#pragma once

#include "../core/error.hpp"

#include <cstddef>
#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace loaf {

    struct SDesktopApp {
        std::string              id;
        std::string              name;
        std::string              exec;
        std::string              icon;
        std::vector<std::string> mimes;
        bool                     terminal  = false;
        bool                     noDisplay = false;
        std::filesystem::path    path;
    };

    enum class EWorkdirStrategyKind {
        FlagSep,
        FlagJoin,
        WeztermStart,
    };

    struct SWorkdirStrategy {
        EWorkdirStrategyKind kind = EWorkdirStrategyKind::FlagSep;
        std::string          flag;

        bool                 operator==(const SWorkdirStrategy&) const = default;
    };

    struct SResolvedTerminal {
        std::filesystem::path                                                    bin;
        std::vector<std::string>                                                 args;
        std::vector<std::string>                                                 execFlag;
        std::optional<SWorkdirStrategy>                                          workdirStrategy;

        [[nodiscard]] std::pair<std::filesystem::path, std::vector<std::string>> forCommand() const;
        [[nodiscard]] std::pair<std::filesystem::path, std::vector<std::string>> forOpenIn(const std::filesystem::path& dir) const;
    };

    struct SPlace {
        std::string id;
        std::string name;
        std::string path;
        std::string icon;
        std::string systemIcon;
        std::string kind;

        bool        operator==(const SPlace&) const = default;
    };

    struct SBookmark {
        std::string                                        uri;
        std::string                                        label;

        [[nodiscard]] std::optional<std::filesystem::path> path() const;
        [[nodiscard]] std::string                          displayName() const;
        bool                                               operator==(const SBookmark&) const = default;
    };

    struct SMenuFile {
        std::string            name;
        std::string            path;
        std::vector<SMenuFile> children;
    };

    class CDesktopIntegration {
      public:
        using WhichFn = std::function<std::optional<std::filesystem::path>(std::string_view)>;

        // Desktop applications & MIME associations (apps.rs)
        [[nodiscard]] static std::vector<std::filesystem::path>      appDirs();
        [[nodiscard]] static std::optional<SDesktopApp>              parseDesktopFile(const std::filesystem::path& path, std::string_view id);
        [[nodiscard]] static std::vector<SDesktopApp>                allApps();
        static void                                                  invalidateApps();
        [[nodiscard]] static std::optional<SDesktopApp>              findApp(std::string_view id);
        [[nodiscard]] static bool                                    mimeCovers(std::string_view declared, std::string_view mime);
        [[nodiscard]] static std::optional<SDesktopApp>              defaultFor(std::string_view mime);
        [[nodiscard]] static std::optional<SDesktopApp>              defaultForIn(const std::vector<SDesktopApp>& apps, std::string_view mime);
        [[nodiscard]] static std::vector<SDesktopApp>                appsForMime(std::string_view mime);
        [[nodiscard]] static TResult<void>                           setDefaultApp(std::string_view mime, std::string_view id);
        [[nodiscard]] static std::optional<std::string>              userDefaultApp(std::string_view mime);
        [[nodiscard]] static TResult<void>                           clearDefaultApp(std::string_view mime);
        [[nodiscard]] static std::string                             clearDefaultIn(std::string_view existing, std::string_view mime);
        [[nodiscard]] static std::string                             setDefaultIn(std::string_view existing, std::string_view mime, std::string_view desktop);
        [[nodiscard]] static std::vector<std::string>                expandExec(const SDesktopApp& app, const std::vector<std::filesystem::path>& files);
        [[nodiscard]] static std::vector<std::string>                tokenize(std::string_view input);
        [[nodiscard]] static std::optional<std::vector<std::string>> tokenizeStrict(std::string_view input);
        [[nodiscard]] static std::string                             availableTerminalOptionsJson(std::string_view themeName);
        [[nodiscard]] static std::optional<SResolvedTerminal>        resolveTerminalWith(std::optional<std::string_view> envTerm, std::string_view desktop, const WhichFn& whichFn,
                                                                                         const std::filesystem::path& cfgDir);
        [[nodiscard]] static std::optional<SResolvedTerminal>        resolveTerminalWithPreference(std::optional<std::string_view> preferredTerminal,
                                                                                                   std::optional<std::string_view> envTerm, std::string_view desktop,
                                                                                                   const WhichFn& whichFn, const std::filesystem::path& cfgDir);
        [[nodiscard]] static std::optional<std::pair<std::filesystem::path, std::vector<std::string>>> terminalCommand();
        [[nodiscard]] static TResult<void>                                                             openTerminalIn(const std::filesystem::path& dir);
        [[nodiscard]] static TResult<void> launchApp(const SDesktopApp& app, const std::vector<std::filesystem::path>& files);
        [[nodiscard]] static bool          usesShellSyntax(std::string_view command);
        [[nodiscard]] static std::string   commandScript(std::string_view command);

        // XDG user dirs, bookmarks, recent, templates, scripts, starred (xdg.rs)
        [[nodiscard]] static std::vector<std::pair<std::string, std::filesystem::path>> parseUserDirs(std::string_view content, const std::filesystem::path& home);
        [[nodiscard]] static std::vector<std::pair<std::string, std::filesystem::path>> userDirs();
        [[nodiscard]] static std::optional<std::filesystem::path>                       userDir(std::string_view key);
        [[nodiscard]] static std::vector<SPlace>                                        defaultPlaces();

        [[nodiscard]] static std::filesystem::path                                      bookmarksFile();
        [[nodiscard]] static std::vector<SBookmark>                                     parseBookmarks(std::string_view content);
        [[nodiscard]] static std::string                                                formatBookmarks(const std::vector<SBookmark>& list);
        [[nodiscard]] static std::vector<SBookmark>                                     bookmarks();
        [[nodiscard]] static std::string                                                uriFor(const std::filesystem::path& path);
        [[nodiscard]] static TResult<void>                                              addBookmark(const std::filesystem::path& path);
        [[nodiscard]] static TResult<void>                                              removeBookmark(const std::filesystem::path& path);
        [[nodiscard]] static TResult<void>                                              renameBookmark(const std::filesystem::path& path, std::string_view label);
        [[nodiscard]] static TResult<void>                                              moveBookmark(const std::filesystem::path& path, std::size_t to);

        [[nodiscard]] static std::filesystem::path                                      recentFile();
        [[nodiscard]] static std::vector<std::pair<std::filesystem::path, std::string>> parseRecent(std::string_view content);
        [[nodiscard]] static std::vector<std::filesystem::path>                         recentFiles(std::size_t limit);
        [[nodiscard]] static std::string            addRecentIn(std::string_view content, const std::filesystem::path& path, std::string_view mime, std::string_view nowIso);
        static void                                 addRecent(const std::filesystem::path& path, std::string_view mime);

        [[nodiscard]] static std::vector<SMenuFile> templates();
        [[nodiscard]] static std::vector<std::filesystem::path> scriptDirs();
        [[nodiscard]] static std::vector<SMenuFile>             scripts();
        [[nodiscard]] static TResult<void>                      runScript(const std::filesystem::path& script, const std::filesystem::path& currentDir,
                                                                          const std::vector<std::filesystem::path>& selected);

        [[nodiscard]] static std::vector<std::filesystem::path> starred();
        [[nodiscard]] static TResult<void>                      setStarred(const std::filesystem::path& path, bool on);
    };

} // namespace loaf
