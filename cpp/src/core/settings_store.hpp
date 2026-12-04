#pragma once

#include "error.hpp"

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace loaf {

    inline constexpr const char*   kAdminSettingsEnv      = "LOAF_ADMIN_SETTINGS";
    inline constexpr std::uint32_t kAdminSnapshotVersion  = 1;
    inline constexpr std::size_t   kAdminSnapshotMaxBytes = 64 * 1024;

    struct SAdminSnapshot {
        std::uint32_t                      version = kAdminSnapshotVersion;
        std::map<std::string, std::string> settings;
        std::optional<std::string>         wallpaperColorsJson;
        std::optional<bool>                systemDark;
        std::optional<std::string>         fontFamily;
        std::optional<double>              fontFactor;
        std::optional<std::string>         placesJson;
    };

    class CSettingsStore {
      public:
        static std::optional<std::string>        get(std::string_view key);
        static std::string                       getOr(std::string_view key, std::string_view defaultValue);
        static bool                              getBool(std::string_view key, bool defaultValue);
        static void                              set(std::string_view key, std::string_view value);
        static void                              setBool(std::string_view key, bool value);

        static void                              recordVisit(std::string_view path);
        static std::vector<std::string>          frequent(std::size_t limit);

        static bool                              isEffectiveRoot();
        static std::span<const std::string_view> adminSettingsAllowlist();
        static TResult<std::string> buildAdminSnapshot(std::optional<std::string> wallpaperColorsJson, std::optional<bool> systemDark, std::optional<std::string> fontFamily,
                                                       std::optional<double> fontFactor, std::optional<std::string> placesJson);
        static std::optional<SAdminSnapshot>        parseAdminSnapshot(std::string_view raw);
        static std::optional<std::string>           filterLocalPlacesJson(std::string_view raw);
        static void                                 filterAdminSettings(std::map<std::string, std::string>& settings);
        static const std::optional<SAdminSnapshot>& importedAdminSnapshot();
    };

} // namespace loaf
