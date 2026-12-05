#include "theme_palette.hpp"

#include "../desktop/icon_resolver.hpp"

#include "qcoreapplication.h"
#include "qjsengine.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qpointer.h"
#include "qqmlengine.h"

#include <array>
#include <string_view>

namespace loaf {

    namespace {

        struct SPaletteDef {
            std::string_view name;
            const char*      darkBg;
            const char*      darkSurfaceLowest;
            const char*      darkSurfaceLow;
            const char*      darkSurface;
            const char*      darkSurfaceHigh;
            const char*      darkSurfaceHighest;
            const char*      darkPrimary;
            const char*      darkFg;
            const char*      darkContainer;
            const char*      darkContainerFg;
            const char*      darkSecondaryContainer;
            const char*      darkSecondaryContainerFg;
            const char*      darkTertiaryContainer;
            const char*      darkTextMain;
            const char*      darkTextMuted;
            const char*      darkOutline;
            const char*      darkOutlineVariant;

            const char*      lightBg;
            const char*      lightSurfaceLowest;
            const char*      lightSurfaceLow;
            const char*      lightSurface;
            const char*      lightSurfaceHigh;
            const char*      lightSurfaceHighest;
            const char*      lightPrimary;
            const char*      lightFg;
            const char*      lightContainer;
            const char*      lightContainerFg;
            const char*      lightSecondaryContainer;
            const char*      lightSecondaryContainerFg;
            const char*      lightTertiaryContainer;
            const char*      lightTextMain;
            const char*      lightTextMuted;
            const char*      lightOutline;
            const char*      lightOutlineVariant;
        };

        constexpr std::array<SPaletteDef, 7> kStaticPalettes = {{
            {"lavender", "#121214", "#0d0e0f", "#18181b", "#1f1f23", "#29292f", "#35343c", "#d0bcff", "#381e72", "#4f378b", "#eaddff", "#4a4458",
             "#eaddff",  "#633b48", "#e6e6e8", "#b2adb9", "#938f99", "#49454f", "#faf8fc", "#ffffff", "#f4eef7", "#eee8f1", "#e8e2eb", "#e2dce5",
             "#65558f",  "#ffffff", "#eaddff", "#210f47", "#e8def8", "#1d192b", "#ffd8e4", "#1d1b20", "#5e5765", "#79747e", "#cac4d0"},
            {"amber",   "#131315", "#0d0e0f", "#19181a", "#212023", "#2c2a2f", "#38363c", "#f5bd6d", "#432c00", "#5e4100", "#ffdea7", "#443a29",
             "#ffdea7", "#52361c", "#f5ede4", "#cbbfae", "#958978", "#484136", "#fdf8f4", "#ffffff", "#f7efe7", "#ede4db", "#e2d8cd", "#d6cbc0",
             "#825500", "#ffffff", "#ffdea7", "#2a1800", "#f0dfc8", "#2f1e00", "#ffdcc1", "#221b14", "#544b3f", "#867b6e", "#c4b7a7"},
            {"catppuccin", "#1e1e2e", "#11111b", "#181825", "#24253a", "#313244", "#45475a", "#cba6f7", "#11111b", "#45475a", "#cdd6f4", "#313244",
             "#89b4fa",    "#453347", "#cdd6f4", "#a6adc8", "#7f849c", "#45475a", "#eff1f5", "#ffffff", "#f5f6f8", "#e6e9ef", "#dce0e8", "#ccd0da",
             "#8839ef",    "#ffffff", "#dce0e8", "#5c1db6", "#ccd0da", "#0c4ecf", "#e8c0cc", "#4c4f69", "#5c5f77", "#8c8fa1", "#bcc0cc"},
            {"nord",    "#2e3440", "#1e222a", "#242933", "#353c4a", "#3b4252", "#434c5e", "#88c0d0", "#1f232a", "#434c5e", "#eceff4", "#3b4252",
             "#8fbcbb", "#4c3a42", "#eceff4", "#abb5c7", "#616e88", "#434c5e", "#eceff4", "#ffffff", "#f4f6f9", "#e5e9f0", "#d8dee9", "#cbd3df",
             "#3b608a", "#ffffff", "#d8dee9", "#2e3440", "#ccd5e2", "#234167", "#dfc5c5", "#2e3440", "#434c5e", "#6b778f", "#c2cbda"},
            {"tokyonight", "#1a1b26", "#13141c", "#16161e", "#1f2335", "#24283b", "#292e42", "#7aa2f7", "#15161e", "#292e42", "#c0caf5", "#232c45",
             "#7dcfff",    "#4a2c3d", "#c0caf5", "#8994bd", "#565f89", "#343b58", "#e6e7ed", "#ffffff", "#edeef3", "#dfe0e8", "#d1d3de", "#c4c6d3",
             "#34548a",    "#ffffff", "#d1d3de", "#1a1b26", "#c4cae0", "#192e59", "#dbb8c3", "#2e3347", "#4e546e", "#6d738f", "#b6b9cb"},
            {"gruvbox", "#282828", "#1d2021", "#222425", "#32302f", "#3c3836", "#504945", "#fabd2f", "#1d2021", "#504945", "#fabd2f", "#3e3832",
             "#fadb7f", "#4c2c2a", "#ebdbb2", "#bdae93", "#7c6f64", "#48433f", "#fbf1c7", "#ffffff", "#f6ebc1", "#ebdbb2", "#d5c4a1", "#bdae93",
             "#af3a03", "#ffffff", "#d5c4a1", "#282828", "#ddcdab", "#7c3504", "#e0b4a4", "#282828", "#504945", "#7c6f64", "#bdae93"},
            {"rosepine", "#191724", "#110f1a", "#151320", "#1f1d2e", "#26233a", "#393552", "#ebbcba", "#191724", "#393552", "#e0def4", "#2a273f",
             "#9ccfd8",  "#3e2b3d", "#e0def4", "#a29eb8", "#6e6a86", "#38344e", "#faf4ed", "#ffffff", "#f6ede3", "#fffaf3", "#f2e9de", "#e4dcd0",
             "#b85854",  "#ffffff", "#f2e9de", "#575279", "#e8dfd3", "#184f65", "#dfbebe", "#575279", "#68637e", "#797593", "#d2c9bd"},
        }};

