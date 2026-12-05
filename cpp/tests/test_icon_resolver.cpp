#include "../src/desktop/icon_resolver.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <filesystem>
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
    for (const auto& [id, _name] : CIconResolver::installedThemes())
        QVERIFY2(CIconResolver::loadTheme(id).has_value(), id.c_str());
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

QTEST_MAIN(CIconResolverTest)
#include "test_icon_resolver.moc"
