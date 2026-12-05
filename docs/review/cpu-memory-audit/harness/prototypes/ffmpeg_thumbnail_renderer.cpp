#include "ffmpeg_thumbnail_renderer.hpp"

#include "qtransform.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libavutil/log.h>
#include <libavutil/mathematics.h>
#include <libavutil/rational.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <memory>
#include <mutex>

namespace loaf::audit {

    namespace {

        struct SInterruptContext {
            const std::atomic<bool>*              cancelFlag = nullptr;
            std::chrono::steady_clock::time_point deadline;
            bool                                  timedOut = false;
        };

        int interruptCallback(void* opaque) {
            auto* context = static_cast<SInterruptContext*>(opaque);
            if (context == nullptr)
                return 0;
            if (context->cancelFlag != nullptr && context->cancelFlag->load(std::memory_order_relaxed))
                return 1;
            if (std::chrono::steady_clock::now() >= context->deadline) {
                context->timedOut = true;
                return 1;
            }
            return 0;
        }

        struct SFormatDeleter {
            void operator()(AVFormatContext* formatContext) const noexcept {
                if (formatContext != nullptr)
                    avformat_close_input(&formatContext);
            }
        };

        struct SCodecDeleter {
            void operator()(AVCodecContext* codecContext) const noexcept {
                if (codecContext != nullptr)
                    avcodec_free_context(&codecContext);
            }
        };

        struct SFrameDeleter {
            void operator()(AVFrame* frame) const noexcept {
                if (frame != nullptr)
                    av_frame_free(&frame);
            }
        };

        struct SPacketDeleter {
            void operator()(AVPacket* packet) const noexcept {
                if (packet != nullptr)
                    av_packet_free(&packet);
            }
        };

        struct SSwsDeleter {
            void operator()(SwsContext* swsContext) const noexcept {
                if (swsContext != nullptr)
                    sws_freeContext(swsContext);
            }
        };

        using CFormatContextPtr = std::unique_ptr<AVFormatContext, SFormatDeleter>;
        using CCodecContextPtr  = std::unique_ptr<AVCodecContext, SCodecDeleter>;
        using CFramePtr         = std::unique_ptr<AVFrame, SFrameDeleter>;
        using CPacketPtr        = std::unique_ptr<AVPacket, SPacketDeleter>;
        using CSwsContextPtr    = std::unique_ptr<SwsContext, SSwsDeleter>;

