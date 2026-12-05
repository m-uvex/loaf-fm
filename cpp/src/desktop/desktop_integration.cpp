#include "desktop_integration.hpp"

#include "../core/message.hpp"
#include "../core/settings_store.hpp"
#include "../core/util.hpp"
#include "../fs/trash_service.hpp"
#include "icon_resolver.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qprocess.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <ctime>
#include <format>
#include <fstream>
#include <mutex>
#include <set>
#include <sstream>
#include <sys/stat.h>
#include <unordered_map>
#include <unordered_set>

namespace loaf {
    namespace {

        std::string trimCopy(std::string_view input) {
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

        bool eqIgnoreCase(std::string_view a, std::string_view b) {
            if (a.size() != b.size())
                return false;
            for (std::size_t i = 0; i < a.size(); ++i) {
                if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i])))
                    return false;
            }
            return true;
        }

        std::string replaceAll(std::string text, std::string_view from, std::string_view to) {
            if (from.empty())
                return text;
            std::size_t pos = 0;
            while ((pos = text.find(from, pos)) != std::string::npos) {
                text.replace(pos, from.size(), to);
                pos += to.size();
            }
            return text;
        }

        std::optional<std::string> readTextFile(const std::filesystem::path& path) {
            std::ifstream in(path);
            if (!in.is_open())
                return std::nullopt;
            std::ostringstream ss;
            ss << in.rdbuf();
            return ss.str();
        }

        std::vector<std::string> splitLines(std::string_view text) {
            std::vector<std::string> lines;
            std::size_t              start = 0;
            while (start < text.size()) {
                std::size_t end = text.find('\n', start);
                if (end == std::string_view::npos)
                    end = text.size();
                std::string_view line = text.substr(start, end - start);
                if (!line.empty() && line.back() == '\r')
                    line.remove_suffix(1);
                lines.emplace_back(line);
                start = end < text.size() ? end + 1 : end;
            }
            return lines;
        }

        std::vector<std::string> localeChain() {
            std::string raw;
            for (const char* var : {"LC_ALL", "LC_MESSAGES", "LANG"}) {
                if (const char* val = std::getenv(var); val != nullptr && val[0] != '\0') {
                    raw = val;
                    break;
                }
            }
            const std::size_t cut = raw.find_first_of(".@");
            if (cut != std::string::npos)
                raw.resize(cut);
            std::ranges::replace(raw, '-', '_');

            std::vector<std::string> chain;
            if (!raw.empty() && raw != "C" && raw != "POSIX") {
                chain.push_back(raw);
                if (const std::size_t us = raw.find('_'); us != std::string::npos)
                    chain.push_back(raw.substr(0, us));
            }
            return chain;
        }

        std::mutex                              gAppsMutex;
        std::optional<std::vector<SDesktopApp>> gAppsCache;

        void scanAppDir(const std::filesystem::path& dir, const std::string& prefix, std::unordered_set<std::string>& seen, std::vector<SDesktopApp>& out,
                        std::set<std::pair<dev_t, ino_t>>& visitedDirs, int depth) {
            constexpr int kMaxAppDirDepth = 8;
            if (depth > kMaxAppDirDepth)
                return;
            struct stat dirSt{};
            if (::stat(dir.c_str(), &dirSt) != 0 || !S_ISDIR(dirSt.st_mode))
                return;
            if (!visitedDirs.emplace(dirSt.st_dev, dirSt.st_ino).second)
                return;
            std::error_code                     ec;
            std::filesystem::directory_iterator it(dir, ec);
            if (ec)
                return;
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const auto        p     = it->path();
                const std::string fname = p.filename().string();
                std::error_code   dirEc;
                if (std::filesystem::is_directory(p, dirEc) && !dirEc) {
                    scanAppDir(p, prefix + fname + "-", seen, out, visitedDirs, depth + 1);
                    it.increment(ec);
                    continue;
                }
                if (fname.ends_with(".desktop")) {
                    const std::string id = prefix + fname.substr(0, fname.size() - 8);
                    if (seen.insert(id).second) {
                        if (auto app = CDesktopIntegration::parseDesktopFile(p, id))
                            out.push_back(std::move(*app));
                    }
                }
                it.increment(ec);
            }
        }

        std::vector<std::filesystem::path> mimeappsFiles() {
            std::vector<std::string> desktops;
            if (const char* env = std::getenv("XDG_CURRENT_DESKTOP"); env != nullptr) {
                std::istringstream ss(env);
                std::string        item;
                while (std::getline(ss, item, ':')) {
                    if (!item.empty())
                        desktops.push_back(toLowerCopy(item));
                }
            }
            std::vector<std::filesystem::path> dirs;
            dirs.push_back(configHome());
            const char*       cfgDirs    = std::getenv("XDG_CONFIG_DIRS");
            const std::string cfgDirsStr = (cfgDirs != nullptr && cfgDirs[0] != '\0') ? cfgDirs : "/etc/xdg";
            {
                std::istringstream ss(cfgDirsStr);
                std::string        item;
                while (std::getline(ss, item, ':')) {
                    if (!item.empty())
                        dirs.emplace_back(item);
                }
            }
            dirs.push_back(dataHome() / "applications");
            for (const auto& d : dataDirs())
                dirs.push_back(d / "applications");

            std::vector<std::filesystem::path> out;
            for (const auto& d : dirs) {
                for (const auto& de : desktops)
                    out.push_back(d / (de + "-mimeapps.list"));
                out.push_back(d / "mimeapps.list");
            }
            return out;
        }

        std::vector<std::string> groupValues(std::string_view content, std::string_view group, std::string_view mime) {
            bool                     inGroup = false;
            std::vector<std::string> out;
            for (const std::string& rawLine : splitLines(content)) {
                const std::string line = trimCopy(rawLine);
                if (line.starts_with('[')) {
                    inGroup = line == group;
                    continue;
                }
                if (!inGroup)
                    continue;
                const std::size_t eq = line.find('=');
                if (eq == std::string::npos)
                    continue;
                if (!eqIgnoreCase(trimCopy(std::string_view(line).substr(0, eq)), mime))
                    continue;
                std::istringstream ss(line.substr(eq + 1));
                std::string        item;
                while (std::getline(ss, item, ';')) {
                    std::string t = trimCopy(item);
                    if (!t.empty())
                        out.push_back(std::move(t));
                }
            }
            return out;
        }

        std::pair<std::vector<std::string>, bool> tokenizeCore(std::string_view input) {
            std::vector<std::string> tokens;
            std::string              current;
            std::optional<char>      quote;
            bool                     escaped  = false;
            bool                     hasToken = false;
            bool                     valid    = true;

            for (const char ch : input) {
                if (escaped) {
                    current.push_back(ch);
                    escaped = false;
                    continue;
                }
                if (ch == '\\' && quote != '\'') {
                    escaped = true;
                } else if ((ch == '"' || ch == '\'') && !quote) {
                    quote    = ch;
                    hasToken = true;
                } else if (quote && ch == *quote) {
                    quote.reset();
                } else if (std::isspace(static_cast<unsigned char>(ch)) != 0 && !quote) {
                    if (hasToken || !current.empty()) {
                        tokens.push_back(std::move(current));
                        current.clear();
                        hasToken = false;
                    }
                } else {
                    current.push_back(ch);
                }
            }
            if (escaped || quote)
                valid = false;
            if (hasToken || !current.empty())
                tokens.push_back(std::move(current));
            return {std::move(tokens), valid};
        }

        struct STerminalSpec {
            std::string_view                bin;
            std::vector<std::string>        execFlag;
            std::optional<SWorkdirStrategy> workdirStrategy;
        };

        const std::vector<STerminalSpec>& builtinTerminalSpecs() {
            static const std::vector<STerminalSpec> specs = {
                {"xdg-terminal-exec", {}, SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--dir="}},
                {"kgx", {"--"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--working-directory="}},
                {"gnome-terminal", {"--"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--working-directory="}},
                {"konsole", {"-e"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagSep, "--workdir"}},
                {"kitty", {}, SWorkdirStrategy{EWorkdirStrategyKind::FlagSep, "-d"}},
                {"alacritty", {"-e"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagSep, "--working-directory"}},
                {"foot", {}, SWorkdirStrategy{EWorkdirStrategyKind::FlagSep, "-D"}},
                {"wezterm", {"start", "--"}, SWorkdirStrategy{EWorkdirStrategyKind::WeztermStart, ""}},
                {"ghostty", {"-e"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--working-directory="}},
                {"xfce4-terminal", {"-x"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--working-directory="}},
                {"tilix", {"-e"}, SWorkdirStrategy{EWorkdirStrategyKind::FlagSep, "-w"}},
                {"xterm", {"-e"}, std::nullopt},
            };
            return specs;
        }

        std::string_view terminalDisplayName(std::string_view bin) {
            if (bin == "xdg-terminal-exec")
                return "System terminal launcher";
            if (bin == "kgx")
                return "GNOME Console";
            if (bin == "gnome-terminal")
                return "GNOME Terminal";
            if (bin == "konsole")
                return "Konsole";
            if (bin == "kitty")
                return "Kitty";
            if (bin == "alacritty")
                return "Alacritty";
            if (bin == "foot")
                return "Foot";
            if (bin == "wezterm")
                return "WezTerm";
            if (bin == "ghostty")
                return "Ghostty";
            if (bin == "xfce4-terminal")
                return "Xfce Terminal";
            if (bin == "tilix")
                return "Tilix";
            if (bin == "xterm")
                return "XTerm";
            return bin;
        }

        std::optional<SResolvedTerminal> parseTerminalCandidate(std::string_view cmdStr, const CDesktopIntegration::WhichFn& whichFn) {
            const auto tokens = CDesktopIntegration::tokenizeStrict(cmdStr);
            if (!tokens || tokens->empty())
                return std::nullopt;
            const auto p = whichFn((*tokens)[0]);
            if (!p)
                return std::nullopt;
            const std::string baseName = p->filename().string();
            const auto&       specs    = builtinTerminalSpecs();
            const auto        specIt   = std::ranges::find_if(specs, [&](const STerminalSpec& s) { return s.bin == baseName; });

            SResolvedTerminal resolved;
            resolved.bin = *p;
            resolved.args.assign(tokens->begin() + 1, tokens->end());
            if (specIt != specs.end()) {
                resolved.execFlag        = specIt->execFlag;
                resolved.workdirStrategy = specIt->workdirStrategy;
            } else {
                resolved.execFlag = {"-e"};
            }
            return resolved;
        }

        std::optional<std::string> readIniRawValue(const std::filesystem::path& path, std::string_view group, std::string_view key) {
            const auto content = readTextFile(path);
            if (!content)
                return std::nullopt;
            bool inGroup = group.empty();
            for (const std::string& rawLine : splitLines(*content)) {
                const std::string line = trimCopy(rawLine);
                if (line.starts_with('[') && line.ends_with(']') && line.size() >= 2) {
                    inGroup = std::string_view(line).substr(1, line.size() - 2) == group;
                    continue;
                }
                if (!inGroup)
                    continue;
                const std::size_t eq = line.find('=');
                if (eq == std::string::npos)
                    continue;
                if (trimCopy(std::string_view(line).substr(0, eq)) == key) {
                    const std::string val = trimCopy(std::string_view(line).substr(eq + 1));
                    if (!val.empty())
                        return val;
                }
            }
            return std::nullopt;
        }

        std::optional<SResolvedTerminal> resolveDesktopTerminalWith(std::string_view desktop, const CDesktopIntegration::WhichFn& whichFn, const std::filesystem::path& cfgDir) {
            const auto kde = [&]() -> std::optional<SResolvedTerminal> {
                const auto val = readIniRawValue(cfgDir / "kdeglobals", "General", "TerminalApplication");
                if (!val)
                    return std::nullopt;
                return parseTerminalCandidate(*val, whichFn);
            };
            const auto gsettings = [&]() -> std::optional<SResolvedTerminal> {
                const auto bin = whichFn("gsettings");
                if (!bin)
                    return std::nullopt;
                const auto res = runCapture(QString::fromStdString(bin->string()),
                                            {QStringLiteral("get"), QStringLiteral("org.gnome.desktop.default-applications.terminal"), QStringLiteral("exec")});
                if (!res.ok)
                    return std::nullopt;
                std::string exec = trimCopy(res.stdoutText);
                while (!exec.empty() && exec.front() == '\'')
                    exec.erase(exec.begin());
                while (!exec.empty() && exec.back() == '\'')
                    exec.pop_back();
                exec = trimCopy(exec);
                if (exec.empty())
                    return std::nullopt;
                return parseTerminalCandidate(exec, whichFn);
            };
            const auto xfce = [&]() -> std::optional<SResolvedTerminal> {
                const auto val = readIniRawValue(cfgDir / "xfce4/helpers.rc", "", "TerminalEmulator");
                if (!val)
                    return std::nullopt;
                return parseTerminalCandidate(*val, whichFn);
            };

            std::string desk(desktop);
            for (char& c : desk)
                c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));

            if (desk.find("GNOME") != std::string::npos) {
                if (auto r = gsettings())
                    return r;
                if (auto r = kde())
                    return r;
                return xfce();
            }
            if (desk.find("XFCE") != std::string::npos) {
                if (auto r = xfce())
                    return r;
                if (auto r = kde())
                    return r;
                return gsettings();
            }
            if (auto r = kde())
                return r;
            if (auto r = gsettings())
                return r;
            return xfce();
        }

        std::optional<std::string_view> xmlAttr(std::string_view tag, std::string_view name) {
            const std::string key = std::format(" {}=\"", name);
            const std::size_t pos = tag.find(key);
            if (pos == std::string_view::npos)
                return std::nullopt;
            const std::size_t start = pos + key.size();
            const std::size_t end   = tag.find('"', start);
            if (end == std::string_view::npos)
                return std::nullopt;
            return tag.substr(start, end - start);
        }

        std::string xmlUnescape(std::string_view input) {
            std::string s(input);
            s = replaceAll(std::move(s), "&lt;", "<");
            s = replaceAll(std::move(s), "&gt;", ">");
            s = replaceAll(std::move(s), "&quot;", "\"");
            s = replaceAll(std::move(s), "&apos;", "'");
            s = replaceAll(std::move(s), "&amp;", "&");
            return s;
        }

        std::string xmlEscape(std::string_view input) {
            std::string s(input);
            s = replaceAll(std::move(s), "&", "&amp;");
            s = replaceAll(std::move(s), "<", "&lt;");
            s = replaceAll(std::move(s), ">", "&gt;");
            s = replaceAll(std::move(s), "\"", "&quot;");
            return s;
        }

        std::string isoUtcNow() {
            const std::time_t now = std::time(nullptr);
            std::tm           tm{};
            gmtime_r(&now, &tm);
            return std::format("{:04d}-{:02d}-{:02d}T{:02d}:{:02d}:{:02d}Z", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec);
        }

        std::vector<SMenuFile> buildMenuTree(const std::filesystem::path& dir, const std::function<bool(const std::filesystem::path&)>& want, std::size_t depth) {
            std::vector<SMenuFile>              out;
            std::error_code                     ec;
            std::filesystem::directory_iterator it(dir, ec);
            if (ec)
                return out;
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const auto        p    = it->path();
                const std::string name = p.filename().string();
                it.increment(ec);
                if (name.starts_with('.'))
                    continue;
                std::error_code dirEc;
                if (std::filesystem::is_directory(p, dirEc) && !dirEc) {
                    if (depth < 3) {
                        auto children = buildMenuTree(p, want, depth + 1);
                        if (!children.empty())
                            out.push_back(SMenuFile{name, p.string(), std::move(children)});
                    }
                } else if (want(p)) {
                    out.push_back(SMenuFile{name, p.string(), {}});
                }
            }
            std::ranges::sort(out, [](const SMenuFile& a, const SMenuFile& b) { return toLowerCopy(a.name) < toLowerCopy(b.name); });
            return out;
        }

        std::filesystem::path starredFile() {
            return configHome() / "loaf/starred.json";
        }

    } // namespace

    std::pair<std::filesystem::path, std::vector<std::string>> SResolvedTerminal::forCommand() const {
        std::vector<std::string> fullArgs = args;
        for (const std::string& flag : execFlag) {
            if (flag == "start" && std::ranges::find(fullArgs, std::string_view("start")) != fullArgs.end())
                continue;
            fullArgs.push_back(flag);
        }
        return {bin, std::move(fullArgs)};
    }

    std::pair<std::filesystem::path, std::vector<std::string>> SResolvedTerminal::forOpenIn(const std::filesystem::path& dir) const {
        std::vector<std::string> fullArgs = args;
        const std::string        dirStr   = dir.string();
        if (workdirStrategy) {
            switch (workdirStrategy->kind) {
                case EWorkdirStrategyKind::FlagSep:
                    fullArgs.push_back(workdirStrategy->flag);
                    fullArgs.push_back(dirStr);
                    break;
                case EWorkdirStrategyKind::FlagJoin: fullArgs.push_back(workdirStrategy->flag + dirStr); break;
                case EWorkdirStrategyKind::WeztermStart:
                    if (std::ranges::find(fullArgs, std::string_view("start")) == fullArgs.end())
                        fullArgs.emplace_back("start");
                    fullArgs.emplace_back("--cwd");
                    fullArgs.push_back(dirStr);
                    break;
            }
        }
        return {bin, std::move(fullArgs)};
    }

    std::optional<std::filesystem::path> SBookmark::path() const {
        if (!uri.starts_with("file://"))
            return std::nullopt;
        return CTrashService::decodePath(std::string_view(uri).substr(7));
    }

    std::string SBookmark::displayName() const {
        if (!label.empty())
            return label;
        if (const auto p = path()) {
            const std::string fname = p->filename().string();
            if (!fname.empty())
                return fname;
        }
        return uri;
    }

    std::vector<std::filesystem::path> CDesktopIntegration::appDirs() {
        std::vector<std::filesystem::path> candidates;
        candidates.push_back(dataHome() / "applications");
        candidates.push_back(dataHome() / "flatpak/exports/share/applications");
        for (const auto& d : dataDirs())
            candidates.push_back(d / "applications");

        std::unordered_set<std::string>    seen;
        std::vector<std::filesystem::path> out;
        std::error_code                    ec;
        for (auto& d : candidates) {
            if (std::filesystem::is_directory(d, ec) && !ec && seen.insert(d.string()).second)
                out.push_back(std::move(d));
        }
        return out;
    }

    std::optional<SDesktopApp> CDesktopIntegration::parseDesktopFile(const std::filesystem::path& path, std::string_view id) {
        const auto content = readTextFile(path);
        if (!content)
            return std::nullopt;

        bool                                         inGroup = false;
        std::unordered_map<std::string, std::string> kv;
        for (const std::string& rawLine : splitLines(*content)) {
            const std::string line = trimCopy(rawLine);
            if (line.empty() || line.starts_with('#'))
                continue;
            if (line.starts_with('[')) {
                inGroup = line == "[Desktop Entry]";
                continue;
            }
            if (!inGroup)
                continue;
            const std::size_t eq = line.find('=');
            if (eq != std::string::npos) {
                kv.try_emplace(trimCopy(std::string_view(line).substr(0, eq)), trimCopy(std::string_view(line).substr(eq + 1)));
            }
        }

        const auto get = [&](const std::string& k) -> std::string {
            const auto it = kv.find(k);
            return it != kv.end() ? it->second : std::string{};
        };
        const auto isTrue = [&](const std::string& k) { return eqIgnoreCase(get(k), "true"); };

        if (get("Type") != "Application" || isTrue("Hidden"))
            return std::nullopt;
        const std::string exec = get("Exec");
        if (exec.empty())
            return std::nullopt;

        const std::string tryExec = get("TryExec");
        if (!tryExec.empty()) {
            std::error_code ec;
            const bool      ok = tryExec.starts_with('/') ? (std::filesystem::exists(tryExec, ec) && !ec) : which(tryExec).has_value();
            if (!ok)
                return std::nullopt;
        }

        std::string name;
        for (const std::string& code : localeChain()) {
            if (const auto it = kv.find(std::format("Name[{}]", code)); it != kv.end()) {
                name = it->second;
                break;
            }
        }
        if (name.empty())
            name = get("Name");
        if (name.empty())
            return std::nullopt;

        std::vector<std::string> mimes;
        {
            std::istringstream ss(get("MimeType"));
            std::string        item;
            while (std::getline(ss, item, ';')) {
                std::string t = trimCopy(item);
                if (!t.empty())
                    mimes.push_back(std::move(t));
            }
        }

        return SDesktopApp{
            .id        = std::string(id),
            .name      = std::move(name),
            .exec      = exec,
            .icon      = get("Icon"),
            .mimes     = std::move(mimes),
            .terminal  = isTrue("Terminal"),
            .noDisplay = isTrue("NoDisplay"),
            .path      = path,
        };
    }

    std::vector<SDesktopApp> CDesktopIntegration::allApps() {
        std::scoped_lock lock(gAppsMutex);
        if (gAppsCache)
            return *gAppsCache;
        std::unordered_set<std::string>   seen;
        std::vector<SDesktopApp>          apps;
        std::set<std::pair<dev_t, ino_t>> visitedDirs;
        for (const auto& dir : appDirs())
            scanAppDir(dir, "", seen, apps, visitedDirs, 0);
        std::ranges::sort(apps, [](const SDesktopApp& a, const SDesktopApp& b) { return toLowerCopy(a.name) < toLowerCopy(b.name); });
        gAppsCache = apps;
        return apps;
    }

    void CDesktopIntegration::invalidateApps() {
        std::scoped_lock lock(gAppsMutex);
        gAppsCache.reset();
    }

    std::optional<SDesktopApp> CDesktopIntegration::findApp(std::string_view id) {
        if (id.ends_with(".desktop"))
            id.remove_suffix(8);
        for (const auto& app : allApps()) {
            if (app.id == id)
                return app;
        }
        return std::nullopt;
    }

    bool CDesktopIntegration::mimeCovers(std::string_view declared, std::string_view mime) {
        const std::string d = toLowerCopy(trimCopy(declared));
        const std::string m = toLowerCopy(trimCopy(mime));
        if (d.empty() || m.empty())
            return false;
        if (d == m || d == "*/*" || d == "all/all")
            return true;
        if (d.ends_with("/*")) {
            const std::string_view prefix = std::string_view(d).substr(0, d.size() - 2);
            const std::size_t      slash  = m.find('/');
            return slash != std::string::npos && std::string_view(m).substr(0, slash) == prefix;
        }
        static constexpr std::array<std::pair<std::string_view, std::string_view>, 7> kAliases = {{
            {"image/jpg", "image/jpeg"},
            {"image/pjpeg", "image/jpeg"},
            {"application/x-zip-compressed", "application/zip"},
            {"application/x-7z-compressed", "application/x-7z"},
            {"text/xml", "application/xml"},
            {"text/markdown", "text/x-markdown"},
            {"application/x-pdf", "application/pdf"},
        }};
        return std::ranges::any_of(kAliases, [&](const auto& pair) { return (d == pair.first && m == pair.second) || (d == pair.second && m == pair.first); });
    }

    std::optional<SDesktopApp> CDesktopIntegration::defaultFor(std::string_view mime) {
        return defaultForIn(allApps(), mime);
    }

    std::optional<SDesktopApp> CDesktopIntegration::defaultForIn(const std::vector<SDesktopApp>& apps, std::string_view mime) {
        if (mime.empty())
            return std::nullopt;
        const auto installed = [&](std::string_view id) -> std::optional<SDesktopApp> {
            if (id.ends_with(".desktop"))
                id.remove_suffix(8);
            for (const auto& app : apps) {
                if (app.id == id)
                    return app;
            }
            return std::nullopt;
        };

        std::unordered_set<std::string> removed;
        std::vector<std::string>        files;
        for (const auto& p : mimeappsFiles()) {
            if (auto c = readTextFile(p))
                files.push_back(std::move(*c));
        }

        for (const std::string& content : files) {
            for (std::string r : groupValues(content, "[Removed Associations]", mime)) {
                if (r.ends_with(".desktop"))
                    r.resize(r.size() - 8);
                removed.insert(std::move(r));
            }
            for (const std::string& id : groupValues(content, "[Default Applications]", mime)) {
                if (auto app = installed(id))
                    return app;
            }
        }
        for (const std::string& content : files) {
            for (const std::string& id : groupValues(content, "[Added Associations]", mime)) {
                std::string stripped = id;
                if (stripped.ends_with(".desktop"))
                    stripped.resize(stripped.size() - 8);
                if (removed.contains(stripped))
                    continue;
                if (auto app = installed(id))
                    return app;
            }
        }
        for (const auto& app : apps) {
            if (removed.contains(app.id))
                continue;
            if (std::ranges::any_of(app.mimes, [&](const std::string& m) { return mimeCovers(m, mime); }))
                return app;
        }
        return std::nullopt;
    }

    std::vector<SDesktopApp> CDesktopIntegration::appsForMime(std::string_view mime) {
        const auto               apps = allApps();
        std::vector<SDesktopApp> list;
        for (const auto& app : apps) {
            if (std::ranges::any_of(app.mimes, [&](const std::string& m) { return mimeCovers(m, mime); }))
                list.push_back(app);
        }
        if (const auto def = defaultForIn(apps, mime)) {
            const auto it = std::ranges::find_if(list, [&](const SDesktopApp& a) { return a.id == def->id; });
            if (it != list.end() && it != list.begin())
                std::rotate(list.begin(), it, it + 1);
        }
        return list;
    }

    TResult<void> CDesktopIntegration::setDefaultApp(std::string_view mime, std::string_view id) {
        const std::string desktop  = id.ends_with(".desktop") ? std::string(id) : std::format("{}.desktop", id);
        const auto        path     = configHome() / "mimeapps.list";
        const std::string existing = readTextFile(path).value_or("");
        const std::string updated  = setDefaultIn(existing, mime, desktop);
        if (auto res = writeAtomic(path, updated); !res)
            return std::unexpected(res.error());
        invalidateApps();
        return {};
    }

    std::optional<std::string> CDesktopIntegration::userDefaultApp(std::string_view mime) {
        const auto content = readTextFile(configHome() / "mimeapps.list");
        if (!content)
            return std::nullopt;
        const auto vals = groupValues(*content, "[Default Applications]", mime);
        if (vals.empty())
            return std::nullopt;
        std::string id = vals.front();
        if (id.ends_with(".desktop"))
            id.resize(id.size() - 8);
        return id;
    }

    TResult<void> CDesktopIntegration::clearDefaultApp(std::string_view mime) {
        const auto path     = configHome() / "mimeapps.list";
        const auto existing = readTextFile(path);
        if (!existing)
            return {};
        const std::string updated = clearDefaultIn(*existing, mime);
        if (updated != *existing) {
            if (auto res = writeAtomic(path, updated); !res)
                return std::unexpected(res.error());
            invalidateApps();
        }
        return {};
    }

    std::string CDesktopIntegration::clearDefaultIn(std::string_view existing, std::string_view mime) {
        bool                     inGroup = false;
        std::vector<std::string> kept;
        for (const std::string& line : splitLines(existing)) {
            const std::string t = trimCopy(line);
            if (t.starts_with('[')) {
                inGroup = t == "[Default Applications]";
                kept.push_back(line);
                continue;
            }
            const std::size_t eq    = t.find('=');
            const bool        match = inGroup && eq != std::string::npos && eqIgnoreCase(trimCopy(std::string_view(t).substr(0, eq)), mime);
            if (!match)
                kept.push_back(line);
        }
        std::string out;
        for (std::size_t i = 0; i < kept.size(); ++i) {
            if (i > 0)
                out.push_back('\n');
            out += kept[i];
        }
        out.push_back('\n');
        return out;
    }

    std::string CDesktopIntegration::setDefaultIn(std::string_view existing, std::string_view mime, std::string_view desktop) {
        std::vector<std::string>   lines    = splitLines(existing);
        const std::string          entry    = std::format("{}={}", mime, desktop);
        bool                       inGroup  = false;
        bool                       replaced = false;
        std::optional<std::size_t> groupEnd;
        std::size_t                i = 0;
        while (i < lines.size()) {
            const std::string t = trimCopy(lines[i]);
            if (t.starts_with('[')) {
                if (inGroup && !groupEnd)
                    groupEnd = i;
                inGroup = t == "[Default Applications]";
                ++i;
                continue;
            }
            if (inGroup) {
                const std::size_t eq = t.find('=');
                if (eq != std::string::npos && eqIgnoreCase(trimCopy(std::string_view(t).substr(0, eq)), mime)) {
                    if (replaced) {
                        lines.erase(lines.begin() + static_cast<std::ptrdiff_t>(i));
                        continue;
                    }
                    lines[i] = entry;
                    replaced = true;
                }
            }
            ++i;
        }

        if (!replaced) {
            const bool hasGroup = std::ranges::any_of(lines, [](const std::string& l) { return trimCopy(l) == "[Default Applications]"; });
            if (hasGroup) {
                std::size_t at = groupEnd.value_or(lines.size());
                while (at > 0 && trimCopy(lines[at - 1]).empty())
                    --at;
                lines.insert(lines.begin() + static_cast<std::ptrdiff_t>(at), entry);
            } else {
                if (!lines.empty() && !trimCopy(lines.back()).empty())
                    lines.emplace_back();
                lines.emplace_back("[Default Applications]");
                lines.push_back(entry);
            }
        }

        std::string out;
        for (std::size_t idx = 0; idx < lines.size(); ++idx) {
            if (idx > 0)
                out.push_back('\n');
            out += lines[idx];
        }
        out.push_back('\n');
        return out;
    }

    std::vector<std::string> CDesktopIntegration::expandExec(const SDesktopApp& app, const std::vector<std::filesystem::path>& files) {
        std::string cleaned             = replaceAll(app.exec, "@@u", "");
        cleaned                         = replaceAll(std::move(cleaned), "@@", "");
        const auto               tokens = tokenize(cleaned);
        std::vector<std::string> out;
        const auto               toUri = [](const std::filesystem::path& p) { return "file://" + CTrashService::encodePath(p); };

        for (const std::string& tok : tokens) {
            if (tok == "%f") {
                if (!files.empty())
                    out.push_back(files.front().string());
            } else if (tok == "%F") {
                for (const auto& f : files)
                    out.push_back(f.string());
            } else if (tok == "%u") {
                if (!files.empty())
                    out.push_back(toUri(files.front()));
            } else if (tok == "%U") {
                for (const auto& f : files)
                    out.push_back(toUri(f));
            } else if (tok == "%i") {
                if (!app.icon.empty()) {
                    out.emplace_back("--icon");
                    out.push_back(app.icon);
                }
            } else if (tok == "%c") {
                out.push_back(app.name);
            } else if (tok == "%k") {
                out.push_back(app.path.string());
            } else if (tok == "%d" || tok == "%D" || tok == "%n" || tok == "%N" || tok == "%v" || tok == "%m") {
                continue;
            } else {
                std::string t = tok;
                if (t.find("%f") != std::string::npos)
                    t = replaceAll(std::move(t), "%f", files.empty() ? std::string_view{} : std::string_view(files.front().string()));
                if (t.find("%u") != std::string::npos)
                    t = replaceAll(std::move(t), "%u", files.empty() ? std::string{} : toUri(files.front()));
                t = replaceAll(std::move(t), "%%", "%");
                if (!t.empty())
                    out.push_back(std::move(t));
            }
        }
        return out;
    }

    std::vector<std::string> CDesktopIntegration::tokenize(std::string_view input) {
        return tokenizeCore(input).first;
    }

    std::optional<std::vector<std::string>> CDesktopIntegration::tokenizeStrict(std::string_view input) {
        auto [tokens, valid] = tokenizeCore(input);
        if (valid && !tokens.empty())
            return std::move(tokens);
        return std::nullopt;
    }

    std::string CDesktopIntegration::availableTerminalOptionsJson(std::string_view themeName) {
        const auto installed = allApps();
        QJsonArray options;
        for (const auto& spec : builtinTerminalSpecs()) {
            if (!which(spec.bin))
                continue;
            std::string iconName = "utilities-terminal";
            for (const auto& app : installed) {
                const auto toks = tokenize(app.exec);
                if (!toks.empty() && std::filesystem::path(toks.front()).filename().string() == spec.bin && !app.icon.empty()) {
                    iconName = app.icon;
                    break;
                }
            }
            QJsonObject obj;
            obj.insert(QStringLiteral("value"), QString::fromUtf8(spec.bin.data(), static_cast<qsizetype>(spec.bin.size())));
            const auto label = terminalDisplayName(spec.bin);
            obj.insert(QStringLiteral("label"), QString::fromUtf8(label.data(), static_cast<qsizetype>(label.size())));
            obj.insert(QStringLiteral("iconUrl"), QString::fromStdString(CIconResolver::resolve(themeName, iconName, 48)));
            obj.insert(QStringLiteral("icon"), QStringLiteral("terminal"));
            options.append(obj);
        }
        return QJsonDocument(options).toJson(QJsonDocument::Compact).toStdString();
    }

    std::optional<SResolvedTerminal> CDesktopIntegration::resolveTerminalWith(std::optional<std::string_view> envTerm, std::string_view desktop, const WhichFn& whichFn,
                                                                              const std::filesystem::path& cfgDir) {
        return resolveTerminalWithPreference(std::nullopt, envTerm, desktop, whichFn, cfgDir);
    }

    std::optional<SResolvedTerminal> CDesktopIntegration::resolveTerminalWithPreference(std::optional<std::string_view> preferredTerminal, std::optional<std::string_view> envTerm,
                                                                                        std::string_view desktop, const WhichFn& whichFn, const std::filesystem::path& cfgDir) {
        if (preferredTerminal && !trimCopy(*preferredTerminal).empty())
            return parseTerminalCandidate(*preferredTerminal, whichFn);
        if (envTerm) {
            if (auto r = parseTerminalCandidate(*envTerm, whichFn))
                return r;
        }
        if (const auto p = whichFn("xdg-terminal-exec")) {
            return SResolvedTerminal{
                .bin             = *p,
                .args            = {},
                .execFlag        = {},
                .workdirStrategy = SWorkdirStrategy{EWorkdirStrategyKind::FlagJoin, "--dir="},
            };
        }
        if (auto r = resolveDesktopTerminalWith(desktop, whichFn, cfgDir))
            return r;
        for (const auto& spec : builtinTerminalSpecs()) {
            if (const auto p = whichFn(spec.bin)) {
                return SResolvedTerminal{
                    .bin             = *p,
                    .args            = {},
                    .execFlag        = spec.execFlag,
                    .workdirStrategy = spec.workdirStrategy,
                };
            }
        }
        return std::nullopt;
    }

    std::optional<std::pair<std::filesystem::path, std::vector<std::string>>> CDesktopIntegration::terminalCommand() {
        std::optional<std::string> envTerm;
        if (const char* env = std::getenv("TERMINAL"); env != nullptr)
            envTerm = env;
        const char*       desk    = std::getenv("XDG_CURRENT_DESKTOP");
        const std::string desktop = desk != nullptr ? desk : "";
        const auto        res =
            resolveTerminalWith(envTerm ? std::optional<std::string_view>(*envTerm) : std::nullopt, desktop, [](std::string_view name) { return which(name); }, configHome());
        if (!res)
            return std::nullopt;
        return res->forCommand();
    }

    TResult<void> CDesktopIntegration::openTerminalIn(const std::filesystem::path& dir) {
        std::error_code ec;
        if (!std::filesystem::is_directory(dir, ec) || ec)
            return std::unexpected(SError::notFound(SMessage::key(EMessageKey::NotifyNoTerminal).toJsonString()));

        const auto                 preferred = CSettingsStore::get("preferredTerminal");
        std::optional<std::string> envTerm;
        if (const char* env = std::getenv("TERMINAL"); env != nullptr)
            envTerm = env;
        const char*       desk    = std::getenv("XDG_CURRENT_DESKTOP");
        const std::string desktop = desk != nullptr ? desk : "";

        const auto        res = resolveTerminalWithPreference(
            preferred ? std::optional<std::string_view>(*preferred) : std::nullopt, envTerm ? std::optional<std::string_view>(*envTerm) : std::nullopt, desktop,
            [](std::string_view name) { return which(name); }, configHome());
        if (!res)
            return std::unexpected(SError::notFound(SMessage::key(EMessageKey::NotifyNoTerminal).toJsonString()));

        const auto [bin, args] = res->forOpenIn(dir);
        QStringList qArgs;
        for (const auto& a : args)
            qArgs << QString::fromStdString(a);
        if (!spawnDetached(QString::fromStdString(bin.string()), qArgs, QString::fromStdString(dir.string())))
            return std::unexpected(SError::io("failed to spawn terminal"));
        return {};
    }

    TResult<void> CDesktopIntegration::launchApp(const SDesktopApp& app, const std::vector<std::filesystem::path>& files) {
        auto argv = expandExec(app, files);
        if (argv.empty())
            return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::NotifyEmptyExec).toJsonString()));
        if (app.terminal) {
            if (const auto term = terminalCommand()) {
                std::vector<std::string> full;
                full.push_back(term->first.string());
                full.insert(full.end(), term->second.begin(), term->second.end());
                full.insert(full.end(), std::make_move_iterator(argv.begin()), std::make_move_iterator(argv.end()));
                argv = std::move(full);
            }
        }
        QString         cwd;
        std::error_code ec;
        if (!files.empty()) {
            const auto parent = files.front().parent_path();
            if (!parent.empty() && std::filesystem::is_directory(parent, ec) && !ec)
                cwd = QString::fromStdString(parent.string());
        }
        QStringList qArgs;
        for (std::size_t i = 1; i < argv.size(); ++i)
            qArgs << QString::fromStdString(argv[i]);
        if (!spawnDetached(QString::fromStdString(argv.front()), qArgs, cwd))
            return std::unexpected(SError::io("failed to launch app"));
        return {};
    }

    bool CDesktopIntegration::usesShellSyntax(std::string_view command) {
        return command.find_first_of("|&;><`$(){}*?\n") != std::string_view::npos;
    }

    std::string CDesktopIntegration::commandScript(std::string_view command) {
        static constexpr std::array<std::string_view, 4> kPlaceholders = {"%f", "%F", "%u", "%U"};
        std::string                                      out(command);
        bool                                             replaced = false;
        for (const std::string_view ph : kPlaceholders) {
            if (out.find(ph) != std::string::npos) {
                out      = replaceAll(std::move(out), std::format("\"{}\"", ph), "\"$1\"");
                out      = replaceAll(std::move(out), std::format("'{}'", ph), "\"$1\"");
                out      = replaceAll(std::move(out), ph, "\"$1\"");
                replaced = true;
            }
        }
        if (!replaced && !usesShellSyntax(out))
            out += " \"$1\"";
        return out;
    }

    std::vector<std::pair<std::string, std::filesystem::path>> CDesktopIntegration::parseUserDirs(std::string_view content, const std::filesystem::path& home) {
        std::vector<std::pair<std::string, std::filesystem::path>> out;
        for (const std::string& rawLine : splitLines(content)) {
            const std::string line = trimCopy(rawLine);
            if (line.starts_with('#'))
                continue;
            const std::size_t eq = line.find('=');
            if (eq == std::string::npos)
                continue;
            std::string key = trimCopy(std::string_view(line).substr(0, eq));
            if (!key.starts_with("XDG_") || !key.ends_with("_DIR") || key.size() <= 8)
                continue;
            key             = key.substr(4, key.size() - 8);
            std::string val = trimCopy(std::string_view(line).substr(eq + 1));
            while (!val.empty() && val.front() == '"')
                val.erase(val.begin());
            while (!val.empty() && val.back() == '"')
                val.pop_back();

            std::filesystem::path path;
            if (val.starts_with("$HOME")) {
                std::string rest = val.substr(5);
                while (!rest.empty() && rest.front() == '/')
                    rest.erase(rest.begin());
                path = rest.empty() ? home : (home / rest);
            } else if (val.starts_with('/')) {
                path = val;
            } else {
                continue;
            }
            if (path == home)
                continue;
            out.emplace_back(std::move(key), std::move(path));
        }
        return out;
    }

    std::vector<std::pair<std::string, std::filesystem::path>> CDesktopIntegration::userDirs() {
        const auto                                                                    home      = homeDir();
        const std::string                                                             content   = readTextFile(configHome() / "user-dirs.dirs").value_or("");
        auto                                                                          dirs      = parseUserDirs(content, home);
        static constexpr std::array<std::pair<std::string_view, std::string_view>, 8> kDefaults = {{
            {"DESKTOP", "Desktop"},
            {"DOWNLOAD", "Downloads"},
            {"TEMPLATES", "Templates"},
            {"PUBLICSHARE", "Public"},
            {"DOCUMENTS", "Documents"},
            {"MUSIC", "Music"},
            {"PICTURES", "Pictures"},
            {"VIDEOS", "Videos"},
        }};
        for (const auto& [key, name] : kDefaults) {
            if (std::ranges::none_of(dirs, [&](const auto& pair) { return pair.first == key; }))
                dirs.emplace_back(std::string(key), home / name);
        }
        return dirs;
    }

    std::optional<std::filesystem::path> CDesktopIntegration::userDir(std::string_view key) {
        for (const auto& [k, p] : userDirs()) {
            if (k == key)
                return p;
        }
        return std::nullopt;
    }

    std::vector<SPlace> CDesktopIntegration::defaultPlaces() {
        const auto          home = homeDir();
        std::vector<SPlace> out;
        out.push_back(SPlace{
            .id         = "home",
            .name       = SMessage::key(EMessageKey::PlaceHome).toJsonString(),
            .path       = home.string(),
            .icon       = "house",
            .systemIcon = "user-home",
            .kind       = "place",
        });

        const auto                                                                                       dirs      = userDirs();
        static constexpr std::array<std::tuple<std::string_view, std::string_view, std::string_view>, 6> kStandard = {{
            {"DESKTOP", "desktop", "user-desktop"},
            {"DOCUMENTS", "file-text", "folder-documents"},
            {"DOWNLOAD", "download", "folder-download"},
            {"PICTURES", "image", "folder-pictures"},
            {"MUSIC", "music", "folder-music"},
            {"VIDEOS", "video", "folder-videos"},
        }};
        std::error_code                                                                                  ec;
        for (const auto& [key, icon, sys] : kStandard) {
            const auto it = std::ranges::find_if(dirs, [&](const auto& pair) { return pair.first == key; });
            if (it == dirs.end() || !std::filesystem::is_directory(it->second, ec) || ec)
                continue;
            const std::string fname = it->second.filename().string();
            out.push_back(SPlace{
                .id         = std::string(key),
                .name       = SMessage::raw(fname.empty() ? std::string(key) : fname).toJsonString(),
                .path       = it->second.string(),
                .icon       = std::string(icon),
                .systemIcon = std::string(sys),
                .kind       = "place",
            });
        }

        for (const std::string_view name : {"Projects", "Projekte", "Projets", "Proyectos", "Projetos", "Проекты", "Progetti", "Projeler", "Development", "Dev", "Code"}) {
            const auto p = home / name;
            if (std::filesystem::is_directory(p, ec) && !ec) {
                const std::string fname = p.filename().string();
                out.push_back(SPlace{
                    .id         = "PROJECTS",
                    .name       = SMessage::raw(fname.empty() ? "Projects" : fname).toJsonString(),
                    .path       = p.string(),
                    .icon       = "code",
                    .systemIcon = "folder-development",
                    .kind       = "place",
                });
                break;
            }
        }

        for (const std::string_view name : {"Games", "Spiele", "Jeux", "Juegos", "Jogos", "Игры", "Giochi", "Oyunlar"}) {
            const auto p = home / name;
            if (std::filesystem::is_directory(p, ec) && !ec) {
                const std::string fname = p.filename().string();
                out.push_back(SPlace{
                    .id         = "GAMES",
                    .name       = SMessage::raw(fname.empty() ? "Games" : fname).toJsonString(),
                    .path       = p.string(),
                    .icon       = "game-controller",
                    .systemIcon = "applications-games",
                    .kind       = "place",
                });
                break;
            }
        }
        return out;
    }

    std::filesystem::path CDesktopIntegration::bookmarksFile() {
        return configHome() / "gtk-3.0/bookmarks";
    }

    std::vector<SBookmark> CDesktopIntegration::parseBookmarks(std::string_view content) {
        std::vector<SBookmark> out;
        for (const std::string& rawLine : splitLines(content)) {
            const std::string line = trimCopy(rawLine);
            if (line.empty())
                continue;
            const std::size_t sp = line.find(' ');
            if (sp != std::string::npos)
                out.push_back(SBookmark{line.substr(0, sp), trimCopy(std::string_view(line).substr(sp + 1))});
            else
                out.push_back(SBookmark{line, {}});
        }
        return out;
    }

    std::string CDesktopIntegration::formatBookmarks(const std::vector<SBookmark>& list) {
        std::string out;
        for (const SBookmark& b : list) {
            out += b.uri;
            if (!b.label.empty()) {
                out.push_back(' ');
                out += b.label;
            }
            out.push_back('\n');
        }
        return out;
    }

    std::vector<SBookmark> CDesktopIntegration::bookmarks() {
        return parseBookmarks(readTextFile(bookmarksFile()).value_or(""));
    }

    std::string CDesktopIntegration::uriFor(const std::filesystem::path& path) {
        return "file://" + CTrashService::encodePath(path);
    }

    TResult<void> CDesktopIntegration::addBookmark(const std::filesystem::path& path) {
        auto              list = bookmarks();
        const std::string uri  = uriFor(path);
        if (std::ranges::none_of(list, [&](const SBookmark& b) { return b.uri == uri; })) {
            list.push_back(SBookmark{uri, {}});
            return writeAtomic(bookmarksFile(), formatBookmarks(list));
        }
        return {};
    }

    TResult<void> CDesktopIntegration::removeBookmark(const std::filesystem::path& path) {
        auto              list   = bookmarks();
        const std::string uri    = uriFor(path);
        const std::size_t before = list.size();
        std::erase_if(list, [&](const SBookmark& b) { return b.uri == uri || b.path() == path; });
        if (list.size() != before)
            return writeAtomic(bookmarksFile(), formatBookmarks(list));
        return {};
    }

    TResult<void> CDesktopIntegration::renameBookmark(const std::filesystem::path& path, std::string_view label) {
        std::string sanitized(label);
        for (char& ch : sanitized) {
            if (ch == '\r' || ch == '\n')
                ch = ' ';
        }
        const std::string clean = trimCopy(sanitized);
        auto              list  = bookmarks();
        for (SBookmark& b : list) {
            if (b.path() == path)
                b.label = clean;
        }
        return writeAtomic(bookmarksFile(), formatBookmarks(list));
    }

    TResult<void> CDesktopIntegration::moveBookmark(const std::filesystem::path& path, std::size_t to) {
        auto       list = bookmarks();
        const auto it   = std::ranges::find_if(list, [&](const SBookmark& b) { return b.path() == path; });
        if (it == list.end())
            return {};
        SBookmark item = std::move(*it);
        list.erase(it);
        const std::size_t dest = std::min(to, list.size());
        list.insert(list.begin() + static_cast<std::ptrdiff_t>(dest), std::move(item));
        return writeAtomic(bookmarksFile(), formatBookmarks(list));
    }

    std::filesystem::path CDesktopIntegration::recentFile() {
        return dataHome() / "recently-used.xbel";
    }

    std::vector<std::pair<std::filesystem::path, std::string>> CDesktopIntegration::parseRecent(std::string_view content) {
        std::vector<std::pair<std::filesystem::path, std::string>> out;
        std::size_t                                                pos = 0;
        while ((pos = content.find("<bookmark ", pos)) != std::string_view::npos) {
            const std::size_t      end    = content.find('>', pos);
            const std::size_t      tagEnd = end == std::string_view::npos ? content.size() : end;
            const std::string_view tag    = content.substr(pos, tagEnd - pos);
            if (const auto rawHref = xmlAttr(tag, "href")) {
                const std::string href = xmlUnescape(*rawHref);
                if (href.starts_with("file://")) {
                    auto stamp = xmlAttr(tag, "modified");
                    if (!stamp)
                        stamp = xmlAttr(tag, "visited");
                    if (!stamp)
                        stamp = xmlAttr(tag, "added");
                    out.emplace_back(CTrashService::decodePath(std::string_view(href).substr(7)), stamp ? std::string(*stamp) : std::string{});
                }
            }
            pos = tagEnd < content.size() ? tagEnd + 1 : content.size();
        }
        std::ranges::stable_sort(out, [](const auto& a, const auto& b) { return a.second > b.second; });
        return out;
    }

    std::vector<std::filesystem::path> CDesktopIntegration::recentFiles(std::size_t limit) {
        const std::string                  content = readTextFile(recentFile()).value_or("");
        std::unordered_set<std::string>    seen;
        std::vector<std::filesystem::path> out;
        std::error_code                    ec;
        for (auto& [p, _stamp] : parseRecent(content)) {
            if (out.size() >= limit)
                break;
            if (seen.insert(p.string()).second) {
                (void)std::filesystem::symlink_status(p, ec);
                if (!ec)
                    out.push_back(std::move(p));
            }
        }
        return out;
    }

    std::string CDesktopIntegration::addRecentIn(std::string_view content, const std::filesystem::path& path, std::string_view mime, std::string_view nowIso) {
        const std::string href   = xmlEscape(uriFor(path));
        const std::string needle = std::format("href=\"{}\"", href);
        if (const std::size_t pos = content.find(needle); pos != std::string_view::npos) {
            const std::size_t tagStart  = content.rfind("<bookmark", pos);
            const std::size_t start     = tagStart == std::string_view::npos ? pos : tagStart;
            const std::size_t tagEndRel = content.find('>', pos);
            const std::size_t end       = tagEndRel == std::string_view::npos ? content.size() : tagEndRel;
            std::string       tag(content.substr(start, end - start));
            for (const std::string_view key : {"modified", "visited"}) {
                const std::string k = std::format(" {}=\"", key);
                if (const std::size_t s = tag.find(k); s != std::string::npos) {
                    const std::size_t vs = s + k.size();
                    if (const std::size_t ve = tag.find('"', vs); ve != std::string::npos)
                        tag.replace(vs, ve - vs, nowIso);
                }
            }
            return std::string(content.substr(0, start)) + tag + std::string(content.substr(end));
        }

        const std::string safeMime = xmlEscape(mime.empty() ? "application/octet-stream" : mime);
        const std::string entry    = std::format("  <bookmark href=\"{0}\" added=\"{1}\" modified=\"{1}\" visited=\"{1}\">\n"
                                                    "    <info>\n"
                                                    "      <metadata owner=\"http://freedesktop.org\">\n"
                                                    "        <mime:mime-type type=\"{2}\"/>\n"
                                                    "        <bookmark:applications>\n"
                                                    "          <bookmark:application name=\"Loaf\" exec=\"&apos;loaf %u&apos;\" modified=\"{1}\" count=\"1\"/>\n"
                                                    "        </bookmark:applications>\n"
                                                    "      </metadata>\n"
                                                    "    </info>\n"
                                                    "  </bookmark>\n",
                                                 href, nowIso, safeMime);
        if (const std::size_t close = content.rfind("</xbel>"); close != std::string_view::npos)
            return std::string(content.substr(0, close)) + entry + std::string(content.substr(close));
        return std::format("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                           "<xbel version=\"1.0\"\n"
                           "      xmlns:bookmark=\"http://www.freedesktop.org/standards/desktop-bookmarks\"\n"
                           "      xmlns:mime=\"http://www.freedesktop.org/standards/shared-mime-info\"\n"
                           ">\n{}</xbel>\n",
                           entry);
    }

    void CDesktopIntegration::addRecent(const std::filesystem::path& path, std::string_view mime) {
        static std::mutex gRecentMutex;
        std::scoped_lock  lock(gRecentMutex);
        const auto        file    = recentFile();
        const std::string content = readTextFile(file).value_or("");
        if (!content.empty() && content.find("<xbel") == std::string::npos)
            return;
        const std::string updated = addRecentIn(content, path, mime, isoUtcNow());
        (void)writeAtomic(file, updated);
    }

    std::vector<SMenuFile> CDesktopIntegration::templates() {
        const auto dir = userDir("TEMPLATES");
        if (!dir)
            return {};
        return buildMenuTree(
            *dir,
            [](const std::filesystem::path& p) {
                std::error_code ec;
                return std::filesystem::is_regular_file(p, ec) && !ec;
            },
            0);
    }

    std::vector<std::filesystem::path> CDesktopIntegration::scriptDirs() {
        return {dataHome() / "nautilus/scripts", dataHome() / "loaf/scripts"};
    }

    std::vector<SMenuFile> CDesktopIntegration::scripts() {
        const auto isExec = [](const std::filesystem::path& p) {
            std::error_code ec;
            const auto      st = std::filesystem::status(p, ec);
            if (ec || !std::filesystem::is_regular_file(st))
                return false;
            const auto perms = st.permissions();
            return (perms & (std::filesystem::perms::owner_exec | std::filesystem::perms::group_exec | std::filesystem::perms::others_exec)) != std::filesystem::perms::none;
        };
        std::vector<SMenuFile> out;
        for (const auto& d : scriptDirs()) {
            auto tree = buildMenuTree(d, isExec, 0);
            out.insert(out.end(), std::make_move_iterator(tree.begin()), std::make_move_iterator(tree.end()));
        }
        return out;
    }

    TResult<void> CDesktopIntegration::runScript(const std::filesystem::path& script, const std::filesystem::path& currentDir, const std::vector<std::filesystem::path>& selected) {
        std::string paths;
        std::string uris;
        QStringList args;
        for (const auto& p : selected) {
            paths += p.string() + "\n";
            uris += uriFor(p) + "\n";
            args << QString::fromStdString(p.filename().string());
        }
        QProcess proc;
        proc.setProgram(QString::fromStdString(script.string()));
        proc.setArguments(args);
        proc.setWorkingDirectory(QString::fromStdString(currentDir.string()));
        QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
        env.insert(QStringLiteral("NAUTILUS_SCRIPT_SELECTED_FILE_PATHS"), QString::fromStdString(paths));
        env.insert(QStringLiteral("NAUTILUS_SCRIPT_SELECTED_URIS"), QString::fromStdString(uris));
        env.insert(QStringLiteral("NAUTILUS_SCRIPT_CURRENT_URI"), QString::fromStdString(uriFor(currentDir)));
        proc.setProcessEnvironment(env);
        if (!proc.startDetached())
            return std::unexpected(SError::io("failed to start script"));
        return {};
    }

    std::vector<std::filesystem::path> CDesktopIntegration::starred() {
        std::vector<std::filesystem::path> out;
        const auto                         raw = readTextFile(starredFile());
        if (!raw)
            return out;
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
        if (!doc.isArray())
            return out;
        for (const QJsonValue& v : doc.array()) {
            if (v.isString())
                out.emplace_back(v.toString().toStdString());
        }
        return out;
    }

    TResult<void> CDesktopIntegration::setStarred(const std::filesystem::path& path, bool on) {
        auto list = starred();
        std::erase(list, path);
        if (on)
            list.push_back(path);
        QJsonArray arr;
        for (const auto& p : list)
            arr.append(QString::fromStdString(p.string()));
        const QByteArray bytes = QJsonDocument(arr).toJson(QJsonDocument::Indented);
        return writeAtomic(starredFile(), bytes.toStdString());
    }

} // namespace loaf
