#pragma once

#include "../core/error.hpp"

#include "qjsonobject.h"

#include <cstdint>
#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace loaf {

    struct SQuickLook {
        std::string  name;
        std::string  path;
        std::string  kind = "none";
        std::string  language;
        std::string  text;
        bool         truncated = false;
        std::string  imageUrl;
        std::string  thumbId;
        std::string  sizeStr;
        std::int64_t modified = 0;
        std::string  mime;
        std::string  note;
    };

    struct SReadHeadResult {
        std::string text;
        bool        truncated   = false;
        bool        looksBinary = false;
    };

    struct SColumnDef {
        std::string_view key;
        std::string_view label;
        std::string_view category;
        int              width         = 100;
        bool             quick         = false;
        bool             defaultAsc    = true;
        bool             needsExternal = false;
    };

    class CFileInfoProvider {
      public:
        static constexpr std::uint64_t                                                        kPreviewBytes = 256 * 1024;

        [[nodiscard]] static std::string_view                                                 previewLanguage(std::string_view ext);
        [[nodiscard]] static SReadHeadResult                                                  readHead(const std::filesystem::path& path);
        [[nodiscard]] static SQuickLook                                                       quickLook(const std::filesystem::path& path);
        [[nodiscard]] static std::string                                                      modeString(std::uint32_t mode, bool isDir, bool isLink);
        [[nodiscard]] static std::optional<std::tuple<std::string, std::string, std::string>> matchMountFromTable(std::string_view target, std::string_view mountsContent);
        [[nodiscard]] static QJsonObject                                                      itemInfo(const std::filesystem::path& path);
        [[nodiscard]] static TResult<void>                                                    setPermissions(const std::filesystem::path& path, std::uint32_t mode, bool recursive);

        // Metadata columns (metadata.rs)
        [[nodiscard]] static std::string metadataCatalogJson();
        [[nodiscard]] static bool        isExtraColumn(std::string_view key);
        [[nodiscard]] static std::string formatPermissionBits(std::uint32_t mode);
        static void populateFromExifObject(const QJsonObject& obj, const std::unordered_set<std::string>& want, std::unordered_map<std::string, std::string>& out);
        [[nodiscard]] static std::unordered_map<std::string, std::unordered_map<std::string, std::string>> extractBatch(const std::vector<std::string>& paths,
                                                                                                                        const std::vector<std::string>& requested);
        [[nodiscard]] static std::unordered_map<std::string, std::unordered_map<std::string, std::string>>
        extractBatch(const std::vector<std::string>& paths, const std::vector<std::string>& requested, std::function_ref<bool()> cancelled);
    };

} // namespace loaf
