#include "icon_resolver.hpp"

#include "../core/settings_store.hpp"
#include "../core/util.hpp"
#include "../fs/trash_service.hpp"

#include "qbytearray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qprocess.h"
#include "qstring.h"
#include "qtconcurrentrun.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cctype>
#include <format>
#include <fstream>
#include <functional>
#include <list>
#include <mutex>
#include <set>
#include <sstream>
#include <unordered_map>
#include <unordered_set>

namespace loaf {
    namespace {

        constexpr std::array<std::string_view, 3> kExtensions = {"svg", "png", "xpm"};

        std::string                               trimCopy(std::string_view input) {
            std::size_t start = 0;
            while (start < input.size() && std::isspace(static_cast<unsigned char>(input[start])) != 0)
                ++start;
            std::size_t end = input.size();
            while (end > start && std::isspace(static_cast<unsigned char>(input[end - 1])) != 0)
                --end;
            return std::string(input.substr(start, end - start));
        }

        std::string toLowerCopy(std::string_view input) {
            std::string out(input);
            for (char& c : out)
                c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            return out;
        }

        std::optional<std::string> readTextFile(const std::filesystem::path& path) {
            std::ifstream in(path);
            if (!in.is_open())
                return std::nullopt;
            std::ostringstream ss;
            ss << in.rdbuf();
            return ss.str();
        }

        std::optional<std::string> iniValue(const std::filesystem::path& path, std::string_view group, std::string_view key) {
            const auto content = readTextFile(path);
            if (!content)
                return std::nullopt;
            bool               inGroup = false;
            std::istringstream stream(*content);
            std::string        line;
            while (std::getline(stream, line)) {
                const std::string trimmed = trimCopy(line);
                if (trimmed.starts_with('[')) {
                    inGroup = trimmed == group;
                    continue;
                }
                if (!inGroup)
                    continue;
                const std::size_t eq = trimmed.find('=');
                if (eq == std::string::npos)
                    continue;
                if (trimCopy(std::string_view(trimmed).substr(0, eq)) == key) {
                    std::string val = trimCopy(std::string_view(trimmed).substr(eq + 1));
                    if (val.size() >= 2 && val.front() == '"' && val.back() == '"')
                        val = val.substr(1, val.size() - 2);
                    if (!val.empty())
                        return val;
                }
            }
            return std::nullopt;
        }

        struct SIconCacheKey {
            std::string   theme;
            std::string   name;
            std::uint32_t size = 0;

            bool          operator==(const SIconCacheKey&) const = default;
        };

        struct SIconCacheKeyHash {
            std::size_t operator()(const SIconCacheKey& key) const noexcept {
                const std::size_t h1 = std::hash<std::string>{}(key.theme);
                const std::size_t h2 = std::hash<std::string>{}(key.name);
                const std::size_t h3 = std::hash<std::uint32_t>{}(key.size);
                return h1 ^ (h2 << 1U) ^ (h3 << 2U);
            }
        };

        constexpr std::size_t                                      kMaxIconCacheEntries = 2048;

        std::mutex                                                 gThemesMutex;
        std::unordered_map<std::string, std::optional<SIconTheme>> gThemesCache;

        using TIconLruList = std::list<std::pair<SIconCacheKey, std::string>>;
        std::mutex                                                                   gIconCacheMutex;
        TIconLruList                                                                 gIconCacheLru;
        std::unordered_map<SIconCacheKey, TIconLruList::iterator, SIconCacheKeyHash> gIconCacheIndex;

        std::mutex                                                                   gSystemThemeMutex;
        std::optional<std::string>                                                   gSystemTheme;

        std::optional<std::filesystem::path>                                         lookupIn(const SIconTheme& theme, std::string_view name, std::uint32_t size) {
            std::error_code ec;
            for (const SIconSubDir& dir : theme.dirs) {
                if (!CIconResolver::matchesSize(dir, size))
                    continue;
                for (const auto& root : theme.roots) {
                    for (const std::string_view ext : kExtensions) {
                        const auto candidate = root / dir.path / std::format("{}.{}", name, ext);
                        if (std::filesystem::is_regular_file(candidate, ec) && !ec)
                            return candidate;
                    }
                }
            }

            std::optional<std::pair<std::uint32_t, std::filesystem::path>> best;
            for (const SIconSubDir& dir : theme.dirs) {
                const std::uint32_t dist = CIconResolver::sizeDistance(dir, size);
                if (best && dist >= best->first)
                    continue;
                for (const auto& root : theme.roots) {
                    for (const std::string_view ext : kExtensions) {
                        const auto candidate = root / dir.path / std::format("{}.{}", name, ext);
                        if (std::filesystem::is_regular_file(candidate, ec) && !ec) {
                            best = std::make_pair(dist, candidate);
                            break;
                        }
                    }
                }
            }
            if (best)
                return best->second;
            return std::nullopt;
        }

