#include "file_info_provider.hpp"

#include "../core/message.hpp"
#include "../core/util.hpp"
#include "../fs/archive_service.hpp"
#include "../fs/directory_scanner.hpp"
#include "../fs/trash_service.hpp"
#include "drive_manager.hpp"
#include "icon_resolver.hpp"

#include "qimagereader.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qmimedatabase.h"
#include "qmimetype.h"
#include "qprocess.h"

#include <cerrno>
#include <fcntl.h>
#include <grp.h>
#include <pwd.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <ctime>
#include <format>
#include <fstream>
#include <sstream>

namespace loaf {
    namespace {

        constexpr std::array<SColumnDef, 38> kExtraColumns = {{
            {"extension", "Extension", "File System", 84, true, true, false},
            {"created", "Date Created", "File System", 145, true, false, false},
            {"accessed", "Date Accessed", "File System", 145, false, false, false},
            {"permissions", "Permissions", "File System", 96, true, true, false},
            {"owner", "Owner", "File System", 96, false, true, false},
            {"group", "Group", "File System", 96, false, true, false},
            {"symlink_target", "Link Target", "File System", 150, false, true, false},
            {"links", "Hard Links", "File System", 84, false, false, false},
            {"inode", "Inode", "File System", 100, false, true, false},
            {"mime_type", "MIME Type", "File System", 140, false, true, true},
            {"dimensions", "Dimensions", "Camera & Photo", 110, true, false, true},
            {"date_taken", "Date Taken", "Camera & Photo", 145, true, false, true},
            {"camera_make", "Camera Make", "Camera & Photo", 115, false, true, true},
            {"camera_model", "Camera Model", "Camera & Photo", 130, true, true, true},
            {"camera_id", "Camera ID", "Camera & Photo", 125, true, true, true},
            {"iso", "ISO Speed", "Camera & Photo", 84, true, true, true},
            {"aperture", "F-Stop", "Camera & Photo", 80, true, true, true},
            {"exposure_time", "Exposure Time", "Camera & Photo", 105, false, true, true},
            {"focal_length", "Focal Length", "Camera & Photo", 100, false, true, true},
            {"lens_model", "Lens Model", "Camera & Photo", 140, false, true, true},
            {"flash", "Flash Mode", "Camera & Photo", 110, false, true, true},
            {"gps", "GPS Coordinates", "Camera & Photo", 155, false, true, true},
            {"color_space", "Color Space", "Camera & Photo", 100, false, true, true},
            {"orientation", "Orientation", "Camera & Photo", 110, false, true, true},
            {"duration", "Duration", "Audio & Video", 88, true, false, true},
            {"bitrate", "Bitrate", "Audio & Video", 96, false, false, true},
            {"frame_rate", "Frame Rate", "Audio & Video", 92, false, false, true},
            {"video_codec", "Video Codec", "Audio & Video", 105, false, true, true},
            {"audio_codec", "Audio Codec", "Audio & Video", 105, false, true, true},
            {"title", "Title", "Audio & Video", 140, false, true, true},
            {"artist", "Artist", "Audio & Video", 125, true, true, true},
            {"album", "Album", "Audio & Video", 125, false, true, true},
            {"genre", "Genre", "Audio & Video", 100, false, true, true},
            {"track", "Track #", "Audio & Video", 76, false, true, true},
            {"year", "Year", "Audio & Video", 72, false, false, true},
            {"author", "Author", "Document", 125, true, true, true},
            {"pages", "Pages", "Document", 76, false, false, true},
            {"creator_tool", "Program Name", "Document", 130, false, true, true},
        }};

        std::string                          hexEncodePath(std::string_view path) {
            static constexpr char kHex[] = "0123456789abcdef";
            std::string           out;
            out.reserve(path.size() * 2);
            for (const char raw : path) {
                const auto c = static_cast<unsigned char>(raw);
                out.push_back(kHex[(c >> 4U) & 0x0FU]);
                out.push_back(kHex[c & 0x0FU]);
            }
            return out;
        }

        std::string userName(std::uint32_t uid) {
            std::vector<char> buf(4096);
            struct passwd     pw{};
            struct passwd*    out = nullptr;
            if (::getpwuid_r(uid, &pw, buf.data(), buf.size(), &out) == 0 && out != nullptr && pw.pw_name != nullptr)
                return pw.pw_name;
            return std::to_string(uid);
        }

        std::string groupName(std::uint32_t gid) {
            std::vector<char> buf(4096);
            struct group      gr{};
            struct group*     out = nullptr;
            if (::getgrgid_r(gid, &gr, buf.data(), buf.size(), &out) == 0 && out != nullptr && gr.gr_name != nullptr)
                return gr.gr_name;
            return std::to_string(gid);
        }

        std::string formatTimestamp(std::int64_t secs) {
            if (secs <= 0)
                return {};
            const auto t = static_cast<std::time_t>(secs);
            std::tm    tm{};
            if (::localtime_r(&t, &tm) == nullptr)
                return {};
            return std::format("{:04d}-{:02d}-{:02d} {:02d}:{:02d}", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min);
        }