        int extractRotationDegrees(const AVStream* stream, const AVFrame* frame) {
            const std::int32_t* matrix = nullptr;
            if (frame != nullptr) {
                if (const AVFrameSideData* frameSide = av_frame_get_side_data(frame, AV_FRAME_DATA_DISPLAYMATRIX);
                    frameSide != nullptr && frameSide->size >= static_cast<std::size_t>(9 * sizeof(std::int32_t))) {
                    matrix = reinterpret_cast<const std::int32_t*>(frameSide->data);
                }
            }
            if (matrix == nullptr && stream != nullptr && stream->codecpar != nullptr) {
                if (const AVPacketSideData* pktSide = av_packet_side_data_get(stream->codecpar->coded_side_data, stream->codecpar->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
                    pktSide != nullptr && pktSide->size >= static_cast<std::size_t>(9 * sizeof(std::int32_t))) {
                    matrix = reinterpret_cast<const std::int32_t*>(pktSide->data);
                }
            }
            if (matrix == nullptr)
                return 0;
            const double rawDeg  = -av_display_rotation_get(matrix);
            const int    rounded = (static_cast<int>(std::lround(rawDeg / 90.0)) * 90) % 360;
            return rounded < 0 ? rounded + 360 : rounded;
        }

        bool isNearBlack(const QImage& image) {
            if (image.isNull() || image.width() <= 0 || image.height() <= 0)
                return true;
            const int    stepX     = std::max(1, image.width() / 16);
            const int    stepY     = std::max(1, image.height() / 16);
            double       lumaSum   = 0.0;
            double       lumaSqSum = 0.0;
            std::int64_t samples   = 0;
            for (int y = 0; y < image.height(); y += stepY) {
                const auto* line = reinterpret_cast<const std::uint8_t*>(image.constScanLine(y));
                for (int x = 0; x < image.width(); x += stepX) {
                    const std::uint8_t r    = line[x * 4 + 0];
                    const std::uint8_t g    = line[x * 4 + 1];
                    const std::uint8_t b    = line[x * 4 + 2];
                    const double       luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                    lumaSum += luma;
                    lumaSqSum += luma * luma;
                    ++samples;
                }
            }
            if (samples == 0)
                return true;
            const double mean     = lumaSum / static_cast<double>(samples);
            const double variance = std::max(0.0, (lumaSqSum / static_cast<double>(samples)) - mean * mean);
            return mean < 14.0 && variance < 45.0;
        }

        QImage frameToScaledImage(const AVFrame* frame, const AVStream* stream, int targetSize) {
            if (frame == nullptr || frame->width <= 0 || frame->height <= 0)
                return {};
            AVRational sar = frame->sample_aspect_ratio;
            if (sar.num <= 0 || sar.den <= 0)
                sar = stream->sample_aspect_ratio;
            double displayWidth  = static_cast<double>(frame->width);
            double displayHeight = static_cast<double>(frame->height);
            if (sar.num > 0 && sar.den > 0 && sar.num != sar.den)
                displayWidth = displayWidth * static_cast<double>(sar.num) / static_cast<double>(sar.den);

            const double scale = std::min(1.0, static_cast<double>(targetSize) / std::max(displayWidth, displayHeight));
            const int    outW  = std::max(1, static_cast<int>(std::lround(displayWidth * scale)));
            const int    outH  = std::max(1, static_cast<int>(std::lround(displayHeight * scale)));

            CSwsContextPtr sws(sws_getContext(frame->width, frame->height, static_cast<AVPixelFormat>(frame->format), outW, outH, AV_PIX_FMT_RGBA, SWS_BILINEAR, nullptr,
                                              nullptr, nullptr));
            if (!sws)
                return {};

            QImage          out(outW, outH, QImage::Format_RGBA8888);
            std::uint8_t*   dstData[4]     = {out.bits(), nullptr, nullptr, nullptr};
            int             dstLinesize[4] = {static_cast<int>(out.bytesPerLine()), 0, 0, 0};
            const int       scaled         = sws_scale(sws.get(), frame->data, frame->linesize, 0, frame->height, dstData, dstLinesize);
            if (scaled <= 0)
                return {};

            const int rotation = extractRotationDegrees(stream, frame);
            if (rotation != 0) {
                QTransform transform;
                transform.rotate(rotation);
                out = out.transformed(transform, Qt::SmoothTransformation);
            }
            return out;
        }

        QImage decodeAttachedPicture(const AVStream* stream, int targetSize) {
            if (stream == nullptr || (stream->disposition & AV_DISPOSITION_ATTACHED_PIC) == 0)
                return {};
            const AVPacket& attached = stream->attached_pic;
            if (attached.data == nullptr || attached.size <= 0)
                return {};
            QImage cover;
            if (!cover.loadFromData(attached.data, attached.size))
                return {};
            if (cover.width() > targetSize || cover.height() > targetSize)
                cover = cover.scaled(targetSize, targetSize, Qt::KeepAspectRatio, Qt::SmoothTransformation);
            return cover;
        }

    } // namespace

    CFfmpegThumbnailRenderer::CFfmpegThumbnailRenderer() {
        static std::once_flag initOnce;
        std::call_once(initOnce, []() { av_log_set_level(AV_LOG_QUIET); });
    }

    const char* CFfmpegThumbnailRenderer::name() const noexcept {
        return "ffmpeg-direct";
    }

    SThumbnailResult CFfmpegThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        SInterruptContext interruptContext{
            .cancelFlag = &cancel,
            .deadline   = startTime + std::chrono::milliseconds(std::max(500, request.timeoutMs)),
            .timedOut   = false,
        };

        AVFormatContext* rawFormat = avformat_alloc_context();
        if (rawFormat == nullptr)
            return finish(ERenderStatus::Transient, {}, "avformat_alloc_context failed");
        rawFormat->interrupt_callback.callback = &interruptCallback;
        rawFormat->interrupt_callback.opaque   = &interruptContext;
        rawFormat->probesize                   = 2 * 1024 * 1024;
        rawFormat->max_analyze_duration        = 1500000;
        rawFormat->flags |= AVFMT_FLAG_NONBLOCK;

        const std::string pathStr = request.filePath.string();
        if (avformat_open_input(&rawFormat, pathStr.c_str(), nullptr, nullptr) < 0) {
            if (interruptContext.timedOut)
                return finish(ERenderStatus::TimedOut, {}, "open timed out");
            if (cancel.load(std::memory_order_relaxed))
                return finish(ERenderStatus::Cancelled);
            return finish(ERenderStatus::Failed, {}, "avformat_open_input failed");
        }
        CFormatContextPtr formatContext(rawFormat);

        if (avformat_find_stream_info(formatContext.get(), nullptr) < 0)
            return finish(ERenderStatus::Failed, {}, "avformat_find_stream_info failed");

