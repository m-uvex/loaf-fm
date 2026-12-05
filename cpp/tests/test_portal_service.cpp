#include "../src/desktop/portal_service.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qtest.h"

#include <filesystem>
#include <string>
#include <vector>

using namespace loaf::portal;

namespace {

    bool fakeMime(std::string_view fileName, const SFilter& filter) {
        std::string_view actual = "application/octet-stream";
        if (fileName.ends_with(".png"))
            actual = "image/png";
        else if (fileName.ends_with(".jpg"))
            actual = "image/jpeg";
        else if (fileName.ends_with(".md"))
            actual = "text/markdown";

        for (const SFilterPattern& p : filter.patterns) {
            if (p.kind == EFilterKind::MimeType && (actual == p.pattern || (actual == "text/markdown" && p.pattern == "text/plain")))
                return true;
        }
        return false;
    }

    SFilter makeFilter(std::string name, std::initializer_list<std::pair<const char*, const char*>> pats) {
        SFilter f;
        f.name = std::move(name);
        for (const auto& [k, p] : pats)
            f.patterns.push_back(SFilterPattern::create(std::string_view(k) == "glob" ? EFilterKind::Glob : EFilterKind::MimeType, p));
        return f;
    }

    QJsonObject specOf(std::string_view raw) {
        const auto res = normalizeRequest(raw);
        if (!res)
            return {};
        return *res;
    }

    std::string errOf(std::string_view raw) {
        const auto res = normalizeRequest(raw);
        if (res)
            return {};
        return res.error().message;
    }

} // namespace

class CPortalServiceTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    // uri.rs (4 tests)
    void encodesReservedAndNonAsciiBytes();
    void decodesWhatItEncodes();
    void decodeRejectsNonFileUris();
    void decodeToleratesStrayPercentSigns();

    // filters.rs (10 tests)
    void globPatternsMatchCaseInsensitively();
    void mimePatternsUseInjectedMatcher();
    void mimeInheritanceDelegatedToMatcher();
    void patternsAreAlternatives();
    void emptyPatternsMatchEverything();
    void regexFlavoredGlobsAreNormalized();
    void chromiumFiltersMatchCaseInsensitiveBracketGlobs();
    void chromiumsFilterJsonRoundTrips();
    void parseAcceptsValidAndRejectsMalformed();
    void extensionsExtractsGlobsCompoundAndChromiumBrackets();

    // request.rs (11 tests)
    void openRequestGetsDefaults();
    void saveRequestPrefersCurrentFolderAndCurrentName();
    void saveRequestFallsBackToCurrentFile();
    void multipleAndDirectoryOnlyApplyToOpen();
    void rejectsUnknownKindsAndBadPaths();
    void rejectsPathTraversalInNames();
    void saveFilesKeepsPlainNames();
    void malformedFiltersAreDroppedButGoodOnesKept();
    void filtersMergeGlobAndMimeExtensions();
    void malformedChoicesAreDroppedButGoodOnesKept();
    void envelopeReportsOkAndErrors();
    void validatesDbusRequestHandlesAndRejectsNullByteInUri();
};

void CPortalServiceTest::encodesReservedAndNonAsciiBytes() {
    QCOMPARE(pathToFileUri("/home/u/file.txt"), std::string("file:///home/u/file.txt"));
    QCOMPARE(pathToFileUri("/home/u/My File.txt"), std::string("file:///home/u/My%20File.txt"));
    QCOMPARE(pathToFileUri("/tmp/a#b?c.txt"), std::string("file:///tmp/a%23b%3Fc.txt"));
    QCOMPARE(pathToFileUri("/tmp/50%.txt"), std::string("file:///tmp/50%25.txt"));
    QCOMPARE(pathToFileUri("/tmp/\xE6\x97\xA5\xE6\x9C\xAC.txt"), std::string("file:///tmp/%E6%97%A5%E6%9C%AC.txt"));
}

