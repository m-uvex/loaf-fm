#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

namespace loaf {

    struct SRgb {
        std::uint8_t r = 0;
        std::uint8_t g = 0;
        std::uint8_t b = 0;

        bool         operator==(const SRgb&) const = default;
    };

    class CThemeEngine {
      public:
        [[nodiscard]] static bool                detectSystemDarkMode();
        [[nodiscard]] static std::string         readSystemHostname();
        [[nodiscard]] static std::string         detectDeviceType();

        [[nodiscard]] static std::optional<SRgb> parseHex(std::string_view hex);
        [[nodiscard]] static std::string         toHex(SRgb rgb);
        [[nodiscard]] static float               relativeLuminance(SRgb rgb);
        [[nodiscard]] static float               contrastRatio(SRgb c1, SRgb c2);
        [[nodiscard]] static std::string         ensureContrast(std::string_view textHex, std::string_view bgHex, float minContrast, bool preferLight);

        // Single source of truth for hot-reloaded palette colors: $XDG_CONFIG_HOME/loaf/colors.json.
        [[nodiscard]] static std::filesystem::path colorsFilePath();
        [[nodiscard]] static std::string           normalizeWallpaperColors(std::string_view content);
        [[nodiscard]] static std::string           readWallpaperColors();
        [[nodiscard]] static std::string           readWallpaperColorsFrom(const std::filesystem::path& path);
        [[nodiscard]] static std::string           wallpaperColorSourcesJson();
    };

} // namespace loaf
