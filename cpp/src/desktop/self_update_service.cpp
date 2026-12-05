#include "self_update_service.hpp"

#include "../core/settings_store.hpp"

#include "qcryptographichash.h"
#include "qfile.h"
#include "qprocess.h"

#include <sys/stat.h>
#include <unistd.h>

#include <cctype>
#include <format>
#include <sstream>

namespace loaf {
    namespace {

        std::string toLowerCopy(std::string_view s) {
            std::string out(s);
            for (char& c : out)
                c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            return out;
        }

    } // namespace

    std::string CSelfUpdateService::buildLabel() {
        if (std::string_view(LOAF_CHANNEL) == "nightly")
            return std::format("Nightly {}", LOAF_BUILD_COMMIT);
        return LOAF_VERSION;
    }

    std::string CSelfUpdateService::channel() {
        const auto saved = CSettingsStore::get("updateChannel");
        if (saved && (*saved == "stable" || *saved == "nightly"))
            return *saved;
        return LOAF_CHANNEL;
    }

    bool CSelfUpdateService::wantedAsset(EInstallKind kind, std::string_view channel, std::string_view assetName) {
        const bool nightly = channel == "nightly";
        if (kind == EInstallKind::Standalone) {
            if (nightly)
                return assetName == "loaf-nightly-linux-x86_64";
            return assetName.starts_with("loaf-v") && assetName.ends_with("-linux-x86_64");
        }
        const bool hasNightly = assetName.find("nightly") != std::string_view::npos;
        return assetName.starts_with("Loaf-") && assetName.ends_with("-x86_64.AppImage") && nightly == hasNightly;
    }

    std::unordered_map<std::string, std::string> CSelfUpdateService::parseChecksums(std::string_view text) {
        std::unordered_map<std::string, std::string> out;
        std::istringstream                           ss{std::string(text)};
        std::string                                  line;
        while (std::getline(ss, line)) {
            std::istringstream ls(line);
            std::string        hash;
            std::string        name;
            if (!(ls >> hash >> name))
                continue;
            while (!name.empty() && name.front() == '*')
                name.erase(name.begin());
            out.emplace(std::move(name), toLowerCopy(hash));
        }
        return out;
    }

    TResult<std::string> CSelfUpdateService::sha256OfFile(const std::filesystem::path& path) {
        QFile file(QString::fromStdString(path.string()));
        if (!file.open(QIODevice::ReadOnly))
            return std::unexpected(SError::io("Could not read " + path.string()));
        QCryptographicHash hash(QCryptographicHash::Sha256);
        if (!hash.addData(&file))
            return std::unexpected(SError::io("Could not hash " + path.string()));
        return hash.result().toHex().toLower().toStdString();
    }

    TResult<void> CSelfUpdateService::installFile(const SUpdateTarget& target, std::string_view url, std::string_view expectedSha256) {
        const auto dir = target.path.parent_path();
        if (dir.empty())
            return std::unexpected(SError::invalidArgument("Loaf's folder is unknown"));
        const auto      tmp = dir / std::format(".loaf-update-{}", ::getpid());

        std::error_code ec;
        if (url.starts_with("file://")) {
            const std::filesystem::path src(url.substr(7));
            std::filesystem::copy_file(src, tmp, std::filesystem::copy_options::overwrite_existing, ec);
            if (ec) {
                std::filesystem::remove(tmp, ec);
                return std::unexpected(SError::io("The download failed. Nothing was changed."));
            }
        } else if (url.starts_with("https://")) {
            QProcess proc;
            proc.start(QStringLiteral("curl"),
                       {QStringLiteral("-fsSL"), QStringLiteral("--proto"), QStringLiteral("=https"), QStringLiteral("--proto-redir"), QStringLiteral("=https"),
                        QStringLiteral("--tlsv1.2"), QStringLiteral("--max-time"), QStringLiteral("900"), QStringLiteral("-o"), QString::fromStdString(tmp.string()),
                        QStringLiteral("--"), QString::fromUtf8(url.data(), static_cast<qsizetype>(url.size()))});
            if (!proc.waitForFinished(900000) || proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
                std::filesystem::remove(tmp, ec);
                return std::unexpected(SError::io("The download failed. Nothing was changed."));
            }
        } else {
            return std::unexpected(SError::invalidArgument("Update URL must use HTTPS"));
        }

        const auto got = sha256OfFile(tmp);
        if (!got) {
            std::filesystem::remove(tmp, ec);
            return std::unexpected(got.error());
        }
        if (*got != expectedSha256) {
            std::filesystem::remove(tmp, ec);
            return std::unexpected(SError::io("The download did not match SHA256SUMS. Nothing was changed."));
        }

        if (::chmod(tmp.c_str(), 0755) != 0) {
            std::filesystem::remove(tmp, ec);
            return std::unexpected(SError::io("Could not set permissions on update"));
        }

        QProcess probe;
        probe.start(QString::fromStdString(tmp.string()), {QStringLiteral("--version")});
        const bool runs = probe.waitForFinished(5000) && probe.exitStatus() == QProcess::NormalExit && probe.exitCode() == 0 && probe.readAllStandardOutput().startsWith("loaf ");
        if (!runs) {
            std::filesystem::remove(tmp, ec);
            return std::unexpected(SError::io("The new build would not start on this system (it may need libraries that are not installed). Nothing was changed."));
        }

        const std::filesystem::path previous(target.path.string() + ".previous");
        std::filesystem::remove(previous, ec);
        std::filesystem::rename(target.path, previous, ec);
        if (ec) {
            std::filesystem::remove(tmp, ec);
            return std::unexpected(SError::io("Could not move the current copy aside"));
        }
        std::filesystem::rename(tmp, target.path, ec);
        if (ec) {
            std::error_code rbEc;
            std::filesystem::rename(previous, target.path, rbEc);
            std::filesystem::remove(tmp, rbEc);
            return std::unexpected(SError::io("Could not put the new copy in place"));
        }
        return {};
    }

} // namespace loaf
