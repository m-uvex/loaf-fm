#include "../src/fs/trash_service.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <cstdlib>
#include <fstream>
#include <sys/stat.h>
#include <unistd.h>

namespace loaf {

    class CTrashServiceTest : public QObject {
        Q_OBJECT

      private slots:
        void encodesAndDecodesPaths();
        void parsesInfo();
        void unescapesMountPoints();
        void plantedTrashSymlinksAreIgnored();
        void localTimestampShape();
        void trashRestoreCycleKeepsSymlinkTargets();
        void trashInfoPercentEncodesSpacesAndPercent();
        void decodePathRejectsNullByte();
    };

    void CTrashServiceTest::encodesAndDecodesPaths() {
        const std::filesystem::path p("/home/a b/\xC3\xBCn\xC3\xAF%.txt");
        QCOMPARE(CTrashService::decodePath(CTrashService::encodePath(p)), p);
        QCOMPARE(CTrashService::decodePath("/x/%zz"), std::filesystem::path("/x/%zz"));
        QCOMPARE(CTrashService::decodePath("/x/%\xC3\xA9"), std::filesystem::path("/x/%\xC3\xA9"));
        QCOMPARE(CTrashService::decodePath("/x/%4"), std::filesystem::path("/x/%4"));
    }

    void CTrashServiceTest::parsesInfo() {
        const auto parsed = CTrashService::parseInfo("[Trash Info]\nPath=/a/b%20c\nDeletionDate=2026-01-02T03:04:05\n");
        QVERIFY(parsed.has_value());
        QCOMPARE(parsed->first, std::filesystem::path("/a/b c"));
        QCOMPARE(parsed->second, std::string("2026-01-02T03:04:05"));
        QVERIFY(!CTrashService::parseInfo("[Other]\nPath=/x\n").has_value());
    }

    void CTrashServiceTest::unescapesMountPoints() {
        QCOMPARE(CTrashService::unescapeMount("/run/media/u/Extra\\040Volume"), std::string("/run/media/u/Extra Volume"));
        QCOMPARE(CTrashService::unescapeMount("/a\\04"), std::string("/a\\04"));
        QCOMPARE(CTrashService::unescapeMount("/a\\777b"), std::string("/a\\777b"));
    }

    void CTrashServiceTest::plantedTrashSymlinksAreIgnored() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  victim = d / "victim";
        std::filesystem::create_directories(victim / "docs");
        QVERIFY(writeAtomic(victim / "docs/keep.txt", std::string_view{"x"}).has_value());

        const auto root = d / (".Trash-" + std::to_string(::getuid()));
        std::filesystem::create_directories(root / "info");
        std::filesystem::create_symlink(victim, root / "files");
        QVERIFY(writeAtomic(root / "info/docs.trashinfo", std::string_view{"[Trash Info]\nPath=docs\n"}).has_value());

        QVERIFY(CTrashService::listIn(std::span{&root, 1}).empty());
        QVERIFY(CTrashService::emptyIn(std::span{&root, 1}).has_value());
        QVERIFY(std::filesystem::exists(victim / "docs/keep.txt"));

        const auto root2 = d / "t2";
        std::filesystem::create_directories(root2 / "files/x");
        std::filesystem::create_directories(root2 / "info");
        QVERIFY(writeAtomic(root2 / "info/x.trashinfo", std::string_view{"[Trash Info]\nPath=../../etc/x\n"}).has_value());
        QVERIFY(CTrashService::listIn(std::span{&root2, 1}).empty());
    }

    void CTrashServiceTest::localTimestampShape() {
        const std::string t = CTrashService::localTimestamp();
        QCOMPARE(t.size(), 19U);
        QCOMPARE(t[10], 'T');
    }

    void CTrashServiceTest::trashRestoreCycleKeepsSymlinkTargets() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  dataDir = d / "data";
        std::filesystem::create_directories(dataDir);
        ::setenv("XDG_DATA_HOME", dataDir.c_str(), 1);

        QVERIFY(writeAtomic(d / "target.txt", std::string_view{"precious"}).has_value());
        std::filesystem::create_symlink(d / "target.txt", d / "link");

        const auto item = CTrashService::trash(d / "link");
        QVERIFY(item.has_value());
        QVERIFY(std::filesystem::exists(d / "target.txt"));
        struct stat st{};
        QCOMPARE(::lstat(item->trashed.c_str(), &st), 0);
        QVERIFY(S_ISLNK(st.st_mode));
        QCOMPARE(item->original, std::filesystem::canonical(d) / "link");

        QVERIFY(writeAtomic(d / "link", std::string_view{"new file"}).has_value());
        const auto back = CTrashService::restore(*item);
        QVERIFY(back.has_value());
        QVERIFY(*back != d / "link");
        std::ifstream     inLink(d / "link");
        const std::string linkText((std::istreambuf_iterator<char>(inLink)), std::istreambuf_iterator<char>());
        QCOMPARE(linkText, std::string("new file"));
        QVERIFY(!std::filesystem::exists(item->info));

        QVERIFY(writeAtomic(d / "dup", std::string_view{"1"}).has_value());
        const auto a = CTrashService::trash(d / "dup");
        QVERIFY(a.has_value());
        QVERIFY(writeAtomic(d / "dup", std::string_view{"2"}).has_value());
        const auto b = CTrashService::trash(d / "dup");
        QVERIFY(b.has_value());
        QVERIFY(a->trashed != b->trashed);

        const auto onlyHome = CTrashService::homeTrash();
        const auto listed   = CTrashService::listIn(std::span{&onlyHome, 1});
        QVERIFY(std::ranges::any_of(listed, [&](const STrashedItem& it) { return it.trashed == b->trashed; }));
        QVERIFY(CTrashService::emptyIn(std::span{&onlyHome, 1}).has_value());
        QVERIFY(std::filesystem::is_empty(onlyHome / "files"));

        ::unsetenv("XDG_DATA_HOME");
    }

    void CTrashServiceTest::trashInfoPercentEncodesSpacesAndPercent() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  dataDir = d / "data";
        std::filesystem::create_directories(dataDir);
        ::setenv("XDG_DATA_HOME", dataDir.c_str(), 1);

        const auto special = d / "my report 50%.txt";
        QVERIFY(writeAtomic(special, std::string_view{"content"}).has_value());
        const auto item = CTrashService::trash(special);
        QVERIFY(item.has_value());

        std::ifstream     in(item->info);
        const std::string raw((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        QVERIFY(raw.find("my%20report%2050%25.txt") != std::string::npos);
        QVERIFY(raw.find("my report 50%.txt") == std::string::npos);

        const auto onlyHome = CTrashService::homeTrash();
        const auto listed   = CTrashService::listIn(std::span{&onlyHome, 1});
        QVERIFY(std::ranges::any_of(listed, [&](const STrashedItem& it) { return it.original.filename() == "my report 50%.txt"; }));

        ::unsetenv("XDG_DATA_HOME");
    }

    void CTrashServiceTest::decodePathRejectsNullByte() {
        QVERIFY(CTrashService::decodePath("/tmp/a%00b").empty());
        QVERIFY(!CTrashService::parseInfo("[Trash Info]\nPath=/tmp/a%00b\nDeletionDate=2026-01-02T03:04:05\n").has_value());
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CTrashServiceTest)
#include "test_trash_service.moc"