        QVariantMap                          toVariantMap(const SPaletteDef& p) {
            return {
                {QStringLiteral("darkBg"), QString::fromLatin1(p.darkBg)},
                {QStringLiteral("darkSurfaceLowest"), QString::fromLatin1(p.darkSurfaceLowest)},
                {QStringLiteral("darkSurfaceLow"), QString::fromLatin1(p.darkSurfaceLow)},
                {QStringLiteral("darkSurface"), QString::fromLatin1(p.darkSurface)},
                {QStringLiteral("darkSurfaceHigh"), QString::fromLatin1(p.darkSurfaceHigh)},
                {QStringLiteral("darkSurfaceHighest"), QString::fromLatin1(p.darkSurfaceHighest)},
                {QStringLiteral("darkPrimary"), QString::fromLatin1(p.darkPrimary)},
                {QStringLiteral("darkFg"), QString::fromLatin1(p.darkFg)},
                {QStringLiteral("darkContainer"), QString::fromLatin1(p.darkContainer)},
                {QStringLiteral("darkContainerFg"), QString::fromLatin1(p.darkContainerFg)},
                {QStringLiteral("darkSecondaryContainer"), QString::fromLatin1(p.darkSecondaryContainer)},
                {QStringLiteral("darkSecondaryContainerFg"), QString::fromLatin1(p.darkSecondaryContainerFg)},
                {QStringLiteral("darkTertiaryContainer"), QString::fromLatin1(p.darkTertiaryContainer)},
                {QStringLiteral("darkTextMain"), QString::fromLatin1(p.darkTextMain)},
                {QStringLiteral("darkTextMuted"), QString::fromLatin1(p.darkTextMuted)},
                {QStringLiteral("darkOutline"), QString::fromLatin1(p.darkOutline)},
                {QStringLiteral("darkOutlineVariant"), QString::fromLatin1(p.darkOutlineVariant)},

                {QStringLiteral("lightBg"), QString::fromLatin1(p.lightBg)},
                {QStringLiteral("lightSurfaceLowest"), QString::fromLatin1(p.lightSurfaceLowest)},
                {QStringLiteral("lightSurfaceLow"), QString::fromLatin1(p.lightSurfaceLow)},
                {QStringLiteral("lightSurface"), QString::fromLatin1(p.lightSurface)},
                {QStringLiteral("lightSurfaceHigh"), QString::fromLatin1(p.lightSurfaceHigh)},
                {QStringLiteral("lightSurfaceHighest"), QString::fromLatin1(p.lightSurfaceHighest)},
                {QStringLiteral("lightPrimary"), QString::fromLatin1(p.lightPrimary)},
                {QStringLiteral("lightFg"), QString::fromLatin1(p.lightFg)},
                {QStringLiteral("lightContainer"), QString::fromLatin1(p.lightContainer)},
                {QStringLiteral("lightContainerFg"), QString::fromLatin1(p.lightContainerFg)},
                {QStringLiteral("lightSecondaryContainer"), QString::fromLatin1(p.lightSecondaryContainer)},
                {QStringLiteral("lightSecondaryContainerFg"), QString::fromLatin1(p.lightSecondaryContainerFg)},
                {QStringLiteral("lightTertiaryContainer"), QString::fromLatin1(p.lightTertiaryContainer)},
                {QStringLiteral("lightTextMain"), QString::fromLatin1(p.lightTextMain)},
                {QStringLiteral("lightTextMuted"), QString::fromLatin1(p.lightTextMuted)},
                {QStringLiteral("lightOutline"), QString::fromLatin1(p.lightOutline)},
                {QStringLiteral("lightOutlineVariant"), QString::fromLatin1(p.lightOutlineVariant)},
            };
        }

