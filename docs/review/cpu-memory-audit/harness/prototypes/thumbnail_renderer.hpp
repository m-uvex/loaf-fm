#pragma once

#include "qimage.h"
#include "qstring.h"

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <string>

namespace loaf::audit {

    enum class ERenderStatus {
        Ok,
        Failed,
        Transient,
        Cancelled,
        TimedOut,
    };

    struct SThumbnailRequest {
        std::filesystem::path filePath;
        int                   targetSize = 256;
        int                   timeoutMs  = 5000;
    };

    struct SThumbnailResult {
        ERenderStatus status = ERenderStatus::Failed;
        QImage        image;
        std::string   errorMessage;
        double        elapsedMs = 0.0;
    };

    class IThumbnailRenderer {
      public:
        virtual ~IThumbnailRenderer()                                                                                    = default;
        [[nodiscard]] virtual const char*      name() const noexcept                                                     = 0;
        [[nodiscard]] virtual SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) = 0;
    };

} // namespace loaf::audit
