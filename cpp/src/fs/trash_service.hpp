#pragma once

#include "../core/error.hpp"

#include <filesystem>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace loaf {

    struct STrashedItem {
        std::filesystem::path original;
        std::filesystem::path trashed;
        std::filesystem::path info;
        std::string           deleted;

        bool                  operator==(const STrashedItem&) const = default;
    };

    class CTrashService {
      public:
        [[nodiscard]] static std::filesystem::path                                        homeTrash();
        [[nodiscard]] static std::string                                                  encodePath(const std::filesystem::path& path);
        [[nodiscard]] static std::filesystem::path                                        decodePath(std::string_view encoded);
        [[nodiscard]] static std::string                                                  localTimestamp();
        [[nodiscard]] static std::string                                                  unescapeMount(std::string_view escaped);
        [[nodiscard]] static bool                                                         isVirtualFs(std::string_view fsType);

        [[nodiscard]] static std::optional<std::pair<std::filesystem::path, std::string>> parseInfo(std::string_view content);
        [[nodiscard]] static std::vector<std::filesystem::path>                           allTrashDirs();

        [[nodiscard]] static TResult<STrashedItem>                                        trash(const std::filesystem::path& path);
        [[nodiscard]] static std::vector<STrashedItem>                                    list();
        [[nodiscard]] static std::vector<STrashedItem>                                    listIn(std::span<const std::filesystem::path> roots);
        [[nodiscard]] static std::optional<STrashedItem>                                  lookup(const std::filesystem::path& trashed);
        [[nodiscard]] static TResult<std::filesystem::path>                               restore(const STrashedItem& item);
        [[nodiscard]] static TResult<void>                                                erase(const STrashedItem& item);
        [[nodiscard]] static TResult<void>                                                emptyAll();
        [[nodiscard]] static TResult<void>                                                emptyIn(std::span<const std::filesystem::path> roots);
        [[nodiscard]] static bool                                                         isInTrash(const std::filesystem::path& path);
    };

} // namespace loaf
