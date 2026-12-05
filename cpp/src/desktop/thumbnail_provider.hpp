#pragma once

// Asynchronous thumbnail image provider: image://thumb/<hex path>-<mtime>[/cover][/round]
// Follows the freedesktop.org Thumbnail Managing Standard.

#include "qbytearray.h"
#include "qimage.h"
#include "qobject.h"
#include "qquickimageprovider.h"
#include "qrunnable.h"
#include "qsize.h"
#include "qstring.h"
#include "qthreadpool.h"

#include <atomic>
#include <memory>

namespace loaf {

    // Work item run on CThumbnailProvider's thread pool. Owned by Qt's QThreadPool (autoDelete = true).
    class CThumbnailRunnable : public QObject, public QRunnable {
        Q_OBJECT
      public:
        CThumbnailRunnable(const QByteArray& rawPath, const QSize& requestedSize, bool cover, bool roundCorners, std::shared_ptr<std::atomic<bool>> cancelled,
                           std::shared_ptr<std::atomic<bool>> shutdown);
        void run() override;

      Q_SIGNALS:
        void done(const QImage& image, const QString& error);

      private:
        QByteArray                         mRawPath;
        QSize                              mRequestedSize;
        bool                               mCover        = false;
        bool                               mRoundCorners = false;
        std::shared_ptr<std::atomic<bool>> mCancelled;
        std::shared_ptr<std::atomic<bool>> mShutdown;
    };

    // Registered on QQmlEngine via addImageProvider("thumb", new CThumbnailProvider()); engine takes ownership.
    class CThumbnailProvider : public QQuickAsyncImageProvider {
      public:
        CThumbnailProvider();
        ~CThumbnailProvider() override;
        QQuickImageResponse* requestImageResponse(const QString& id, const QSize& requestedSize) override;

        // Evicts oldest cached thumbnails under root when total size exceeds maxBytes, down to targetBytes.
        static void evictCache(const QString& root, qint64 maxBytes = 256LL * 1024 * 1024, qint64 targetBytes = 200LL * 1024 * 1024);

      private:
        QThreadPool                        mPool;
        std::shared_ptr<std::atomic<bool>> mShutdown;
    };

} // namespace loaf