        std::optional<std::filesystem::path> lookupChain(std::string_view themeName, std::string_view name, std::uint32_t size, std::size_t depth,
                                                         std::vector<std::string>& visited) {
            if (depth > 8 || std::ranges::find(visited, themeName) != visited.end())
                return std::nullopt;
            visited.emplace_back(themeName);
            const auto theme = CIconResolver::loadTheme(themeName);
            if (!theme)
                return std::nullopt;
            if (const auto path = lookupIn(*theme, name, size))
                return path;
            for (const std::string& parent : theme->inherits) {
                if (const auto path = lookupChain(parent, name, size, depth + 1, visited))
                    return path;
            }
            return std::nullopt;
        }

        std::optional<std::string> gsettingsIconTheme() {
            const auto bin = which("gsettings");
            if (!bin)
                return std::nullopt;
            const auto res =
                runCapture(QString::fromStdString(bin->string()), {QStringLiteral("get"), QStringLiteral("org.gnome.desktop.interface"), QStringLiteral("icon-theme")});
            if (!res.ok)
                return std::nullopt;
            std::string val = trimCopy(res.stdoutText);
            while (!val.empty() && val.front() == '\'')
                val.erase(val.begin());
            while (!val.empty() && val.back() == '\'')
                val.pop_back();
            if (val.empty())
                return std::nullopt;
            return val;
        }

        std::string detectSystemTheme() {
            if (const char* envTheme = std::getenv("LOAF_ICON_THEME"); envTheme != nullptr && envTheme[0] != '\0')
                return envTheme;

            const auto  cfg = configHome();
            std::string desktop;
            if (const char* envDesk = std::getenv("XDG_CURRENT_DESKTOP"); envDesk != nullptr) {
                desktop = envDesk;
                for (char& c : desktop)
                    c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
            }

            const auto kde = [&]() { return iniValue(cfg / "kdeglobals", "[Icons]", "Theme"); };
            const auto gtk = [&]() {
                auto v = iniValue(cfg / "gtk-4.0/settings.ini", "[Settings]", "gtk-icon-theme-name");
                if (!v)
                    v = iniValue(cfg / "gtk-3.0/settings.ini", "[Settings]", "gtk-icon-theme-name");
                return v;
            };

            std::optional<std::string> picked;
            if (desktop.find("KDE") != std::string::npos) {
                picked = kde();
                if (!picked)
                    picked = gsettingsIconTheme();
                if (!picked)
                    picked = gtk();
            } else {
                picked = gsettingsIconTheme();
                if (!picked)
                    picked = gtk();
                if (!picked)
                    picked = kde();
            }

            if (picked && CIconResolver::loadTheme(*picked))
                return *picked;
            if (CIconResolver::loadTheme("Adwaita"))
                return "Adwaita";
            return "hicolor";
        }

        constexpr std::string_view                                  kCustomIconsKey = "customIcons";
        std::mutex                                                  gCustomIconsMutex;
        std::optional<std::unordered_map<std::string, std::string>> gCustomIconsCache;

        std::filesystem::path                                       customIconsDir() {
            return dataHome() / "loaf/custom-icons";
        }

        std::unordered_map<std::string, std::string> loadCustomIcons() {
            std::unordered_map<std::string, std::string> map;
            const auto                                   raw = CSettingsStore::get(kCustomIconsKey);
            if (!raw)
                return map;
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
            if (!doc.isObject())
                return map;
            const QJsonObject obj = doc.object();
            for (auto it = obj.constBegin(); it != obj.constEnd(); ++it) {
                if (it.value().isString())
                    map.emplace(it.key().toStdString(), it.value().toString().toStdString());
            }
            return map;
        }

