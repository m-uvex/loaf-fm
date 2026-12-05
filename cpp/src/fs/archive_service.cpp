#include "archive_service.hpp"

#include "../core/util.hpp"
#include "file_operation_runner.hpp"

#include "qprocess.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <charconv>
#include <csignal>
#include <format>
#include <sstream>
#include <sys/stat.h>
#include <unistd.h>

namespace loaf {

    namespace {

        constexpr std::size_t   kMaxStdoutBytes         = 64ULL * 1024ULL * 1024ULL;
        constexpr std::size_t   kMaxStderrBytes         = 2ULL * 1024ULL * 1024ULL;
        constexpr std::size_t   kMaxExtractedEntries    = 200000U;
        constexpr std::uint64_t kMaxExtractedTotalBytes = 16ULL * 1024ULL * 1024ULL * 1024ULL;

        std::string             toLowerAscii(std::string_view s) {
            std::string out(s);
            for (char& ch : out)
                ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            return out;
        }

        bool isSafeRelativeMember(std::string_view member) {
            if (member.empty() || member.front() == '/' || member.find('\0') != std::string_view::npos)
                return false;
            const std::filesystem::path p(member);
            if (p.is_absolute())
                return false;
            for (const auto& comp : p) {
                if (comp == "..")
                    return false;
            }
            return true;
        }

        bool isLexicallyInside(const std::filesystem::path& child, const std::filesystem::path& root) {
            const auto normChild = child.lexically_normal();
            const auto normRoot  = root.lexically_normal();
            auto       ic        = normChild.begin();
            auto       ir        = normRoot.begin();
            for (; ir != normRoot.end(); ++ir, ++ic) {
                if (ic == normChild.end() || *ic != *ir)
                    return false;
            }
            return true;
        }

        TResult<void> auditExtractedTree(const std::filesystem::path& stagingRoot) {
            std::error_code                    ec;
            const auto                         canonRoot  = std::filesystem::canonical(stagingRoot, ec);
            const auto                         checkRoot  = ec ? stagingRoot.lexically_normal() : canonRoot;
            std::size_t                        entryCount = 0;
            std::uint64_t                      totalBytes = 0;
            std::vector<std::filesystem::path> stack{stagingRoot};

            while (!stack.empty()) {
                const auto cur = std::move(stack.back());
                stack.pop_back();
                ec.clear();
                auto it = std::filesystem::directory_iterator(cur, ec);
                while (!ec && it != std::filesystem::directory_iterator{}) {
                    if (++entryCount > kMaxExtractedEntries)
                        return std::unexpected(SError{EErrorCode::InvalidArgument, "archive exceeds maximum entry count"});
                    const auto  p = it->path();
                    struct stat st{};
                    if (::lstat(p.c_str(), &st) == 0) {
                        if (S_ISLNK(st.st_mode)) {
                            std::error_code linkEc;
                            const auto      target = std::filesystem::read_symlink(p, linkEc);
                            if (linkEc)
                                return std::unexpected(SError{EErrorCode::InvalidArgument, "unreadable archive symlink"});
                            if (target.is_absolute())
                                return std::unexpected(SError{EErrorCode::InvalidArgument, "archive contains absolute symlink"});
                            const auto resolved = (p.parent_path() / target).lexically_normal();
                            if (!isLexicallyInside(resolved, stagingRoot) && !isLexicallyInside(resolved, checkRoot))
                                return std::unexpected(SError{EErrorCode::InvalidArgument, "archive symlink escapes extraction directory"});
                        } else if (S_ISREG(st.st_mode)) {
                            if (st.st_size > 0) {
                                totalBytes += static_cast<std::uint64_t>(st.st_size);
                                if (totalBytes > kMaxExtractedTotalBytes)
                                    return std::unexpected(SError{EErrorCode::InvalidArgument, "archive exceeds maximum uncompressed size"});
                            }
                        } else if (S_ISDIR(st.st_mode)) {
                            stack.push_back(p);
                        }
                    }
                    it.increment(ec);
                }
            }
            return {};
        }

