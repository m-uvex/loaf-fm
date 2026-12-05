#include "../src/fs/file_operation_runner.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <atomic>
#include <cerrno>
#include <cstring>
#include <fstream>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

namespace loaf {

    namespace {

        class CCancelAfterMonitor final : public ITransferMonitor {
          public:
            explicit CCancelAfterMonitor(std::uint64_t limit) : mLimit(limit) {}
            [[nodiscard]] bool cancelled() const override {
                return mFlag.load(std::memory_order_seq_cst);
            }
            void advance(std::uint64_t bytes, const std::filesystem::path&) override {
                if (mSeen.fetch_add(bytes, std::memory_order_seq_cst) + bytes >= mLimit)
                    mFlag.store(true, std::memory_order_seq_cst);
            }

          private:
            std::uint64_t              mLimit = 0;
            std::atomic<std::uint64_t> mSeen{0};
            std::atomic<bool>          mFlag{false};
        };

    } // namespace

    class CFileOperationsTest : public QObject {
        Q_OBJECT

      private slots:
        void placeUniqueNeverReplaces();
        void copiesTreeWithLinksAndModes();
        void refusesCopyIntoItself();
        void cancelledCopyLeavesNothingBehind();
        void replaceFolderSwapsInsteadOfNesting();
        void removeTreeDoesNotFollowLinks();
        void uniqueNames();
        void ignoresUnsupportedPermissionErrors_data();
        void ignoresUnsupportedPermissionErrors();
        void copyTreePreservesExistingTargetOnConflict();
        void copyTreeHandlesFifoAndRejectsSocket();
        void refusesCopyIntoSymlinkedSelf();
    };

