#pragma once

#include "thumbnail_renderer.hpp"

#include <string>

namespace loaf::audit {

    class CExternalThumbnailRenderer final : public IThumbnailRenderer {
      public:
        enum class ETool {
            FfmpegThumbnailer,
            EvinceThumbnailer,
        };

        explicit CExternalThumbnailRenderer(ETool tool);
        ~CExternalThumbnailRenderer() override = default;

        [[nodiscard]] const char*      name() const noexcept override;
        [[nodiscard]] SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) override;

      private:
        ETool mTool = ETool::FfmpegThumbnailer;
    };

} // namespace loaf::audit