        bool isPathUnderMount(std::string_view target, std::string_view mountPoint) {
            if (mountPoint.empty())
                return false;
            if (mountPoint == "/")
                return target.starts_with('/');
            if (target == mountPoint)
                return true;
            return target.size() > mountPoint.size() && target.starts_with(mountPoint) && target[mountPoint.size()] == '/';
        }

        std::optional<std::tuple<std::string, std::string, std::string>> mountOf(const std::filesystem::path& path) {
            std::error_code   ec;
            const auto        canon  = std::filesystem::canonical(path, ec);
            const std::string target = ec ? path.string() : canon.string();

            std::ifstream     in("/proc/self/mounts");
            if (!in.is_open())
                return std::nullopt;
            std::ostringstream content;
            content << in.rdbuf();
            return CFileInfoProvider::matchMountFromTable(target, content.str());
        }

        std::string jsonFieldStr(const QJsonObject& obj, std::initializer_list<const char*> keys) {
            for (const char* k : keys) {
                const QJsonValue v = obj.value(QLatin1StringView(k));
                if (v.isString()) {
                    const QString s = v.toString().trimmed();
                    if (!s.isEmpty())
                        return s.toStdString();
                } else if (v.isDouble()) {
                    return QString::number(v.toDouble(), 'g', 15).toStdString();
                }
            }
            return {};
        }

        // Trim trailing incomplete UTF-8 sequence if buffer was cut mid-character.
        std::size_t validUtf8PrefixLength(std::string_view bytes) {
            if (bytes.empty())
                return 0;
            std::size_t end = bytes.size();
            // Walk back at most 3 continuation bytes (10xxxxxx).
            std::size_t back = 0;
            while (back < 3 && end > 0 && (static_cast<unsigned char>(bytes[end - 1]) & 0xC0U) == 0x80U) {
                --end;
                ++back;
            }
            if (end == 0)
                return bytes.size();
            const auto  lead     = static_cast<unsigned char>(bytes[end - 1]);
            std::size_t expected = 1;
            if ((lead & 0x80U) == 0x00U)
                expected = 1;
            else if ((lead & 0xE0U) == 0xC0U)
                expected = 2;
            else if ((lead & 0xF0U) == 0xE0U)
                expected = 3;
            else if ((lead & 0xF8U) == 0xF0U)
                expected = 4;
            else
                return bytes.size();

            const std::size_t available = bytes.size() - (end - 1);
            if (available < expected)
                return end - 1;
            return bytes.size();
        }

    } // namespace

    std::string_view CFileInfoProvider::previewLanguage(std::string_view ext) {
        if (ext == "md" || ext == "markdown")
            return "markdown";
        if (ext == "rs")
            return "rust";
        if (ext == "py" || ext == "pyw")
            return "python";
        if (ext == "js" || ext == "mjs" || ext == "cjs" || ext == "ts" || ext == "jsx" || ext == "tsx")
            return "javascript";
        if (ext == "c" || ext == "h")
            return "c";
        if (ext == "cpp" || ext == "cc" || ext == "cxx" || ext == "hpp" || ext == "hh")
            return "cpp";
        if (ext == "java" || ext == "kt" || ext == "kts" || ext == "scala")
            return "java";
        if (ext == "go")
            return "go";
        if (ext == "sh" || ext == "bash" || ext == "zsh" || ext == "fish" || ext == "nu" || ext == "ps1" || ext == "bat" || ext == "cmd")
            return "shell";
        if (ext == "nix")
            return "nix";
        if (ext == "lua")
            return "lua";
        if (ext == "sql")
            return "sql";
        if (ext == "html" || ext == "htm" || ext == "xml" || ext == "svg" || ext == "qml" || ext == "xhtml")
            return "markup";
        if (ext == "css" || ext == "scss" || ext == "sass" || ext == "less")
            return "css";
        if (ext == "json" || ext == "json5" || ext == "jsonc")
            return "json";
        if (ext == "yaml" || ext == "yml" || ext == "toml" || ext == "ini" || ext == "conf" || ext == "cfg" || ext == "properties")
            return "yaml";
        if (ext == "rb" || ext == "php" || ext == "swift" || ext == "hs" || ext == "ml" || ext == "ex" || ext == "exs" || ext == "erl" || ext == "clj" || ext == "zig" ||
            ext == "dart" || ext == "r" || ext == "jl")
            return "c_like";
        return "text";
    }

    SReadHeadResult CFileInfoProvider::readHead(const std::filesystem::path& path) {
        CScopedFd fd(::open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC));
        if (!fd.isValid())
            return {};
        struct stat st{};
        if (::fstat(fd.get(), &st) != 0 || !S_ISREG(st.st_mode))
            return {};
        const std::uint64_t len    = st.st_size > 0 ? static_cast<std::uint64_t>(st.st_size) : 0ULL;
        const std::size_t   toRead = static_cast<std::size_t>(std::min<std::uint64_t>(kPreviewBytes, len > 0 ? len : kPreviewBytes));