void CPortalServiceTest::decodesWhatItEncodes() {
    for (const char* raw : {"/home/u/file.txt", "/home/u/My File.txt", "/tmp/a#b?c.txt", "/tmp/\xE6\x97\xA5\xE6\x9C\xAC.txt"}) {
        const auto decoded = fileUriToPath(pathToFileUri(raw));
        QVERIFY(decoded.has_value());
        QCOMPARE(*decoded, std::filesystem::path(raw));
    }
}

void CPortalServiceTest::decodeRejectsNonFileUris() {
    QVERIFY(!fileUriToPath("http://example.com/x").has_value());
    QVERIFY(!fileUriToPath("/plain/path").has_value());
    QVERIFY(!fileUriToPath("file://relative").has_value());
    const auto ok = fileUriToPath("file:///tmp/x");
    QVERIFY(ok.has_value());
    QCOMPARE(*ok, std::filesystem::path("/tmp/x"));
}

void CPortalServiceTest::decodeToleratesStrayPercentSigns() {
    const auto ok = fileUriToPath("file:///tmp/50%.txt");
    QVERIFY(ok.has_value());
    QCOMPARE(*ok, std::filesystem::path("/tmp/50%.txt"));
}

void CPortalServiceTest::globPatternsMatchCaseInsensitively() {
    const auto f = makeFilter("Images", {{"glob", "*.JPG"}, {"glob", "*.png"}});
    QVERIFY(f.matches("photo.jpg", fakeMime));
    QVERIFY(f.matches("photo.PNG", fakeMime));
    QVERIFY(!f.matches("photo.jpeg", fakeMime));
    QVERIFY(f.matches("shot.png", fakeMime));
}

void CPortalServiceTest::mimePatternsUseInjectedMatcher() {
    const auto f = makeFilter("Images", {{"mime", "image/png"}});
    QVERIFY(f.matches("shot.png", fakeMime));
    QVERIFY(!f.matches("shot.jpg", fakeMime));
}

void CPortalServiceTest::mimeInheritanceDelegatedToMatcher() {
    const auto f = makeFilter("Text", {{"mime", "text/plain"}});
    QVERIFY(f.matches("notes.md", fakeMime));
}

void CPortalServiceTest::patternsAreAlternatives() {
    const auto f = makeFilter("Images", {{"glob", "*.png"}, {"mime", "image/jpeg"}});
    QVERIFY(f.matches("shot.png", fakeMime));
    QVERIFY(f.matches("shot.jpg", fakeMime));
    QVERIFY(!f.matches("notes.md", fakeMime));
}

void CPortalServiceTest::emptyPatternsMatchEverything() {
    const auto f = makeFilter("All files", {});
    QVERIFY(f.matches("anything.bin", fakeMime));
}

void CPortalServiceTest::regexFlavoredGlobsAreNormalized() {
    const auto bins = makeFilter("Binaries", {{"glob", ".*bin"}});
    QVERIFY(bins.matches("100MB.bin", fakeMime));
    QVERIFY(bins.matches("bin", fakeMime));

    const auto pdf = makeFilter("Pdf", {{"glob", ".*\\.pdf"}});
    QVERIFY(pdf.matches("doc.pdf", fakeMime));

    const auto all = makeFilter("Everything", {{"glob", ".*"}});
    QVERIFY(all.matches("whatever.txt", fakeMime));

    const auto starDotStar = makeFilter("All Files", {{"glob", "*.*"}});
    QVERIFY(starDotStar.matches("100MB.bin", fakeMime));
    QVERIFY(starDotStar.matches("makefile", fakeMime));

    const auto img = makeFilter("Images", {{"glob", "*.png"}});
    QVERIFY(img.matches("shot.png", fakeMime));
    QVERIFY(!img.matches("shot.jpg", fakeMime));

    const auto dot = makeFilter("Dotfiles", {{"glob", ".hidden"}});
    QVERIFY(dot.matches(".hidden", fakeMime));
    QVERIFY(!dot.matches("notes.md", fakeMime));
}

