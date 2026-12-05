#include "startup.hpp"

#include "util.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <charconv>
#include <cstdlib>
#include <cstring>
#include <format>
#include <limits>
#include <print>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace loaf {

    namespace {

        std::string_view trimSv(std::string_view s) {
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front())) != 0)
                s.remove_prefix(1);
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back())) != 0)
                s.remove_suffix(1);
            return s;
        }

        bool iequals(std::string_view a, std::string_view b) {
            if (a.size() != b.size())
                return false;
            for (std::size_t i = 0; i < a.size(); ++i) {
                if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i])))
                    return false;
            }
            return true;
        }

        std::vector<std::string_view> qpaTokens(std::string_view qpa) {
            std::vector<std::string_view> tokens;
            std::size_t                   start = 0;
            while (start <= qpa.size()) {
                const std::size_t      sep   = qpa.find_first_of(";,", start);
                const std::string_view token = trimSv(sep == std::string_view::npos ? qpa.substr(start) : qpa.substr(start, sep - start));
                if (!token.empty())
                    tokens.push_back(token);
                if (sep == std::string_view::npos)
                    break;
                start = sep + 1;
            }
            return tokens;
        }

        bool isHeadlessQpaPlatform(std::string_view qpa) {
            static constexpr std::array<std::string_view, 7> kHeadless = {
                "offscreen", "minimal", "minimalegl", "vnc", "linuxfb", "eglfs", "vkkhrdisplay",
            };
            for (const auto token : qpaTokens(qpa)) {
                for (const auto h : kHeadless) {
                    if (iequals(token, h))
                        return true;
                }
            }
            return false;
        }

        bool isUnixSocketAlive(const std::filesystem::path& path) {
            const std::string pathStr = path.string();
            if (pathStr.empty() || pathStr.size() >= sizeof(sockaddr_un::sun_path))
                return false;

            CScopedFd fd(::socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0));
            if (!fd.isValid())
                return false;

            sockaddr_un addr{};
            addr.sun_family = AF_UNIX;
            std::memcpy(addr.sun_path, pathStr.c_str(), pathStr.size() + 1);
            return ::connect(fd.get(), reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0;
        }

        std::filesystem::path waylandSocketPath(const std::filesystem::path& runtimeDir, std::string_view display) {
            if (!display.empty() && display.front() == '/')
                return std::filesystem::path(display);
            return runtimeDir / display;
        }

        std::optional<std::string> findLiveWaylandSocket(const std::filesystem::path& runtimeDir) {
            std::error_code                                    ec;
            std::vector<std::pair<std::uint64_t, std::string>> candidates;
            auto                                               it = std::filesystem::directory_iterator(runtimeDir, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const std::string name = it->path().filename().string();
                it.increment(ec);
                const std::string_view sv(name);
                if (!sv.starts_with("wayland-") || sv.ends_with(".lock"))
                    continue;
                const std::string_view rest = sv.substr(8);
                if (rest.empty())
                    continue;
                std::uint64_t order  = std::numeric_limits<std::uint64_t>::max();
                std::uint64_t parsed = 0;
                const auto    res    = std::from_chars(rest.data(), rest.data() + rest.size(), parsed);
                if (res.ec == std::errc{} && res.ptr == rest.data() + rest.size())
                    order = parsed;
                candidates.emplace_back(order, name);
            }
            std::ranges::sort(candidates);
            for (const auto& [order, name] : candidates) {
                (void)order;
                if (isUnixSocketAlive(runtimeDir / name))
                    return name;
            }
            return std::nullopt;
        }

        std::optional<std::uint32_t> localX11DisplayNumber(std::string_view display) {
            if (!display.starts_with(':'))
                return std::nullopt;
            display.remove_prefix(1);
            const std::size_t      dot    = display.find('.');
            const std::string_view numStr = (dot == std::string_view::npos) ? display : display.substr(0, dot);
            std::uint32_t          num    = 0;
            const auto             res    = std::from_chars(numStr.data(), numStr.data() + numStr.size(), num);
            if (res.ec != std::errc{} || res.ptr != numStr.data() + numStr.size())
                return std::nullopt;
            return num;
        }

        std::optional<std::string> findLiveX11Display(const std::filesystem::path& x11Dir) {
            std::error_code                                              ec;
            std::vector<std::pair<std::uint32_t, std::filesystem::path>> candidates;
            auto                                                         it = std::filesystem::directory_iterator(x11Dir, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const auto entryPath = it->path();
                it.increment(ec);
                const std::string      name = entryPath.filename().string();
                const std::string_view sv(name);
                if (!sv.starts_with('X'))
                    continue;
                const std::string_view numStr = sv.substr(1);
                std::uint32_t          num    = 0;
                const auto             res    = std::from_chars(numStr.data(), numStr.data() + numStr.size(), num);
                if (res.ec == std::errc{} && res.ptr == numStr.data() + numStr.size())
                    candidates.emplace_back(num, entryPath);
            }
            std::ranges::sort(candidates, [](const auto& a, const auto& b) { return a.first < b.first; });
            for (const auto& [num, path] : candidates) {
                if (isUnixSocketAlive(path))
                    return std::format(":{}", num);
            }
            return std::nullopt;
        }

        std::optional<std::string> envOpt(const char* name) {
            const char* val = std::getenv(name);
            if (!val)
                return std::nullopt;
            return std::string(val);
        }

    } // namespace

    std::string helpText() {
        return "Loaf - a Material 3 file manager\n\n"
               "Usage: loaf [OPTIONS] [PATH...]\n\n"
               "Opens each PATH (a folder, a file to show in its folder, or a file:// URI or Loaf MTP address).\n"
               "By default each launch opens a new window. Disable \"Open in new window\" in\n"
               "Settings > Behavior to open in a tab of the running instance instead.\n\n"
               "Options:\n"
               "  -p, --path <DIR>   Start in DIR\n"
               "  -m, --mini         Start in the compact (mini) layout\n"
               "      --new-window   Always open a separate window\n"
               "      --class <NAME> Use NAME as the window class (Wayland app id / WM_CLASS)\n"
               "      --portal       Serve the xdg-desktop-portal file chooser (D-Bus\n"
               "                     activation): no main window until one is requested\n"
               "  -v, --verbose      Print diagnostic messages\n"
               "      --version      Print the version and exit\n"
               "  -h, --help         Print this help and exit\n";
    }

    std::optional<std::string> envLanguage() {
        const auto raw = envOpt("LOAF_LANG");
        if (!raw.has_value())
            return std::nullopt;
        const std::string_view trimmed = trimSv(*raw);
        if (trimmed.empty())
            return std::nullopt;
        return std::string(trimmed);
    }

    std::string resolveLanguage(std::optional<std::string_view> envValue, std::optional<std::string_view> storedValue) {
        if (envValue.has_value()) {
            const std::string_view t = trimSv(*envValue);
            if (!t.empty())
                return std::string(t);
        }
        if (storedValue.has_value()) {
            const std::string_view t = trimSv(*storedValue);
            if (!t.empty())
                return std::string(t);
        }
        return {};
    }

    TResult<SCliArgs> parseCliArgs(std::span<const std::string_view> args) {
        SCliArgs out;
        for (std::size_t i = 0; i < args.size(); ++i) {
            const std::string_view a = args[i];
            if (a == "-h" || a == "--help") {
                out.showHelp = true;
                return out;
            }
            if (a == "--version") {
                out.showVer = true;
                return out;
            }
            if (a == "-v" || a == "--verbose") {
                out.verbose = true;
            } else if (a == "-m" || a == "--mini") {
                out.mini = true;
            } else if (a == "--new-window") {
                out.newWindow = true;
            } else if (a == "--portal") {
                out.portal = true;
            } else if (a == "--class") {
                if (i + 1 >= args.size() || args[i + 1].empty())
                    return std::unexpected(SError{EErrorCode::InvalidArgument, "--class needs a name"});
                out.windowClass = std::string(args[++i]);
            } else if (a == "-p" || a == "--path") {
                if (i + 1 >= args.size())
                    return std::unexpected(SError{EErrorCode::InvalidArgument, "--path needs a folder"});
                out.paths.emplace_back(args[++i]);
            } else if (a == "--") {
                for (std::size_t j = i + 1; j < args.size(); ++j)
                    out.paths.emplace_back(args[j]);
                break;
            } else if (a.size() > 1 && a.front() == '-') {
                return std::unexpected(SError{EErrorCode::InvalidArgument, std::format("unknown option '{}' (see --help)", a)});
            } else {
                out.paths.emplace_back(a);
            }
        }

        std::error_code       ec;
        std::filesystem::path cwd = std::filesystem::current_path(ec);
        if (ec)
            cwd = homeDir();
        for (std::string& p : out.paths) {
            const std::string_view sv(p);
            if (!sv.starts_with("file://") && !sv.starts_with("mtp://") && !sv.starts_with('/'))
                p = (cwd / p).string();
        }
        return out;
    }

    SDisplayEnvPatch resolveDisplayEnv(const SDisplayEnv& env, const std::filesystem::path& x11Dir) {
        SDisplayEnvPatch       patch;
        const std::string_view qpa = env.qtQpaPlatform.has_value() ? std::string_view(*env.qtQpaPlatform) : std::string_view{};
        if (isHeadlessQpaPlatform(qpa))
            return patch;

        const bool hasQpa       = !trimSv(qpa).empty();
        const auto tokens       = qpaTokens(qpa);
        const bool wantsWayland = !hasQpa || std::ranges::any_of(tokens, [](std::string_view t) { return iequals(t, "wayland"); });
        const bool wantsXcb     = !hasQpa || std::ranges::any_of(tokens, [](std::string_view t) { return iequals(t, "xcb"); });

        bool       waylandAlive = false;
        if (wantsWayland && env.xdgRuntimeDir.has_value()) {
            const std::string_view configured = env.waylandDisplay.has_value() ? std::string_view(*env.waylandDisplay) : std::string_view{};
            const std::string_view candidate  = configured.empty() ? std::string_view("wayland-0") : configured;
            if (isUnixSocketAlive(waylandSocketPath(*env.xdgRuntimeDir, candidate))) {
                waylandAlive = true;
            } else if (auto live = findLiveWaylandSocket(*env.xdgRuntimeDir); live.has_value()) {
                patch.waylandDisplay = std::move(*live);
                waylandAlive         = true;
            }
        }

        bool                   x11Alive       = false;
        const std::string_view currentDisplay = env.display.has_value() ? std::string_view(*env.display) : std::string_view{};
        if (const auto num = localX11DisplayNumber(currentDisplay); num.has_value()) {
            if (isUnixSocketAlive(x11Dir / std::format("X{}", *num))) {
                x11Alive = true;
            } else if (auto live = findLiveX11Display(x11Dir); live.has_value()) {
                patch.display = std::move(*live);
                x11Alive      = true;
            }
        } else if (currentDisplay.empty() && !waylandAlive) {
            if (auto live = findLiveX11Display(x11Dir); live.has_value()) {
                patch.display = std::move(*live);
                x11Alive      = true;
            }
        }

        if (!waylandAlive && x11Alive && hasQpa && !wantsXcb)
            patch.qtQpaPlatform = "xcb";

        return patch;
    }

    void sanitizeDisplayEnv() {
        SDisplayEnv env;
        env.waylandDisplay = envOpt("WAYLAND_DISPLAY");
        env.display        = envOpt("DISPLAY");
        env.qtQpaPlatform  = envOpt("QT_QPA_PLATFORM");
        if (const auto rt = envOpt("XDG_RUNTIME_DIR"); rt.has_value())
            env.xdgRuntimeDir = std::filesystem::path(*rt);

        const SDisplayEnvPatch patch   = resolveDisplayEnv(env, std::filesystem::path("/tmp/.X11-unix"));
        const bool             verbose = std::getenv("LOAF_VERBOSE") != nullptr;

        if (patch.waylandDisplay.has_value()) {
            if (verbose)
                std::println(stderr, "loaf: recovered WAYLAND_DISPLAY={}", *patch.waylandDisplay);
            ::setenv("WAYLAND_DISPLAY", patch.waylandDisplay->c_str(), 1);
        }
        if (patch.display.has_value()) {
            if (verbose)
                std::println(stderr, "loaf: recovered DISPLAY={}", *patch.display);
            ::setenv("DISPLAY", patch.display->c_str(), 1);
        }
        if (patch.qtQpaPlatform.has_value()) {
            if (verbose)
                std::println(stderr, "loaf: fallback QT_QPA_PLATFORM={}", *patch.qtQpaPlatform);
            ::setenv("QT_QPA_PLATFORM", patch.qtQpaPlatform->c_str(), 1);
        }
    }

} // namespace loaf
