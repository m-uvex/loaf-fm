#include "../src/desktop/self_update_service.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <sys/stat.h>
#include <unistd.h>

#include <filesystem>
#include <fstream>
#include <string>

using namespace loaf;

class CSelfUpdateTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    void picksTheRightAssetPerChannel();
    void installSwapsInVerifiedFileAndKeepsPrevious();
    void parsesSha256sums();
};

void CSelfUpdateTest::picksTheRightAssetPerChannel() {
    QVERIFY(CSelfUpdateService::wantedAsset(EInstallKind::Standalone, "nightly", "loaf-nightly-linux-x86_64"));
    QVERIFY(!CSelfUpdateService::wantedAsset(EInstallKind::Standalone, "stable", "loaf-nightly-linux-x86_64"));
    QVERIFY(CSelfUpdateService::wantedAsset(EInstallKind::Standalone, "stable", "loaf-v0.5.1-linux-x86_64"));
    QVERIFY(CSelfUpdateService::wantedAsset(EInstallKind::AppImage, "nightly", "Loaf-nightly-x86_64.AppImage"));
    QVERIFY(!CSelfUpdateService::wantedAsset(EInstallKind::AppImage, "stable", "Loaf-nightly-x86_64.AppImage"));
    QVERIFY(CSelfUpdateService::wantedAsset(EInstallKind::AppImage, "stable", "Loaf-0.5.1-x86_64.AppImage"));
}

void CSelfUpdateTest::installSwapsInVerifiedFileAndKeepsPrevious() {
    const std::string fakeBuild = "#!/bin/sh\necho \"loaf 9.9.9\"\n";
    QTemporaryDir     tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path dir(tempDir.path().toStdString());

    const auto                  targetPath = dir / "loaf";
    { std::ofstream(targetPath, std::ios::binary) << "old build"; }
    const auto newPath = dir / "new-download";
    { std::ofstream(newPath, std::ios::binary) << fakeBuild; }
    const std::string   url = "file://" + newPath.string();
    const SUpdateTarget target{targetPath, EInstallKind::Standalone};
    const auto          good = CSelfUpdateService::sha256OfFile(newPath);
    QVERIFY(good.has_value());

    const auto readAll = [](const std::filesystem::path& p) {
        std::ifstream in(p, std::ios::binary);
        return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    };

    // A build that does not start is refused and changes nothing.
    const auto broken = dir / "broken";
    { std::ofstream(broken, std::ios::binary) << "not a program"; }
    const auto brokenHash = CSelfUpdateService::sha256OfFile(broken);
    QVERIFY(brokenHash.has_value());
    QVERIFY(!CSelfUpdateService::installFile(target, "file://" + broken.string(), *brokenHash).has_value());
    QCOMPARE(readAll(targetPath), std::string("old build"));

    // A checksum mismatch changes nothing.
    QVERIFY(!CSelfUpdateService::installFile(target, url, std::string(64, '0')).has_value());
    QCOMPARE(readAll(targetPath), std::string("old build"));
    QVERIFY(!std::filesystem::exists(dir / (".loaf-update-" + std::to_string(::getpid()))));

    // A verified download replaces the binary and keeps the old one.
    const auto ok = CSelfUpdateService::installFile(target, url, *good);
    QVERIFY(ok.has_value());
    QCOMPARE(readAll(targetPath), fakeBuild);
    QCOMPARE(readAll(targetPath.string() + ".previous"), std::string("old build"));

    struct stat st{};
    QCOMPARE(::stat(targetPath.c_str(), &st), 0);
    QCOMPARE(static_cast<std::uint32_t>(st.st_mode) & 0777U, 0755U);
}

void CSelfUpdateTest::parsesSha256sums() {
    const auto sums = CSelfUpdateService::parseChecksums("ABCD  loaf-v0.5.1-linux-x86_64\n1234 *Loaf-0.5.1-x86_64.AppImage\n");
    QCOMPARE(sums.at("loaf-v0.5.1-linux-x86_64"), std::string("abcd"));
    QCOMPARE(sums.at("Loaf-0.5.1-x86_64.AppImage"), std::string("1234"));
}

QTEST_GUILESS_MAIN(CSelfUpdateTest)
#include "test_self_update.moc"