        // Fast path: embedded cover art (covers both MP3/FLAC/M4A audio and videos with attached_pic).
        for (unsigned int i = 0; i < formatContext->nb_streams; ++i) {
            const AVStream* stream = formatContext->streams[i];
            if ((stream->disposition & AV_DISPOSITION_ATTACHED_PIC) != 0) {
                QImage cover = decodeAttachedPicture(stream, request.targetSize);
                if (!cover.isNull())
                    return finish(ERenderStatus::Ok, std::move(cover));
            }
        }

        const int videoIndex = av_find_best_stream(formatContext.get(), AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
        if (videoIndex < 0)
            return finish(ERenderStatus::Failed, {}, "no video stream");

        AVStream*      videoStream = formatContext->streams[videoIndex];
        const AVCodec* decoder     = avcodec_find_decoder(videoStream->codecpar->codec_id);
        if (decoder == nullptr)
            return finish(ERenderStatus::Failed, {}, "decoder not found");

        CCodecContextPtr codecContext(avcodec_alloc_context3(decoder));
        if (!codecContext)
            return finish(ERenderStatus::Transient, {}, "avcodec_alloc_context3 failed");
        if (avcodec_parameters_to_context(codecContext.get(), videoStream->codecpar) < 0)
            return finish(ERenderStatus::Failed, {}, "avcodec_parameters_to_context failed");

        // Bounded resource limits: single decoder thread, skip non-keyframes on seek probe.
        codecContext->thread_count = 1;
        codecContext->thread_type  = 0;

        if (avcodec_open2(codecContext.get(), decoder, nullptr) < 0)
            return finish(ERenderStatus::Failed, {}, "avcodec_open2 failed");

        CFramePtr  frame(av_frame_alloc());
        CPacketPtr packet(av_packet_alloc());
        if (!frame || !packet)
            return finish(ERenderStatus::Transient, {}, "frame/packet alloc failed");

        auto decodeOneAt = [&](double fraction, bool keyframeOnly) -> QImage {
            if (formatContext->duration > 0 && fraction > 0.0) {
                const std::int64_t seekTarget = static_cast<std::int64_t>(static_cast<double>(formatContext->duration) * fraction);
                (void)av_seek_frame(formatContext.get(), -1, seekTarget, AVSEEK_FLAG_BACKWARD);
                avcodec_flush_buffers(codecContext.get());
            }
            codecContext->skip_frame = keyframeOnly ? AVDISCARD_NONKEY : AVDISCARD_DEFAULT;

            int packetsRead = 0;
            while (packetsRead < 96 && av_read_frame(formatContext.get(), packet.get()) >= 0) {
                if (cancel.load(std::memory_order_relaxed) || interruptContext.timedOut) {
                    av_packet_unref(packet.get());
                    return {};
                }
                if (packet->stream_index != videoIndex) {
                    av_packet_unref(packet.get());
                    continue;
                }
                ++packetsRead;
                const int sendRc = avcodec_send_packet(codecContext.get(), packet.get());
                av_packet_unref(packet.get());
                if (sendRc < 0 && sendRc != AVERROR(EAGAIN))
                    continue;
                const int recvRc = avcodec_receive_frame(codecContext.get(), frame.get());
                if (recvRc == 0) {
                    QImage img = frameToScaledImage(frame.get(), videoStream, request.targetSize);
                    av_frame_unref(frame.get());
                    if (!img.isNull())
                        return img;
                }
            }
            // Flush decoder for single-frame / short clips.
            (void)avcodec_send_packet(codecContext.get(), nullptr);
            if (avcodec_receive_frame(codecContext.get(), frame.get()) == 0) {
                QImage img = frameToScaledImage(frame.get(), videoStream, request.targetSize);
                av_frame_unref(frame.get());
                return img;
            }
            return {};
        };

        // Try 15% keyframe first; if near-black, probe 45% and 70%; fallback to frame 0 full decode.
        QImage bestImage;
        for (const double frac : {0.15, 0.45, 0.70}) {
            if (cancel.load(std::memory_order_relaxed))
                return finish(ERenderStatus::Cancelled);
            if (interruptContext.timedOut)
                return finish(ERenderStatus::TimedOut);
            QImage candidate = decodeOneAt(frac, true);
            if (candidate.isNull())
                continue;
            bestImage = candidate;
            if (!isNearBlack(candidate))
                return finish(ERenderStatus::Ok, std::move(candidate));
        }
        if (bestImage.isNull()) {
            (void)av_seek_frame(formatContext.get(), -1, 0, AVSEEK_FLAG_BACKWARD);
            avcodec_flush_buffers(codecContext.get());
            bestImage = decodeOneAt(0.0, false);
        }

        if (interruptContext.timedOut)
            return finish(ERenderStatus::TimedOut);
        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);
        if (bestImage.isNull())
            return finish(ERenderStatus::Failed, {}, "no decodable video frame");
        return finish(ERenderStatus::Ok, std::move(bestImage));
    }

} // namespace loaf::audit
