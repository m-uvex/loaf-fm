#include "../src/core/util.hpp"
#include "../src/desktop/ffmpeg_thumbnail_renderer.hpp"
#include "../src/desktop/mupdf_thumbnail_renderer.hpp"
#include "../src/desktop/thumbnail_provider.hpp"

#include "qdir.h"
#include "qelapsedtimer.h"
#include "qfileinfo.h"
#include "qimage.h"
#include "qimagereader.h"
#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <atomic>
#include <chrono>
#include <string_view>
#include <thread>

namespace loaf {

    namespace {

        constexpr std::string_view kMinimalPdf = "%PDF-1.4\n"
                                                 "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n"
                                                 "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n"
                                                 "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>\nendobj\n"
                                                 "xref\n0 4\n"
                                                 "0000000000 65535 f \n"
                                                 "0000000009 00000 n \n"
                                                 "0000000058 00000 n \n"
                                                 "0000000115 00000 n \n"
                                                 "trailer\n<< /Size 4 /Root 1 0 R >>\n"
                                                 "startxref\n190\n%%EOF\n";

    } // namespace

    class CThumbnailRenderersTest : public QObject {
        Q_OBJECT

      private slots:
        void mupdfRendersValidPdfAndRespectsCancellation();
        void ffmpegSupportsMediaMimesAndHandlesInvalidInput();
        void thumbnailProviderHitsDiskCacheWithoutRewriting();
        void thumbnailProviderMemoryCacheStripsForeignMetadataAndCancelsDirectory();
    };

    void CThumbnailRenderersTest::mupdfRendersValidPdfAndRespectsCancellation() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto pdfPath     = std::filesystem::path(tmpDir.path().toStdString()) / "sample.pdf";
        const auto corruptPath = std::filesystem::path(tmpDir.path().toStdString()) / "corrupt.pdf";
        QVERIFY(writeAtomic(pdfPath, kMinimalPdf).has_value());
        QVERIFY(writeAtomic(corruptPath, std::string_view{"not a pdf"}).has_value());

        CMupdfThumbnailRenderer renderer;
        QVERIFY(renderer.supportsMime(QStringLiteral("application/pdf")));
        QVERIFY(!renderer.supportsMime(QStringLiteral("image/png")));

        std::atomic<bool> cancelled{false};
        const auto        ok = renderer.render(QString::fromStdString(pdfPath.string()), 128, std::chrono::milliseconds(5000), cancelled);
        QCOMPARE(ok.status, EThumbnailRenderStatus::Ok);
        QVERIFY(!ok.image.isNull());
        QVERIFY(ok.image.width() <= 128);
        QVERIFY(ok.image.height() <= 128);
        QVERIFY(ok.image.height() > ok.image.width());

        const auto bad = renderer.render(QString::fromStdString(corruptPath.string()), 128, std::chrono::milliseconds(5000), cancelled);
        QCOMPARE(bad.status, EThumbnailRenderStatus::Failed);
        QVERIFY(bad.image.isNull());

