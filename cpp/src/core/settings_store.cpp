#include "settings_store.hpp"

#include "util.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qjsonvalue.h"
#include "qloggingcategory.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <format>
#include <fstream>
#include <mutex>
#include <sstream>
#include <unistd.h>

namespace loaf {

    namespace {

        Q_LOGGING_CATEGORY(lcSettings, "loaf.settings")

        std::mutex                                          gSettingsMutex;
        std::mutex                                          gSettingsDiskMutex;
        std::optional<std::map<std::string, std::string>>   gSettingsCache;

        std::mutex                                          gVisitsMutex;
        std::mutex                                          gVisitsDiskMutex;
        std::optional<std::map<std::string, std::uint32_t>> gVisitsCache;

        constexpr std::array<std::string_view, 68>          kAllowlist = {
            "themeMode",
            "systemDark",
            "accentName",
            "wallpaperPaletteSource",
            "backgroundOpacity",
            "panelOpacity",
            "cornerRadius",
            "density",
            "highContrast",
            "showBackgroundShapes",
            "showOutlines",
            "outlineIntensity",
            "reduceMotion",
            "lowPower",
            "bookshelfArt",
            "fontChoice",
            "customFontFamily",
            "monoFontFamily",
            "fontScale",
            "fontWeight",
            "iconSource",
            "customIconTheme",
            "customIcons",
            "iconColor",
            "iconColorMode",
            "phosphorWeight",
            "showExperimentalIcons",
            "systemIconTheme",
            "pcName",
            "pcSectionConfig",
            "pcSectionOrder",
            "sidebarCollapsedSections",
            "sidebarCustomTabs",
            "sidebarHiddenDrives",
            "sidebarShowInternalDrives",
            "sidebarTab",
            "hideTrashWhenEmpty",
            "pathBarMode",
            "showNewTabButton",
            "showNewTabWindowButtons",
            "showNewWindowButton",
            "toolbarOperations",
            "showTooltips",
            "showThumbnails",
            "thumbnailShape",
            "scrollStrength",
            "zoomIndex",
            "listColumnWidths",
            "listVisibleColumns",
            "view_mode",
            "sort_by",
            "sort_ascending",
            "group_by",
            "group_ascending",
            "folder_position",
            "show_hidden",
            "disambiguate_duplicates",
            "clickToOpen",
            "clickToRename",
            "openFolderMode",
            "dragAction",
            "archiveOpenAction",
            "showAdvancedArchives",
            "searchContents",
            "disabledMenuItems",
            "keybindings",
            "contextMenuMode",
            "language",
        };

        std::filesystem::path configDir() {
            return configHome() / "loaf";
        }

        std::filesystem::path settingsFile() {
            return configDir() / "config.json";
        }

        std::filesystem::path visitsFile() {
            return configDir() / "visits.json";
        }

        std::optional<std::string> readFileText(const std::filesystem::path& path) {
            std::ifstream in(path, std::ios::binary);
            if (!in)
                return std::nullopt;
            std::ostringstream ss;
            ss << in.rdbuf();
            return ss.str();
        }

        std::string jsonValueToString(const QJsonValue& value) {
            if (value.isString())
                return value.toString().toStdString();
            if (value.isBool())
                return value.toBool() ? "true" : "false";
            if (value.isDouble())
                return QString::number(value.toDouble()).toStdString();
            if (value.isObject())
                return QJsonDocument(value.toObject()).toJson(QJsonDocument::Compact).toStdString();
            if (value.isArray())
                return QJsonDocument(value.toArray()).toJson(QJsonDocument::Compact).toStdString();
            return "null";
        }

