#include "qtmultimedia_thumbnail_renderer.hpp"

#include "qeventloop.h"
#include "qmediaplayer.h"
#include "qtimer.h"
#include "qurl.h"
#include "qvideoframe.h"
#include "qvideosink.h"

#include <chrono>

namespace loaf::audit {

    const char* CQtMultimediaThumbnailRenderer::name() const noexcept {
        return "qt-multimedia";
    }

    SThumbnailResult CQtMultimediaThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        QEventLoop   loop;
        QMediaPlayer player;
        QVideoSink   sink;
        QImage       captured;
        bool         errored = false;

        player.setVideoSink(&sink);
        QObject::connect(&sink, &QVideoSink::videoFrameChanged, &loop, [&](const QVideoFrame& frame) {
            if (!captured.isNull() || !frame.isValid())
                return;
            QImage img = frame.toImage();
            if (!img.isNull()) {
                captured = img.scaled(request.targetSize, request.targetSize, Qt::KeepAspectRatio, Qt::SmoothTransformation);
                loop.quit();
            }
        });
        QObject::connect(&player, &QMediaPlayer::errorOccurred, &loop, [&](QMediaPlayer::Error, const QString&) {
            errored = true;
            loop.quit();
        });

        QTimer timer;
        timer.setSingleShot(true);
        QObject::connect(&timer, &QTimer::timeout, &loop, &QEventLoop::quit);
        timer.start(std::max(500, request.timeoutMs));

        player.setSource(QUrl::fromLocalFile(QString::fromStdString(request.filePath.string())));
        player.play();
        loop.exec();
        player.stop();

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);
        if (errored || captured.isNull())
            return finish(ERenderStatus::Failed, {}, "QMediaPlayer failed to grab frame");
        return finish(ERenderStatus::Ok, std::move(captured));
    }

} // namespace loaf::audit
