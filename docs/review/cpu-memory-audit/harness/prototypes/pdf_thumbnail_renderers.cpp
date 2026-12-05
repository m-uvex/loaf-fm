#include "pdf_thumbnail_renderers.hpp"

#include "qpdfdocument.h"
#include "qpdfdocumentrenderoptions.h"
#include "qsize.h"
#include "qstring.h"

#include <stdckdint.h>
#include <mupdf/fitz.h>

#include <poppler-qt6.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>

namespace loaf::audit {

    namespace {

        // Per-process MuPDF locks table for safe multi-threaded rendering.
        std::array<std::mutex, FZ_LOCK_MAX> gMupdfLocks;

        void                                mupdfLockFn(void*, int lock) {
            gMupdfLocks[static_cast<std::size_t>(lock)].lock();
        }

        void mupdfUnlockFn(void*, int lock) {
            gMupdfLocks[static_cast<std::size_t>(lock)].unlock();
        }

        const fz_locks_context gMupdfLocksCtx = {
            nullptr,
            &mupdfLockFn,
            &mupdfUnlockFn,
        };

        // RAII wrappers for MuPDF C handles.
        class CMupdfContext {
          public:
            explicit CMupdfContext(std::size_t storeLimitBytes) : mContext(fz_new_context(nullptr, &gMupdfLocksCtx, storeLimitBytes)) {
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

            CMupdfContext(const CMupdfContext&)            = delete;
            CMupdfContext& operator=(const CMupdfContext&) = delete;

            [[nodiscard]] fz_context* get() const noexcept {
                return mContext;
            }

          private:
            fz_context* mContext = nullptr;
        };

        class CMupdfDocument {
          public:
            CMupdfDocument(fz_context* context, fz_document* document) : mContext(context), mDocument(document) {}
            ~CMupdfDocument() {
                if (mContext != nullptr && mDocument != nullptr)
                    fz_drop_document(mContext, mDocument);
            }
            CMupdfDocument(const CMupdfDocument&)            = delete;
            CMupdfDocument& operator=(const CMupdfDocument&) = delete;
            [[nodiscard]] fz_document* get() const noexcept {
                return mDocument;
            }

          private:
            fz_context*  mContext  = nullptr;
            fz_document* mDocument = nullptr;
        };

        class CMupdfPage {
          public:
            CMupdfPage(fz_context* context, fz_page* page) : mContext(context), mPage(page) {}
            ~CMupdfPage() {
                if (mContext != nullptr && mPage != nullptr)
                    fz_drop_page(mContext, mPage);
            }
            CMupdfPage(const CMupdfPage&)            = delete;
            CMupdfPage& operator=(const CMupdfPage&) = delete;
            [[nodiscard]] fz_page* get() const noexcept {
                return mPage;
            }

          private:
            fz_context* mContext = nullptr;
            fz_page*    mPage    = nullptr;
        };

        class CMupdfPixmap {
          public:
            CMupdfPixmap(fz_context* context, fz_pixmap* pixmap) : mContext(context), mPixmap(pixmap) {}
            ~CMupdfPixmap() {
                if (mContext != nullptr && mPixmap != nullptr)
                    fz_drop_pixmap(mContext, mPixmap);
            }
            CMupdfPixmap(const CMupdfPixmap&)            = delete;
            CMupdfPixmap& operator=(const CMupdfPixmap&) = delete;
            [[nodiscard]] fz_pixmap* get() const noexcept {
                return mPixmap;
            }

          private:
            fz_context* mContext = nullptr;
            fz_pixmap*  mPixmap  = nullptr;
        };

    } // namespace

    CMupdfThumbnailRenderer::CMupdfThumbnailRenderer(std::size_t storeLimitBytes) : mStoreLimitBytes(storeLimitBytes) {}

    const char* CMupdfThumbnailRenderer::name() const noexcept {
        return "mupdf";
    }

    SThumbnailResult CMupdfThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        // Per-thread MuPDF context with bounded store limit; avoids lock contention while bounding store RAM.
        thread_local CMupdfContext threadContext(mStoreLimitBytes);
        fz_context*                context = threadContext.get();
        if (context == nullptr)
            return finish(ERenderStatus::Transient, {}, "fz_new_context failed");

        fz_document* rawDoc  = nullptr;
        fz_page*     rawPage = nullptr;
        fz_pixmap*   rawPix  = nullptr;
        QImage       outputImage;
        std::string  errorMsg;
        bool         ok = false;

