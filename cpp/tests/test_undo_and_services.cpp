#include "../src/core/undo_stack.hpp"
#include "../src/core/util.hpp"
#include "../src/desktop/file_info_provider.hpp"
#include "../src/desktop/thumbnail_provider.hpp"
#include "../src/network/network_service.hpp"

#include "qfile.h"
#include "qimage.h"
#include "qjsonobject.h"
#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <filesystem>
#include <fstream>

namespace loaf {

    class CUndoAndServicesTest : public QObject {
        Q_OBJECT

      private Q_SLOTS:
        void initTestCase() {
            QVERIFY(mTempDir.isValid());
            mPrevRuntime = qgetenv("XDG_RUNTIME_DIR");
            mPrevCache   = qgetenv("XDG_CACHE_HOME");
            qputenv("XDG_RUNTIME_DIR", (mTempDir.path() + QStringLiteral("/run")).toUtf8());
            qputenv("XDG_CACHE_HOME", (mTempDir.path() + QStringLiteral("/cache")).toUtf8());
        }

        void cleanupTestCase() {
            if (mPrevRuntime.isEmpty())
                qunsetenv("XDG_RUNTIME_DIR");
            else
                qputenv("XDG_RUNTIME_DIR", mPrevRuntime);
            if (mPrevCache.isEmpty())
                qunsetenv("XDG_CACHE_HOME");
            else
                qputenv("XDG_CACHE_HOME", mPrevCache);
        }

        void undoStackRenameAndCapacity() {
            QTemporaryDir dir;
            QVERIFY(dir.isValid());
            const std::filesystem::path a = std::filesystem::path(dir.path().toStdString()) / "alpha.txt";
            const std::filesystem::path b = std::filesystem::path(dir.path().toStdString()) / "beta.txt";
            {
                std::ofstream out(b);
                out << "hello";
            }

            CUndoStack stack;
            QVERIFY(!stack.canUndo());
            QVERIFY(!stack.canRedo());

            stack.push(SUndoEntry{"Rename", SUndoRename{{{a, b}}}});
            QVERIFY(stack.canUndo());
            QCOMPARE(stack.undoLabel(), std::string("Rename"));

            const auto undone = stack.undo();
            QVERIFY(undone.has_value());
            QVERIFY(std::filesystem::exists(a));
            QVERIFY(!std::filesystem::exists(b));
            QVERIFY(stack.canRedo());

            const auto redone = stack.redo();
            QVERIFY(redone.has_value());
            QVERIFY(std::filesystem::exists(b));
            QVERIFY(!std::filesystem::exists(a));

            // Capacity cap (kMaxEntries)
            for (std::size_t i = 0; i < CUndoStack::kMaxEntries + 15; ++i)
                stack.push(SUndoEntry{"Create", SUndoCreate{{}}});
            std::size_t popped = 0;
            while (stack.popUndo().has_value())
                ++popped;
            QCOMPARE(popped, CUndoStack::kMaxEntries);
        }

        void fileInfoImageDimensionsAndBirthTime() {
            QTemporaryDir dir;
            QVERIFY(dir.isValid());
            const QString imgPath = dir.path() + QStringLiteral("/sample.png");
            QImage        img(64, 48, QImage::Format_RGBA8888);
            img.fill(Qt::red);
            QVERIFY(img.save(imgPath, "PNG"));

            const std::filesystem::path fsPath(imgPath.toStdString());
            const QJsonObject           info = CFileInfoProvider::itemInfo(fsPath);
            QCOMPARE(info.value(QStringLiteral("exists")).toBool(), true);
            QCOMPARE(info.value(QStringLiteral("dimensions")).toString(), QStringLiteral("64 x 48"));

            const auto batch = CFileInfoProvider::extractBatch({fsPath.string()}, {"dimensions", "created", "extension"});
            QVERIFY(batch.contains(fsPath.string()));
            const auto& meta = batch.at(fsPath.string());
            QCOMPARE(meta.at("dimensions"), std::string("64 x 48"));
            QCOMPARE(meta.at("extension"), std::string("PNG"));
        }

        void thumbnailProviderLoadsAndEvicts() {
            QTemporaryDir dir;
            QVERIFY(dir.isValid());
            const QString imgPath = dir.path() + QStringLiteral("/thumb_src.png");
            QImage        img(128, 96, QImage::Format_RGBA8888);
            img.fill(Qt::blue);
            QVERIFY(img.save(imgPath, "PNG"));

            CThumbnailProvider provider;
            const QString      id   = QString::fromLatin1(imgPath.toUtf8().toHex()) + QStringLiteral("-1");
            auto*              resp = provider.requestImageResponse(id, QSize(64, 64));
            QVERIFY(resp != nullptr);
            QSignalSpy spy(resp, &QQuickImageResponse::finished);
            QVERIFY(spy.wait(5000));
            std::unique_ptr<QQuickTextureFactory> factory(resp->textureFactory());
            QVERIFY(factory != nullptr);
            QVERIFY(!factory->image().isNull());
            delete resp;

            // Cache eviction (Freedesktop Thumbnail Managing Standard layout: normal/)
            QTemporaryDir cacheDir;
            QVERIFY(cacheDir.isValid());
            const auto normalDir = std::filesystem::path(cacheDir.path().toStdString()) / "normal";
            std::filesystem::create_directories(normalDir);
            for (int i = 0; i < 4; ++i) {
                QFile f(QString::fromStdString((normalDir / ("f" + std::to_string(i) + ".png")).string()));
                QVERIFY(f.open(QIODevice::WriteOnly));
                f.write(QByteArray(4096, 'x'));
            }
            CThumbnailProvider::evictCache(cacheDir.path(), 8192, 4096);
            qint64 remaining = 0;
            for (const auto& entry : std::filesystem::directory_iterator(normalDir))
                remaining += static_cast<qint64>(entry.file_size());
            QVERIFY(remaining <= 4096);
        }

        void networkFindMountPointAndUtilHelpers() {
            QCOMPARE(trimCopy("  hello \t\n"), std::string("hello"));
            QCOMPARE(toLowerCopy("HeLLo-123"), std::string("hello-123"));

            const auto gvfs = std::filesystem::path(qgetenv("XDG_RUNTIME_DIR").toStdString()) / "gvfs";
            const auto smb  = gvfs / "smb-share:server=nas.local,share=media,user=alice";
            std::filesystem::create_directories(smb);

            SNetworkProfile prof;
            prof.protocol = ENetworkProtocol::Smb;
            prof.server   = "NAS.LOCAL";
            prof.share    = "media";
            const auto mp = CNetworkService::findMountPoint(prof);
            QVERIFY(mp.has_value());
            QCOMPARE(*mp, smb);
        }

      private:
        QTemporaryDir mTempDir;
        QByteArray    mPrevRuntime;
        QByteArray    mPrevCache;
    };

} // namespace loaf

QTEST_MAIN(loaf::CUndoAndServicesTest)
#include "test_undo_and_services.moc"
