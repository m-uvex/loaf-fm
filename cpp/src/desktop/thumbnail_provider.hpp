#pragma once

// Asynchronous thumbnail image provider: image://thumb/<hex path>-<mtime>[/cover][/round]
// Follows the freedesktop.org Thumbnail Managing Standard.

#include "qquickimageprovider.h"
#include "qsize.h"
#include "qstring.h"
#include "qthreadpool.h"

#include <atomic>
#include <cstddef>
#include <memory>
#include <string_view>

namespace loaf {

    // Registered on QQmlEngine via addImageProvider("thumb", new CThumbnailProvider()); engine takes ownership.
    class CThumbnailProvider : public QQuickAsyncImageProvider {
      public:
        CThumbnailProvider();
        ~CThumbnailProvider() override;
        QQuickImageResponse*             requestImageResponse(const QString& id, const QSize& requestedSize) override;

        static void                      cancelDirectory(std::string_view directoryPath);
        static void                      clearMemoryCache();
        [[nodiscard]] static std::size_t memoryCacheBytes();

        // Evicts oldest cached thumbnails under root when total size exceeds maxBytes, down to targetBytes.
        static void evictCache(const QString& root, qint64 maxBytes = 256LL * 1024 * 1024, qint64 targetBytes = 200LL * 1024 * 1024);

      private:
        QThreadPool                        mPool;
        std::shared_ptr<std::atomic<bool>> mShutdown;
    };

} // namespace loaf
