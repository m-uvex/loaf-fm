#pragma once

#include "thumbnail_renderer.hpp"

namespace loaf::audit {

    class CMupdfThumbnailRenderer final : public IThumbnailRenderer {
      public:
        explicit CMupdfThumbnailRenderer(std::size_t storeLimitBytes = 32ULL * 1024 * 1024);
        ~CMupdfThumbnailRenderer() override = default;

        [[nodiscard]] const char*      name() const noexcept override;
        [[nodiscard]] SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) override;

      private:
        std::size_t mStoreLimitBytes = 32ULL * 1024 * 1024;
    };

    class CQtPdfThumbnailRenderer final : public IThumbnailRenderer {
      public:
        CQtPdfThumbnailRenderer()           = default;
        ~CQtPdfThumbnailRenderer() override = default;

        [[nodiscard]] const char*      name() const noexcept override;
        [[nodiscard]] SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) override;
    };

    class CPopplerPdfThumbnailRenderer final : public IThumbnailRenderer {
      public:
        CPopplerPdfThumbnailRenderer()           = default;
        ~CPopplerPdfThumbnailRenderer() override = default;

        [[nodiscard]] const char*      name() const noexcept override;
        [[nodiscard]] SThumbnailResult render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) override;
    };

} // namespace loaf::audit