        bool looksLikePasswordError(std::string_view text) {
            const std::string low = toLowerAscii(text);
            return low.find("wrong password") != std::string::npos || low.find("enter password") != std::string::npos || low.find("cannot open encrypted") != std::string::npos ||
                low.find("password required") != std::string::npos || low.find("encrypted") != std::string::npos;
        }

        std::vector<SArchiveListEntry> parse7zListing(std::string_view output) {
            std::vector<SArchiveListEntry> out;
            std::istringstream             iss{std::string(output)};
            std::string                    line;
            bool                           inBlock = false;
            SArchiveListEntry              cur;
            bool                           hasPath = false;

            auto                           flush = [&]() {
                if (hasPath && !cur.path.empty()) {
                    while (cur.path.starts_with("./"))
                        cur.path.erase(0, 2);
                    while (!cur.path.empty() && cur.path.back() == '/')
                        cur.path.pop_back();
                    if (!cur.path.empty())
                        out.push_back(cur);
                }
                cur     = SArchiveListEntry{};
                hasPath = false;
            };

            while (std::getline(iss, line)) {
                while (!line.empty() && (line.back() == '\r' || line.back() == '\n'))
                    line.pop_back();
                if (line == "----------") {
                    inBlock = true;
                    continue;
                }
                if (!inBlock)
                    continue;
                if (line.empty()) {
                    flush();
                    continue;
                }
                if (line.starts_with("Path = ")) {
                    flush();
                    cur.path = line.substr(7);
                    hasPath  = true;
                } else if (line.starts_with("Folder = ")) {
                    cur.isDir = (line.substr(9) == "+");
                } else if (line.starts_with("Attributes = ")) {
                    if (line.substr(13).starts_with('D'))
                        cur.isDir = true;
                } else if (line.starts_with("Size = ")) {
                    std::uint64_t          sz = 0;
                    const std::string_view v  = std::string_view(line).substr(7);
                    if (std::from_chars(v.data(), v.data() + v.size(), sz).ec == std::errc{})
                        cur.size = sz;
                } else if (line.starts_with("Modified = ")) {
                    cur.modified = line.substr(11);
                }
            }
            flush();
            return withImpliedArchiveDirs(std::move(out));
        }

    } // namespace

    std::optional<EArchiveKind> CArchiveService::kindOf(const std::filesystem::path& path) {
        const std::string lower = toLowerAscii(path.filename().string());
        if (lower.ends_with(".tar.gz") || lower.ends_with(".tgz"))
            return EArchiveKind::TarGz;
        if (lower.ends_with(".tar.xz") || lower.ends_with(".txz"))
            return EArchiveKind::TarXz;
        if (lower.ends_with(".tar.bz2") || lower.ends_with(".tbz2"))
            return EArchiveKind::TarBz2;
        if (lower.ends_with(".tar.zst") || lower.ends_with(".tzst"))
            return EArchiveKind::TarZst;
        if (lower.ends_with(".tar"))
            return EArchiveKind::Tar;
        if (lower.ends_with(".zip") || lower.ends_with(".jar") || lower.ends_with(".apk"))
            return EArchiveKind::Zip;
        if (lower.ends_with(".7z"))
            return EArchiveKind::SevenZip;
        if (lower.ends_with(".rar"))
            return EArchiveKind::Rar;
        if (lower.ends_with(".cpio"))
            return EArchiveKind::Cpio;
        if (lower.ends_with(".iso"))
            return EArchiveKind::Iso;
        return std::nullopt;
    }

