#include "mupdf_thumbnail_renderer.hpp"

#include "qfile.h"

#include <stdckdint.h>
#include <mupdf/fitz.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <mutex>

namespace loaf {

    namespace {

        constexpr int                        kMaxRenderedEdge = 2048;

        std::array<std::mutex, FZ_LOCK_MAX>& mupdfLocks() {
            // Intentionally leaked so MuPDF locks outlive thread_local CMupdfContext destructors on worker-thread exit.
            static auto* locks = new std::array<std::mutex, FZ_LOCK_MAX>();
            return *locks;
        }

        void lockMupdf(void*, int lockIndex) {
            mupdfLocks()[static_cast<std::size_t>(lockIndex)].lock();
        }

        void unlockMupdf(void*, int lockIndex) {
            mupdfLocks()[static_cast<std::size_t>(lockIndex)].unlock();
        }

        const fz_locks_context gMupdfLocksContext = {
            nullptr,
            &lockMupdf,
            &unlockMupdf,
        };

        class CMupdfContext {
          public:
            explicit CMupdfContext(std::size_t storeLimitBytes) : mContext(fz_new_context(nullptr, &gMupdfLocksContext, storeLimitBytes)) {
                if (mContext != nullptr) {
                    fz_set_error_callback(mContext, [](void*, const char*) {}, nullptr);
                    fz_set_warning_callback(mContext, [](void*, const char*) {}, nullptr);
                    fz_register_document_handlers(mContext);
                }
            }

            ~CMupdfContext() {
                if (mContext != nullptr)
                    fz_drop_context(mContext);
            }

            CMupdfContext(const CMupdfContext&)                       = delete;
            CMupdfContext&            operator=(const CMupdfContext&) = delete;

            [[nodiscard]] fz_context* get() const noexcept {
                return mContext;
            }

          private:
            fz_context* mContext = nullptr;
        };

        struct SMupdfRenderState {
            fz_document* document = nullptr;
            fz_page*     page     = nullptr;
            fz_pixmap*   pixmap   = nullptr;
            QImage       image;
            bool         ok = false;
        };

        void renderPageInContext(fz_context* context, const char* filePath, int targetSize, SMupdfRenderState& state) {
            fz_try(context) {
                state.document = fz_open_document(context, filePath);
                if (state.document != nullptr && fz_needs_password(context, state.document) == 0 && fz_count_pages(context, state.document) > 0) {
                    state.page               = fz_load_page(context, state.document, 0);
                    const fz_rect bounds     = fz_bound_page(context, state.page);
                    const float   pageWidth  = bounds.x1 - bounds.x0;
                    const float   pageHeight = bounds.y1 - bounds.y0;
                    if (pageWidth > 0.0f && pageHeight > 0.0f && std::isfinite(pageWidth) && std::isfinite(pageHeight)) {
                        const float     scale     = static_cast<float>(targetSize) / std::max(pageWidth, pageHeight);
                        const fz_matrix transform = fz_scale(scale, scale);
                        const fz_irect  box       = fz_round_rect(fz_transform_rect(bounds, transform));
                        const int       outWidth  = box.x1 - box.x0;
                        const int       outHeight = box.y1 - box.y0;
                        if (outWidth > 0 && outHeight > 0 && outWidth <= kMaxRenderedEdge && outHeight <= kMaxRenderedEdge) {
                            state.pixmap = fz_new_pixmap_from_page_contents(context, state.page, transform, fz_device_rgb(context), 0);
                            if (state.pixmap != nullptr && state.pixmap->w > 0 && state.pixmap->h > 0 && state.pixmap->n == 3) {
                                state.image = QImage(state.pixmap->w, state.pixmap->h, QImage::Format_RGB888);
                                for (int y = 0; y < state.pixmap->h; ++y) {
                                    std::memcpy(state.image.scanLine(y), state.pixmap->samples + static_cast<std::size_t>(y) * static_cast<std::size_t>(state.pixmap->stride),
                                                static_cast<std::size_t>(state.pixmap->w) * 3U);
                                }
                                state.ok = true;
                            }
                        }
                    }
                }
            }
            fz_always(context) {
                if (state.pixmap != nullptr) {
                    fz_drop_pixmap(context, state.pixmap);
                    state.pixmap = nullptr;
                }
                if (state.page != nullptr) {
                    fz_drop_page(context, state.page);
                    state.page = nullptr;
                }
                if (state.document != nullptr) {
                    fz_drop_document(context, state.document);
                    state.document = nullptr;
                }
                fz_empty_store(context);
            }
            fz_catch(context) {
                state.ok    = false;
                state.image = {};
            }
        }

    } // namespace

    CMupdfThumbnailRenderer::CMupdfThumbnailRenderer(std::size_t storeLimitBytes) : mStoreLimitBytes(storeLimitBytes) {}

    bool CMupdfThumbnailRenderer::supportsMime(const QString& mimeType) const {
        return mimeType == QLatin1StringView("application/pdf");
    }

    SThumbnailRenderResult CMupdfThumbnailRenderer::render(const QString& filePath, int targetSize, std::chrono::milliseconds timeout, const std::atomic<bool>& cancelled) const {
        (void)timeout;
        if (cancelled.load(std::memory_order_relaxed))
            return {EThumbnailRenderStatus::Cancelled, {}};
        if (targetSize <= 0)
            return {EThumbnailRenderStatus::Failed, {}};

        thread_local CMupdfContext threadContext(mStoreLimitBytes);
        fz_context*                context = threadContext.get();
        if (context == nullptr)
            return {EThumbnailRenderStatus::TransientError, {}};

        const QByteArray  encodedPath = QFile::encodeName(filePath);
        SMupdfRenderState state;
        renderPageInContext(context, encodedPath.constData(), targetSize, state);

        if (cancelled.load(std::memory_order_relaxed))
            return {EThumbnailRenderStatus::Cancelled, {}};
        if (!state.ok || state.image.isNull())
            return {EThumbnailRenderStatus::Failed, {}};
        return {EThumbnailRenderStatus::Ok, std::move(state.image)};
    }

} // namespace loaf
