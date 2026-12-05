#include "../src/network/mtp_service.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

using namespace loaf;

class CMtpServiceTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    // mtp.rs (4 tests)
    void locationRoundtripAndEdgeCases();
    void locationRejectsInvalidUrls();
    void decodeEntriesFixture();
    void decodeEntriesErrorHandling();

    // mtp_ops.rs (4 tests)
    void splitName();
    void sanitizeFilename();
    void findUniqueLocalName();
    void statResponseDecode();
};

void CMtpServiceTest::locationRoundtripAndEdgeCases() {
    const std::string udi     = "/org/kde/kmtpd/device_0";
    const std::string hexU    = CMtpService::hexEncode(udi);
    const std::string rootUrl = "mtp://loaf/" + hexU + "/";

    const auto        loc = SMtpLocation::parse(rootUrl);
    QVERIFY(loc.has_value());
    QCOMPARE(loc->url(), rootUrl);
    QCOMPARE(loc->title(), std::string("Phone"));
    QVERIFY(loc->isRoot());
    QVERIFY(!loc->parent().has_value());
    QCOMPARE(loc->breadcrumbs(), (std::vector<std::pair<std::string, std::string>>{{"Phone", rootUrl}}));

    const std::string stName     = "Internal Storage #1 (SD card & 100%)";
    const auto        locStorage = loc->child(stName);
    QVERIFY(locStorage.has_value());
    QCOMPARE(locStorage->title(), stName);
    QVERIFY(!locStorage->isRoot());
    QCOMPARE(locStorage->parent(), loc);
    const std::string stUrl = locStorage->url();
    QCOMPARE(SMtpLocation::parse(stUrl), locStorage);

    const std::string dir1    = "DCIM \xF0\x9F\x93\x81";
    const auto        locDir1 = locStorage->child(dir1);
    QVERIFY(locDir1.has_value());
    QCOMPARE(locDir1->title(), dir1);
    QCOMPARE(locDir1->parent(), locStorage);
    const std::string dir1Url = locDir1->url();
    QCOMPARE(SMtpLocation::parse(dir1Url), locDir1);

    const std::string dir2    = "Camera";
    const auto        locDir2 = locDir1->child(dir2);
    QVERIFY(locDir2.has_value());
    QCOMPARE(locDir2->title(), dir2);
    QCOMPARE(locDir2->parent(), locDir1);
    const std::string dir2Url = locDir2->url();
    QCOMPARE(SMtpLocation::parse(dir2Url), locDir2);

    const auto crumbs = locDir2->breadcrumbs();
    QCOMPARE(crumbs.size(), std::size_t{4});
    QCOMPARE(crumbs[0], (std::pair<std::string, std::string>{"Phone", rootUrl}));
    QCOMPARE(crumbs[1], (std::pair<std::string, std::string>{stName, stUrl}));
    QCOMPARE(crumbs[2], (std::pair<std::string, std::string>{dir1, dir1Url}));
    QCOMPARE(crumbs[3], (std::pair<std::string, std::string>{dir2, dir2Url}));
}

void CMtpServiceTest::locationRejectsInvalidUrls() {
    QVERIFY(!SMtpLocation::parse("file:///home").has_value());
    QVERIFY(!SMtpLocation::parse("mtp:udi=/test/phone/").has_value());
    QVERIFY(!SMtpLocation::parse("mtp://").has_value());

    const std::string hexU = CMtpService::hexEncode("/test");
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "?query=1").has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "#frag").has_value());

    std::string upperHex = hexU;
    for (char& c : upperHex)
        c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    if (upperHex != hexU)
        QVERIFY(!SMtpLocation::parse("mtp://" + upperHex).has_value());

    QVERIFY(!SMtpLocation::parse("mtp://not_hex_zz").has_value());
    QVERIFY(!SMtpLocation::parse("mtp://123").has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "/" + CMtpService::percentEncode("a/b")).has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "/" + CMtpService::percentEncode(".")).has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "/" + CMtpService::percentEncode("..")).has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "/" + CMtpService::percentEncode(std::string_view("a\0b", 3))).has_value());
    QVERIFY(!SMtpLocation::parse("mtp://" + hexU + "/st//dir").has_value());
}

