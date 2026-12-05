#include "../src/desktop/icon_resolver.hpp"
#include "../src/desktop/thumbnail_provider.hpp"

#include "qdir.h"
#include "qfile.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <chrono>
#include <filesystem>
#include <format>
#include <fstream>
#include <string>
#include <vector>

using namespace loaf;

class CIconResolverTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    void fallbackOrder();
    void indexParsingAndSizes();
    void installedThemesAreLoadable();
    void resolvesOnThisMachine();
    void copiesGetDistinctNames();
    void iconCacheIsBoundedByLru();
    void thumbnailDiskCacheEvictsOldest();
};

void CIconResolverTest::fallbackOrder() {
    const std::vector<std::string> expected{"text-x-python", "text-x-python-symbolic", "text-x", "text-x-symbolic", "text", "text-symbolic"};
    QCOMPARE(CIconResolver::fallbackNames("text-x-python"), expected);

    const auto sym = CIconResolver::fallbackNames("go-next-symbolic");
    QVERIFY(sym.size() >= 2);
    QCOMPARE(sym[0], std::string("go-next-symbolic"));
    QCOMPARE(sym[1], std::string("go-next"));
}

void CIconResolverTest::indexParsingAndSizes() {
    const auto [dirs, inh] = CIconResolver::parseIndex("[Icon Theme]\nName=T\nInherits=Adwaita, hicolor\n"
                                                       "Directories=48x48/places,scalable/places\n\n"
                                                       "[48x48/places]\nSize=48\nType=Fixed\n\n"
                                                       "[scalable/places]\nSize=16\nMinSize=8\nMaxSize=512\nType=Scalable\n");
    const std::vector<std::string> expectedInh{"Adwaita", "hicolor"};
    QCOMPARE(inh, expectedInh);
    QCOMPARE(dirs.size(), std::size_t{2});
    QVERIFY(CIconResolver::matchesSize(dirs[0], 48));
    QVERIFY(!CIconResolver::matchesSize(dirs[0], 32));
    QVERIFY(CIconResolver::matchesSize(dirs[1], 100));
}

void CIconResolverTest::installedThemesAreLoadable() {
    for (const auto& [id, displayName] : CIconResolver::installedThemes()) {
        (void)displayName;
        QVERIFY2(CIconResolver::loadTheme(id).has_value(), id.c_str());
    }
}

void CIconResolverTest::resolvesOnThisMachine() {
    const std::string theme = CIconResolver::systemTheme();
    const std::string url   = CIconResolver::resolve(theme, "folder", 48);
    QVERIFY2(url.empty() || url.starts_with("file:///"), url.c_str());
}

void CIconResolverTest::copiesGetDistinctNames() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path tmp(tempDir.path().toStdString());
    const auto                  img = tmp / "Pic.PNG";
    {
        std::ofstream out(img, std::ios::binary);
        out.write("img", 3);
    }

    const auto a = CCustomIconStore::storeCopy(tmp / "icons", "/x/folder", img);
    const auto b = CCustomIconStore::storeCopy(tmp / "icons", "/x/folder", img);
    QVERIFY(a.has_value());
    QVERIFY(b.has_value());
    QVERIFY(*a != *b);
    QCOMPARE(a->extension().string(), std::string(".png"));

    std::ifstream in(*a, std::ios::binary);
    std::string   bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    QCOMPARE(bytes, std::string("img"));
}

void CIconResolverTest::iconCacheIsBoundedByLru() {
    CIconResolver::clearCache();
    for (int i = 0; i < 2300; ++i)
        (void)CIconResolver::resolve("nonexistent-theme-for-lru-test", std::format("missing-icon-{}", i), 48);
    QVERIFY(CIconResolver::cacheSize() <= 2048U);
    QCOMPARE(CIconResolver::cacheSize(), std::size_t{2048});
}

void CIconResolverTest::thumbnailDiskCacheEvictsOldest() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path root(tempDir.path().toStdString());
    const std::filesystem::path normalDir = root / "normal";
    std::filesystem::create_directories(normalDir);

    const auto now = std::filesystem::file_time_type::clock::now();
    for (int i = 0; i < 6; ++i) {
        const auto        p = normalDir / std::format("thumb{}.png", i);
        std::ofstream     out(p, std::ios::binary);
        const std::string payload(1024, static_cast<char>('a' + i));
        out.write(payload.data(), static_cast<std::streamsize>(payload.size()));
        out.close();
        std::filesystem::last_write_time(p, now - std::chrono::seconds(60 - i * 10));
    }

    // 6 KiB total -> cap at 4 KiB, evict oldest down to 2 KiB (keeps newest 2: thumb4, thumb5).
    CThumbnailProvider::evictCache(QString::fromStdString(root.string()), 4096, 2048);
    QVERIFY(!std::filesystem::exists(normalDir / "thumb0.png"));
    QVERIFY(!std::filesystem::exists(normalDir / "thumb1.png"));
    QVERIFY(!std::filesystem::exists(normalDir / "thumb2.png"));
    QVERIFY(!std::filesystem::exists(normalDir / "thumb3.png"));
    QVERIFY(std::filesystem::exists(normalDir / "thumb4.png"));
    QVERIFY(std::filesystem::exists(normalDir / "thumb5.png"));
}

QTEST_MAIN(CIconResolverTest)
#include "test_icon_resolver.moc"