    std::string CArchiveService::baseName(const std::filesystem::path& path) {
        const std::string                                name      = path.filename().string();
        const std::string                                lower     = toLowerAscii(name);
        static constexpr std::array<std::string_view, 4> kCompound = {".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2"};
        for (const auto ext : kCompound) {
            if (lower.ends_with(ext) && name.size() > ext.size())
                return name.substr(0, name.size() - ext.size());
        }
        const std::size_t dot = name.rfind('.');
        if (dot != std::string::npos && dot > 0)
            return name.substr(0, dot);
        return name;
    }

    std::optional<std::filesystem::path> CArchiveService::sevenZipBinary() {
        static constexpr std::array<std::string_view, 3> kNames = {"7zz", "7z", "7za"};
        return whichAny(kNames);
    }

    TResult<std::string> CArchiveService::runTool(const QString& program, const QStringList& args, const QString& workingDir, std::optional<std::string_view> stdinData,
                                                  std::function_ref<bool()> cancelled) {
        QProcess proc;
        proc.setProgram(program);
        proc.setArguments(args);
        if (!workingDir.isEmpty())
            proc.setWorkingDirectory(workingDir);
        // Detach from any controlling TTY so tools like p7zip read passwords from stdin instead of blocking on /dev/tty.
        proc.setChildProcessModifier([]() { ::setsid(); });
        proc.start();
        if (!proc.waitForStarted(5000))
            return std::unexpected(SError{EErrorCode::MissingTool, proc.errorString().toStdString()});

        if (stdinData.has_value()) {
            proc.write(stdinData->data(), static_cast<qint64>(stdinData->size()));
            proc.closeWriteChannel();
        } else {
            proc.closeWriteChannel();
        }

        std::string stdoutText;
        std::string stderrText;
        bool        outputOverflow = false;
        auto        drainPipes     = [&]() {
            const QByteArray outChunk = proc.readAllStandardOutput();
            if (!outChunk.isEmpty()) {
                if (stdoutText.size() + static_cast<std::size_t>(outChunk.size()) > kMaxStdoutBytes)
                    outputOverflow = true;
                else
                    stdoutText.append(outChunk.constData(), static_cast<std::size_t>(outChunk.size()));
            }
            const QByteArray errChunk = proc.readAllStandardError();
            if (!errChunk.isEmpty() && stderrText.size() < kMaxStderrBytes) {
                const std::size_t take = std::min(static_cast<std::size_t>(errChunk.size()), kMaxStderrBytes - stderrText.size());
                stderrText.append(errChunk.constData(), take);
            }
        };

        auto killGroup = [&]() {
            const qint64 pid = proc.processId();
            if (pid > 0)
                (void)::kill(-static_cast<pid_t>(pid), SIGKILL);
            proc.kill();
            proc.waitForFinished(2000);
        };

        while (proc.state() != QProcess::NotRunning) {
            drainPipes();
            if (outputOverflow) {
                killGroup();
                return std::unexpected(SError{EErrorCode::IoError, "archive tool output exceeded limit"});
            }
            if (cancelled()) {
                killGroup();
                return std::unexpected(SError{EErrorCode::Cancelled, "cancelled"});
            }
            proc.waitForFinished(50);
        }
        drainPipes();
        if (outputOverflow)
            return std::unexpected(SError{EErrorCode::IoError, "archive tool output exceeded limit"});

        if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
            const std::string combined = stderrText.empty() ? stdoutText : stderrText;
            if (looksLikePasswordError(combined) || looksLikePasswordError(stdoutText))
                return std::unexpected(SError{EErrorCode::NeedPassword, combined});
            return std::unexpected(SError{EErrorCode::IoError, combined});
        }
        return stdoutText;
    }

    TResult<void> CArchiveService::compress(const std::filesystem::path& archivePath, std::span<const std::filesystem::path> sources, std::string_view format,
                                            std::string_view password, std::function_ref<bool()> cancelled) {
        if (sources.empty())
            return std::unexpected(SError{EErrorCode::InvalidArgument, "no sources to compress"});

        const std::filesystem::path baseDir = sources.front().parent_path();
        QStringList                 members;
        for (const auto& s : sources)
            members << QStringLiteral("./") + QString::fromStdString(s.filename().string());

        const QString qArchive       = QString::fromStdString(archivePath.string());
        const QString qBaseDir       = QString::fromStdString(baseDir.string());
        auto          cleanupPartial = [&]() {
            std::error_code ec;
            std::filesystem::remove(archivePath, ec);
        };

        if (format == "tar" || format == "tar.gz" || format == "tar.xz" || format == "tar.bz2" || format == "tar.zst") {
            const auto tarBin = which("tar");
            if (!tarBin.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "tar"});
            QStringList args;
            args << QStringLiteral("--force-local");
            if (format == "tar")
                args << QStringLiteral("-cf");
            else if (format == "tar.gz")
                args << QStringLiteral("-czf");
            else if (format == "tar.xz")
                args << QStringLiteral("-cJf");
            else if (format == "tar.bz2")
                args << QStringLiteral("-cjf");
            else
                args << QStringLiteral("--zstd") << QStringLiteral("-cf");
            args << qArchive << QStringLiteral("--") << members;
            auto r = runTool(QString::fromStdString(tarBin->string()), args, qBaseDir, std::nullopt, cancelled);
            if (!r.has_value()) {
                cleanupPartial();
                return std::unexpected(r.error());
            }
            return {};
        }

        if (format == "7z" || format == "zip_encrypted" || (!password.empty() && format == "zip")) {
            const auto sz = sevenZipBinary();
            if (!sz.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "7z"});
            QStringList args;
            args << QStringLiteral("a") << QStringLiteral("-y") << QStringLiteral("-bd") << (format == "7z" ? QStringLiteral("-t7z") : QStringLiteral("-tzip"));
            if (format != "7z" && !password.empty())
                args << QStringLiteral("-mem=AES256");
            std::optional<std::string> stdinPw;
            if (!password.empty()) {
                args << QStringLiteral("-p");
                if (format == "7z")
                    args << QStringLiteral("-mhe=on");
                stdinPw = std::format("{}\n{}\n", password, password);
            }
            args << QStringLiteral("--") << qArchive << members;
            auto r = runTool(QString::fromStdString(sz->string()), args, qBaseDir, stdinPw ? std::optional<std::string_view>(*stdinPw) : std::nullopt, cancelled);
            if (!r.has_value()) {
                cleanupPartial();
                return std::unexpected(r.error());
            }
            return {};
        }

        if (format == "zip") {
            if (const auto sz = sevenZipBinary(); sz.has_value()) {
                QStringList args;
                args << QStringLiteral("a") << QStringLiteral("-tzip") << QStringLiteral("--") << qArchive << members;
                auto r = runTool(QString::fromStdString(sz->string()), args, qBaseDir, std::nullopt, cancelled);
                if (!r.has_value()) {
                    cleanupPartial();
                    return std::unexpected(r.error());
                }
                return {};
            }
            const auto zipBin = which("zip");
            if (!zipBin.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "zip"});
            const QString safeArchive = qArchive.startsWith(QLatin1Char('-')) ? (QStringLiteral("./") + qArchive) : qArchive;
            QStringList   args;
            args << QStringLiteral("-r") << QStringLiteral("-q") << QStringLiteral("-y") << safeArchive << QStringLiteral("--") << members;
            auto r = runTool(QString::fromStdString(zipBin->string()), args, qBaseDir, std::nullopt, cancelled);
            if (!r.has_value()) {
                cleanupPartial();
                return std::unexpected(r.error());
            }
            return {};
        }

        return std::unexpected(SError{EErrorCode::Unsupported, "unsupported archive format"});
    }

    TResult<void> CArchiveService::extract(const std::filesystem::path& archivePath, const std::filesystem::path& destDir, std::string_view password,
                                           std::function_ref<bool()> cancelled) {
        const auto kind = kindOf(archivePath);
        if (!kind.has_value())
            return std::unexpected(SError{EErrorCode::Unsupported, "not an archive"});

        std::error_code ec;
        std::filesystem::create_directories(destDir, ec);
        if (ec)
            return std::unexpected(SError{EErrorCode::IoError, ec.message()});

        const QString qArchive = QString::fromStdString(archivePath.string());
        const QString qDest    = QString::fromStdString(destDir.string());

        if (*kind == EArchiveKind::Tar || *kind == EArchiveKind::TarGz || *kind == EArchiveKind::TarXz || *kind == EArchiveKind::TarBz2 || *kind == EArchiveKind::TarZst) {
            const auto tarBin = which("tar");
            if (!tarBin.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "tar"});
            QStringList args;
            args << QStringLiteral("--force-local") << QStringLiteral("--no-same-owner") << QStringLiteral("--no-same-permissions");
            if (*kind == EArchiveKind::TarZst)
                args << QStringLiteral("--zstd");
            args << QStringLiteral("-xf") << qArchive << QStringLiteral("-C") << qDest;
            auto r = runTool(QString::fromStdString(tarBin->string()), args, {}, std::nullopt, cancelled);
            if (!r.has_value())
                return std::unexpected(r.error());
            return {};
        }

        if (const auto sz = sevenZipBinary(); sz.has_value()) {
            QStringList args;
            args << QStringLiteral("x") << QStringLiteral("-y") << QStringLiteral("-bd") << (QStringLiteral("-o") + qDest);
            // Without -p, 7-Zip asks for a password on stdin only when needed (-p alone means empty password).
            std::optional<std::string> stdinPw;
            if (!password.empty())
                stdinPw = std::format("{}\n", password);
            else
                stdinPw = "\n";
            args << QStringLiteral("--") << qArchive;
            auto r = runTool(QString::fromStdString(sz->string()), args, {}, stdinPw ? std::optional<std::string_view>(*stdinPw) : std::nullopt, cancelled);
            if (!r.has_value())
                return std::unexpected(r.error());
            return {};
        }

        return std::unexpected(SError{EErrorCode::MissingTool, "7z"});
    }

    TResult<std::vector<SArchiveListEntry>> CArchiveService::list(const std::filesystem::path& archivePath, std::string_view password) {
        const auto kind = kindOf(archivePath);
        if (!kind.has_value())
            return std::unexpected(SError{EErrorCode::Unsupported, "not an archive"});

        const QString qArchive = QString::fromStdString(archivePath.string());
        auto          never    = []() { return false; };

        if (*kind == EArchiveKind::Tar || *kind == EArchiveKind::TarGz || *kind == EArchiveKind::TarXz || *kind == EArchiveKind::TarBz2 || *kind == EArchiveKind::TarZst) {
            const auto tarBin = which("tar");
            if (!tarBin.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "tar"});
            QStringList args;
            args << QStringLiteral("--force-local");
            if (*kind == EArchiveKind::TarZst)
                args << QStringLiteral("--zstd");
            args << QStringLiteral("-tvf") << qArchive;
            const auto out = runTool(QString::fromStdString(tarBin->string()), args, {}, std::nullopt, never);
            if (!out.has_value())
                return std::unexpected(out.error());
            return withImpliedArchiveDirs(parseTarListing(*out));
        }

        if (const auto sz = sevenZipBinary(); sz.has_value()) {
            QStringList args;
            args << QStringLiteral("l") << QStringLiteral("-slt");
            std::optional<std::string> stdinPw;
            if (!password.empty())
                stdinPw = std::format("{}\n", password);
            else
                stdinPw = "\n";
            args << QStringLiteral("--") << qArchive;
            const auto out = runTool(QString::fromStdString(sz->string()), args, {}, stdinPw ? std::optional<std::string_view>(*stdinPw) : std::nullopt, never);
            if (!out.has_value())
                return std::unexpected(out.error());
            return parse7zListing(*out);
        }

        return std::unexpected(SError{EErrorCode::MissingTool, "7z"});
    }

    TResult<std::filesystem::path> CArchiveService::extractMember(const std::filesystem::path& archivePath, std::string_view member, const std::filesystem::path& destDir,
                                                                  std::string_view password) {
        if (!isSafeRelativeMember(member))
            return std::unexpected(SError{EErrorCode::InvalidArgument, "unsafe archive member path"});
        const auto kind = kindOf(archivePath);
        if (!kind.has_value())
            return std::unexpected(SError{EErrorCode::Unsupported, "not an archive"});

        std::error_code ec;
        std::filesystem::create_directories(destDir, ec);
        if (ec)
            return std::unexpected(SError{EErrorCode::IoError, ec.message()});
        const auto    canonDest = std::filesystem::canonical(destDir, ec);
        const QString qArchive  = QString::fromStdString(archivePath.string());
        const QString qDest     = QString::fromStdString(destDir.string());
        auto          never     = []() { return false; };

        auto          verifyOutput = [&](const std::filesystem::path& outPath) -> TResult<std::filesystem::path> {
            struct stat st{};
            if (::lstat(outPath.c_str(), &st) != 0)
                return std::unexpected(SError{EErrorCode::NotFound, "extracted member not found"});
            if (S_ISLNK(st.st_mode))
                return std::unexpected(SError{EErrorCode::InvalidArgument, "archive member is a symlink"});
            std::error_code checkEc;
            const auto      canonOut = std::filesystem::canonical(outPath, checkEc);
            if (checkEc || (!ec && !isLexicallyInside(canonOut, canonDest)))
                return std::unexpected(SError{EErrorCode::InvalidArgument, "extracted member escapes destination"});
            return outPath;
        };

        if (*kind == EArchiveKind::Tar || *kind == EArchiveKind::TarGz || *kind == EArchiveKind::TarXz || *kind == EArchiveKind::TarBz2 || *kind == EArchiveKind::TarZst) {
            const auto tarBin = which("tar");
            if (!tarBin.has_value())
                return std::unexpected(SError{EErrorCode::MissingTool, "tar"});
            // Try exact member name and "./" prefixed member name
            for (const std::string& cand : {std::string(member), std::string("./") + std::string(member)}) {
                QStringList args;
                args << QStringLiteral("--force-local") << QStringLiteral("--no-same-owner") << QStringLiteral("--no-same-permissions");
                if (*kind == EArchiveKind::TarZst)
                    args << QStringLiteral("--zstd");
                args << QStringLiteral("-xf") << qArchive << QStringLiteral("-C") << qDest << QStringLiteral("--") << QString::fromStdString(cand);
                if (runTool(QString::fromStdString(tarBin->string()), args, {}, std::nullopt, never).has_value()) {
                    const auto verified = verifyOutput(destDir / member);
                    if (verified.has_value())
                        return verified;
                    if (verified.error().code != EErrorCode::NotFound)
                        return verified;
                }
            }
            return std::unexpected(SError{EErrorCode::NotFound, "member not found in tar archive"});
        }

        if (const auto sz = sevenZipBinary(); sz.has_value()) {
            QStringList args;
            args << QStringLiteral("x") << QStringLiteral("-y") << QStringLiteral("-bd") << (QStringLiteral("-o") + qDest);
            std::optional<std::string> stdinPw;
            if (!password.empty())
                stdinPw = std::format("{}\n", password);
            else
                stdinPw = "\n";
            args << QStringLiteral("--") << qArchive << QString::fromUtf8(member.data(), static_cast<qsizetype>(member.size()));
            const auto r = runTool(QString::fromStdString(sz->string()), args, {}, stdinPw ? std::optional<std::string_view>(*stdinPw) : std::nullopt, never);
            if (!r.has_value())
                return std::unexpected(r.error());
            return verifyOutput(destDir / member);
        }

        return std::unexpected(SError{EErrorCode::MissingTool, "7z"});
    }

    TResult<std::vector<std::filesystem::path>> CArchiveService::extractSafely(const std::filesystem::path& archivePath, const std::filesystem::path& targetDir, bool toFolder,
                                                                               std::string_view password, std::uint64_t opId, std::function_ref<bool()> cancelled) {
        const auto staging = targetDir / std::format(".loaf-extract-{}-{}", ::getpid(), opId);
        auto       cleanup = [&]() { (void)CFileOperationRunner::removeTree(staging); };

        if (auto r = extract(archivePath, staging, password, cancelled); !r.has_value()) {
            cleanup();
            return std::unexpected(r.error());
        }
        if (auto audit = auditExtractedTree(staging); !audit.has_value()) {
            cleanup();
            return std::unexpected(audit.error());
        }

        std::vector<std::filesystem::path> topEntries;
        std::error_code                    ec;
        auto                               it = std::filesystem::directory_iterator(staging, ec);
        while (!ec && it != std::filesystem::directory_iterator{}) {
            topEntries.push_back(it->path());
            it.increment(ec);
        }

        std::vector<std::filesystem::path> placed;
        if (toFolder) {
            const std::string folderName = baseName(archivePath);
            if (topEntries.size() == 1 && std::filesystem::is_directory(topEntries[0], ec)) {
                auto p = CFileOperationRunner::placeUnique(topEntries[0], targetDir, topEntries[0].filename().string());
                cleanup();
                if (!p.has_value())
                    return std::unexpected(p.error());
                placed.push_back(std::move(*p));
                return placed;
            }
            auto p = CFileOperationRunner::placeUnique(staging, targetDir, folderName);
            if (!p.has_value()) {
                cleanup();
                return std::unexpected(p.error());
            }
            placed.push_back(std::move(*p));
            return placed;
        }

        for (const auto& entry : topEntries) {
            auto p = CFileOperationRunner::placeUnique(entry, targetDir, entry.filename().string());
            if (!p.has_value()) {
                cleanup();
                return std::unexpected(p.error());
            }
            placed.push_back(std::move(*p));
        }
        cleanup();
        return placed;
    }

    std::vector<SArchiveListEntry> CArchiveService::parseTarListing(std::string_view output) {
        std::vector<SArchiveListEntry> out;
        std::istringstream             iss{std::string(output)};
        std::string                    line;
        while (std::getline(iss, line)) {
            if (line.empty())
                continue;
            // Format: perms owner/group size YYYY-MM-DD HH:MM[:SS] path [-> link]
            std::istringstream ls(line);
            std::string        perms;
            std::string        owner;
            std::string        sizeStr;
            std::string        dateStr;
            std::string        timeStr;
            if (!(ls >> perms >> owner >> sizeStr >> dateStr >> timeStr))
                continue;

            std::string rest;
            std::getline(ls, rest);
            while (!rest.empty() && std::isspace(static_cast<unsigned char>(rest.front())) != 0)
                rest.erase(rest.begin());
            if (perms.starts_with('l')) {
                if (const std::size_t arrow = rest.find(" -> "); arrow != std::string::npos)
                    rest.resize(arrow);
            }
            while (rest.starts_with("./"))
                rest.erase(0, 2);
            while (!rest.empty() && rest.back() == '/')
                rest.pop_back();
            if (rest.empty())
                continue;

            std::uint64_t size = 0;
            (void)std::from_chars(sizeStr.data(), sizeStr.data() + sizeStr.size(), size);
            const bool isDir = !perms.empty() && perms[0] == 'd';
            out.push_back(SArchiveListEntry{rest, isDir, size, dateStr + " " + timeStr});
        }
        return out;
    }

} // namespace loaf
