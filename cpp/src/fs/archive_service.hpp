#pragma once

#include "../core/error.hpp"
#include "file_pane_model.hpp"

#include "qstringlist.h"

#include <filesystem>
#include <functional>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace loaf {

    enum class EArchiveKind {
        Zip,
        SevenZip,
        Rar,
        Tar,
        TarGz,
        TarXz,
        TarBz2,
        TarZst,
        Cpio,
        Iso,
        Other7z,
    };

    class CArchiveService {
      public:
        [[nodiscard]] static std::optional<EArchiveKind>          kindOf(const std::filesystem::path& path);
        [[nodiscard]] static std::string                          baseName(const std::filesystem::path& path);
        [[nodiscard]] static std::optional<std::filesystem::path> sevenZipBinary();

        [[nodiscard]] static TResult<std::string> runTool(const QString& program, const QStringList& args, const QString& workingDir, std::optional<std::string_view> stdinData,
                                                          std::function_ref<bool()> cancelled);

        [[nodiscard]] static TResult<void>        compress(const std::filesystem::path& archivePath, std::span<const std::filesystem::path> sources, std::string_view format,
                                                           std::string_view password, std::function_ref<bool()> cancelled);
        [[nodiscard]] static TResult<void>        extract(const std::filesystem::path& archivePath, const std::filesystem::path& destDir, std::string_view password,
                                                          std::function_ref<bool()> cancelled);
        [[nodiscard]] static TResult<std::vector<SArchiveListEntry>> list(const std::filesystem::path& archivePath, std::string_view password);
        [[nodiscard]] static TResult<std::filesystem::path> extractMember(const std::filesystem::path& archivePath, std::string_view member, const std::filesystem::path& destDir,
                                                                          std::string_view password);
        [[nodiscard]] static TResult<std::vector<std::filesystem::path>> extractSafely(const std::filesystem::path& archivePath, const std::filesystem::path& targetDir,
                                                                                       bool toFolder, std::string_view password, std::uint64_t opId,
                                                                                       std::function_ref<bool()> cancelled);

        [[nodiscard]] static std::vector<SArchiveListEntry>              parseTarListing(std::string_view output);
    };

} // namespace loaf