void CPortalServiceTest::chromiumFiltersMatchCaseInsensitiveBracketGlobs() {
    const auto bin = makeFilter("*.bin", {{"glob", "*.[bB][iI][nN]"}});
    QVERIFY(bin.matches("100MB.bin", fakeMime));
    QVERIFY(bin.matches("100MB.BIN", fakeMime));
    QVERIFY(!bin.matches("notes.txt", fakeMime));

    const auto all = makeFilter("All Files", {{"glob", "*.*"}});
    QVERIFY(all.matches("100MB.bin", fakeMime));
    QVERIFY(all.matches("archive.tar.gz", fakeMime));
}

void CPortalServiceTest::chromiumsFilterJsonRoundTrips() {
    const auto f = SFilter::parse(R"({"name":"*.bin","patterns":[["glob","*.[bB][iI][nN]"]]})");
    QVERIFY(f.has_value());
    QVERIFY(f->matches("100MB.bin", fakeMime));
    QVERIFY(!f->matches("photo.png", fakeMime));
}

void CPortalServiceTest::parseAcceptsValidAndRejectsMalformed() {
    const auto valid = SFilter::parse(R"({"name":"Images","patterns":[["glob","*.png"],["mime","image/png"]]})");
    QCOMPARE(valid, std::optional<SFilter>(makeFilter("Images", {{"glob", "*.png"}, {"mime", "image/png"}})));
    QVERIFY(!SFilter::parse("").has_value());
    QVERIFY(!SFilter::parse("not json").has_value());
    QVERIFY(!SFilter::parse(R"({"patterns":[]})").has_value());
    QVERIFY(!SFilter::parse(R"({"name":"X","patterns":[["regex","a"]]})").has_value());
    QVERIFY(!SFilter::parse(R"({"name":"X","patterns":[["glob"]]})").has_value());
    QVERIFY(!SFilter::fromJson(QJsonValue(QStringLiteral("a string"))).has_value());
}

void CPortalServiceTest::extensionsExtractsGlobsCompoundAndChromiumBrackets() {
    const auto f = makeFilter("Images", {{"glob", "*.PNG"}, {"glob", "*.jpg"}, {"glob", "*.png"}});
    QCOMPARE(f.extensions(), (std::vector<std::string>{".png", ".jpg"}));

    const auto archive = makeFilter("Tarball", {{"glob", "*.tar.gz"}});
    QCOMPARE(archive.extensions(), (std::vector<std::string>{".tar.gz"}));

    const auto chromium = makeFilter("Bin", {{"glob", "*.[bB][iI][nN]"}});
    QCOMPARE(chromium.extensions(), (std::vector<std::string>{".bin"}));

    const auto regexGlob = makeFilter("Pdf", {{"glob", ".*\\.pdf"}});
    QCOMPARE(regexGlob.extensions(), (std::vector<std::string>{".pdf"}));

    const auto catchAll = makeFilter("All", {{"glob", "*"}, {"glob", "*.*"}, {"glob", ".*"}});
    QVERIFY(catchAll.extensions().empty());

    const auto wild = makeFilter("Wild", {{"glob", "*.p?g"}, {"glob", "*.[a-z]pg"}, {"glob", "*.[!a]pg"}, {"glob", ".hidden"}, {"glob", "foo*.txt"}, {"glob", "*.."}});
    QVERIFY(wild.extensions().empty());
}

void CPortalServiceTest::openRequestGetsDefaults() {
    const auto s = specOf(R"({"kind":"open","handle":"/org/x/request/1"})");
    QCOMPARE(s.value("kind").toString(), QStringLiteral("open"));
    QCOMPARE(s.value("modal").toBool(), true);
    QCOMPARE(s.value("multiple").toBool(), false);
    QCOMPARE(s.value("directory").toBool(), false);
    QCOMPARE(s.value("start_folder").toString(), QString());
    QCOMPARE(s.value("current_name").toString(), QString());
    QVERIFY(s.value("files").toArray().isEmpty());
    QVERIFY(s.value("filters").toArray().isEmpty());
    QVERIFY(s.value("current_filter").isNull());
    QVERIFY(s.value("choices").toArray().isEmpty());
}