        void saveCustomIcons(const std::unordered_map<std::string, std::string>& map) {
            QJsonObject obj;
            for (const auto& [k, v] : map)
                obj.insert(QString::fromStdString(k), QString::fromStdString(v));
            const QByteArray bytes = QJsonDocument(obj).toJson(QJsonDocument::Compact);
            CSettingsStore::set(kCustomIconsKey, bytes.toStdString());
        }

        std::optional<std::string> rawCustomIcon(std::string_view path) {
            std::scoped_lock lock(gCustomIconsMutex);
            if (!gCustomIconsCache)
                gCustomIconsCache = loadCustomIcons();
            const auto it = gCustomIconsCache->find(std::string(path));
            if (it == gCustomIconsCache->end())
                return std::nullopt;
            return it->second;
        }

        void gioSetName(std::string_view path, std::optional<std::string_view> name) {
            const auto gio = which("gio");
            if (!gio)
                return;
            QStringList args{QStringLiteral("set")};
            if (name) {
                args << QString::fromUtf8(path.data(), static_cast<qsizetype>(path.size())) << QStringLiteral("metadata::custom-icon-name")
                     << QString::fromUtf8(name->data(), static_cast<qsizetype>(name->size()));
            } else {
                args << QStringLiteral("-t") << QStringLiteral("unset") << QString::fromUtf8(path.data(), static_cast<qsizetype>(path.size()))
                     << QStringLiteral("metadata::custom-icon-name");
            }
            const QString program = QString::fromStdString(gio->string());
            (void)QtConcurrent::run(interactiveThreadPool(), [program, args]() {
                QProcess proc;
                proc.setProgram(program);
                proc.setArguments(args);
                proc.setStandardOutputFile(QProcess::nullDevice());
                proc.setStandardErrorFile(QProcess::nullDevice());
                proc.start();
                proc.waitForFinished(3000);
            });
        }

        void gioSetIcon(std::string_view path, const std::optional<std::filesystem::path>& icon) {
            const auto gio = which("gio");
            if (!gio)
                return;
            QStringList args{QStringLiteral("set")};
            if (icon) {
                const std::string uri = "file://" + CTrashService::encodePath(*icon);
                args << QString::fromUtf8(path.data(), static_cast<qsizetype>(path.size())) << QStringLiteral("metadata::custom-icon") << QString::fromStdString(uri);
            } else {
                args << QStringLiteral("-t") << QStringLiteral("unset") << QString::fromUtf8(path.data(), static_cast<qsizetype>(path.size()))
                     << QStringLiteral("metadata::custom-icon");
            }
            const QString program = QString::fromStdString(gio->string());
            (void)QtConcurrent::run(interactiveThreadPool(), [program, args]() {
                QProcess proc;
                proc.setProgram(program);
                proc.setArguments(args);
                proc.setStandardOutputFile(QProcess::nullDevice());
                proc.setStandardErrorFile(QProcess::nullDevice());
                proc.start();
                proc.waitForFinished(3000);
            });
        }

    } // namespace

    std::vector<std::filesystem::path> CIconResolver::baseDirs() {
        std::vector<std::filesystem::path> dirs;
        dirs.push_back(homeDir() / ".icons");
        dirs.push_back(dataHome() / "icons");
        for (const auto& d : dataDirs())
            dirs.push_back(d / "icons");
        dirs.emplace_back("/usr/share/pixmaps");

        std::vector<std::filesystem::path> deduped;
        for (auto& d : dirs) {
            if (deduped.empty() || deduped.back() != d)
                deduped.push_back(std::move(d));
        }
        return deduped;
    }