    void CFileOperationsTest::placeUniqueNeverReplaces() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "taken");
        std::filesystem::create_directories(d / "src");
        QVERIFY(writeAtomic(d / "src/f", std::string_view{"x"}).has_value());

        QVERIFY(!CFileOperationRunner::renameNoReplace(d / "src", d / "taken").has_value());
        const auto to = CFileOperationRunner::placeUnique(d / "src", d, "taken");
        QVERIFY(to.has_value());
        QCOMPARE(*to, d / "taken (2)");
        QVERIFY(std::filesystem::is_directory(d / "taken"));
        QVERIFY(std::filesystem::is_regular_file(d / "taken (2)/f"));
    }

    void CFileOperationsTest::copiesTreeWithLinksAndModes() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  src = d / "src";
        std::filesystem::create_directories(src / "sub");
        QVERIFY(writeAtomic(src / "a.txt", std::string_view{"hello"}).has_value());
        QVERIFY(writeAtomic(src / "sub/b.bin", std::string(3 * 1024 * 1024, '\x07')).has_value());
        QCOMPARE(::chmod((src / "a.txt").c_str(), 0640), 0);
        std::filesystem::create_symlink("a.txt", src / "link");

        CSilentMonitor silent;
        QVERIFY(CFileOperationRunner::copyTree(src, d / "dst", silent).has_value());
        const auto        dst = d / "dst";

        std::ifstream     inA(dst / "a.txt", std::ios::binary);
        const std::string contentA((std::istreambuf_iterator<char>(inA)), std::istreambuf_iterator<char>());
        QCOMPARE(contentA, std::string("hello"));
        QCOMPARE(std::filesystem::file_size(dst / "sub/b.bin"), 3ULL * 1024 * 1024);
        QCOMPARE(std::filesystem::read_symlink(dst / "link"), std::filesystem::path("a.txt"));

        struct stat srcSt{};
        struct stat dstSt{};
        QCOMPARE(::stat((src / "a.txt").c_str(), &srcSt), 0);
        QCOMPARE(::stat((dst / "a.txt").c_str(), &dstSt), 0);
        QCOMPARE(dstSt.st_mode & 0777, mode_t{0640});
        QCOMPARE(dstSt.st_mtime, srcSt.st_mtime);
    }

    void CFileOperationsTest::refusesCopyIntoItself() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "a");

        CSilentMonitor silent;
        QVERIFY(!CFileOperationRunner::copyTree(d / "a", d / "a/inner", silent).has_value());
        QVERIFY(!CFileOperationRunner::movePath(d / "a", d / "a/inner", silent).has_value());
        QVERIFY(std::filesystem::is_directory(d / "a"));
    }

    void CFileOperationsTest::cancelledCopyLeavesNothingBehind() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "src");
        const std::string payload(9 * 1024 * 1024, '\x01');
        for (int i = 0; i < 4; ++i)
            QVERIFY(writeAtomic(d / ("src/f" + std::to_string(i)), payload).has_value());

        CCancelAfterMonitor mon(10ULL * 1024 * 1024);
        const auto          res = CFileOperationRunner::copyTree(d / "src", d / "dst", mon);
        QVERIFY(!res.has_value());
        QCOMPARE(res.error().code, EErrorCode::Cancelled);
        QVERIFY(!std::filesystem::exists(d / "dst"));
        int count = 0;
        for (const auto& entry : std::filesystem::directory_iterator(d / "src")) {
            (void)entry;
            ++count;
        }
        QCOMPARE(count, 4);
    }

    void CFileOperationsTest::replaceFolderSwapsInsteadOfNesting() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "a/photos");
        QVERIFY(writeAtomic(d / "a/photos/new.jpg", std::string_view{"new"}).has_value());
        std::filesystem::create_directories(d / "b/photos");
        QVERIFY(writeAtomic(d / "b/photos/old.jpg", std::string_view{"old"}).has_value());

        CSilentMonitor silent;
        QVERIFY(CFileOperationRunner::replace(d / "a/photos", d / "b/photos", false, silent).has_value());
        QVERIFY(std::filesystem::exists(d / "b/photos/new.jpg"));
        QVERIFY(!std::filesystem::exists(d / "b/photos/old.jpg"));
        QVERIFY(!std::filesystem::exists(d / "b/photos/photos"));
        QVERIFY(std::filesystem::exists(d / "a/photos/new.jpg"));

        int bEntries = 0;
        for (const auto& entry : std::filesystem::directory_iterator(d / "b")) {
            (void)entry;
            ++bEntries;
        }
        QCOMPARE(bEntries, 1);

        QVERIFY(CFileOperationRunner::replace(d / "a/photos", d / "b/photos", true, silent).has_value());
        QVERIFY(!std::filesystem::exists(d / "a/photos"));
    }

    void CFileOperationsTest::removeTreeDoesNotFollowLinks() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "real");
        QVERIFY(writeAtomic(d / "real/keep", std::string_view{"x"}).has_value());
        std::filesystem::create_symlink(d / "real", d / "link");

        QVERIFY(CFileOperationRunner::removeTree(d / "link").has_value());
        QVERIFY(std::filesystem::exists(d / "real/keep"));
        struct stat st{};
        QVERIFY(::lstat((d / "link").c_str(), &st) != 0);
    }

    void CFileOperationsTest::uniqueNames() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        QVERIFY(writeAtomic(d / "a.txt", std::string_view{""}).has_value());
        QVERIFY(writeAtomic(d / "x.tar.gz", std::string_view{""}).has_value());
        QVERIFY(writeAtomic(d / ".bashrc", std::string_view{""}).has_value());

        QCOMPARE(CFileOperationRunner::uniqueName(d, "a.txt"), d / "a (2).txt");
        QCOMPARE(CFileOperationRunner::uniqueName(d, "x.tar.gz"), d / "x (2).tar.gz");
        QCOMPARE(CFileOperationRunner::uniqueName(d, ".bashrc"), d / ".bashrc (2)");
        QCOMPARE(CFileOperationRunner::uniqueName(d, "free"), d / "free");
    }

    void CFileOperationsTest::ignoresUnsupportedPermissionErrors_data() {
        QTest::addColumn<int>("errNo");
        QTest::addColumn<bool>("ignored");

        QTest::newRow("EOPNOTSUPP") << EOPNOTSUPP << true;
        QTest::newRow("ENOSYS") << ENOSYS << true;
        QTest::newRow("EINVAL") << EINVAL << true;
        QTest::newRow("EPERM") << EPERM << true;
        QTest::newRow("EIO") << EIO << false;
    }

    void CFileOperationsTest::ignoresUnsupportedPermissionErrors() {
        QFETCH(int, errNo);
        QFETCH(bool, ignored);
        QCOMPARE(CFileOperationRunner::isUnsupportedPermErrno(errNo), ignored);
    }

    void CFileOperationsTest::copyTreePreservesExistingTargetOnConflict() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        QVERIFY(writeAtomic(d / "src.txt", std::string_view{"new"}).has_value());
        QVERIFY(writeAtomic(d / "existing.txt", std::string_view{"precious"}).has_value());

        CSilentMonitor silent;
        const auto     fileRes = CFileOperationRunner::copyTree(d / "src.txt", d / "existing.txt", silent);
        QVERIFY(!fileRes.has_value());
        QCOMPARE(fileRes.error().code, EErrorCode::AlreadyExists);
        QVERIFY(std::filesystem::exists(d / "existing.txt"));
        std::ifstream     in(d / "existing.txt", std::ios::binary);
        const std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        QCOMPARE(text, std::string("precious"));

        std::filesystem::create_directories(d / "srcDir");
        std::filesystem::create_directories(d / "existingDir");
        QVERIFY(writeAtomic(d / "existingDir/keep.txt", std::string_view{"keep"}).has_value());
        const auto dirRes = CFileOperationRunner::copyTree(d / "srcDir", d / "existingDir", silent);
        QVERIFY(!dirRes.has_value());
        QCOMPARE(dirRes.error().code, EErrorCode::AlreadyExists);
        QVERIFY(std::filesystem::exists(d / "existingDir/keep.txt"));
    }

    void CFileOperationsTest::copyTreeHandlesFifoAndRejectsSocket() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  fifoSrc = d / "pipe_in";
        QCOMPARE(::mkfifo(fifoSrc.c_str(), 0600), 0);

        CSilentMonitor silent;
        QVERIFY(CFileOperationRunner::copyTree(fifoSrc, d / "pipe_out", silent).has_value());
        struct stat st{};
        QCOMPARE(::lstat((d / "pipe_out").c_str(), &st), 0);
        QVERIFY(S_ISFIFO(st.st_mode));

        const auto sockSrc = d / "sock";
        const int  fd      = ::socket(AF_UNIX, SOCK_STREAM, 0);
        QVERIFY(fd >= 0);
        sockaddr_un addr{};
        addr.sun_family = AF_UNIX;
        std::strncpy(addr.sun_path, sockSrc.c_str(), sizeof(addr.sun_path) - 1);
        const int bound = ::bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
        ::close(fd);
        QCOMPARE(bound, 0);

        const auto sockRes = CFileOperationRunner::copyTree(sockSrc, d / "sock_copy", silent);
        QVERIFY(!sockRes.has_value());
        QCOMPARE(sockRes.error().code, EErrorCode::Unsupported);
    }

    void CFileOperationsTest::refusesCopyIntoSymlinkedSelf() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "real");
        std::filesystem::create_symlink(d / "real", d / "realLink");

        CSilentMonitor silent;
        const auto     res = CFileOperationRunner::copyTree(d / "realLink", d / "real/sub", silent);
        QVERIFY(!res.has_value());
        QCOMPARE(res.error().code, EErrorCode::InvalidArgument);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CFileOperationsTest)
#include "test_file_operations.moc"
