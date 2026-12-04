#pragma once

#include "../core/error.hpp"

#include <filesystem>
#include <string>
#include <string_view>
#include <unordered_map>

namespace loaf {

    enum class EInstallKind {
        Standalone,
        AppImage,
    };

    struct SUpdateTarget {
        std::filesystem::path path;
        EInstallKind          kind = EInstallKind::Standalone;
    };

    class CSelfUpdateService {
      public:
        [[nodiscard]] static std::string                                  buildLabel();
        [[nodiscard]] static std::string                                  channel();
        [[nodiscard]] static bool                                         wantedAsset(EInstallKind kind, std::string_view channel, std::string_view assetName);
        [[nodiscard]] static std::unordered_map<std::string, std::string> parseChecksums(std::string_view text);
        [[nodiscard]] static TResult<std::string>                         sha256OfFile(const std::filesystem::path& path);
        [[nodiscard]] static TResult<void>                                installFile(const SUpdateTarget& target, std::string_view url, std::string_view expectedSha256);
    };

} // namespace loaf
