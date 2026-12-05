#include "external_thumbnail_renderer.hpp"

#include "qimagereader.h"
#include "qprocess.h"
#include "qtemporarydir.h"

#include <chrono>

namespace loaf::audit {

    CExternalThumbnailRenderer::CExternalThumbnailRenderer(ETool tool) : mTool(tool) {}

    const char* CExternalThumbnailRenderer::name() const noexcept {
        return mTool == ETool::FfmpegThumbnailer ? "external-ffmpegthumbnailer" : "external-evince-thumbnailer";
    }

    SThumbnailResult CExternalThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        QTemporaryDir tempDir;
        if (!tempDir.isValid())
            return finish(ERenderStatus::Transient, {}, "tempDir invalid");
        const QString outPath = tempDir.filePath(QStringLiteral("thumb.png"));
        const QString inPath  = QString::fromStdString(request.filePath.string());

        QProcess      proc;
        if (mTool == ETool::FfmpegThumbnailer) {
            proc.setProgram(QStringLiteral("ffmpegthumbnailer"));
            proc.setArguments({QStringLiteral("-i"), inPath, QStringLiteral("-o"), outPath, QStringLiteral("-s"), QString::number(request.targetSize)});
        } else {
            proc.setProgram(QStringLiteral("evince-thumbnailer"));
            proc.setArguments({QStringLiteral("-s"), QString::number(request.targetSize), inPath, outPath});
        }
        proc.setStandardOutputFile(QProcess::nullDevice());
        proc.setStandardErrorFile(QProcess::nullDevice());
        proc.start();
        if (!proc.waitForStarted(3000))
            return finish(ERenderStatus::Transient, {}, "failed to start external tool");

        const int timeoutMs = std::max(500, request.timeoutMs);
        for (int waited = 0; waited < timeoutMs; waited += 50) {
            if (proc.waitForFinished(50))
                break;
            if (cancel.load(std::memory_order_relaxed)) {
                proc.kill();
                proc.waitForFinished(1000);
                return finish(ERenderStatus::Cancelled);
            }
        }
        if (proc.state() != QProcess::NotRunning) {
            proc.kill();
            proc.waitForFinished(1000);
            return finish(ERenderStatus::TimedOut, {}, "external thumbnailer timed out");
        }
        if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0)
            return finish(ERenderStatus::Failed, {}, "external tool exited non-zero");

        QImageReader reader(outPath);
        QImage       img = reader.read();
        if (img.isNull())
            return finish(ERenderStatus::Failed, {}, "empty output image");
        return finish(ERenderStatus::Ok, std::move(img));
    }

} // namespace loaf::audit
