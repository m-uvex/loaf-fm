#pragma once

#include "error.hpp"

#include <filesystem>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace loaf {

    inline constexpr const char* kDefaultWindowClass = "loaf";

    struct SCliArgs {
        std::vector<std::string> paths;
        bool                     mini        = false;
        bool                     newWindow   = false;
        bool                     portal      = false;
        bool                     verbose     = false;
        bool                     showHelp    = false;
        bool                     showVer     = false;
        std::string              windowClass = kDefaultWindowClass;
    };

    struct SDisplayEnv {
        std::optional<std::string>           waylandDisplay;
        std::optional<std::string>           display;
        std::optional<std::string>           qtQpaPlatform;
        std::optional<std::filesystem::path> xdgRuntimeDir;
    };

    struct SDisplayEnvPatch {
        std::optional<std::string> waylandDisplay;
        std::optional<std::string> display;
        std::optional<std::string> qtQpaPlatform;

        bool                       operator==(const SDisplayEnvPatch&) const = default;
    };

    [[nodiscard]] std::string                helpText();
    [[nodiscard]] std::optional<std::string> envLanguage();
    [[nodiscard]] std::string                resolveLanguage(std::optional<std::string_view> envValue, std::optional<std::string_view> storedValue);
    [[nodiscard]] TResult<SCliArgs>          parseCliArgs(std::span<const std::string_view> args);
    [[nodiscard]] SDisplayEnvPatch           resolveDisplayEnv(const SDisplayEnv& env, const std::filesystem::path& x11Dir);
    void                                     sanitizeDisplayEnv();

} // namespace loaf