void CPortalServiceTest::saveRequestPrefersCurrentFolderAndCurrentName() {
    const auto s = specOf(R"({
        "kind":"save",
        "handle":"/org/x/request/1",
        "current_folder":"/home/u/Downloads",
        "current_name":"a.txt",
        "current_file":"/home/u/Documents/ignored.txt"
    })");
    QCOMPARE(s.value("start_folder").toString(), QStringLiteral("/home/u/Downloads"));
    QCOMPARE(s.value("current_name").toString(), QStringLiteral("a.txt"));
    QCOMPARE(s.value("current_file").toString(), QStringLiteral("/home/u/Documents/ignored.txt"));
}

void CPortalServiceTest::saveRequestFallsBackToCurrentFile() {
    const auto s = specOf(R"({"kind":"save","handle":"/org/x/request/1","current_file":"/home/u/report.pdf"})");
    QCOMPARE(s.value("start_folder").toString(), QStringLiteral("/home/u"));
    QCOMPARE(s.value("current_name").toString(), QStringLiteral("report.pdf"));
}

void CPortalServiceTest::multipleAndDirectoryOnlyApplyToOpen() {
    const auto s = specOf(R"({"kind":"save","handle":"/h","multiple":true,"directory":true})");
    QCOMPARE(s.value("multiple").toBool(), false);
    QCOMPARE(s.value("directory").toBool(), false);
}

void CPortalServiceTest::rejectsUnknownKindsAndBadPaths() {
    QVERIFY(errOf(R"({"kind":"print","handle":"/h"})").find("unknown request kind") != std::string::npos);
    QVERIFY(errOf(R"({"handle":"/h"})").find("kind is missing") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"open"})").find("object path") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"open","handle":"/h","current_folder":"relative/path"})").find("absolute") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"save","handle":"/h","current_folder":"/a\u0000b"})").find("NUL") != std::string::npos);
}

void CPortalServiceTest::rejectsPathTraversalInNames() {
    QVERIFY(errOf(R"({"kind":"save","handle":"/h","current_name":"a/b.txt"})").find("plain file name") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"save","handle":"/h","current_name":".."})").find("'.' or '..'") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"save-files","handle":"/h","files":["ok.txt","../escape"]})").find("plain file name") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"save-files","handle":"/h","files":["ok.txt",3]})").find("file names") != std::string::npos);
    QVERIFY(errOf(R"({"kind":"save-files","handle":"/h"})").find("files") != std::string::npos);
}

void CPortalServiceTest::saveFilesKeepsPlainNames() {
    const auto s = specOf(R"({"kind":"save-files","handle":"/h","files":["a.png","b.png"]})");
    QCOMPARE(s.value("files").toArray().size(), 2);
    QCOMPARE(s.value("files").toArray().at(0).toString(), QStringLiteral("a.png"));
    QCOMPARE(s.value("files").toArray().at(1).toString(), QStringLiteral("b.png"));

    const auto empty = specOf(R"({"kind":"save-files","handle":"/h","files":[]})");
    QVERIFY(empty.value("files").toArray().isEmpty());
}

void CPortalServiceTest::malformedFiltersAreDroppedButGoodOnesKept() {
    const auto s = specOf(R"({
        "kind":"open",
        "handle":"/h",
        "filters":[
            {"name":"Images","patterns":[["glob","*.png"],["mime","image/png"]]},
            {"name":"Broken","patterns":[["regex","a"]]},
            "not an object"
        ]
    })");
    QCOMPARE(s.value("filters").toArray().size(), 1);
    const auto f0 = s.value("filters").toArray().at(0).toObject();
    QCOMPARE(f0.value("name").toString(), QStringLiteral("Images"));
    QCOMPARE(f0.value("extensions").toArray().size(), 1);
    QCOMPARE(f0.value("extensions").toArray().at(0).toString(), QStringLiteral(".png"));

    const auto cur = specOf(R"({"kind":"open","handle":"/h","current_filter":{"name":"B","patterns":[]}})");
    QCOMPARE(cur.value("current_filter").toObject().value("name").toString(), QStringLiteral("B"));

    const auto bad = specOf(R"({"kind":"open","handle":"/h","current_filter":"junk"})");
    QVERIFY(bad.value("current_filter").isNull());
}