        QString wpLookup(const QJsonObject& data, const QString& key, const char* fallback, bool isDark) {
            if (data.isEmpty())
                return QString::fromLatin1(fallback);
            const QString subKey = isDark ? QStringLiteral("dark") : QStringLiteral("light");
            if (const QJsonValue sub = data.value(subKey); sub.isObject()) {
                const QString v = sub.toObject().value(key).toString();
                if (!v.isEmpty())
                    return v;
            }
            const QString flatKey = isDark ? key : (QStringLiteral("light_") + key);
            const QString v       = data.value(flatKey).toString();
            if (!v.isEmpty())
                return v;
            return QString::fromLatin1(fallback);
        }

    } // namespace

    CThemePalette::CThemePalette(QObject* parent) : QObject(parent) {}

    CThemePalette* CThemePalette::instance() {
        static QPointer<CThemePalette> inst;
        if (!inst)
            inst = new CThemePalette(QCoreApplication::instance());
        return inst;
    }

    CThemePalette* CThemePalette::create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
        Q_UNUSED(qmlEngine);
        Q_UNUSED(jsEngine);
        CThemePalette* inst = instance();
        QQmlEngine::setObjectOwnership(inst, QQmlEngine::CppOwnership);
        return inst;
    }

    QVariantMap CThemePalette::paletteFor(const QString& accentName, const QString& wallpaperColorsJson) const {
        if (accentName == QLatin1StringView("wallpaper")) {
            const QJsonDocument doc  = QJsonDocument::fromJson(wallpaperColorsJson.toUtf8());
            const QJsonObject   data = doc.isObject() ? doc.object() : QJsonObject{};
            return {
                {QStringLiteral("darkBg"), wpLookup(data, QStringLiteral("background"), "#121214", true)},
                {QStringLiteral("darkSurfaceLowest"), wpLookup(data, QStringLiteral("surface_container_lowest"), "#0d0e0f", true)},
                {QStringLiteral("darkSurfaceLow"), wpLookup(data, QStringLiteral("surface_container_low"), "#18191a", true)},
                {QStringLiteral("darkSurface"), wpLookup(data, QStringLiteral("surface_container"), "#1e2021", true)},
                {QStringLiteral("darkSurfaceHigh"), wpLookup(data, QStringLiteral("surface_container_high"), "#282a2b", true)},
                {QStringLiteral("darkSurfaceHighest"), wpLookup(data, QStringLiteral("surface_container_highest"), "#333537", true)},
                {QStringLiteral("darkPrimary"), wpLookup(data, QStringLiteral("primary"), "#cfc6ab", true)},
                {QStringLiteral("darkFg"), wpLookup(data, QStringLiteral("on_primary"), "#201b0a", true)},
                {QStringLiteral("darkContainer"), wpLookup(data, QStringLiteral("primary_container"), "#4c4732", true)},
                {QStringLiteral("darkContainerFg"), wpLookup(data, QStringLiteral("on_primary_container"), "#ece2c6", true)},
                {QStringLiteral("darkSecondaryContainer"), wpLookup(data, QStringLiteral("secondary_container"), "#454336", true)},
                {QStringLiteral("darkSecondaryContainerFg"), wpLookup(data, QStringLiteral("on_secondary_container"), "#ece2c6", true)},
                {QStringLiteral("darkTertiaryContainer"), wpLookup(data, QStringLiteral("tertiary_container"), "#524332", true)},
                {QStringLiteral("darkTextMain"), wpLookup(data, QStringLiteral("on_surface"), "#e6e2dd", true)},
                {QStringLiteral("darkTextMuted"), wpLookup(data, QStringLiteral("on_surface_variant"), "#cac6c1", true)},
                {QStringLiteral("darkOutline"), wpLookup(data, QStringLiteral("outline"), "#92908a", true)},
                {QStringLiteral("darkOutlineVariant"), wpLookup(data, QStringLiteral("outline_variant"), "#484742", true)},

                {QStringLiteral("lightBg"), wpLookup(data, QStringLiteral("background"), "#fcf8f4", false)},
                {QStringLiteral("lightSurfaceLowest"), wpLookup(data, QStringLiteral("surface_container_lowest"), "#ffffff", false)},
                {QStringLiteral("lightSurfaceLow"), wpLookup(data, QStringLiteral("surface_container_low"), "#f7f2ed", false)},
                {QStringLiteral("lightSurface"), wpLookup(data, QStringLiteral("surface_container"), "#f1ece6", false)},
                {QStringLiteral("lightSurfaceHigh"), wpLookup(data, QStringLiteral("surface_container_high"), "#ebe5df", false)},
                {QStringLiteral("lightSurfaceHighest"), wpLookup(data, QStringLiteral("surface_container_highest"), "#e5dfd8", false)},
                {QStringLiteral("lightPrimary"), wpLookup(data, QStringLiteral("primary"), "#655e48", false)},
                {QStringLiteral("lightFg"), wpLookup(data, QStringLiteral("on_primary"), "#ffffff", false)},
                {QStringLiteral("lightContainer"), wpLookup(data, QStringLiteral("primary_container"), "#ece2c6", false)},
                {QStringLiteral("lightContainerFg"), wpLookup(data, QStringLiteral("on_primary_container"), "#201b0a", false)},
                {QStringLiteral("lightSecondaryContainer"), wpLookup(data, QStringLiteral("secondary_container"), "#ece2cf", false)},
                {QStringLiteral("lightSecondaryContainerFg"), wpLookup(data, QStringLiteral("on_secondary_container"), "#201b0a", false)},
                {QStringLiteral("lightTertiaryContainer"), wpLookup(data, QStringLiteral("tertiary_container"), "#f0ddd0", false)},
                {QStringLiteral("lightTextMain"), wpLookup(data, QStringLiteral("on_surface"), "#1d1c16", false)},
                {QStringLiteral("lightTextMuted"), wpLookup(data, QStringLiteral("on_surface_variant"), "#525048", false)},
                {QStringLiteral("lightOutline"), wpLookup(data, QStringLiteral("outline"), "#7a7770", false)},
                {QStringLiteral("lightOutlineVariant"), wpLookup(data, QStringLiteral("outline_variant"), "#cbc7be", false)},
            };
        }
        const std::string key = accentName.toStdString();
        for (const auto& p : kStaticPalettes) {
            if (p.name == key)
                return toVariantMap(p);
        }
        return toVariantMap(kStaticPalettes.front());
    }

    QColor CThemePalette::onColor(const QColor& c) const {
        const double l = 0.2126 * c.redF() + 0.7152 * c.greenF() + 0.0722 * c.blueF();
        return l > 0.45 ? QColor(QStringLiteral("#000000")) : QColor(QStringLiteral("#ffffff"));
    }

    QString CThemePalette::systemIcon(const QString& iconSource, const QString& customTheme, const QString& name) const {
        if (name.isEmpty() || iconSource == QLatin1StringView("phosphor"))
            return {};
        std::string themeName;
        if (iconSource == QLatin1StringView("adwaita"))
            themeName = "Adwaita";
        else if (iconSource == QLatin1StringView("custom") && !customTheme.isEmpty())
            themeName = customTheme.toStdString();
        else
            themeName = CIconResolver::systemTheme();
        return QString::fromStdString(CIconResolver::resolve(themeName, name.toStdString(), 48));
    }

} // namespace loaf
