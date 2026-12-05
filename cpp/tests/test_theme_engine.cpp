#include "../src/core/loaf_core.hpp"
#include "../src/core/util.hpp"
#include "../src/desktop/theme_engine.hpp"

#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <cmath>
#include <cstdlib>

namespace loaf {

    class CThemeEngineTest : public QObject {
        Q_OBJECT

      private slots:
        void colorConversionsAndContrast();
        void normalizesFlatAndCamelCaseColorsJson();
        void normalizesNestedDarkAndLightSchemes();
        void readsAndHotReloadsXdgColorsJson();
    };

    void CThemeEngineTest::colorConversionsAndContrast() {
        const auto rgb = CThemeEngine::parseHex("#381e72");
        QVERIFY(rgb.has_value());
        QCOMPARE(*rgb, (SRgb{56, 30, 114}));
        QCOMPARE(CThemeEngine::toHex(*rgb), std::string("#381e72"));

        const SRgb white{255, 255, 255};
        const SRgb black{0, 0, 0};
        QVERIFY(std::abs(CThemeEngine::contrastRatio(white, black) - 21.0F) < 0.1F);

        const std::string adjusted = CThemeEngine::ensureContrast("#606060", "#101010", 4.5F, true);
        const auto        adjRgb   = CThemeEngine::parseHex(adjusted);
        QVERIFY(adjRgb.has_value());
        QVERIFY(CThemeEngine::contrastRatio(*adjRgb, SRgb{16, 16, 16}) >= 4.5F);
    }

    void CThemeEngineTest::normalizesFlatAndCamelCaseColorsJson() {
        const char*         input      = "{\"background\":\"#1b1923\",\"surfaceContainer\":\"#242230\",\"primary\":\"bd93f9\",\"onSurface\":\"#f8f8f2\"}";
        const std::string   normalized = CThemeEngine::normalizeWallpaperColors(input);
        const QJsonDocument doc        = QJsonDocument::fromJson(QByteArray::fromStdString(normalized));
        QVERIFY(doc.isObject());
        const QJsonObject val  = doc.object();
        const QJsonObject dark = val.value(QStringLiteral("dark")).toObject();
        QCOMPARE(dark.value(QStringLiteral("background")).toString(), QStringLiteral("#1b1923"));
        QCOMPARE(dark.value(QStringLiteral("surface_container")).toString(), QStringLiteral("#242230"));
        QCOMPARE(dark.value(QStringLiteral("primary")).toString(), QStringLiteral("#bd93f9"));
        QVERIFY(val.contains(QStringLiteral("light")));
    }

    void CThemeEngineTest::normalizesNestedDarkAndLightSchemes() {
        const char*       input      = "{\"dark\":{\"primary\":\"#aabbcc\",\"background\":\"#101012\"},\"light\":{\"primary\":\"#224466\",\"background\":\"#faf8fc\"}}";
        const std::string normalized = CThemeEngine::normalizeWallpaperColors(input);
        const QJsonObject val        = QJsonDocument::fromJson(QByteArray::fromStdString(normalized)).object();
        QCOMPARE(val.value(QStringLiteral("dark")).toObject().value(QStringLiteral("primary")).toString(), QStringLiteral("#aabbcc"));
        QCOMPARE(val.value(QStringLiteral("light")).toObject().value(QStringLiteral("primary")).toString(), QStringLiteral("#224466"));
        QCOMPARE(val.value(QStringLiteral("light")).toObject().value(QStringLiteral("background")).toString(), QStringLiteral("#faf8fc"));
    }

    void CThemeEngineTest::readsAndHotReloadsXdgColorsJson() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const QByteArray oldXdg = qgetenv("XDG_CONFIG_HOME");
        ::setenv("XDG_CONFIG_HOME", tmpDir.path().toUtf8().constData(), 1);

        const std::filesystem::path colorsPath = CThemeEngine::colorsFilePath();
        QCOMPARE(colorsPath, std::filesystem::path(tmpDir.path().toStdString()) / "loaf" / "colors.json");
        QVERIFY(writeAtomic(colorsPath, std::string_view{"{\"primary\":\"#112233\"}"}).has_value());

        CLoafCore         core;
        QSignalSpy        spy(&core, &CLoafCore::wallpaper_colors_jsonChanged);

        const QJsonObject initial = QJsonDocument::fromJson(core.wallpaperColorsJson().toUtf8()).object();
        QCOMPARE(initial.value(QStringLiteral("dark")).toObject().value(QStringLiteral("primary")).toString(), QStringLiteral("#112233"));

        QVERIFY(writeAtomic(colorsPath, std::string_view{"{\"primary\":\"#445566\"}"}).has_value());
        QVERIFY(spy.wait(1500));

        const QJsonObject updated = QJsonDocument::fromJson(core.wallpaperColorsJson().toUtf8()).object();
        QCOMPARE(updated.value(QStringLiteral("dark")).toObject().value(QStringLiteral("primary")).toString(), QStringLiteral("#445566"));

        if (oldXdg.isEmpty())
            ::unsetenv("XDG_CONFIG_HOME");
        else
            ::setenv("XDG_CONFIG_HOME", oldXdg.constData(), 1);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CThemeEngineTest)
#include "test_theme_engine.moc"
