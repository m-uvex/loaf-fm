#pragma once

#include "../core/error.hpp"

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

namespace loaf {

    struct SIconSubDir {
        std::string   path;
        std::uint32_t size      = 48;
        std::uint32_t minSize   = 48;
        std::uint32_t maxSize   = 48;
        std::uint32_t threshold = 2;
        std::string   kind      = "Threshold";
        std::uint32_t scale     = 1;
    };

    struct SIconTheme {
        std::vector<std::filesystem::path> roots;
        std::vector<SIconSubDir>           dirs;
        std::vector<std::string>           inherits;
    };

    class CIconResolver {
      public:
        [[nodiscard]] static std::vector<std::filesystem::path>                            baseDirs();
        [[nodiscard]] static std::pair<std::vector<SIconSubDir>, std::vector<std::string>> parseIndex(std::string_view content);
        [[nodiscard]] static bool                                                          matchesSize(const SIconSubDir& dir, std::uint32_t size);
        [[nodiscard]] static std::uint32_t                                                 sizeDistance(const SIconSubDir& dir, std::uint32_t size);
        [[nodiscard]] static std::optional<SIconTheme>                                     loadTheme(std::string_view name);
        [[nodiscard]] static std::vector<std::string>                                      fallbackNames(std::string_view name);
        [[nodiscard]] static std::string                                                   resolve(std::string_view theme, std::string_view name, std::uint32_t size);
        [[nodiscard]] static std::vector<std::pair<std::string, std::string>>              installedThemes();
        [[nodiscard]] static std::vector<std::string>                                      themeIconNames(std::string_view theme);
        static void                                                                        reloadSystemTheme();
        [[nodiscard]] static std::string                                                   systemTheme();
        [[nodiscard]] static std::size_t                                                   cacheSize();
        static void                                                                        clearCache();
    };

    class CCustomIconStore {
      public:
        [[nodiscard]] static std::unordered_map<std::string, std::string> snapshot();
        [[nodiscard]] static std::optional<std::string>                   get(std::string_view path);
        [[nodiscard]] static std::optional<std::string>                   spec(std::string_view path);
        [[nodiscard]] static TResult<void>                                setSpec(std::string_view path, std::string_view specJson);
        [[nodiscard]] static TResult<void>                                set(std::string_view path, const std::filesystem::path& imagePath);
        static void                                                       moved(std::string_view fromPath, std::string_view toPath);
        static void                                                       clear(std::string_view path);

        // Pure helper exposed for unit testing.
        [[nodiscard]] static TResult<std::filesystem::path> storeCopy(const std::filesystem::path& dir, std::string_view path, const std::filesystem::path& imagePath);
    };

} // namespace loaf
