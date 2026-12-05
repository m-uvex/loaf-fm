#pragma once

#include "thumbnail_renderer.hpp"

namespace loaf::audit {

    class CQtMultimediaThumbnailRenderer final : public IThumbnailRenderer {
      public:
        CQtMultimediaThumbnailRenderer()           = default;
        ~CQtMultimediaThumbnailRenderer() override = default;

        [[nodiscard]] const char*      name() const noexcept override;
        [[nodiscard]] SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) override;
    };

} // namespace loaf::audit
