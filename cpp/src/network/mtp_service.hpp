#pragma once

#include "../core/error.hpp"
#include "../fs/directory_scanner.hpp"

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace loaf {

    struct SMtpLocation {
        std::string                                                    udi;
        std::optional<std::string>                                     storage;
        std::vector<std::string>                                       dirs;

        [[nodiscard]] static std::optional<SMtpLocation>               parse(std::string_view input);
        [[nodiscard]] std::string                                      url() const;
        [[nodiscard]] bool                                             isRoot() const;
        [[nodiscard]] std::optional<SMtpLocation>                      parent() const;
        [[nodiscard]] std::string                                      title() const;
        [[nodiscard]] std::string                                      rootUrl() const;
        [[nodiscard]] std::vector<std::pair<std::string, std::string>> breadcrumbs() const;
        [[nodiscard]] std::optional<SMtpLocation>                      child(std::string_view name) const;

        bool                                                           operator==(const SMtpLocation&) const = default;
    };

    struct SMtpStatResponse {
        std::optional<bool>          exists;
        std::optional<std::string>   name;
        std::optional<bool>          isDir;
        std::optional<std::uint64_t> size;
        std::optional<std::int64_t>  modified;
        std::optional<std::string>   error;
    };

    struct SMtpDevice {
        std::string   udi;
        std::string   name;
        std::string   url;
        std::uint64_t totalBytes = 0;
        std::uint64_t freeBytes  = 0;
    };

    class CMtpService {
      public:
        [[nodiscard]] static std::string                                   hexEncode(std::string_view bytes);
        [[nodiscard]] static std::optional<std::string>                    hexDecode(std::string_view hex);
        [[nodiscard]] static std::string                                   percentEncode(std::string_view s);
        [[nodiscard]] static std::optional<std::string>                    percentDecode(std::string_view s);

        [[nodiscard]] static TResult<std::vector<SFileEntry>>              decodeEntries(const SMtpLocation& location, std::string_view json);
        [[nodiscard]] static TResult<SMtpStatResponse>                     decodeStatResponse(std::string_view json);

        [[nodiscard]] static std::pair<std::string_view, std::string_view> splitName(std::string_view name);
        [[nodiscard]] static std::string                                   sanitizeFilename(std::string_view name);
        [[nodiscard]] static std::string                                   findUniqueLocalName(const std::filesystem::path& dir, std::string_view originalName);

        // Live kmtpd5 / kiod6 D-Bus operations
        [[nodiscard]] static std::vector<SMtpDevice>          listDevices();
        [[nodiscard]] static TResult<std::vector<SFileEntry>> listLocation(const SMtpLocation& location);
        [[nodiscard]] static TResult<std::filesystem::path>   downloadToTemp(const SMtpLocation& location);
    };

} // namespace loaf
