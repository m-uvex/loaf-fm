#pragma once

#include "error.hpp"
#include "message.hpp"

#include "qjsonobject.h"
#include "qstringlist.h"

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace loaf {

    struct SBookmarkEntry {
        std::string uri;
        std::string label;
    };

    struct SAdminCommandSpec {
        std::filesystem::path    program;
        std::vector<std::string> args;
    };

    [[nodiscard]] std::vector<std::filesystem::path> parseLocalPaths(std::string_view jsonArray);
    [[nodiscard]] std::string                        restoreSuccessMessage(std::size_t restored, std::size_t renamed, std::optional<std::string_view> singleName);
    [[nodiscard]] std::string                        transferSuccessMessage(std::string_view action, EMessageKey verbKey, std::size_t transferred, std::size_t skipped);
    [[nodiscard]] std::optional<QJsonObject>         networkPlaceFromBookmark(const SBookmarkEntry& bookmark);
    [[nodiscard]] std::string                        canonicalRemoteUri(std::string_view uri);
    [[nodiscard]] std::string                        completePath(std::string_view input, bool showHidden);
    [[nodiscard]] TResult<std::string>               validateName(std::string_view raw);
    [[nodiscard]] TResult<void>                      batchRenamePairs(std::span<const std::pair<std::filesystem::path, std::filesystem::path>> pairs);
    [[nodiscard]] std::string                        formatSpeed(double bytesPerSec);
    [[nodiscard]] std::string                        formatEta(std::uint64_t seconds);
    [[nodiscard]] SAdminCommandSpec                  buildAdminCommand(const std::filesystem::path& pkexec, const std::filesystem::path& exe, const std::filesystem::path& dir,
                                                                       std::string_view snapshotJson);
    [[nodiscard]] std::optional<std::string>         classifyPkexecExit(std::optional<int> exitCode);

} // namespace loaf