        cancelled.store(true);
        const auto aborted = renderer.render(QString::fromStdString(pdfPath.string()), 128, std::chrono::milliseconds(5000), cancelled);
        QCOMPARE(aborted.status, EThumbnailRenderStatus::Cancelled);
    }

    void CThumbnailRenderersTest::ffmpegSupportsMediaMimesAndHandlesInvalidInput() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto badVideo = std::filesystem::path(tmpDir.path().toStdString()) / "broken.mp4";
        QVERIFY(writeAtomic(badVideo, std::string_view{"corrupt video bytes"}).has_value());

        CFfmpegThumbnailRenderer renderer;
        QVERIFY(renderer.supportsMime(QStringLiteral("video/mp4")));
        QVERIFY(renderer.supportsMime(QStringLiteral("audio/mpeg")));
        QVERIFY(!renderer.supportsMime(QStringLiteral("application/pdf")));

        std::atomic<bool> cancelled{false};
        const auto        bad = renderer.render(QString::fromStdString(badVideo.string()), 128, std::chrono::milliseconds(5000), cancelled);
        QCOMPARE(bad.status, EThumbnailRenderStatus::Failed);
        QVERIFY(bad.image.isNull());

        cancelled.store(true);
        const auto aborted = renderer.render(QString::fromStdString(badVideo.string()), 128, std::chrono::milliseconds(5000), cancelled);
        QCOMPARE(aborted.status, EThumbnailRenderStatus::Cancelled);
    }

    void CThumbnailRenderersTest::thumbnailProviderHitsDiskCacheWithoutRewriting() {
        QTemporaryDir tmpDir;
        QTemporaryDir cacheDir;
        QVERIFY(tmpDir.isValid() && cacheDir.isValid());

        const QByteArray oldCache = qgetenv("XDG_CACHE_HOME");
        qputenv("XDG_CACHE_HOME", cacheDir.path().toUtf8());

        const auto pdfPath = std::filesystem::path(tmpDir.path().toStdString()) / "cached.pdf";
        QVERIFY(writeAtomic(pdfPath, kMinimalPdf).has_value());

        CThumbnailProvider provider;
        const QString      thumbId = QString::fromLatin1(QByteArray::fromStdString(pdfPath.string()).toHex()) + QStringLiteral("-1");

        auto               fetchOnce = [&]() {
            QQuickImageResponse* response = provider.requestImageResponse(thumbId, QSize(96, 96));
            QSignalSpy           spy(response, &QQuickImageResponse::finished);
            if (!spy.wait(5000)) {
                delete response;
                return false;
            }
            std::unique_ptr<QQuickTextureFactory> factory(response->textureFactory());
            const bool                            ok = factory != nullptr && !factory->image().isNull() && factory->image().width() > 1;
            delete response;
            return ok;
        };

        QVERIFY(fetchOnce());
        const QDir          normalDir(cacheDir.path() + QStringLiteral("/thumbnails/normal"));
        const QFileInfoList entries = normalDir.entryInfoList({QStringLiteral("*.png")}, QDir::Files);
        QCOMPARE(entries.size(), 1);
        const qint64 firstMtimeNs = entries.first().lastModified().toMSecsSinceEpoch();

        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        QVERIFY(fetchOnce());
        QFileInfo refreshed(entries.first().absoluteFilePath());
        refreshed.refresh();
        QCOMPARE(refreshed.lastModified().toMSecsSinceEpoch(), firstMtimeNs);

        if (oldCache.isEmpty())
            qunsetenv("XDG_CACHE_HOME");
        else
            qputenv("XDG_CACHE_HOME", oldCache);
    }

    void CThumbnailRenderersTest::thumbnailProviderMemoryCacheStripsForeignMetadataAndCancelsDirectory() {
        QTemporaryDir tmpDir;
        QTemporaryDir cacheDir;
        QVERIFY(tmpDir.isValid() && cacheDir.isValid());

        const QByteArray oldCache = qgetenv("XDG_CACHE_HOME");
        qputenv("XDG_CACHE_HOME", cacheDir.path().toUtf8());
        CThumbnailProvider::clearMemoryCache();
        QCOMPARE(CThumbnailProvider::memoryCacheBytes(), static_cast<std::size_t>(0));

        const auto pngPath = std::filesystem::path(tmpDir.path().toStdString()) / "diagram.drawio.png";
        QImage     src(192, 192, QImage::Format_ARGB32);
        src.fill(QColor(40, 120, 210));
        src.setText(QStringLiteral("mxfile"), QString(64 * 1024, QLatin1Char('x')));
        QVERIFY(src.save(QString::fromStdString(pngPath.string()), "PNG"));

        const qint64       mtimeSec = QFileInfo(QString::fromStdString(pngPath.string())).lastModified().toSecsSinceEpoch();
        CThumbnailProvider provider;
        const QString      thumbId = QString::fromLatin1(QByteArray::fromStdString(pngPath.string()).toHex()) + QStringLiteral("-") + QString::number(mtimeSec);

        auto               fetchOnce = [&]() {
            QQuickImageResponse* response = provider.requestImageResponse(thumbId, QSize(96, 96));
            QSignalSpy           spy(response, &QQuickImageResponse::finished);
            if (!spy.wait(5000)) {
                delete response;
                return false;
            }
            std::unique_ptr<QQuickTextureFactory> factory(response->textureFactory());
            const bool                            ok = factory != nullptr && !factory->image().isNull() && factory->image().width() > 1;
            delete response;
            return ok;
        };

        QVERIFY(fetchOnce());
        const QDir          normalDir(cacheDir.path() + QStringLiteral("/thumbnails/normal"));
        const QFileInfoList entries = normalDir.entryInfoList({QStringLiteral("*.png")}, QDir::Files);
        QCOMPARE(entries.size(), 1);
        const qint64 firstMtimeMs = entries.first().lastModified().toMSecsSinceEpoch();

        // Cached thumbnail PNG must not preserve bloated foreign text chunks like mxfile.
        QImageReader cachedReader(entries.first().absoluteFilePath());
        QVERIFY(!cachedReader.textKeys().contains(QStringLiteral("mxfile")));
        QVERIFY(CThumbnailProvider::memoryCacheBytes() > 0);

        // Second fetch hits the in-memory decoded LRU cache without rewriting disk cache.
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        QElapsedTimer memTimer;
        memTimer.start();
        QVERIFY(fetchOnce());
        QVERIFY(memTimer.elapsed() < 50);

        // Clearing memory cache exercises the fast libpng disk-cache reader without rewriting disk cache.
        CThumbnailProvider::clearMemoryCache();
        QCOMPARE(CThumbnailProvider::memoryCacheBytes(), static_cast<std::size_t>(0));
        QVERIFY(fetchOnce());
        QVERIFY(CThumbnailProvider::memoryCacheBytes() > 0);

        QFileInfo refreshed(entries.first().absoluteFilePath());
        refreshed.refresh();
        QCOMPARE(refreshed.lastModified().toMSecsSinceEpoch(), firstMtimeMs);

        // Directory cancellation cancels active requests for that directory cleanly.
        CThumbnailProvider::clearMemoryCache();
        QQuickImageResponse* cancelledResponse = provider.requestImageResponse(thumbId, QSize(96, 96));
        QSignalSpy           cancelSpy(cancelledResponse, &QQuickImageResponse::finished);
        CThumbnailProvider::cancelDirectory(tmpDir.path().toStdString());
        QVERIFY(cancelSpy.wait(5000));
        delete cancelledResponse;

        if (oldCache.isEmpty())
            qunsetenv("XDG_CACHE_HOME");
        else
            qputenv("XDG_CACHE_HOME", oldCache);
    }

} // namespace loaf

QTEST_MAIN(loaf::CThumbnailRenderersTest)
#include "test_thumbnail_renderers.moc"