        fz_try(context) {
            const std::string pathStr = request.filePath.string();
            rawDoc                    = fz_open_document(context, pathStr.c_str());
            if (rawDoc == nullptr) {
                errorMsg = "fz_open_document returned null";
            } else if (fz_needs_password(context, rawDoc) != 0) {
                errorMsg = "password required";
            } else if (fz_count_pages(context, rawDoc) <= 0) {
                errorMsg = "empty document";
            } else {
                rawPage                = fz_load_page(context, rawDoc, 0);
                const fz_rect bounds   = fz_bound_page(context, rawPage);
                const float   pageW    = bounds.x1 - bounds.x0;
                const float   pageH    = bounds.y1 - bounds.y0;
                if (pageW <= 0.0f || pageH <= 0.0f || !std::isfinite(pageW) || !std::isfinite(pageH)) {
                    errorMsg = "invalid page bounds";
                } else {
                    const float     scale  = static_cast<float>(request.targetSize) / std::max(pageW, pageH);
                    const fz_matrix ctm    = fz_scale(scale, scale);
                    const fz_irect  bbox   = fz_round_rect(fz_transform_rect(bounds, ctm));
                    const int       outW   = bbox.x1 - bbox.x0;
                    const int       outH   = bbox.y1 - bbox.y0;
                    if (outW <= 0 || outH <= 0 || outW > 2048 || outH > 2048) {
                        errorMsg = "rendered bounds out of range";
                    } else {
                        rawPix = fz_new_pixmap_from_page_contents(context, rawPage, ctm, fz_device_rgb(context), 0);
                        if (rawPix != nullptr && rawPix->w > 0 && rawPix->h > 0 && rawPix->n == 3) {
                            outputImage = QImage(rawPix->w, rawPix->h, QImage::Format_RGB888);
                            for (int y = 0; y < rawPix->h; ++y) {
                                std::memcpy(outputImage.scanLine(y), rawPix->samples + static_cast<std::size_t>(y) * static_cast<std::size_t>(rawPix->stride),
                                            static_cast<std::size_t>(rawPix->w) * 3U);
                            }
                            ok = true;
                        } else {
                            errorMsg = "pixmap render failed";
                        }
                    }
                }
            }
        }
        fz_always(context) {
            if (rawPix != nullptr)
                fz_drop_pixmap(context, rawPix);
            if (rawPage != nullptr)
                fz_drop_page(context, rawPage);
            if (rawDoc != nullptr)
                fz_drop_document(context, rawDoc);
            fz_empty_store(context);
        }
        fz_catch(context) {
            errorMsg = fz_caught_message(context);
            ok       = false;
        }

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);
        if (!ok || outputImage.isNull())
            return finish(ERenderStatus::Failed, {}, errorMsg.empty() ? "mupdf render failed" : errorMsg);
        return finish(ERenderStatus::Ok, std::move(outputImage));
    }

    const char* CQtPdfThumbnailRenderer::name() const noexcept {
        return "qt-pdf";
    }

    SThumbnailResult CQtPdfThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        QPdfDocument            doc;
        const QPdfDocument::Error err = doc.load(QString::fromStdString(request.filePath.string()));
        if (err != QPdfDocument::Error::None)
            return finish(ERenderStatus::Failed, {}, "QPdfDocument::load failed");
        if (doc.pageCount() <= 0)
            return finish(ERenderStatus::Failed, {}, "empty pdf");

        const QSizeF pagePt = doc.pagePointSize(0);
        if (pagePt.width() <= 0.0 || pagePt.height() <= 0.0 || !std::isfinite(pagePt.width()) || !std::isfinite(pagePt.height()))
            return finish(ERenderStatus::Failed, {}, "invalid page size");

        const double scale = static_cast<double>(request.targetSize) / std::max(pagePt.width(), pagePt.height());
        const QSize  pxSize(std::clamp(static_cast<int>(std::lround(pagePt.width() * scale)), 1, request.targetSize),
                            std::clamp(static_cast<int>(std::lround(pagePt.height() * scale)), 1, request.targetSize));

        QPdfDocumentRenderOptions options;
        QImage                    img = doc.render(0, pxSize, options);
        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);
        if (img.isNull())
            return finish(ERenderStatus::Failed, {}, "QPdfDocument::render returned null");
        return finish(ERenderStatus::Ok, std::move(img));
    }

    const char* CPopplerPdfThumbnailRenderer::name() const noexcept {
        return "poppler-qt6";
    }

    SThumbnailResult CPopplerPdfThumbnailRenderer::render(const SThumbnailRequest& request, const std::atomic<bool>& cancel) {
        const auto startTime = std::chrono::steady_clock::now();
        auto       finish    = [&](ERenderStatus status, QImage image = {}, std::string error = {}) {
            const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
            return SThumbnailResult{status, std::move(image), std::move(error), elapsed};
        };

        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);

        std::unique_ptr<Poppler::Document> doc = Poppler::Document::load(QString::fromStdString(request.filePath.string()));
        if (!doc || doc->isLocked() || doc->numPages() <= 0)
            return finish(ERenderStatus::Failed, {}, "Poppler load/locked failed");

        doc->setRenderHint(Poppler::Document::Antialiasing, true);
        doc->setRenderHint(Poppler::Document::TextAntialiasing, true);

        std::unique_ptr<Poppler::Page> page = doc->page(0);
        if (!page)
            return finish(ERenderStatus::Failed, {}, "Poppler page(0) null");

        const QSizeF pagePt = page->pageSizeF();
        if (pagePt.width() <= 0.0 || pagePt.height() <= 0.0 || !std::isfinite(pagePt.width()) || !std::isfinite(pagePt.height()))
            return finish(ERenderStatus::Failed, {}, "invalid page size");

        const double dpi = 72.0 * static_cast<double>(request.targetSize) / std::max(pagePt.width(), pagePt.height());
        if (!std::isfinite(dpi) || dpi <= 0.0 || dpi > 600.0)
            return finish(ERenderStatus::Failed, {}, "dpi out of bounds");

        QImage img = page->renderToImage(dpi, dpi);
        if (cancel.load(std::memory_order_relaxed))
            return finish(ERenderStatus::Cancelled);
        if (img.isNull())
            return finish(ERenderStatus::Failed, {}, "Poppler renderToImage null");
        return finish(ERenderStatus::Ok, std::move(img));
    }

} // namespace loaf::audit
