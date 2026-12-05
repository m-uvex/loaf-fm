#include "../src/fs/archive_service.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <algorithm>
#include <fstream>

namespace loaf {

    class CArchiveServiceTest : public QObject {
        Q_OBJECT

      private slots:
        void kindsAndBaseNames();
        void optionLikeNamesAreNotOptions();
        void encryptedRoundTripWithoutArgvPassword();
        void listsAndExtractsOneMember();
        void parsesTarLinesWithSpacesAndLinks();
        void cancelKillsTheTool();
        void extractionNeverNestsOrOverwrites();
        void securityTraversalColonAndSymlinkEscapeRejected();
    };

    void CArchiveServiceTest::kindsAndBaseNames() {
        QCOMPARE(CArchiveService::kindOf("a.TAR.GZ"), std::optional<EArchiveKind>(EArchiveKind::TarGz));
        QCOMPARE(CArchiveService::kindOf("a.tbz2"), std::optional<EArchiveKind>(EArchiveKind::TarBz2));
        QVERIFY(!CArchiveService::kindOf("a.txt").has_value());
        QCOMPARE(CArchiveService::baseName("/x/My Files.tar.zst"), std::string("My Files"));
        QCOMPARE(CArchiveService::baseName("/x/.zip"), std::string(".zip"));
    }

    void CArchiveServiceTest::optionLikeNamesAreNotOptions() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const std::string           evil = "--checkpoint=1 --checkpoint-action=exec=touch PWNED";
        QVERIFY(writeAtomic(d / evil, std::string_view{"x"}).has_value());
        QVERIFY(writeAtomic(d / "-rf", std::string_view{"y"}).has_value());

        const std::vector<std::filesystem::path> sources = {d / evil, d / "-rf"};
        auto                                     never   = []() { return false; };