void CMtpServiceTest::decodeEntriesFixture() {
    const std::string hexU    = CMtpService::hexEncode("/test/phone");
    const auto        rootLoc = SMtpLocation::parse("mtp://" + hexU);
    QVERIFY(rootLoc.has_value());
    const auto loc = rootLoc->child("Internal Storage");
    QVERIFY(loc.has_value());

    const std::string json = R"json({
        "entries": [
            {"name": "DCIM", "is_dir": true, "size": 0, "modified": 1700000000},
            {"name": "photo.jpg", "is_dir": false, "size": 2048576, "modified": 1700000100},
            {"name": ".hidden_folder", "is_dir": true, "size": 0, "modified": 1700000200}
        ]
    })json";

    const auto        entries = CMtpService::decodeEntries(*loc, json);
    QVERIFY(entries.has_value());
    QCOMPARE(entries->size(), std::size_t{3});

    const auto& dcim = (*entries)[0];
    QCOMPARE(dcim.name, std::string("DCIM"));
    QCOMPARE(dcim.displayName, std::string("DCIM"));
    QVERIFY(dcim.isDir);
    QVERIFY(!dcim.isSymlink);
    QVERIFY(!dcim.isHidden);
    QVERIFY(!dcim.thumbable);
    QCOMPARE(std::string(dcim.category), std::string("folder"));
    QCOMPARE(std::string(dcim.icon), std::string("folder"));
    QCOMPARE(dcim.detail, std::string("MTP"));
    QCOMPARE(dcim.path, loc->child("DCIM")->url());

    const auto& photo = (*entries)[1];
    QCOMPARE(photo.name, std::string("photo.jpg"));
    QVERIFY(!photo.isDir);
    QVERIFY(!photo.thumbable);
    QCOMPARE(std::string(photo.category), std::string("image"));
    QCOMPARE(std::string(photo.icon), std::string("file-image"));
    QCOMPARE(photo.size, std::uint64_t{2048576});
    QCOMPARE(photo.modified, std::int64_t{1700000100});

    const auto& hidden = (*entries)[2];
    QCOMPARE(hidden.name, std::string(".hidden_folder"));
    QVERIFY(hidden.isHidden);
    QVERIFY(hidden.isDir);
}

void CMtpServiceTest::decodeEntriesErrorHandling() {
    const auto rootLoc = SMtpLocation::parse("mtp://" + CMtpService::hexEncode("/test/phone"));
    QVERIFY(rootLoc.has_value());

    const auto errRes = CMtpService::decodeEntries(*rootLoc, R"({"entries": [], "error": "Device is locked"})");
    QVERIFY(!errRes.has_value());
    QCOMPARE(errRes.error().message, std::string("Device is locked"));

    QVERIFY(!CMtpService::decodeEntries(*rootLoc, R"({"entries":[{"name":"../escape","is_dir":false,"size":0,"modified":0}]})").has_value());
    QVERIFY(!CMtpService::decodeEntries(*rootLoc, "not-json").has_value());
}

void CMtpServiceTest::splitName() {
    QCOMPARE(CMtpService::splitName("foo.tar.gz"), (std::pair<std::string_view, std::string_view>{"foo.tar", "gz"}));
    QCOMPARE(CMtpService::splitName("notes.txt"), (std::pair<std::string_view, std::string_view>{"notes", "txt"}));
    QCOMPARE(CMtpService::splitName("README"), (std::pair<std::string_view, std::string_view>{"README", ""}));
    QCOMPARE(CMtpService::splitName(".hidden"), (std::pair<std::string_view, std::string_view>{".hidden", ""}));
}

void CMtpServiceTest::sanitizeFilename() {
    QCOMPARE(CMtpService::sanitizeFilename("hello world/1.jpg"), std::string("hello_world_1.jpg"));
    QCOMPARE(CMtpService::sanitizeFilename("a#%\xCF\x80"), std::string("a__\xCF\x80"));
    QCOMPARE(CMtpService::sanitizeFilename(""), std::string("file"));
    QCOMPARE(CMtpService::sanitizeFilename("."), std::string("file"));
    QCOMPARE(CMtpService::sanitizeFilename(".."), std::string("file"));
}

void CMtpServiceTest::findUniqueLocalName() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());
    { std::ofstream(d / "photo.jpg") << "1"; }
    QCOMPARE(CMtpService::findUniqueLocalName(d, "photo.jpg"), std::string("photo (1).jpg"));
    { std::ofstream(d / "photo (1).jpg") << "2"; }
    QCOMPARE(CMtpService::findUniqueLocalName(d, "photo.jpg"), std::string("photo (2).jpg"));
    QCOMPARE(CMtpService::findUniqueLocalName(d, "other.txt"), std::string("other.txt"));
}

void CMtpServiceTest::statResponseDecode() {
    const auto s1 = CMtpService::decodeStatResponse(R"({"exists": true, "name": "notes.txt", "is_dir": false, "size": 123, "modified": 1700000000})");
    QVERIFY(s1.has_value());
    QCOMPARE(s1->exists, std::optional<bool>(true));
    QCOMPARE(s1->name, std::optional<std::string>("notes.txt"));
    QCOMPARE(s1->size, std::optional<std::uint64_t>(123));

    const auto s2 = CMtpService::decodeStatResponse(R"({"exists": false})");
    QVERIFY(s2.has_value());
    QCOMPARE(s2->exists, std::optional<bool>(false));

    const auto s3 = CMtpService::decodeStatResponse(R"({"error": "Device is disconnected"})");
    QVERIFY(s3.has_value());
    QCOMPARE(s3->error, std::optional<std::string>("Device is disconnected"));
}

QTEST_GUILESS_MAIN(CMtpServiceTest)
#include "test_mtp_service.moc"