    std::pair<std::vector<SIconSubDir>, std::vector<std::string>> CIconResolver::parseIndex(std::string_view content) {
        std::unordered_map<std::string, std::unordered_map<std::string, std::string>> sections;
        std::string                                                                   current;
        std::istringstream                                                            stream{std::string(content)};
        std::string                                                                   line;
        while (std::getline(stream, line)) {
            const std::string trimmed = trimCopy(line);
            if (trimmed.empty() || trimmed.starts_with('#'))
                continue;
            if (trimmed.starts_with('[') && trimmed.ends_with(']') && trimmed.size() >= 2) {
                current = trimmed.substr(1, trimmed.size() - 2);
                continue;
            }
            const std::size_t eq = trimmed.find('=');
            if (eq != std::string::npos) {
                sections[current][trimCopy(std::string_view(trimmed).substr(0, eq))] = trimCopy(std::string_view(trimmed).substr(eq + 1));
            }
        }

        const auto mainIt = sections.find("Icon Theme");
        const auto listOf = [&](const std::string& key) {
            std::vector<std::string> out;
            if (mainIt == sections.end())
                return out;
            const auto kv = mainIt->second.find(key);
            if (kv == mainIt->second.end())
                return out;
            std::istringstream ss(kv->second);
            std::string        item;
            while (std::getline(ss, item, ',')) {
                std::string t = trimCopy(item);
                if (!t.empty())
                    out.push_back(std::move(t));
            }
            return out;
        };

        std::vector<std::string> names  = listOf("Directories");
        auto                     scaled = listOf("ScaledDirectories");
        names.insert(names.end(), std::make_move_iterator(scaled.begin()), std::make_move_iterator(scaled.end()));

        std::vector<SIconSubDir> dirs;
        for (const std::string& name : names) {
            const auto secIt = sections.find(name);
            if (secIt == sections.end())
                continue;
            const auto& sec = secIt->second;
            const auto  num = [&](const std::string& key, std::uint32_t fallback) {
                const auto it = sec.find(key);
                if (it == sec.end())
                    return fallback;
                try {
                    return static_cast<std::uint32_t>(std::stoul(it->second));
                } catch (...) { return fallback; }
            };
            const std::uint32_t size   = num("Size", 48);
            const auto          typeIt = sec.find("Type");
            dirs.push_back(SIconSubDir{
                .path      = name,
                .size      = size,
                .minSize   = num("MinSize", size),
                .maxSize   = num("MaxSize", size),
                .threshold = num("Threshold", 2),
                .kind      = typeIt != sec.end() ? typeIt->second : "Threshold",
                .scale     = num("Scale", 1),
            });
        }
        return {std::move(dirs), listOf("Inherits")};
    }

    bool CIconResolver::matchesSize(const SIconSubDir& dir, std::uint32_t size) {
        if (dir.scale != 1)
            return false;
        if (dir.kind == "Fixed")
            return dir.size == size;
        if (dir.kind == "Scalable")
            return dir.minSize <= size && size <= dir.maxSize;
        const std::uint32_t low = dir.size > dir.threshold ? dir.size - dir.threshold : 0;
        return low <= size && size <= dir.size + dir.threshold;
    }

    std::uint32_t CIconResolver::sizeDistance(const SIconSubDir& dir, std::uint32_t size) {
        if (dir.kind == "Scalable") {
            if (size < dir.minSize)
                return dir.minSize - size;
            if (size > dir.maxSize)
                return size - dir.maxSize;
            return 0;
        }
        if (dir.kind == "Threshold") {
            if (size + dir.threshold < dir.size)
                return dir.size - dir.threshold - size;
            if (size > dir.size + dir.threshold)
                return size - dir.size - dir.threshold;
            return 0;
        }
        return dir.size > size ? dir.size - size : size - dir.size;
    }

    std::optional<SIconTheme> CIconResolver::loadTheme(std::string_view name) {
        {
            std::scoped_lock lock(gThemesMutex);
            if (const auto it = gThemesCache.find(std::string(name)); it != gThemesCache.end())
                return it->second;
        }

        SIconTheme      theme;
        bool            parsed = false;
        std::error_code ec;
        for (const auto& base : baseDirs()) {
            const auto root = base / name;
            if (!std::filesystem::is_directory(root, ec) || ec)
                continue;
            theme.roots.push_back(root);
            if (!parsed) {
                if (const auto content = readTextFile(root / "index.theme")) {
                    auto [dirs, inherits] = parseIndex(*content);
                    theme.dirs            = std::move(dirs);
                    theme.inherits        = std::move(inherits);
                    parsed                = true;
                }
            }
        }

        std::optional<SIconTheme> result;
        if (parsed)
            result = std::move(theme);

        std::scoped_lock lock(gThemesMutex);
        gThemesCache[std::string(name)] = result;
        return result;
    }

