#include "core_helpers.hpp"

#include "../fs/file_operation_runner.hpp"
#include "settings_store.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qurl.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdlib>
#include <format>
#include <set>
#include <sys/stat.h>
#include <unistd.h>

namespace loaf {

    std::vector<std::filesystem::path> parseLocalPaths(std::string_view jsonArray) {
        std::vector<std::filesystem::path> out;
        const QJsonDocument                doc = QJsonDocument::fromJson(QByteArray(jsonArray.data(), static_cast<qsizetype>(jsonArray.size())));
        if (!doc.isArray())
            return out;
        for (const QJsonValue& v : doc.array()) {
            if (!v.isString())
                continue;
            const std::string s = v.toString().toStdString();
            if (s.starts_with('/') && s.find("://") == std::string::npos)
                out.emplace_back(s);
        }
        return out;
    }

    std::string restoreSuccessMessage(std::size_t restored, std::size_t renamed, std::optional<std::string_view> singleName) {
        if (renamed > 0)
            return SMessage::key(EMessageKey::OutcomeRestoredRenamed).count(restored).count(renamed).toJsonString();
        if (restored == 1 && singleName.has_value())
            return SMessage::key(EMessageKey::OutcomeRestored).text(std::string(*singleName)).toJsonString();
        return SMessage::key(EMessageKey::OutcomeRestored).count(restored).toJsonString();
    }

    std::string transferSuccessMessage(std::string_view action, EMessageKey verbKey, std::size_t transferred, std::size_t skipped) {
        if (transferred == 0 && skipped > 0)
            return SMessage::key(EMessageKey::OutcomeSkippedOnly).count(skipped).toJsonString();
        if (skipped > 0)
            return SMessage::key(EMessageKey::OutcomeTransferredSkipped).nested(SMessage::key(verbKey)).count(transferred).count(skipped).toJsonString();
        if (action == "move")
            return SMessage::key(EMessageKey::OutcomeMoved).count(transferred).toJsonString();
        if (action == "link")
            return SMessage::key(EMessageKey::OutcomeLinked).count(transferred).toJsonString();
        return SMessage::key(EMessageKey::OutcomeCopied).count(transferred).toJsonString();
    }

    std::optional<QJsonObject> networkPlaceFromBookmark(const SBookmarkEntry& bookmark) {
        const std::size_t sep = bookmark.uri.find("://");
        if (sep == std::string::npos || sep == 0)
            return std::nullopt;
        std::string scheme = bookmark.uri.substr(0, sep);
        for (char& ch : scheme)
            ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        if (scheme == "file")
            return std::nullopt;

        const std::string display = bookmark.label.empty() ? bookmark.uri : bookmark.label;
        QJsonObject       obj;
        obj.insert(QStringLiteral("kind"), QStringLiteral("network"));
        obj.insert(QStringLiteral("id"), QString::fromStdString("network:" + bookmark.uri));
        obj.insert(QStringLiteral("name"), SMessage::raw(display).toQString());
        obj.insert(QStringLiteral("path"), QString::fromStdString(bookmark.uri));
        obj.insert(QStringLiteral("icon"), QStringLiteral("globe"));
        obj.insert(QStringLiteral("system_icon"), QStringLiteral("folder-remote"));
        return obj;
    }

    std::string canonicalRemoteUri(std::string_view uri) {
        QUrl url(QString::fromUtf8(uri.data(), static_cast<qsizetype>(uri.size())));
        if (!url.isValid() || url.scheme().isEmpty())
            return std::string(uri);
        url.setScheme(url.scheme().toLower());
        url.setHost(url.host().toLower());
        QString path = url.path();
        while (path.size() > 1 && path.endsWith(QLatin1Char('/')))
            path.chop(1);
        url.setPath(path);
        return url.toString().toStdString();
    }

