#include "../src/fs/size_totals.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <condition_variable>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>

namespace loaf {

    class CSizeTotalsTest : public QObject {
        Q_OBJECT

      private slots:
        void nestedEmptyAndSymlinks();
        void overlapDedupAndSymlinkAncestor();
        void unreadableDirReportsPartial();
        void duplicateRootsCountOnce();
        void cancelledNormalizationAndMissingContentAreNotExactTotals();
        void coalescingAndStaleGeneration();
        void mountinfoParserHandlesRootEscapesBindAndNested();
        void mountRootUsesFilesystemSpaceWithoutMeasuringPaths();
        void ordinaryDirectoryKeepsRecursiveContentTotal();
    };

    void CSizeTotalsTest::nestedEmptyAndSymlinks() {
        QTemporaryDir tmpDir;
        QTemporaryDir outsideDir;
        QVERIFY(tmpDir.isValid() && outsideDir.isValid());
        const std::filesystem::path tmp(tmpDir.path().toStdString());
        const std::filesystem::path outside(outsideDir.path().toStdString());

        const auto                  empty = tmp / "empty";
        const auto                  sub   = tmp / "sub";
        std::filesystem::create_directories(empty);
        std::filesystem::create_directories(sub);
        QVERIFY(writeAtomic(sub / "a.bin", std::string(100, 'a')).has_value());
        QVERIFY(writeAtomic(sub / ".hidden", std::string(25, 'h')).has_value());
        QVERIFY(writeAtomic(outside / "big.bin", std::string(5000, 'b')).has_value());
        std::filesystem::create_symlink(outside, sub / "link_dir");

        const auto never    = []() { return false; };
        const auto resEmpty = measureDetailed(std::span{&empty, 1}, never);
        QCOMPARE(resEmpty.bytes, 0ULL);
        QVERIFY(!resEmpty.hadErrors);

        const auto resSub = measureDetailed(std::span{&sub, 1}, never);
        QCOMPARE(resSub.bytes, 125ULL);
        QVERIFY(!resSub.hadErrors);
    }

    void CSizeTotalsTest::overlapDedupAndSymlinkAncestor() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path tmp(tmpDir.path().toStdString());
        const auto                  dir    = tmp / "dir";
        const auto                  nested = dir / "nested";
        std::filesystem::create_directories(nested);
        QVERIFY(writeAtomic(nested / "f.bin", std::string(40, 'x')).has_value());

        const std::vector<std::filesystem::path> pair  = {nested, dir};
        const auto                               roots = dedupRoots(pair);
        QCOMPARE(roots.size(), 1U);
        QCOMPARE(measureDetailed(roots, []() { return false; }).bytes, 40ULL);