    std::vector<std::string> CIconResolver::fallbackNames(std::string_view name) {
        std::vector<std::string> out;
        bool                     symbolic = false;
        std::string              current(name);
        if (current.ends_with("-symbolic")) {
            current.resize(current.size() - 9);
            symbolic = true;
        }
        while (true) {
            if (symbolic) {
                out.push_back(current + "-symbolic");
                out.push_back(current);
            } else {
                out.push_back(current);
                out.push_back(current + "-symbolic");
            }
            const std::size_t dash = current.rfind('-');
            if (dash == std::string::npos || dash == 0)
                break;
            current.resize(dash);
        }
        return out;
    }

    std::string CIconResolver::resolve(std::string_view theme, std::string_view name, std::uint32_t size) {
        if (name.empty())
            return {};
        const SIconCacheKey key{std::string(theme), std::string(name), size};
        {
            std::scoped_lock lock(gIconCacheMutex);
            if (const auto it = gIconCacheIndex.find(key); it != gIconCacheIndex.end()) {
                gIconCacheLru.splice(gIconCacheLru.begin(), gIconCacheLru, it->second);
                return it->second->second;
            }
        }

        std::optional<std::filesystem::path> found;
        std::error_code                      ec;
        for (const std::string& candidate : fallbackNames(name)) {
            for (const std::string_view targetTheme : {theme, std::string_view("hicolor")}) {
                std::vector<std::string> visited;
                if (const auto p = lookupChain(targetTheme, candidate, size, 0, visited)) {
                    found = p;
                    break;
                }
            }
            if (found)
                break;
            for (const std::string_view ext : kExtensions) {
                const auto p = std::filesystem::path("/usr/share/pixmaps") / std::format("{}.{}", candidate, ext);
                if (std::filesystem::is_regular_file(p, ec) && !ec) {
                    found = p;
                    break;
                }
            }
            if (found)
                break;
        }

        const std::string url = found ? ("file://" + CTrashService::encodePath(*found)) : std::string{};
        std::scoped_lock  lock(gIconCacheMutex);
        if (const auto it = gIconCacheIndex.find(key); it != gIconCacheIndex.end()) {
            it->second->second = url;
            gIconCacheLru.splice(gIconCacheLru.begin(), gIconCacheLru, it->second);
        } else {
            gIconCacheLru.emplace_front(key, url);
            gIconCacheIndex.emplace(gIconCacheLru.front().first, gIconCacheLru.begin());
            while (gIconCacheLru.size() > kMaxIconCacheEntries) {
                gIconCacheIndex.erase(gIconCacheLru.back().first);
                gIconCacheLru.pop_back();
            }
        }
        return url;
    }

    std::vector<std::pair<std::string, std::string>> CIconResolver::installedThemes() {
        std::unordered_set<std::string>                  seen;
        std::vector<std::pair<std::string, std::string>> out;
        std::error_code                                  ec;
        for (const auto& base : baseDirs()) {
            ec.clear();
            std::filesystem::directory_iterator it(base, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const auto entryPath = it->path();
                it.increment(ec);
                const std::string id    = entryPath.filename().string();
                const auto        index = entryPath / "index.theme";
                std::error_code   regEc;
                if (seen.contains(id) || !std::filesystem::is_regular_file(index, regEc) || regEc)
                    continue;
                seen.insert(id);
                const auto dirs   = iniValue(index, "[Icon Theme]", "Directories");
                const auto hidden = iniValue(index, "[Icon Theme]", "Hidden");
                if (!dirs || (hidden && *hidden == "true"))
                    continue;
                const auto displayName = iniValue(index, "[Icon Theme]", "Name").value_or(id);
                out.emplace_back(id, displayName);
            }
        }
        std::ranges::sort(out, [](const auto& a, const auto& b) { return toLowerCopy(a.second) < toLowerCopy(b.second); });
        return out;
    }

    std::vector<std::string> CIconResolver::themeIconNames(std::string_view theme) {
        const auto loaded = loadTheme(theme);
        if (!loaded)
            return {};
        std::set<std::string> names;
        std::error_code       ec;
        for (const auto& root : loaded->roots) {
            for (const auto& dir : loaded->dirs) {
                ec.clear();
                std::filesystem::directory_iterator it(root / dir.path, ec);
                while (!ec && it != std::filesystem::directory_iterator{}) {
                    const std::string filename = it->path().filename().string();
                    it.increment(ec);
                    const std::size_t dot = filename.rfind('.');
                    if (dot == std::string::npos)
                        continue;
                    const std::string_view stem = std::string_view(filename).substr(0, dot);
                    const std::string_view ext  = std::string_view(filename).substr(dot + 1);
                    if (std::ranges::find(kExtensions, ext) != kExtensions.end() && !stem.ends_with("-symbolic"))
                        names.emplace(stem);
                }
            }
        }
        return {names.begin(), names.end()};
    }

