#pragma once

#include "qimage.h"
#include "qstring.h"

#include <atomic>
#include <chrono>

namespace loaf {

    enum class EThumbnailRenderStatus {
        Ok,
        Unsupported,
        Failed,
        Cancelled,
        TransientError,
    };

    struct SThumbnailRenderResult {
        EThumbnailRenderStatus status = EThumbnailRenderStatus::Unsupported;
        QImage                 image;
    };

    class IThumbnailRenderer {
      public:
        virtual ~IThumbnailRenderer() = default;

        [[nodiscard]] virtual bool                   supportsMime(const QString& mimeType) const = 0;

        [[nodiscard]] virtual SThumbnailRenderResult render(const QString& filePath, int targetSize, std::chrono::milliseconds timeout,
                                                            const std::atomic<bool>& cancelled) const = 0;
    };

} // namespace loaf