        std::string         buf(toRead, '\0');
        std::size_t         totalRead = 0;
        while (totalRead < toRead) {
            const ssize_t n = ::read(fd.get(), buf.data() + totalRead, toRead - totalRead);
            if (n < 0) {
                if (errno == EINTR)
                    continue;
                break;
            }
            if (n == 0)
                break;
            totalRead += static_cast<std::size_t>(n);
        }
        buf.resize(totalRead);
        const bool        truncated = len > kPreviewBytes;

        const std::size_t checkLen = std::min<std::size_t>(buf.size(), 8192);
        const bool        binary   = std::find(buf.begin(), buf.begin() + static_cast<std::ptrdiff_t>(checkLen), '\0') != buf.begin() + static_cast<std::ptrdiff_t>(checkLen);
        if (binary)
            return {{}, truncated, true};

        const std::size_t validLen = validUtf8PrefixLength(buf);
        buf.resize(validLen);
        return {std::move(buf), truncated, false};
    }

    SQuickLook CFileInfoProvider::quickLook(const std::filesystem::path& path) {
        SQuickLook q;
        q.name = path.filename().string();
        q.path = path.string();
        q.kind = "none";
        q.note = SMessage::key(EMessageKey::InfoNoPreview).toJsonString();

        struct stat st{};
        if (::stat(path.c_str(), &st) != 0) {
            q.note = SMessage::key(EMessageKey::InfoMissing).toJsonString();
            return q;
        }
        q.modified = static_cast<std::int64_t>(st.st_mtim.tv_sec);
        if (S_ISDIR(st.st_mode)) {
            std::size_t     count = 0;
            std::error_code ec;
            auto            it = std::filesystem::directory_iterator(path, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                ++count;
                it.increment(ec);
            }
            q.kind = "folder";
            q.note = SMessage::key(EMessageKey::InfoFolderItems).count(count).toJsonString();
            return q;
        }
        if (!S_ISREG(st.st_mode))
            return q;

        q.sizeStr             = formatSize(static_cast<std::uint64_t>(st.st_size));
        q.mime                = QMimeDatabase{}.mimeTypeForFile(QString::fromStdString(q.path)).name().toStdString();
        const std::string ext = CDirectoryScanner::extension(q.name);

        if (CDirectoryScanner::isImageExt(ext) || q.mime.starts_with("image/")) {
            q.kind     = "image";
            q.imageUrl = "file://" + CTrashService::encodePath(path);
            q.thumbId  = std::format("{}-{}", hexEncodePath(q.path), q.modified);
            q.note.clear();
            return q;
        }

        if (CArchiveService::kindOf(path).has_value()) {
            q.kind            = "archive";
            const auto listed = CArchiveService::list(path, "");
            if (listed) {
                std::size_t total = 0;
                for (const auto& e : *listed) {
                    if (!e.isDir)
                        ++total;
                }
                std::vector<std::string> lines;
                const std::size_t        cap = std::min<std::size_t>(listed->size(), 400);
                lines.reserve(cap);
                for (std::size_t i = 0; i < cap; ++i) {
                    const auto& e = (*listed)[i];
                    if (e.isDir)
                        lines.push_back(e.path + "/");
                    else
                        lines.push_back(std::format("{}  ({})", e.path, formatSize(e.size)));
                }
                std::ranges::sort(lines);
                for (std::size_t i = 0; i < lines.size(); ++i) {
                    if (i > 0)
                        q.text.push_back('\n');
                    q.text += lines[i];
                }
                q.truncated = listed->size() > 400;
                q.note      = SMessage::key(EMessageKey::InfoArchiveFiles).count(total).toJsonString();
            } else if (listed.error().code == EErrorCode::NeedPassword) {
                q.note = SMessage::key(EMessageKey::InfoEncryptedArchive).toJsonString();
            } else {
                q.note = listed.error().message;
            }
            return q;
        }

        const auto classified = CDirectoryScanner::classify(q.name, false);
        if (CDirectoryScanner::isVideoExt(ext) || CDirectoryScanner::isAudioExt(ext) || classified.thumbable) {
            q.kind    = classified.thumbable ? "thumbnail" : "media";
            q.thumbId = std::format("{}-{}", hexEncodePath(q.path), q.modified);
            q.note    = SMessage::key(EMessageKey::InfoPressEnter).toJsonString();
            return q;
        }

        const auto head = readHead(path);
        if (head.looksBinary) {
            q.note = SMessage::key(EMessageKey::InfoBinaryFile).toJsonString();
            return q;
        }
        q.kind      = "text";
        q.language  = std::string(previewLanguage(ext));
        q.text      = head.text;
        q.truncated = head.truncated;
        q.note.clear();
        return q;
    }

    std::string CFileInfoProvider::modeString(std::uint32_t mode, bool isDir, bool isLink) {
        std::string out;
        out.reserve(10);
        out.push_back(isLink ? 'l' : (isDir ? 'd' : '-'));
        for (const int shift : {6, 3, 0}) {
            const std::uint32_t bits = (mode >> shift) & 7U;
            out.push_back((bits & 4U) != 0 ? 'r' : '-');
            out.push_back((bits & 2U) != 0 ? 'w' : '-');
            out.push_back((bits & 1U) != 0 ? 'x' : '-');
        }
        return out;
    }

    std::optional<std::tuple<std::string, std::string, std::string>> CFileInfoProvider::matchMountFromTable(std::string_view target, std::string_view mountsContent) {
        std::optional<std::tuple<std::string, std::string, std::string>> best;
        std::istringstream                                               in{std::string(mountsContent)};
        std::string                                                      line;
        while (std::getline(in, line)) {
            std::istringstream ss(line);
            std::string        dev;
            std::string        mp;
            std::string        fsType;
            if (!(ss >> dev >> mp >> fsType))
                continue;
            mp = CTrashService::unescapeMount(mp);
            if (isPathUnderMount(target, mp) && (!best || mp.size() >= std::get<0>(*best).size()))
                best = std::make_tuple(mp, fsType, CTrashService::unescapeMount(dev));
        }
        return best;
    }

    QJsonObject CFileInfoProvider::itemInfo(const std::filesystem::path& path) {
        struct stat lst{};
        if (::lstat(path.c_str(), &lst) != 0) {
            QJsonObject missing;
            missing.insert(QStringLiteral("name"), QString::fromStdString(path.filename().string()));
            missing.insert(QStringLiteral("path"), QString::fromStdString(path.string()));
            missing.insert(QStringLiteral("exists"), false);
            return missing;
        }

        const bool  isLink = S_ISLNK(lst.st_mode);
        struct stat st     = lst;
        if (isLink) {
            struct stat targetSt{};
            if (::stat(path.c_str(), &targetSt) == 0)
                st = targetSt;
        }

        const bool          isDir    = S_ISDIR(st.st_mode);
        const std::string   pathStr  = path.string();
        const QString       qPath    = QString::fromStdString(pathStr);
        const QMimeType     mimeInfo = isDir ? QMimeType{} : QMimeDatabase{}.mimeTypeForFile(qPath);
        const std::string   mime     = isDir ? "inode/directory" : mimeInfo.name().toStdString();
        const std::uint32_t mode     = static_cast<std::uint32_t>(st.st_mode) & 07777U;
        const auto          mount    = mountOf(path);

        const std::string   parentStr    = path.parent_path().string();
        const auto          usage        = parentStr.empty() ? std::nullopt : CDriveManager::statvfsMount(parentStr);
        const std::string   freeStr      = usage ? formatSize(usage->second) : "-";
        const std::string   totalStr     = usage ? formatSize(usage->first) : "";
        const std::uint64_t usedBytes    = (usage && usage->first > usage->second) ? (usage->first - usage->second) : 0ULL;
        const double        usedFraction = (usage && usage->first > 0) ? static_cast<double>(usedBytes) / static_cast<double>(usage->first) : 0.0;

        std::size_t         itemsCount = 0;
        if (isDir) {
            std::error_code ec;
            auto            it = std::filesystem::directory_iterator(path, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                ++itemsCount;
                it.increment(ec);
            }
        }

        std::string linkTarget;
        if (isLink) {
            std::error_code ec;
            const auto      target = std::filesystem::read_symlink(path, ec);
            if (!ec)
                linkTarget = target.string();
        }

        const std::string nameStr    = path.filename().empty() ? "/" : path.filename().string();
        const auto        classified = CDirectoryScanner::classify(nameStr, isDir);
        const std::string customIcon = CCustomIconStore::get(pathStr).value_or("");
        std::string       thumbId;
        if (!customIcon.empty())
            thumbId = hexEncodePath(customIcon) + "-0";
        else if (classified.thumbable)
            thumbId = std::format("{}-{}", hexEncodePath(pathStr), static_cast<std::int64_t>(st.st_mtim.tv_sec));

        const auto  sizeBytes = isDir ? std::uint64_t{0} : static_cast<std::uint64_t>(st.st_size);
        const auto  diskBytes = isDir ? std::uint64_t{0} : static_cast<std::uint64_t>(st.st_blocks) * 512ULL;

        QJsonObject obj;
        obj.insert(QStringLiteral("exists"), true);
        obj.insert(QStringLiteral("name"), QString::fromStdString(nameStr));
        obj.insert(QStringLiteral("path"), QString::fromStdString(pathStr));
        obj.insert(QStringLiteral("parent"), QString::fromStdString(parentStr));
        obj.insert(QStringLiteral("is_dir"), isDir);
        obj.insert(QStringLiteral("is_symlink"), isLink);
        obj.insert(QStringLiteral("link_target"), QString::fromStdString(linkTarget));
        obj.insert(QStringLiteral("size"), static_cast<qint64>(sizeBytes));
        obj.insert(QStringLiteral("size_str"), isDir ? QStringLiteral("-") : QString::fromStdString(std::format("{} ({} bytes)", formatSize(sizeBytes), sizeBytes)));
        obj.insert(QStringLiteral("items"), static_cast<qint64>(itemsCount));
        const std::int64_t birthTs = [&]() -> std::int64_t {
            struct statx sx{};
            if (::statx(AT_FDCWD, path.c_str(), AT_SYMLINK_NOFOLLOW, STATX_BTIME, &sx) == 0 && (sx.stx_mask & STATX_BTIME) != 0)
                return static_cast<std::int64_t>(sx.stx_btime.tv_sec);
            return 0;
        }();
        obj.insert(QStringLiteral("modified_ts"), static_cast<qint64>(st.st_mtim.tv_sec));
        obj.insert(QStringLiteral("accessed_ts"), static_cast<qint64>(st.st_atim.tv_sec));
        obj.insert(QStringLiteral("created_ts"), static_cast<qint64>(birthTs));
        obj.insert(QStringLiteral("mime"), QString::fromStdString(mime));
        obj.insert(QStringLiteral("type"), isDir ? QStringLiteral("Folder") : mimeInfo.comment());
        obj.insert(QStringLiteral("modified"), QString());
        obj.insert(QStringLiteral("accessed"), QString());
        obj.insert(QStringLiteral("created"), birthTs > 0 ? QString::fromStdString(formatTimestamp(birthTs)) : QStringLiteral("-"));
        if (!isDir && (CDirectoryScanner::isImageExt(CDirectoryScanner::extension(nameStr)) || mime.starts_with("image/"))) {
            QImageReader reader(QString::fromStdString(pathStr));
            if (const QSize sz = reader.size(); sz.isValid() && sz.width() > 0 && sz.height() > 0)
                obj.insert(QStringLiteral("dimensions"), QStringLiteral("%1 x %2").arg(sz.width()).arg(sz.height()));
        }
        obj.insert(QStringLiteral("mode"), QString::fromStdString(std::format("{:o}", mode)));
        obj.insert(QStringLiteral("mode_bits"), static_cast<int>(mode));
        obj.insert(QStringLiteral("mode_str"), QString::fromStdString(modeString(mode, isDir, isLink)));
        obj.insert(QStringLiteral("owner"), QString::fromStdString(userName(st.st_uid)));
        obj.insert(QStringLiteral("group"), QString::fromStdString(groupName(st.st_gid)));
        obj.insert(QStringLiteral("is_owner"), st.st_uid == ::getuid());
        obj.insert(QStringLiteral("free_space"), QString::fromStdString(freeStr));
        obj.insert(QStringLiteral("size_on_disk"), static_cast<qint64>(diskBytes));
        obj.insert(QStringLiteral("size_on_disk_str"), isDir ? QStringLiteral("-") : QString::fromStdString(formatSize(diskBytes)));
        obj.insert(QStringLiteral("inode"), static_cast<qint64>(st.st_ino));
        obj.insert(QStringLiteral("hard_links"), static_cast<qint64>(st.st_nlink));
        obj.insert(QStringLiteral("extension"), isDir ? QString() : QString::fromStdString(CDirectoryScanner::extension(nameStr)));
        obj.insert(QStringLiteral("is_hidden"), nameStr.starts_with('.'));
        obj.insert(QStringLiteral("readable"), ::access(path.c_str(), R_OK) == 0);
        obj.insert(QStringLiteral("writable"), ::access(path.c_str(), W_OK) == 0);
        obj.insert(QStringLiteral("mount_point"), mount ? QString::fromStdString(std::get<0>(*mount)) : QString());
        obj.insert(QStringLiteral("fs_type"), mount ? QString::fromStdString(std::get<1>(*mount)) : QString());
        obj.insert(QStringLiteral("device"), mount ? QString::fromStdString(std::get<2>(*mount)) : QString());
        obj.insert(QStringLiteral("total_space"), QString::fromStdString(totalStr));
        obj.insert(QStringLiteral("used_fraction"), usedFraction);
        obj.insert(QStringLiteral("custom_icon"), QString::fromStdString(customIcon));
        obj.insert(QStringLiteral("custom_icon_spec"), QString::fromStdString(CCustomIconStore::spec(pathStr).value_or("")));
        obj.insert(QStringLiteral("icon"), QString::fromUtf8(classified.icon));
        obj.insert(QStringLiteral("system_icon"), QString::fromUtf8(classified.systemIcon));
        obj.insert(QStringLiteral("thumb_id"), QString::fromStdString(thumbId));
        return obj;
    }

    TResult<void> CFileInfoProvider::setPermissions(const std::filesystem::path& path, std::uint32_t mode, bool recursive) {
        const auto apply = [&](const std::filesystem::path& p, bool isDir) -> TResult<void> {
            const int openFlags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (isDir ? O_DIRECTORY : O_NONBLOCK);
            CScopedFd fd(::open(p.c_str(), openFlags));
            if (fd.isValid()) {
                struct stat st{};
                if (::fstat(fd.get(), &st) != 0)
                    return std::unexpected(SError::io("fstat failed"));
                if (S_ISLNK(st.st_mode))
                    return {};
                const std::uint32_t cur      = static_cast<std::uint32_t>(st.st_mode);
                const std::uint32_t nextMode = (isDir || !recursive) ? mode : ((mode & ~0111U) | (cur & 0111U & mode));
                if (::fchmod(fd.get(), static_cast<mode_t>(nextMode & 07777U)) != 0)
                    return std::unexpected(SError::io("fchmod failed"));
                return {};
            }
            if (errno == ELOOP)
                return {};
            struct stat st{};
            if (::lstat(p.c_str(), &st) != 0)
                return std::unexpected(SError::io("lstat failed"));
            if (S_ISLNK(st.st_mode))
                return {};
            const std::uint32_t cur      = static_cast<std::uint32_t>(st.st_mode);
            const std::uint32_t nextMode = (isDir || !recursive) ? mode : ((mode & ~0111U) | (cur & 0111U & mode));
            if (::chmod(p.c_str(), static_cast<mode_t>(nextMode & 07777U)) != 0)
                return std::unexpected(SError::io("chmod failed"));
            return {};
        };

        struct stat rootSt{};
        if (::lstat(path.c_str(), &rootSt) != 0)
            return std::unexpected(SError::io("lstat failed"));
        if (S_ISLNK(rootSt.st_mode))
            return {};
        const bool rootIsDir = S_ISDIR(rootSt.st_mode);

        if (recursive && rootIsDir) {
            // Post-order: update children before directories so stripping +rx on a directory cannot block traversal.
            std::vector<std::filesystem::path> dirsToChmod;
            std::vector<std::filesystem::path> stack{path};
            while (!stack.empty()) {
                const auto d = std::move(stack.back());
                stack.pop_back();
                dirsToChmod.push_back(d);
                std::error_code                     ec;
                std::filesystem::directory_iterator it(d, ec);
                if (ec)
                    return std::unexpected(SError::io(ec.message()));
                while (!ec && it != std::filesystem::directory_iterator{}) {
                    const auto      entryPath = it->path();
                    std::error_code stEc;
                    const auto      st = it->symlink_status(stEc);
                    it.increment(ec);
                    if (stEc || std::filesystem::is_symlink(st))
                        continue;
                    if (std::filesystem::is_directory(st)) {
                        stack.push_back(entryPath);
                    } else if (auto res = apply(entryPath, false); !res) {
                        return res;
                    }
                }
            }
            for (auto it = dirsToChmod.rbegin(); it != dirsToChmod.rend(); ++it) {
                if (auto res = apply(*it, true); !res)
                    return res;
            }
            return {};
        }
        return apply(path, rootIsDir);
    }

    std::string CFileInfoProvider::metadataCatalogJson() {
        QJsonArray arr;
        for (const SColumnDef& col : kExtraColumns) {
            QJsonObject obj;
            obj.insert(QStringLiteral("key"), QString::fromUtf8(col.key.data(), static_cast<qsizetype>(col.key.size())));
            obj.insert(QStringLiteral("label"), QString::fromUtf8(col.label.data(), static_cast<qsizetype>(col.label.size())));
            obj.insert(QStringLiteral("category"), QString::fromUtf8(col.category.data(), static_cast<qsizetype>(col.category.size())));
            obj.insert(QStringLiteral("width"), col.width);
            obj.insert(QStringLiteral("quick"), col.quick);
            obj.insert(QStringLiteral("default_asc"), col.defaultAsc);
            obj.insert(QStringLiteral("needs_external"), col.needsExternal);
            arr.append(obj);
        }
        return QJsonDocument(arr).toJson(QJsonDocument::Compact).toStdString();
    }

    bool CFileInfoProvider::isExtraColumn(std::string_view key) {
        return std::ranges::any_of(kExtraColumns, [&](const SColumnDef& c) { return c.key == key; });
    }

    std::string CFileInfoProvider::formatPermissionBits(std::uint32_t mode) {
        static constexpr std::array<std::pair<std::uint32_t, char>, 9> kBits = {{
            {0400U, 'r'},
            {0200U, 'w'},
            {0100U, 'x'},
            {0040U, 'r'},
            {0020U, 'w'},
            {0010U, 'x'},
            {0004U, 'r'},
            {0002U, 'w'},
            {0001U, 'x'},
        }};
        std::string                                                    out;
        out.reserve(9);
        for (const auto& [mask, ch] : kBits)
            out.push_back((mode & mask) != 0 ? ch : '-');
        return out;
    }

    void CFileInfoProvider::populateFromExifObject(const QJsonObject& obj, const std::unordered_set<std::string>& want, std::unordered_map<std::string, std::string>& out) {
        const auto put = [&](const std::string& key, std::string val) {
            if (!val.empty() && want.contains(key))
                out[key] = std::move(val);
        };
        if (want.contains("dimensions")) {
            const std::string w = jsonFieldStr(obj, {"ImageWidth", "ExifImageWidth"});
            const std::string h = jsonFieldStr(obj, {"ImageHeight", "ExifImageHeight"});
            if (!w.empty() && !h.empty())
                put("dimensions", std::format("{} x {}", w, h));
        }
        put("mime_type", jsonFieldStr(obj, {"MIMEType"}));
        put("date_taken", jsonFieldStr(obj, {"DateTimeOriginal", "CreateDate", "MediaCreateDate"}));
        put("camera_make", jsonFieldStr(obj, {"Make"}));
        put("camera_model", jsonFieldStr(obj, {"Model"}));
        put("camera_id", jsonFieldStr(obj, {"SerialNumber", "InternalSerialNumber", "CameraID", "BodySerialNumber", "UniqueCameraModel"}));
        put("iso", jsonFieldStr(obj, {"ISO", "ISOSpeedRatings"}));
        const std::string fnum = jsonFieldStr(obj, {"FNumber", "Aperture", "ApertureValue"});
        if (!fnum.empty())
            put("aperture", (fnum.starts_with('f') || fnum.starts_with('F')) ? fnum : ("f/" + fnum));
        put("exposure_time", jsonFieldStr(obj, {"ExposureTime", "ShutterSpeed", "ShutterSpeedValue"}));
        put("focal_length", jsonFieldStr(obj, {"FocalLength"}));
        put("lens_model", jsonFieldStr(obj, {"LensModel", "LensID", "Lens"}));
        put("flash", jsonFieldStr(obj, {"Flash"}));
        if (want.contains("gps")) {
            const std::string pos = jsonFieldStr(obj, {"GPSPosition"});
            if (!pos.empty()) {
                put("gps", pos);
            } else {
                const std::string lat = jsonFieldStr(obj, {"GPSLatitude"});
                const std::string lon = jsonFieldStr(obj, {"GPSLongitude"});
                if (!lat.empty() && !lon.empty())
                    put("gps", std::format("{}, {}", lat, lon));
            }
        }
        put("color_space", jsonFieldStr(obj, {"ColorSpace"}));
        put("orientation", jsonFieldStr(obj, {"Orientation"}));
        put("duration", jsonFieldStr(obj, {"Duration", "MediaDuration"}));
        put("bitrate", jsonFieldStr(obj, {"AvgBitrate", "AudioBitrate", "VideoBitrate"}));
        put("frame_rate", jsonFieldStr(obj, {"VideoFrameRate"}));
        put("video_codec", jsonFieldStr(obj, {"VideoCodec", "CompressorID", "CompressorName"}));
        put("audio_codec", jsonFieldStr(obj, {"AudioFormat", "AudioCodec", "AudioEncoding"}));
        put("title", jsonFieldStr(obj, {"Title"}));
        put("artist", jsonFieldStr(obj, {"Artist", "AlbumArtist", "Composer"}));
        put("album", jsonFieldStr(obj, {"Album"}));
        put("genre", jsonFieldStr(obj, {"Genre"}));
        put("track", jsonFieldStr(obj, {"Track", "TrackNumber"}));
        put("year", jsonFieldStr(obj, {"Year", "ContentCreateDate"}));
        put("author", jsonFieldStr(obj, {"Author", "Creator"}));
        put("pages", jsonFieldStr(obj, {"PageCount", "Pages"}));
        put("creator_tool", jsonFieldStr(obj, {"CreatorTool", "Software", "Producer", "Application"}));
    }

    std::unordered_map<std::string, std::unordered_map<std::string, std::string>> CFileInfoProvider::extractBatch(const std::vector<std::string>& paths,
                                                                                                                  const std::vector<std::string>& requested) {
        return extractBatch(paths, requested, []() { return false; });
    }

    std::unordered_map<std::string, std::unordered_map<std::string, std::string>>
    CFileInfoProvider::extractBatch(const std::vector<std::string>& paths, const std::vector<std::string>& requested, std::function_ref<bool()> cancelled) {
        std::unordered_map<std::string, std::unordered_map<std::string, std::string>> result;
        if (paths.empty() || requested.empty() || cancelled())
            return result;

        const std::unordered_set<std::string> want(requested.begin(), requested.end());
        const bool needsStat = want.contains("extension") || want.contains("created") || want.contains("accessed") || want.contains("permissions") || want.contains("owner") ||
            want.contains("group") || want.contains("symlink_target") || want.contains("links") || want.contains("inode") || want.contains("dimensions");
        const bool needsExternal = std::ranges::any_of(kExtraColumns, [&](const SColumnDef& c) { return c.needsExternal && want.contains(std::string(c.key)); });

        std::unordered_map<std::uint32_t, std::string> uidCache;
        std::unordered_map<std::uint32_t, std::string> gidCache;
        std::vector<std::string>                       regularFiles;

        for (const std::string& p : paths) {
            if (cancelled())
                return {};
            struct stat st{};
            if (::lstat(p.c_str(), &st) != 0)
                continue;
            if (S_ISREG(st.st_mode))
                regularFiles.push_back(p);
            if (!needsStat)
                continue;
            auto& map = result[p];
            if (want.contains("extension") && !S_ISDIR(st.st_mode)) {
                std::string ext = CDirectoryScanner::extension(std::filesystem::path(p).filename().string());
                if (!ext.empty()) {
                    for (char& c : ext)
                        c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
                    map["extension"] = std::move(ext);
                }
            }
            if (want.contains("created")) {
                struct statx sx{};
                if (::statx(AT_FDCWD, p.c_str(), AT_SYMLINK_NOFOLLOW, STATX_BTIME, &sx) == 0 && (sx.stx_mask & STATX_BTIME) != 0 && sx.stx_btime.tv_sec > 0)
                    map["created"] = formatTimestamp(static_cast<std::int64_t>(sx.stx_btime.tv_sec));
            }
            if (want.contains("accessed"))
                map["accessed"] = formatTimestamp(static_cast<std::int64_t>(st.st_atim.tv_sec));
            if (want.contains("dimensions") && S_ISREG(st.st_mode)) {
                const std::string ext = CDirectoryScanner::extension(std::filesystem::path(p).filename().string());
                if (CDirectoryScanner::isImageExt(ext)) {
                    QImageReader reader(QString::fromStdString(p));
                    if (const QSize sz = reader.size(); sz.isValid() && sz.width() > 0 && sz.height() > 0)
                        map["dimensions"] = std::format("{} x {}", sz.width(), sz.height());
                }
            }
            if (want.contains("permissions"))
                map["permissions"] = formatPermissionBits(static_cast<std::uint32_t>(st.st_mode));
            if (want.contains("owner")) {
                auto [it, inserted] = uidCache.try_emplace(st.st_uid);
                if (inserted)
                    it->second = userName(st.st_uid);
                map["owner"] = it->second;
            }
            if (want.contains("group")) {
                auto [it, inserted] = gidCache.try_emplace(st.st_gid);
                if (inserted)
                    it->second = groupName(st.st_gid);
                map["group"] = it->second;
            }
            if (want.contains("symlink_target") && S_ISLNK(st.st_mode)) {
                std::error_code ec;
                const auto      target = std::filesystem::read_symlink(p, ec);
                if (!ec)
                    map["symlink_target"] = target.string();
            }
            if (want.contains("links"))
                map["links"] = std::to_string(st.st_nlink);
            if (want.contains("inode"))
                map["inode"] = std::to_string(st.st_ino);
        }

        if (needsExternal && !regularFiles.empty() && !cancelled()) {
            if (const auto bin = which("exiftool")) {
                constexpr std::size_t kExifChunkSize = 64;
                for (std::size_t offset = 0; offset < regularFiles.size(); offset += kExifChunkSize) {
                    if (cancelled())
                        return {};
                    QStringList       qArgs{QStringLiteral("-j"), QStringLiteral("-q"), QStringLiteral("-q"), QStringLiteral("--")};
                    const std::size_t end = std::min(regularFiles.size(), offset + kExifChunkSize);
                    for (std::size_t idx = offset; idx < end; ++idx)
                        qArgs << QString::fromStdString(regularFiles[idx]);

                    QProcess proc;
                    proc.setProgram(QString::fromStdString(bin->string()));
                    proc.setArguments(qArgs);
                    proc.setStandardErrorFile(QProcess::nullDevice());
                    proc.start();
                    if (!proc.waitForStarted(3000))
                        continue;
                    bool aborted = false;
                    for (int waited = 0; waited < 15000; waited += 50) {
                        if (proc.waitForFinished(50))
                            break;
                        if (cancelled()) {
                            proc.kill();
                            proc.waitForFinished(1000);
                            aborted = true;
                            break;
                        }
                    }
                    if (aborted)
                        return {};
                    if (proc.state() != QProcess::NotRunning) {
                        proc.kill();
                        proc.waitForFinished(1000);
                        continue;
                    }
                    if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0)
                        continue;

                    const QJsonDocument doc = QJsonDocument::fromJson(proc.readAllStandardOutput());
                    if (!doc.isArray())
                        continue;
                    for (const QJsonValue& val : doc.array()) {
                        if (!val.isObject())
                            continue;
                        const QJsonObject obj = val.toObject();
                        const QString     src = obj.value(QStringLiteral("SourceFile")).toString();
                        if (src.isEmpty())
                            continue;
                        populateFromExifObject(obj, want, result[src.toStdString()]);
                    }
                }
            }
        }

        return result;
    }

} // namespace loaf