    void CIconResolver::reloadSystemTheme() {
        std::scoped_lock lock(gSystemThemeMutex);
        gSystemTheme.reset();
    }

    std::string CIconResolver::systemTheme() {
        std::scoped_lock lock(gSystemThemeMutex);
        if (gSystemTheme)
            return *gSystemTheme;
        gSystemTheme = detectSystemTheme();
        return *gSystemTheme;
    }

    std::size_t CIconResolver::cacheSize() {
        std::scoped_lock lock(gIconCacheMutex);
        return gIconCacheLru.size();
    }

    void CIconResolver::clearCache() {
        std::scoped_lock lock(gIconCacheMutex);
        gIconCacheIndex.clear();
        gIconCacheLru.clear();
    }

    namespace {

        void removeOwnedCustomIcon(const std::optional<std::string>& old) {
            if (!old.has_value() || !old->starts_with('/'))
                return;
            std::error_code ec;
            const auto      iconsRoot = std::filesystem::canonical(customIconsDir(), ec);
            if (ec)
                return;
            const std::filesystem::path candidate(*old);
            if (!candidate.has_parent_path() || !candidate.has_filename())
                return;
            ec.clear();
            const auto parent = std::filesystem::canonical(candidate.parent_path(), ec);
            if (ec)
                return;
            const auto resolved = parent / candidate.filename();
            auto       ir       = iconsRoot.begin();
            auto       ic       = resolved.begin();
            for (; ir != iconsRoot.end(); ++ir, ++ic) {
                if (ic == resolved.end() || *ic != *ir)
                    return;
            }
            if (ic == resolved.end())
                return;
            std::filesystem::remove(resolved, ec);
        }

    } // namespace

    std::unordered_map<std::string, std::string> CCustomIconStore::snapshot() {
        std::scoped_lock lock(gCustomIconsMutex);
        if (!gCustomIconsCache)
            gCustomIconsCache = loadCustomIcons();
        return *gCustomIconsCache;
    }

    std::optional<std::string> CCustomIconStore::get(std::string_view path) {
        const auto      val = rawCustomIcon(path);
        std::error_code ec;
        if (val && val->starts_with('/') && std::filesystem::is_regular_file(*val, ec) && !ec)
            return val;
        return std::nullopt;
    }

    std::optional<std::string> CCustomIconStore::spec(std::string_view path) {
        const auto val = rawCustomIcon(path);
        if (val && val->starts_with('{'))
            return val;
        return std::nullopt;
    }

    TResult<void> CCustomIconStore::setSpec(std::string_view path, std::string_view specJson) {
        std::error_code ec;
        if (!std::filesystem::exists(path, ec) || ec)
            return std::unexpected(SError::io(std::format("{} does not exist", path)));

        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(specJson.data(), static_cast<qsizetype>(specJson.size())));
        if (!doc.isObject())
            return std::unexpected(SError::invalidArgument("invalid icon"));
        const QJsonObject v    = doc.object();
        const QString     kind = v.value(QStringLiteral("kind")).toString();
        const QString     name = v.value(QStringLiteral("name")).toString();
        if ((kind != QLatin1StringView("glyph") && kind != QLatin1StringView("theme")) || name.isEmpty())
            return std::unexpected(SError::invalidArgument("invalid icon"));

        QJsonObject clean;
        clean.insert(QStringLiteral("kind"), kind);
        clean.insert(QStringLiteral("name"), name);
        clean.insert(QStringLiteral("color"), v.value(QStringLiteral("color")).toString());
        clean.insert(QStringLiteral("weight"), v.value(QStringLiteral("weight")).toString());
        const std::string          cleanStr = QJsonDocument(clean).toJson(QJsonDocument::Compact).toStdString();