        std::map<std::string, std::string> loadSettingsUnlocked() {
            std::map<std::string, std::string> map;
            const auto                         path = settingsFile();
            if (const auto content = readFileText(path); content.has_value()) {
                QJsonParseError     parseErr{};
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*content), &parseErr);
                if (parseErr.error == QJsonParseError::NoError && doc.isObject()) {
                    const QJsonObject obj = doc.object();
                    for (auto it = obj.constBegin(); it != obj.constEnd(); ++it)
                        map.insert_or_assign(it.key().toStdString(), jsonValueToString(it.value()));
                } else if (!content->empty()) {
                    std::error_code ec;
                    const auto      backup = path.parent_path() / std::format("config.json.corrupt.{}", static_cast<long long>(std::time(nullptr)));
                    std::filesystem::copy_file(path, backup, std::filesystem::copy_options::overwrite_existing, ec);
                    qCWarning(lcSettings) << "Corrupted config.json backed up to" << QString::fromStdString(backup.string());
                }
            }
            if (const auto& snapshot = CSettingsStore::importedAdminSnapshot(); snapshot.has_value()) {
                for (const auto& [k, v] : snapshot->settings)
                    map.insert_or_assign(k, v);
            }
            return map;
        }

        std::map<std::string, std::uint32_t> loadVisitsUnlocked() {
            std::map<std::string, std::uint32_t> map;
            if (const auto content = readFileText(visitsFile()); content.has_value()) {
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*content));
                if (doc.isObject()) {
                    const QJsonObject obj = doc.object();
                    for (auto it = obj.constBegin(); it != obj.constEnd(); ++it) {
                        if (it.value().isDouble() && it.value().toDouble() >= 0.0)
                            map.insert_or_assign(it.key().toStdString(), static_cast<std::uint32_t>(it.value().toInteger()));
                    }
                }
            }
            return map;
        }

        bool isAllowlistedKey(std::string_view key) {
            return std::ranges::find(kAllowlist, key) != kAllowlist.end();
        }

    } // namespace

    std::optional<std::string> CSettingsStore::get(std::string_view key) {
        std::scoped_lock lock(gSettingsMutex);
        if (!gSettingsCache.has_value())
            gSettingsCache = loadSettingsUnlocked();
        const auto it = gSettingsCache->find(std::string(key));
        if (it == gSettingsCache->end())
            return std::nullopt;
        return it->second;
    }

    std::string CSettingsStore::getOr(std::string_view key, std::string_view defaultValue) {
        if (auto val = get(key); val.has_value() && !val->empty())
            return *val;
        return std::string(defaultValue);
    }

    bool CSettingsStore::getBool(std::string_view key, bool defaultValue) {
        const auto val = get(key);
        if (!val.has_value())
            return defaultValue;
        if (*val == "true" || *val == "1")
            return true;
        if (*val == "false" || *val == "0")
            return false;
        return defaultValue;
    }

    void CSettingsStore::set(std::string_view key, std::string_view value) {
        std::scoped_lock                   diskLock(gSettingsDiskMutex);
        std::map<std::string, std::string> snapshot;
        {
            std::scoped_lock lock(gSettingsMutex);
            if (!gSettingsCache.has_value())
                gSettingsCache = loadSettingsUnlocked();
            const std::string keyStr(key);
            const auto        it = gSettingsCache->find(keyStr);
            if (it != gSettingsCache->end() && it->second == value)
                return;
            gSettingsCache->insert_or_assign(keyStr, std::string(value));
            snapshot = *gSettingsCache;
        }

        QJsonObject obj;
        for (const auto& [k, v] : snapshot)
            obj.insert(QString::fromStdString(k), QString::fromStdString(v));

        const QByteArray bytes = QJsonDocument(obj).toJson(QJsonDocument::Indented);
        if (const auto res = writeAtomic(settingsFile(), std::string_view(bytes.constData(), static_cast<std::size_t>(bytes.size()))); !res.has_value())
            qCWarning(lcSettings) << "Could not save settings:" << res.error().toQString();
    }

    void CSettingsStore::setBool(std::string_view key, bool value) {
        set(key, value ? "true" : "false");
    }

    void CSettingsStore::recordVisit(std::string_view path) {
        const std::string home = homeDir().string();
        if (path == home || path == "/" || !path.starts_with('/'))
            return;

        std::scoped_lock                     diskLock(gVisitsDiskMutex);
        std::map<std::string, std::uint32_t> snapshot;
        {
            std::scoped_lock lock(gVisitsMutex);
            if (!gVisitsCache.has_value())
                gVisitsCache = loadVisitsUnlocked();
            (*gVisitsCache)[std::string(path)] += 1;
            if (gVisitsCache->size() > 200) {
                std::vector<std::pair<std::string, std::uint32_t>> entries(gVisitsCache->begin(), gVisitsCache->end());
                std::ranges::sort(entries, [](const auto& a, const auto& b) { return a.second > b.second; });
                entries.resize(150);
                gVisitsCache->clear();
                for (auto& [k, c] : entries)
                    gVisitsCache->emplace(std::move(k), c);
            }
            snapshot = *gVisitsCache;
        }

        QJsonObject obj;
        for (const auto& [k, c] : snapshot)
            obj.insert(QString::fromStdString(k), static_cast<qint64>(c));
        const QByteArray bytes = QJsonDocument(obj).toJson(QJsonDocument::Compact);
        (void)writeAtomic(visitsFile(), std::string_view(bytes.constData(), static_cast<std::size_t>(bytes.size())));
    }

    std::vector<std::string> CSettingsStore::frequent(std::size_t limit) {
        std::vector<std::pair<std::string, std::uint32_t>> entries;
        {
            std::scoped_lock lock(gVisitsMutex);
            if (!gVisitsCache.has_value())
                gVisitsCache = loadVisitsUnlocked();
            entries.assign(gVisitsCache->begin(), gVisitsCache->end());
        }

        std::ranges::sort(entries, [](const auto& a, const auto& b) {
            if (a.second != b.second)
                return a.second > b.second;
            return a.first < b.first;
        });

        std::vector<std::string> result;
        result.reserve(std::min(limit, entries.size()));
        for (const auto& [path, count] : entries) {
            (void)count;
            std::error_code ec;
            if (std::filesystem::is_directory(path, ec)) {
                result.push_back(path);
                if (result.size() >= limit)
                    break;
            }
        }
        return result;
    }

    bool CSettingsStore::isEffectiveRoot() {
        return ::geteuid() == 0;
    }

    std::span<const std::string_view> CSettingsStore::adminSettingsAllowlist() {
        return kAllowlist;
    }

    TResult<std::string> CSettingsStore::buildAdminSnapshot(std::optional<std::string> wallpaperColorsJson, std::optional<bool> systemDark, std::optional<std::string> fontFamily,
                                                            std::optional<double> fontFactor, std::optional<std::string> placesJson) {
        std::map<std::string, std::string> settings;
        for (const auto key : kAllowlist) {
            if (auto val = get(key); val.has_value())
                settings.insert_or_assign(std::string(key), std::move(*val));
        }
        filterAdminSettings(settings);

        QJsonObject settingsObj;
        for (const auto& [k, v] : settings)
            settingsObj.insert(QString::fromStdString(k), QString::fromStdString(v));

        QJsonObject root;
        root.insert(QStringLiteral("version"), static_cast<int>(kAdminSnapshotVersion));
        root.insert(QStringLiteral("settings"), settingsObj);
        if (wallpaperColorsJson.has_value())
            root.insert(QStringLiteral("wallpaper_colors_json"), QString::fromStdString(*wallpaperColorsJson));
        if (systemDark.has_value())
            root.insert(QStringLiteral("system_dark"), *systemDark);
        if (fontFamily.has_value())
            root.insert(QStringLiteral("font_family"), QString::fromStdString(*fontFamily));
        if (fontFactor.has_value())
            root.insert(QStringLiteral("font_factor"), *fontFactor);
        if (placesJson.has_value())
            root.insert(QStringLiteral("places_json"), QString::fromStdString(*placesJson));

        const std::string json = QJsonDocument(root).toJson(QJsonDocument::Compact).toStdString();
        if (json.size() > kAdminSnapshotMaxBytes)
            return std::unexpected(SError{EErrorCode::InvalidArgument, std::format("admin settings snapshot exceeds {} bytes ({} bytes)", kAdminSnapshotMaxBytes, json.size())});
        return json;
    }

    std::optional<SAdminSnapshot> CSettingsStore::parseAdminSnapshot(std::string_view raw) {
        if (raw.empty() || raw.size() > kAdminSnapshotMaxBytes)
            return std::nullopt;

        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(raw.data(), static_cast<qsizetype>(raw.size())));
        if (!doc.isObject())
            return std::nullopt;
        const QJsonObject root = doc.object();

        if (!root.value(QStringLiteral("version")).isDouble())
            return std::nullopt;
        const auto version = static_cast<std::uint32_t>(root.value(QStringLiteral("version")).toInteger(-1));
        if (version != kAdminSnapshotVersion)
            return std::nullopt;

        SAdminSnapshot snap;
        snap.version = version;

        if (const QJsonValue settingsVal = root.value(QStringLiteral("settings")); settingsVal.isObject()) {
            const QJsonObject obj = settingsVal.toObject();
            for (auto it = obj.constBegin(); it != obj.constEnd(); ++it) {
                if (it.value().isString())
                    snap.settings.insert_or_assign(it.key().toStdString(), it.value().toString().toStdString());
            }
        }
        filterAdminSettings(snap.settings);

        if (const QJsonValue v = root.value(QStringLiteral("font_family")); v.isString()) {
            const std::string fam = v.toString().toStdString();
            if (fam.size() <= 256)
                snap.fontFamily = fam;
        }
        if (const QJsonValue v = root.value(QStringLiteral("font_factor")); v.isDouble()) {
            const double factor = v.toDouble();
            if (std::isfinite(factor) && factor >= 0.8 && factor <= 1.6)
                snap.fontFactor = factor;
        }
        if (const QJsonValue v = root.value(QStringLiteral("system_dark")); v.isBool())
            snap.systemDark = v.toBool();
        if (const QJsonValue v = root.value(QStringLiteral("wallpaper_colors_json")); v.isString()) {
            const QByteArray    wBytes = v.toString().toUtf8();
            const QJsonDocument wDoc   = QJsonDocument::fromJson(wBytes);
            if (wDoc.isObject())
                snap.wallpaperColorsJson = wBytes.toStdString();
        }
        if (const QJsonValue v = root.value(QStringLiteral("places_json")); v.isString())
            snap.placesJson = filterLocalPlacesJson(v.toString().toStdString());

        return snap;
    }

    std::optional<std::string> CSettingsStore::filterLocalPlacesJson(std::string_view raw) {
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(raw.data(), static_cast<qsizetype>(raw.size())));
        if (!doc.isArray())
            return std::nullopt;

        QJsonArray filtered;
        for (const QJsonValue& item : doc.array()) {
            if (!item.isObject())
                continue;
            const QJsonObject place = item.toObject();
            if (!place.value(QStringLiteral("path")).isString())
                continue;

            const QString path      = place.value(QStringLiteral("path")).toString();
            const QString id        = place.value(QStringLiteral("id")).toString();
            const bool    isBuiltin = (id == QLatin1StringView("pc") && path.isEmpty()) || (id == QLatin1StringView("recent") && path == QLatin1StringView("recent:///")) ||
                (id == QLatin1StringView("starred") && path == QLatin1StringView("starred:///")) || (id == QLatin1StringView("trash") && path == QLatin1StringView("trash:///"));

            if (!isBuiltin && !(path.startsWith(QLatin1Char('/')) && !path.contains(QLatin1StringView("://"))))
                continue;

            QJsonObject cleaned;
            for (auto it = place.constBegin(); it != place.constEnd(); ++it) {
                const QString& k = it.key();
                if ((k == QLatin1StringView("id") || k == QLatin1StringView("kind") || k == QLatin1StringView("name") || k == QLatin1StringView("path") ||
                     k == QLatin1StringView("icon") || k == QLatin1StringView("system_icon")) &&
                    it.value().isString())
                    cleaned.insert(k, it.value());
                else if (k == QLatin1StringView("missing") && it.value().isBool())
                    cleaned.insert(k, it.value());
            }
            filtered.append(cleaned);
        }

        return QJsonDocument(filtered).toJson(QJsonDocument::Compact).toStdString();
    }

    void CSettingsStore::filterAdminSettings(std::map<std::string, std::string>& settings) {
        for (auto it = settings.begin(); it != settings.end();) {
            if (!isAllowlistedKey(it->first))
                it = settings.erase(it);
            else
                ++it;
        }

        if (const auto tabIt = settings.find("sidebarCustomTabs"); tabIt != settings.end()) {
            const std::string raw = std::move(tabIt->second);
            settings.erase(tabIt);

            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(raw));
            if (doc.isArray()) {
                QJsonArray localTabs;
                for (const QJsonValue& tabVal : doc.array()) {
                    const QJsonObject src = tabVal.isObject() ? tabVal.toObject() : QJsonObject{};
                    QJsonArray        itemsArr;
                    if (src.contains(QStringLiteral("items")) && src.value(QStringLiteral("items")).isArray()) {
                        const QByteArray rawItems = QJsonDocument(src.value(QStringLiteral("items")).toArray()).toJson(QJsonDocument::Compact);
                        if (const auto filteredItems = filterLocalPlacesJson(std::string_view(rawItems.constData(), static_cast<std::size_t>(rawItems.size())));
                            filteredItems.has_value()) {
                            const QJsonDocument itemsDoc = QJsonDocument::fromJson(QByteArray::fromStdString(*filteredItems));
                            if (itemsDoc.isArray())
                                itemsArr = itemsDoc.array();
                        }
                    }

                    QJsonObject cleaned;
                    for (auto it = src.constBegin(); it != src.constEnd(); ++it) {
                        const QString& k = it.key();
                        if ((k == QLatin1StringView("id") || k == QLatin1StringView("name") || k == QLatin1StringView("icon")) && it.value().isString())
                            cleaned.insert(k, it.value());
                    }
                    cleaned.insert(QStringLiteral("items"), itemsArr);
                    localTabs.append(cleaned);
                }
                settings.insert_or_assign("sidebarCustomTabs", QJsonDocument(localTabs).toJson(QJsonDocument::Compact).toStdString());
            }
        }
    }

    const std::optional<SAdminSnapshot>& CSettingsStore::importedAdminSnapshot() {
        static const std::optional<SAdminSnapshot> kEmpty = std::nullopt;
        if (!isEffectiveRoot())
            return kEmpty;

        static const std::optional<SAdminSnapshot> kImported = []() -> std::optional<SAdminSnapshot> {
            const char* raw = std::getenv(kAdminSettingsEnv);
            if (!raw)
                return std::nullopt;
            return parseAdminSnapshot(raw);
        }();
        return kImported;
    }

} // namespace loaf
