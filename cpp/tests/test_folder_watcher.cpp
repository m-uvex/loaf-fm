#include "../src/fs/folder_watcher.hpp"

#include "../src/core/util.hpp"

#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <fstream>
#include <sstream>

namespace loaf {

    class CFolderWatcherTest : public QObject {
        Q_OBJECT

      private slots:
        void noticesChangesAndDebounces();
        void unwatchRemovesKernelInotifyWatch();
        void filenameFilterIgnoresSiblingFiles();
    };

    void CFolderWatcherTest::noticesChangesAndDebounces() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());

        CFolderWatcher              watcher;
        QSignalSpy                  spy(&watcher, &CFolderWatcher::directoryChanged);
        watcher.watch(d);

        for (int i = 0; i < 50; ++i)
            QVERIFY(writeAtomic(d / ("f" + std::to_string(i)), std::string_view{"x"}).has_value());

        QTest::qWait(600);
        QVERIFY2(spy.count() >= 1 && spy.count() <= 2, qPrintable(QStringLiteral("expected 1..=2 coalesced refreshes, got %1").arg(spy.count())));

        const std::filesystem::path other = d / "sub";
        std::filesystem::create_directories(other);
        QTest::qWait(400);
        watcher.watch(other);
        const int before = spy.count();

        QVERIFY(writeAtomic(d / "ignored", std::string_view{"x"}).has_value());
        QTest::qWait(400);
        QCOMPARE(spy.count(), before);

        QVERIFY(writeAtomic(other / "seen", std::string_view{"x"}).has_value());
        QTest::qWait(500);
        QVERIFY(spy.count() > before);
    }

    void CFolderWatcherTest::unwatchRemovesKernelInotifyWatch() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());

        CFolderWatcher              watcher;
        const int                   fd = watcher.inotifyFd();
        QVERIFY(fd >= 0);

        auto countKernelWatches = [fd]() -> int {
            std::ifstream in("/proc/self/fdinfo/" + std::to_string(fd));
            if (!in)
                return -1;
            int         count = 0;
            std::string line;
            while (std::getline(in, line)) {
                if (line.starts_with("inotify wd:"))
                    ++count;
            }
            return count;
        };

        watcher.watch(d);
        QVERIFY(watcher.watchDescriptor() >= 0);
        const int whileWatching = countKernelWatches();
        if (whileWatching >= 0)
            QCOMPARE(whileWatching, 1);

        watcher.unwatch();
        QCOMPARE(watcher.watchDescriptor(), -1);
        const int afterUnwatch = countKernelWatches();
        if (afterUnwatch >= 0)
            QCOMPARE(afterUnwatch, 0);
    }

    void CFolderWatcherTest::filenameFilterIgnoresSiblingFiles() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());

        CFolderWatcher              watcher;
        QSignalSpy                  spy(&watcher, &CFolderWatcher::directoryChanged);
        watcher.watch(d, "colors.json");

        QVERIFY(writeAtomic(d / "visits.json", std::string_view{"{}"}).has_value());
        QVERIFY(writeAtomic(d / "config.json", std::string_view{"{}"}).has_value());
        QTest::qWait(400);
        QCOMPARE(spy.count(), 0);

        QVERIFY(writeAtomic(d / "colors.json", std::string_view{"{\"accent\":\"#fff\"}"}).has_value());
        QTest::qWait(500);
        QVERIFY(spy.count() >= 1);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CFolderWatcherTest)
#include "test_folder_watcher.moc"