        std::optional<std::string> old;
        {
            std::scoped_lock lock(gCustomIconsMutex);
            if (!gCustomIconsCache)
                gCustomIconsCache = loadCustomIcons();
            auto& map = *gCustomIconsCache;
            if (const auto it = map.find(std::string(path)); it != map.end())
                old = it->second;
            map[std::string(path)] = cleanStr;
            saveCustomIcons(map);
        }
        removeOwnedCustomIcon(old);
        gioSetIcon(path, std::nullopt);
        if (kind == QLatin1StringView("theme"))
            gioSetName(path, name.toStdString());
        return {};
    }

    TResult<std::filesystem::path> CCustomIconStore::storeCopy(const std::filesystem::path& dir, std::string_view path, const std::filesystem::path& imagePath) {
        std::error_code ec;
        std::filesystem::create_directories(dir, ec);
        if (ec)
            return std::unexpected(SError::io(ec.message()));

        const std::size_t hash = std::hash<std::string_view>{}(path);
        std::string       ext  = imagePath.extension().string();
        if (!ext.empty() && ext.front() == '.')
            ext.erase(ext.begin());
        ext = ext.empty() ? "png" : toLowerCopy(ext);

        static std::atomic<std::uint64_t> gCounter{0};
        const auto nowNanos = static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::system_clock::now().time_since_epoch()).count());
        const std::uint64_t uniqueStamp = nowNanos + gCounter.fetch_add(1, std::memory_order_relaxed);
        const auto          dest        = dir / std::format("{:016x}-{}.{}", hash, uniqueStamp, ext);
        std::filesystem::copy_file(imagePath, dest, std::filesystem::copy_options::overwrite_existing, ec);
        if (ec)
            return std::unexpected(SError::io(ec.message()));
        return dest;
    }

    TResult<void> CCustomIconStore::set(std::string_view path, const std::filesystem::path& imagePath) {
        std::error_code ec;
        if (!std::filesystem::exists(path, ec) || ec)
            return std::unexpected(SError::io(std::format("{} does not exist", path)));
        if (!std::filesystem::is_regular_file(imagePath, ec) || ec)
            return std::unexpected(SError::io(std::format("{} is not a file", imagePath.string())));

        const auto dest = storeCopy(customIconsDir(), path, imagePath);
        if (!dest)
            return std::unexpected(dest.error());

        std::optional<std::string> old;
        {
            std::scoped_lock lock(gCustomIconsMutex);
            if (!gCustomIconsCache)
                gCustomIconsCache = loadCustomIcons();
            auto& map = *gCustomIconsCache;
            if (const auto it = map.find(std::string(path)); it != map.end())
                old = it->second;
            map[std::string(path)] = dest->string();
            saveCustomIcons(map);
        }
        removeOwnedCustomIcon(old);
        gioSetIcon(path, *dest);
        return {};
    }

    void CCustomIconStore::moved(std::string_view fromPath, std::string_view toPath) {
        std::string icon;
        {
            std::scoped_lock lock(gCustomIconsMutex);
            if (!gCustomIconsCache)
                gCustomIconsCache = loadCustomIcons();
            auto&      map = *gCustomIconsCache;
            const auto it  = map.find(std::string(fromPath));
            if (it == map.end())
                return;
            icon = it->second;
            map.erase(it);
            map[std::string(toPath)] = icon;
            saveCustomIcons(map);
        }
        if (icon.starts_with('/')) {
            gioSetIcon(toPath, std::filesystem::path(icon));
        } else {
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(icon));
            if (doc.isObject() && doc.object().value(QStringLiteral("kind")).toString() == QLatin1StringView("theme"))
                gioSetName(toPath, doc.object().value(QStringLiteral("name")).toString().toStdString());
        }
    }

    void CCustomIconStore::clear(std::string_view path) {
        std::optional<std::string> old;
        {
            std::scoped_lock lock(gCustomIconsMutex);
            if (!gCustomIconsCache)
                gCustomIconsCache = loadCustomIcons();
            auto&      map = *gCustomIconsCache;
            const auto it  = map.find(std::string(path));
            if (it != map.end()) {
                old = it->second;
                map.erase(it);
                saveCustomIcons(map);
            }
        }
        std::error_code ec;
        removeOwnedCustomIcon(old);
        gioSetIcon(path, std::nullopt);
        gioSetName(path, std::nullopt);
    }

} // namespace loaf
