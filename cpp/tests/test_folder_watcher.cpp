#include "../src/fs/folder_watcher.hpp"

#include "../src/core/util.hpp"

#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

namespace loaf {

    class CFolderWatcherTest : public QObject {
        Q_OBJECT

      private slots:
        void noticesChangesAndDebounces();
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

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CFolderWatcherTest)
#include "test_folder_watcher.moc"
