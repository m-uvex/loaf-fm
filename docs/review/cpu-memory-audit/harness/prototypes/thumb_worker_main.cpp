#include "ffmpeg_thumbnail_renderer.hpp"
#include "pdf_thumbnail_renderers.hpp"

#include "qbuffer.h"
#include "qguiapplication.h"

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <memory>
#include <string>
#include <sys/resource.h>
#include <unistd.h>
#include <vector>

namespace {

    bool readExact(int fd, void* dst, std::size_t n) {
        auto*       out  = static_cast<std::uint8_t*>(dst);
        std::size_t done = 0;
        while (done < n) {
            const ssize_t r = ::read(fd, out + done, n - done);
            if (r <= 0)
                return false;
            done += static_cast<std::size_t>(r);
        }
        return true;
    }

    bool writeExact(int fd, const void* src, std::size_t n) {
        const auto* in   = static_cast<const std::uint8_t*>(src);
        std::size_t done = 0;
        while (done < n) {
            const ssize_t w = ::write(fd, in + done, n - done);
            if (w <= 0)
                return false;
            done += static_cast<std::size_t>(w);
        }
        return true;
    }

    void applyMemoryLimitMb(std::uint64_t limitMb) {
        if (limitMb == 0)
            return;
        const rlim_t bytes = static_cast<rlim_t>(limitMb) * 1024ULL * 1024ULL;
        struct rlimit lim{bytes, bytes};
        (void)::setrlimit(RLIMIT_AS, &lim);
    }

} // namespace

int main(int argc, char* argv[]) {
    std::string   backend   = "ffmpeg";
    std::uint64_t limitAsMb = 512;
    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--backend" && i + 1 < argc)
            backend = argv[++i];
        else if (arg == "--limit-as-mb" && i + 1 < argc)
            limitAsMb = static_cast<std::uint64_t>(std::strtoull(argv[++i], nullptr, 10));
    }

    // QtPdf requires a QGuiApplication (offscreen); FFmpeg/MuPDF/Poppler only need QCoreApplication/QImage.
    QGuiApplication                                app(argc, argv);
    applyMemoryLimitMb(limitAsMb);

    std::unique_ptr<loaf::audit::IThumbnailRenderer> renderer;
    if (backend == "ffmpeg")
        renderer = std::make_unique<loaf::audit::CFfmpegThumbnailRenderer>();
    else if (backend == "mupdf")
        renderer = std::make_unique<loaf::audit::CMupdfThumbnailRenderer>(32ULL * 1024 * 1024);
    else if (backend == "qtpdf")
        renderer = std::make_unique<loaf::audit::CQtPdfThumbnailRenderer>();
    else if (backend == "poppler")
        renderer = std::make_unique<loaf::audit::CPopplerPdfThumbnailRenderer>();
    else
        return 2;

    const std::atomic<bool> cancel{false};

    for (;;) {
        std::uint32_t pathLen    = 0;
        std::uint32_t targetSize = 256;
        std::uint32_t timeoutMs  = 5000;
        if (!readExact(STDIN_FILENO, &pathLen, sizeof(pathLen)))
            break;
        if (!readExact(STDIN_FILENO, &targetSize, sizeof(targetSize)))
            break;
        if (!readExact(STDIN_FILENO, &timeoutMs, sizeof(timeoutMs)))
            break;
        if (pathLen == 0 || pathLen > 65536)
            break;
        std::string path(pathLen, '\0');
        if (!readExact(STDIN_FILENO, path.data(), pathLen))
            break;

        const loaf::audit::SThumbnailRequest req{
            .filePath   = path,
            .targetSize = static_cast<int>(targetSize),
            .timeoutMs  = static_cast<int>(timeoutMs),
        };
        const auto res = renderer->render(req, cancel);

        std::uint8_t  statusByte = static_cast<std::uint8_t>(res.status == loaf::audit::ERenderStatus::Ok ? 0 : 1);
        std::uint32_t width      = 0;
        std::uint32_t height     = 0;
        QByteArray    rgbaBytes;
        if (statusByte == 0 && !res.image.isNull()) {
            const QImage converted = res.image.convertToFormat(QImage::Format_RGBA8888);
            width                  = static_cast<std::uint32_t>(converted.width());
            height                 = static_cast<std::uint32_t>(converted.height());
            rgbaBytes.resize(static_cast<qsizetype>(width) * static_cast<qsizetype>(height) * 4);
            for (std::uint32_t y = 0; y < height; ++y)
                std::memcpy(rgbaBytes.data() + static_cast<std::size_t>(y) * width * 4U, converted.constScanLine(static_cast<int>(y)), width * 4U);
        }
        const std::uint32_t payloadLen = static_cast<std::uint32_t>(rgbaBytes.size());
        if (!writeExact(STDOUT_FILENO, &statusByte, sizeof(statusByte)))
            break;
        if (!writeExact(STDOUT_FILENO, &width, sizeof(width)))
            break;
        if (!writeExact(STDOUT_FILENO, &height, sizeof(height)))
            break;
        if (!writeExact(STDOUT_FILENO, &payloadLen, sizeof(payloadLen)))
            break;
        if (payloadLen > 0 && !writeExact(STDOUT_FILENO, rgbaBytes.constData(), payloadLen))
            break;
    }
    return 0;
}