        for (const char* fmt : {"tar.gz", "tar.xz", "tar.bz2", "zip"}) {
            const auto arch = d / (std::string("out.") + fmt);
            const auto cRes = CArchiveService::compress(arch, sources, fmt, "", never);
            QVERIFY2(cRes.has_value(), fmt);
            QVERIFY(std::filesystem::exists(arch));
            QVERIFY(!std::filesystem::exists(d / "PWNED"));

            const auto entries = CArchiveService::list(arch, "");
            QVERIFY(entries.has_value());
            QVERIFY(std::ranges::any_of(*entries, [&](const SArchiveListEntry& e) { return e.path == evil; }));

            const auto outDir = d / (std::string("x-") + fmt);
            QVERIFY(CArchiveService::extract(arch, outDir, "", never).has_value());
            std::ifstream     in(outDir / evil);
            const std::string got((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
            QCOMPARE(got, std::string("x"));
        }
    }

    void CArchiveServiceTest::encryptedRoundTripWithoutArgvPassword() {
        if (!CArchiveService::sevenZipBinary().has_value())
            QSKIP("7z not installed");

        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "docs");
        QVERIFY(writeAtomic(d / "docs/secret.txt", std::string_view{"top secret"}).has_value());
        const std::vector<std::filesystem::path> sources = {d / "docs"};
        auto                                     never   = []() { return false; };

        for (const char* fmt : {"7z", "zip_encrypted"}) {
            const auto arch = d / (std::string_view(fmt) == "7z" ? "s.7z" : "s.zip");
            QVERIFY(CArchiveService::compress(arch, sources, fmt, "hunter2", never).has_value());

            const auto outDir = d / (std::string("out-") + fmt);
            const auto noPw   = CArchiveService::extract(arch, outDir, "", never);
            QVERIFY(!noPw.has_value());
            QCOMPARE(noPw.error().code, EErrorCode::NeedPassword);

            const auto badPw = CArchiveService::extract(arch, d / "bad", "wrong", never);
            QVERIFY(!badPw.has_value());
            QCOMPARE(badPw.error().code, EErrorCode::NeedPassword);

            QVERIFY(CArchiveService::extract(arch, outDir, "hunter2", never).has_value());
            std::ifstream     in(outDir / "docs/secret.txt");
            const std::string got((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
            QCOMPARE(got, std::string("top secret"));
        }
    }

    void CArchiveServiceTest::listsAndExtractsOneMember() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "proj/src");
        QVERIFY(writeAtomic(d / "proj/src/main.rs", std::string_view{"fn main(){}"}).has_value());
        QVERIFY(writeAtomic(d / "proj/readme", std::string_view{"hi"}).has_value());
        const std::vector<std::filesystem::path> sources = {d / "proj"};
        auto                                     never   = []() { return false; };

        for (const char* fmt : {"tar.gz", "zip"}) {
            const auto arch = d / (std::string("p.") + fmt);
            QVERIFY(CArchiveService::compress(arch, sources, fmt, "", never).has_value());
            const auto entries = CArchiveService::list(arch, "");
            QVERIFY(entries.has_value());
            QVERIFY(std::ranges::any_of(*entries, [](const SArchiveListEntry& e) { return e.path == "proj/src" && e.isDir; }));
            QVERIFY(std::ranges::any_of(*entries, [](const SArchiveListEntry& e) { return e.path == "proj/src/main.rs" && !e.isDir && e.size == 11; }));

            if (std::string_view(fmt) == "zip" && !CArchiveService::sevenZipBinary().has_value())
                continue;
            const auto got = CArchiveService::extractMember(arch, "proj/src/main.rs", d / (std::string("one-") + fmt), "");
            QVERIFY(got.has_value());
            std::ifstream     in(*got);
            const std::string content((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
            QCOMPARE(content, std::string("fn main(){}"));
        }
    }

    void CArchiveServiceTest::parsesTarLinesWithSpacesAndLinks() {
        const char* t = "drwxr-xr-x u/g 0 2024-01-02 03:04:05 ./a dir/\n"
                        "-rw-r--r-- u/g 12 2024-01-02 03:04:05 ./a dir/f g.txt\n"
                        "lrwxrwxrwx u/g 0 2024-01-02 03:04:05 ./ln -> f g.txt\n";
        const auto  e = CArchiveService::parseTarListing(t);
        QCOMPARE(e.size(), 3U);
        QCOMPARE(e[0].path, std::string("a dir"));
        QVERIFY(e[0].isDir);
        QCOMPARE(e[0].modified, std::string("2024-01-02 03:04:05"));
        QCOMPARE(e[1].path, std::string("a dir/f g.txt"));
        QCOMPARE(e[1].size, 12ULL);
        QCOMPARE(e[2].path, std::string("ln"));
    }

    void CArchiveServiceTest::cancelKillsTheTool() {
        const auto res = CArchiveService::runTool(QStringLiteral("sleep"), {QStringLiteral("5")}, {}, std::nullopt, []() { return true; });
        QVERIFY(!res.has_value());
        QCOMPARE(res.error().code, EErrorCode::Cancelled);
    }

    void CArchiveServiceTest::extractionNeverNestsOrOverwrites() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "src/demo/sub");
        QVERIFY(writeAtomic(d / "src/demo/sub/a.txt", std::string_view{"new"}).has_value());

        const auto arch    = d / "demo.tar.gz";
        auto       never   = []() { return false; };
        const auto demoSrc = d / "src/demo";
        QVERIFY(CArchiveService::compress(arch, std::span{&demoSrc, 1}, "tar.gz", "", never).has_value());

        const auto out = d / "out";
        std::filesystem::create_directories(out / "demo/sub");
        QVERIFY(writeAtomic(out / "demo/sub/a.txt", std::string_view{"precious"}).has_value());
        std::filesystem::rename(arch, out / "demo.tar.gz");
        const auto archOut = out / "demo.tar.gz";

        const auto here = CArchiveService::extractSafely(archOut, out, false, "", 1, never);
        QVERIFY(here.has_value());
        QCOMPARE(*here, (std::vector<std::filesystem::path>{out / "demo (2)"}));

        auto readText = [](const std::filesystem::path& p) {
            std::ifstream in(p);
            return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        };
        QCOMPARE(readText(out / "demo/sub/a.txt"), std::string("precious"));
        QCOMPARE(readText(out / "demo (2)/sub/a.txt"), std::string("new"));

        const auto sub = CArchiveService::extractSafely(archOut, out, true, "", 2, never);
        QVERIFY(sub.has_value());
        QCOMPARE(*sub, (std::vector<std::filesystem::path>{out / "demo (3)"}));
        QVERIFY(std::filesystem::exists(out / "demo (3)/sub/a.txt"));

        for (const auto& entry : std::filesystem::directory_iterator(out))
            QVERIFY(!entry.path().filename().string().starts_with(".loaf-extract"));
    }

    void CArchiveServiceTest::securityTraversalColonAndSymlinkEscapeRejected() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        QVERIFY(writeAtomic(d / "ok.txt", std::string_view{"hello"}).has_value());
        const auto okSrc = d / "ok.txt";
        auto       never = []() { return false; };

        // Colon in archive name must work locally (--force-local).
        const auto colonArch = d / "host:file.tar.gz";
        QVERIFY(CArchiveService::compress(colonArch, std::span{&okSrc, 1}, "tar.gz", "", never).has_value());
        const auto colonList = CArchiveService::list(colonArch, "");
        QVERIFY(colonList.has_value());
        QVERIFY(!colonList->empty());

        // extractMember must reject absolute paths and '..' traversal.
        QVERIFY(!CArchiveService::extractMember(colonArch, "/etc/passwd", d / "out1", "").has_value());
        QVERIFY(!CArchiveService::extractMember(colonArch, "../escape.txt", d / "out1", "").has_value());
        QVERIFY(!CArchiveService::extractMember(colonArch, "a/../../b", d / "out1", "").has_value());

        // extractSafely must reject archives containing symlinks escaping extraction root.
        std::filesystem::create_directories(d / "evil");
        std::filesystem::create_symlink("/etc/passwd", d / "evil/abslink");
        const auto evilSrc  = d / "evil";
        const auto evilArch = d / "evil.tar.gz";
        QVERIFY(CArchiveService::compress(evilArch, std::span{&evilSrc, 1}, "tar.gz", "", never).has_value());
        const auto evilRes = CArchiveService::extractSafely(evilArch, d / "safeout", false, "", 9, never);
        QVERIFY(!evilRes.has_value());
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CArchiveServiceTest)
#include "test_archive_service.moc"