void CPortalServiceTest::filtersMergeGlobAndMimeExtensions() {
    const auto s    = specOf(R"({
        "kind":"save",
        "handle":"/h",
        "filters":[
            {
                "name":"JPEG",
                "patterns":[["glob","*.[jJ][pP][gG]"],["mime","image/jpeg"]],
                "mime_extensions":[".jpg",".jpeg","bad","/etc"]
            },
            {
                "name":"All Files",
                "patterns":[["glob","*"]]
            }
        ]
    })");
    const auto f0   = s.value("filters").toArray().at(0).toObject();
    const auto exts = f0.value("extensions").toArray();
    QCOMPARE(exts.size(), 2);
    QCOMPARE(exts.at(0).toString(), QStringLiteral(".jpg"));
    QCOMPARE(exts.at(1).toString(), QStringLiteral(".jpeg"));
    QVERIFY(!f0.contains("mime_extensions"));
    QVERIFY(s.value("filters").toArray().at(1).toObject().value("extensions").toArray().isEmpty());
}

void CPortalServiceTest::malformedChoicesAreDroppedButGoodOnesKept() {
    const auto s = specOf(R"({
        "kind":"open",
        "handle":"/h",
        "choices":[
            {"label":"Size","id":"size","values":[{"id":"s","label":"Small"}],"selected":"s"},
            {"label":"Missing id","values":[],"selected":""},
            {"label":"Bad values","id":"x","values":[{"id":"s"}],"selected":""}
        ]
    })");
    QCOMPARE(s.value("choices").toArray().size(), 1);
    QCOMPARE(s.value("choices").toArray().at(0).toObject().value("id").toString(), QStringLiteral("size"));
}

void CPortalServiceTest::envelopeReportsOkAndErrors() {
    const auto ok = QJsonDocument::fromJson(QByteArray::fromStdString(normalizeRequestJson(R"({"kind":"open","handle":"/h"})"))).object();
    QCOMPARE(ok.value("ok").toBool(), true);
    QCOMPARE(ok.value("spec").toObject().value("kind").toString(), QStringLiteral("open"));

    const auto bad = QJsonDocument::fromJson(QByteArray::fromStdString(normalizeRequestJson(R"({"kind":"bogus","handle":"/h"})"))).object();
    QCOMPARE(bad.value("ok").toBool(), false);
    QVERIFY(bad.value("error").toString().contains(QStringLiteral("unknown request kind")));

    const auto malformed = QJsonDocument::fromJson(QByteArray::fromStdString(normalizeRequestJson("not json"))).object();
    QCOMPARE(malformed.value("ok").toBool(), false);
}

void CPortalServiceTest::validatesDbusRequestHandlesAndRejectsNullByteInUri() {
    QVERIFY(isValidDbusRequestHandle("/org/freedesktop/portal/desktop/request/1_42/token_1"));
    QVERIFY(!isValidDbusRequestHandle("/"));
    QVERIFY(!isValidDbusRequestHandle("/org/freedesktop/portal/desktop"));
    QVERIFY(!isValidDbusRequestHandle("/org/freedesktop/portal/desktop/request/onlyone"));
    QVERIFY(!isValidDbusRequestHandle("/org/freedesktop/portal/desktop/request/a//b"));
    QVERIFY(!isValidDbusRequestHandle("/org/freedesktop/portal/desktop/request/a/b/"));
    QVERIFY(!isValidDbusRequestHandle("/org/freedesktop/portal/desktop/request/a/../b"));

    QVERIFY(!fileUriToPath("file:///tmp/a%00b").has_value());
    QVERIFY(!fileUriToPath("file://evil.example/etc/passwd").has_value());
    QCOMPARE(fileUriToPath("file://localhost/tmp/ok"), std::optional<std::filesystem::path>("/tmp/ok"));
}

QTEST_MAIN(CPortalServiceTest)
#include "test_portal_service.moc"