        const auto link = tmp / "link";
        std::filesystem::create_symlink(dir, link);
        const std::vector<std::filesystem::path> symPair  = {link, nested};
        const auto                               rootsSym = dedupRoots(symPair);
        QCOMPARE(rootsSym.size(), 2U);
        QCOMPARE(measureDetailed(rootsSym, []() { return false; }).bytes, 40ULL);
    }

    void CSizeTotalsTest::unreadableDirReportsPartial() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path locked = std::filesystem::path(tmpDir.path().toStdString()) / "locked";
        std::filesystem::create_directories(locked);
        QVERIFY(writeAtomic(locked / "secret.bin", std::string(10, 's')).has_value());
        QCOMPARE(::chmod(locked.c_str(), 0000), 0);

        const auto res = measureDetailed(std::span{&locked, 1}, []() { return false; });
        ::chmod(locked.c_str(), 0755);
        if (::geteuid() != 0)
            QVERIFY(res.hadErrors);
    }

    void CSizeTotalsTest::duplicateRootsCountOnce() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto file = std::filesystem::path(tmpDir.path().toStdString()) / "data.bin";
        QVERIFY(writeAtomic(file, std::string(64, 'd')).has_value());
        const std::vector<std::filesystem::path> dup   = {file, file};
        const auto                               roots = dedupRoots(dup);
        QCOMPARE(roots.size(), 1U);
        QCOMPARE(measureDetailed(roots, []() { return false; }).bytes, 64ULL);
    }

    void CSizeTotalsTest::cancelledNormalizationAndMissingContentAreNotExactTotals() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto missing = std::filesystem::path(tmpDir.path().toStdString()) / "missing";
        QVERIFY(!dedupRootsCancellable(std::span{&missing, 1}, []() { return true; }).has_value());

        const auto res = measureDetailed(std::span{&missing, 1}, []() { return false; });
        QVERIFY(res.hadErrors);
        QCOMPARE(res.bytes, 0ULL);
    }

    void CSizeTotalsTest::coalescingAndStaleGeneration() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto f1 = std::filesystem::path(tmpDir.path().toStdString()) / "f1.bin";
        const auto f2 = std::filesystem::path(tmpDir.path().toStdString()) / "f2.bin";
        QVERIFY(writeAtomic(f1, std::string(10, 'a')).has_value());
        QVERIFY(writeAtomic(f2, std::string(2048, 'b')).has_value());

        CSizeLane                                                           lane;
        std::mutex                                                          mtx;
        std::condition_variable                                             cv;
        std::vector<std::tuple<std::uint64_t, std::uint64_t, SSizeOutcome>> received;

        auto                                                                push = [&](std::uint64_t g, std::shared_ptr<std::atomic<std::uint64_t>> cur, SSizeOutcome out) {
            {
                std::scoped_lock lock(mtx);
                received.emplace_back(g, cur->load(std::memory_order_seq_cst), std::move(out));
            }
            cv.notify_all();
        };

        lane.request({f1}, std::nullopt, push);
        lane.request({f2}, std::nullopt, push);

        const std::uint64_t expectedGen = lane.currentGeneration();
        std::unique_lock    lock(mtx);
        const bool          gotLatest = cv.wait_for(lock, std::chrono::seconds(3),
                                                    [&]() { return !received.empty() && std::get<0>(received.back()) == expectedGen && std::get<1>(received.back()) == expectedGen; });
        QVERIFY(gotLatest);
        const auto& [g, cur, out] = received.back();
        QCOMPARE(g, cur);
        QCOMPARE(out.state, std::string("ready"));
        QCOMPARE(out.text, formatSize(2048));

        lane.cancel();
        QVERIFY(g != lane.currentGeneration());
    }

    void CSizeTotalsTest::mountinfoParserHandlesRootEscapesBindAndNested() {
        const char* sample = "22 1 259:2 / / rw,relatime - ext4 /dev/nvme0n1p2 rw\n"
                             "35 22 8:17 / /run/media/astro/New\\040Volume rw,nosuid - ntfs3 /dev/sdb1 rw\n"
                             "36 22 8:18 / /mnt/back\\134slash rw,relatime - ext4 /dev/sdc1 rw\n"
                             "37 22 259:2 /home/astro/bind_src /mnt/bind_dst rw,relatime - ext4 /dev/nvme0n1p2 rw\n";

        QVERIFY(isMountRootInMountinfo(sample, std::filesystem::path("/")));
        QVERIFY(isMountRootInMountinfo(sample, std::filesystem::path("/run/media/astro/New Volume")));
        QVERIFY(isMountRootInMountinfo(sample, std::filesystem::path("/mnt/back\\slash")));
        QVERIFY(isMountRootInMountinfo(sample, std::filesystem::path("/mnt/bind_dst")));
        QVERIFY(!isMountRootInMountinfo(sample, std::filesystem::path("/run/media/astro/New Volume/Subdir")));
        QVERIFY(!isMountRootInMountinfo(sample, std::filesystem::path("/home/astro/bind_src")));
        QVERIFY(!isMountRootInMountinfo("", std::filesystem::path("/")));
    }

    void CSizeTotalsTest::mountRootUsesFilesystemSpaceWithoutMeasuringPaths() {
        CSizeLane                   lane;
        std::mutex                  mtx;
        std::condition_variable     cv;
        std::optional<SSizeOutcome> result;

        lane.request({std::filesystem::path("/nonexistent-loaf-size-fixture")}, std::filesystem::path("/"),
                     [&](std::uint64_t, std::shared_ptr<std::atomic<std::uint64_t>>, SSizeOutcome out) {
                         {
                             std::scoped_lock lock(mtx);
                             result = std::move(out);
                         }
                         cv.notify_all();
                     });

        std::unique_lock lock(mtx);
        QVERIFY(cv.wait_for(lock, std::chrono::seconds(2), [&]() { return result.has_value(); }));
        const auto sp = queryStatvfs("/");
        QVERIFY(sp.has_value());
        QCOMPARE(result->state, std::string("used"));
        QCOMPARE(result->text, formatSize(sp->totalBytes - sp->freeBytes));
    }

    void CSizeTotalsTest::ordinaryDirectoryKeepsRecursiveContentTotal() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const auto tmp  = std::filesystem::path(tmpDir.path().toStdString());
        const auto file = tmp / "data.bin";
        QVERIFY(writeAtomic(file, std::string(64, 'x')).has_value());

        CSizeLane                   lane;
        std::mutex                  mtx;
        std::condition_variable     cv;
        std::optional<SSizeOutcome> result;

        lane.request({file}, tmp, [&](std::uint64_t, std::shared_ptr<std::atomic<std::uint64_t>>, SSizeOutcome out) {
            {
                std::scoped_lock lock(mtx);
                result = std::move(out);
            }
            cv.notify_all();
        });

        std::unique_lock lock(mtx);
        QVERIFY(cv.wait_for(lock, std::chrono::seconds(2), [&]() { return result.has_value(); }));
        QCOMPARE(result->state, std::string("ready"));
        QCOMPARE(result->text, formatSize(64));
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CSizeTotalsTest)
#include "test_size_totals.moc"
