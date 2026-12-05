#include "../src/desktop/file_info_provider.hpp"

#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <sys/stat.h>

#include <filesystem>
#include <fstream>
#include <string>
#include <unordered_map>
#include <unordered_set>

using namespace loaf;

class CFileInfoProviderTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    void modes();
    void mountPrefixRespectsPathBoundary();
    void headIsBounded();
    void recursivePermissionsKeepFileExecBits();
    void formatsPermissionsAndParsesExifFields();
};

void CFileInfoProviderTest::modes() {
    QCOMPARE(CFileInfoProvider::modeString(0755, true, false), std::string("drwxr-xr-x"));
    QCOMPARE(CFileInfoProvider::modeString(0640, false, false), std::string("-rw-r-----"));
}

void CFileInfoProviderTest::mountPrefixRespectsPathBoundary() {
    const std::string mounts = "/dev/sda1 / ext4 rw 0 0\n"
                               "/dev/sdb1 /mnt/a btrfs rw 0 0\n";

    const auto        sibling = CFileInfoProvider::matchMountFromTable("/mnt/ab/file.txt", mounts);
    QVERIFY(sibling.has_value());
    QCOMPARE(std::get<0>(*sibling), std::string("/"));
    QCOMPARE(std::get<1>(*sibling), std::string("ext4"));

    const auto exact = CFileInfoProvider::matchMountFromTable("/mnt/a", mounts);
    QVERIFY(exact.has_value());
    QCOMPARE(std::get<0>(*exact), std::string("/mnt/a"));
    QCOMPARE(std::get<1>(*exact), std::string("btrfs"));

    const auto child = CFileInfoProvider::matchMountFromTable("/mnt/a/sub/file.txt", mounts);
    QVERIFY(child.has_value());
    QCOMPARE(std::get<0>(*child), std::string("/mnt/a"));
}

void CFileInfoProviderTest::headIsBounded() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const auto p = std::filesystem::path(tempDir.path().toStdString()) / "info.txt";
    {
        std::ofstream out(p, std::ios::binary);
        for (int i = 0; i < 200000; ++i)
            out.write("\xC3\xA9", 2);
    }

    const auto res = CFileInfoProvider::readHead(p);
    QVERIFY(res.truncated);
    QVERIFY(!res.looksBinary);
    QVERIFY(res.text.size() <= CFileInfoProvider::kPreviewBytes);
    // Verify valid UTF-8 (no replacement character when decoded by Qt).
    const QString decoded = QString::fromUtf8(res.text.data(), static_cast<qsizetype>(res.text.size()));
    QVERIFY(!decoded.contains(QChar(0xFFFD)));
}

void CFileInfoProviderTest::recursivePermissionsKeepFileExecBits() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());
    std::filesystem::create_directories(d / "sub");
    {
        std::ofstream(d / "sub/a.txt");
        std::ofstream(d / "sub/run.sh");
    }
    ::chmod((d / "sub/run.sh").c_str(), 0755);

    const auto res = CFileInfoProvider::setPermissions(d, 0750, true);
    QVERIFY(res.has_value());

    const auto modeOf = [&](const std::string& rel) {
        struct stat st{};
        ::stat((d / rel).c_str(), &st);
        return static_cast<std::uint32_t>(st.st_mode) & 0777U;
    };
    QCOMPARE(modeOf("sub"), 0750U);
    QCOMPARE(modeOf("sub/a.txt"), 0640U);
    QCOMPARE(modeOf("sub/run.sh"), 0750U);
}

void CFileInfoProviderTest::formatsPermissionsAndParsesExifFields() {
    QCOMPARE(CFileInfoProvider::formatPermissionBits(0100755), std::string("rwxr-xr-x"));
    QCOMPARE(CFileInfoProvider::formatPermissionBits(0100640), std::string("rw-r-----"));

    const QJsonObject sample = QJsonDocument::fromJson(
                                   R"json({
        "SourceFile": "/tmp/a.jpg",
        "Make": "Canon",
        "Model": "EOS R5",
        "SerialNumber": "042021001234",
        "ISO": 800,
        "FNumber": 2.8,
        "ImageWidth": 8192,
        "ImageHeight": 5464
    })json")
                                   .object();
    const std::unordered_set<std::string> want{
        "camera_make", "camera_model", "camera_id", "iso", "aperture", "dimensions",
    };
    std::unordered_map<std::string, std::string> out;
    CFileInfoProvider::populateFromExifObject(sample, want, out);
    QCOMPARE(out["camera_make"], std::string("Canon"));
    QCOMPARE(out["camera_model"], std::string("EOS R5"));
    QCOMPARE(out["camera_id"], std::string("042021001234"));
    QCOMPARE(out["iso"], std::string("800"));
    QCOMPARE(out["aperture"], std::string("f/2.8"));
    QCOMPARE(out["dimensions"], std::string("8192 x 5464"));
}

QTEST_MAIN(CFileInfoProviderTest)
#include "test_file_info_provider.moc"