    std::string completePath(std::string_view input, bool showHidden) {
        if (input.empty())
            return {};
        const std::filesystem::path p(input);
        std::filesystem::path       dir;
        std::string                 prefix;
        if (input.ends_with('/')) {
            dir = p;
        } else {
            dir    = p.has_parent_path() ? p.parent_path() : std::filesystem::path("/");
            prefix = p.filename().string();
        }
        std::string prefixLower = prefix;
        for (char& ch : prefixLower)
            ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));

        std::vector<std::string> matches;
        std::error_code          ec;
        auto                     it = std::filesystem::directory_iterator(dir, ec);
        while (!ec && it != std::filesystem::directory_iterator{}) {
            std::error_code dirEc;
            const bool      isDir = it->is_directory(dirEc) && !dirEc;
            const auto      name  = it->path().filename().string();
            it.increment(ec);
            if (!isDir)
                continue;
            if (!showHidden && name.starts_with('.') && !prefix.starts_with('.'))
                continue;
            std::string nameLower = name;
            for (char& ch : nameLower)
                ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            if (nameLower.starts_with(prefixLower))
                matches.push_back(name);
        }

        if (matches.empty())
            return std::string(input);
        if (matches.size() == 1)
            return (dir / matches[0]).string() + "/";

        std::string common = matches[0];
        for (std::size_t i = 1; i < matches.size(); ++i) {
            std::size_t k = 0;
            while (k < common.size() && k < matches[i].size() && common[k] == matches[i][k])
                ++k;
            common.resize(k);
        }
        if (common.size() <= prefix.size())
            return std::string(input);
        return (dir / common).string();
    }

    TResult<std::string> validateName(std::string_view raw) {
        while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.front())) != 0)
            raw.remove_prefix(1);
        while (!raw.empty() && std::isspace(static_cast<unsigned char>(raw.back())) != 0)
            raw.remove_suffix(1);
        if (raw.empty())
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::NameEmpty).toJsonString()});
        if (raw == "." || raw == "..")
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::NameReserved).toJsonString()});
        if (raw.find('/') != std::string_view::npos)
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::NameSlash).toJsonString()});
        if (raw.find('\0') != std::string_view::npos)
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::NameInvalid).toJsonString()});
        if (raw.size() > 255)
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::NameTooLong).toJsonString()});
        return std::string(raw);
    }

    TResult<void> batchRenamePairs(std::span<const std::pair<std::filesystem::path, std::filesystem::path>> pairs) {
        std::set<std::filesystem::path> sources;
        std::set<std::filesystem::path> targets;
        for (const auto& [src, dst] : pairs) {
            sources.insert(src);
            if (!targets.insert(dst).second)
                return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::OutcomeRenameDuplicate).toJsonString()});
        }
        for (const auto& [src, dst] : pairs) {
            if (src == dst)
                continue;
            struct stat st{};
            if (::lstat(dst.c_str(), &st) == 0 && !sources.contains(dst))
                return std::unexpected(SError{EErrorCode::AlreadyExists, SMessage::key(EMessageKey::OutcomeRenameExists).toJsonString()});
        }

        // Two-phase rename via unique temporary names so cycles (a <-> b) succeed atomically.
        std::vector<std::pair<std::filesystem::path, std::filesystem::path>> staged;
        staged.reserve(pairs.size());
        const auto pid = ::getpid();

        auto       rollback = [&]() {
            for (auto it = staged.rbegin(); it != staged.rend(); ++it)
                (void)::rename(it->second.c_str(), it->first.c_str());
        };

        for (std::size_t i = 0; i < pairs.size(); ++i) {
            const auto& [src, dst] = pairs[i];
            if (src == dst)
                continue;
            const auto tmp = src.parent_path() / std::format(".loaf-rename-{}-{}", pid, i);
            if (auto r = CFileOperationRunner::renameNoReplace(src, tmp); !r.has_value()) {
                rollback();
                return r;
            }
            staged.emplace_back(src, tmp);
        }

        std::size_t stageIdx = 0;
        for (const auto& [src, dst] : pairs) {
            if (src == dst)
                continue;
            const auto& tmp = staged[stageIdx++].second;
            if (auto r = CFileOperationRunner::renameNoReplace(tmp, dst); !r.has_value()) {
                // Undo already-completed phase-2 renames and phase-1 staging
                std::size_t done = 0;
                for (const auto& [s2, d2] : pairs) {
                    if (s2 == d2)
                        continue;
                    if (done + 1 >= stageIdx)
                        break;
                    (void)::rename(d2.c_str(), staged[done].second.c_str());
                    ++done;
                }
                rollback();
                return r;
            }
        }
        return {};
    }

    std::string formatSpeed(double bytesPerSec) {
        if (bytesPerSec <= 0.0)
            return {};
        if (bytesPerSec < 1024.0)
            return std::format("{:.0f} B/s", bytesPerSec);
        if (bytesPerSec < 1024.0 * 1024.0)
            return std::format("{:.0f} KB/s", bytesPerSec / 1024.0);
        return std::format("{:.1f} MB/s", bytesPerSec / (1024.0 * 1024.0));
    }

    std::string formatEta(std::uint64_t seconds) {
        if (seconds == 0)
            return {};
        if (seconds < 60)
            return std::format("{}s left", seconds);
        const std::uint64_t mins = seconds / 60;
        const std::uint64_t secs = seconds % 60;
        if (mins < 60)
            return std::format("{}m {}s left", mins, secs);
        const std::uint64_t hours = mins / 60;
        const std::uint64_t rmins = mins % 60;
        return std::format("{}h {}m left", hours, rmins);
    }

    SAdminCommandSpec buildAdminCommand(const std::filesystem::path& pkexec, const std::filesystem::path& exe, const std::filesystem::path& dir, std::string_view snapshotJson) {
        SAdminCommandSpec spec;
        spec.program = pkexec;
        spec.args.emplace_back("env");
        static constexpr std::array<const char*, 5> kDisplayVars = {"WAYLAND_DISPLAY", "DISPLAY", "XDG_RUNTIME_DIR", "XAUTHORITY", "QT_QPA_PLATFORM"};
        for (const char* name : kDisplayVars) {
            if (const char* val = std::getenv(name); val != nullptr && val[0] != '\0')
                spec.args.push_back(std::format("{}={}", name, val));
        }
        spec.args.emplace_back("LOAF_ADMIN=1");
        spec.args.push_back(std::format("{}={}", kAdminSettingsEnv, snapshotJson));
        spec.args.push_back(exe.string());
        spec.args.emplace_back("--new-window");
        spec.args.emplace_back("--");
        spec.args.push_back(dir.string());
        return spec;
    }

    std::optional<std::string> classifyPkexecExit(std::optional<int> exitCode) {
        if (!exitCode.has_value())
            return "pkexec terminated abnormally";
        if (*exitCode == 0)
            return std::nullopt;
        if (*exitCode == 126)
            return "Authentication dismissed";
        if (*exitCode == 127)
            return "Authentication failed or pkexec not found";
        return std::format("pkexec exited with status {}", *exitCode);
    }

} // namespace loaf
