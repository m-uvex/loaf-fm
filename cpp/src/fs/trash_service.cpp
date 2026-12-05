#include "trash_service.hpp"

#include "../core/message.hpp"
#include "../core/util.hpp"
#include "file_operation_runner.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <format>
#include <fstream>
#include <sstream>
#include <sys/stat.h>
#include <system_error>
#include <unistd.h>

namespace loaf {

    namespace {

        uid_t currentUid() {
            return ::getuid();
        }

        bool isStickyRealDir(const std::filesystem::path& p) {
            struct stat st{};
            if (::lstat(p.c_str(), &st) != 0)
                return false;
            return S_ISDIR(st.st_mode) && (st.st_mode & S_ISVTX) != 0;
        }

        bool ownedRealDir(const std::filesystem::path& p) {
            struct stat st{};
            if (::lstat(p.c_str(), &st) != 0)
                return false;
            return S_ISDIR(st.st_mode) && st.st_uid == currentUid();
        }

        bool usableTrash(const std::filesystem::path& root) {
            return ownedRealDir(root / "files") && ownedRealDir(root / "info");
        }

        TResult<void> ensureTrashDirs(const std::filesystem::path& root) {
            for (const char* sub : {"files", "info"}) {
                const auto  d = root / sub;
                struct stat st{};
                if (::lstat(d.c_str(), &st) != 0) {
                    std::error_code ec;
                    std::filesystem::create_directories(d, ec);
                    if (ec)
                        return std::unexpected(SError{EErrorCode::IoError, ec.message()});
                    (void)::chmod(d.c_str(), 0700);
                }
            }
            if (!usableTrash(root))
                return std::unexpected(SError{EErrorCode::PermissionDenied, SMessage::key(EMessageKey::TrashErrorUnsafe).toJsonString()});
            return {};
        }

        TResult<std::filesystem::path> absoluteNoFollow(const std::filesystem::path& p) {
            const auto name = p.filename();
            if (name.empty())
                return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::TrashErrorNoFilename).toJsonString()});
            std::error_code       ec;
            std::filesystem::path parent = p.parent_path();
            if (parent.empty())
                parent = std::filesystem::current_path(ec);
            if (ec)
                return std::unexpected(SError{EErrorCode::IoError, ec.message()});
            const auto canonParent = std::filesystem::canonical(parent, ec);
            if (ec)
                return std::unexpected(SError{EErrorCode::IoError, ec.message()});
            return canonParent / name;
        }

        std::optional<std::filesystem::path> topdirOf(const std::filesystem::path& p) {
            struct stat st{};
            if (::lstat(p.c_str(), &st) != 0)
                return std::nullopt;
            const dev_t           dev = st.st_dev;
            std::filesystem::path cur = p;
            for (;;) {
                const auto parent = cur.parent_path();
                if (parent.empty() || parent == cur)
                    return cur;
                struct stat pst{};
                if (::stat(parent.c_str(), &pst) == 0 && pst.st_dev == dev)
                    cur = parent;
                else
                    return cur;
            }
        }

        std::optional<std::filesystem::path> topdirTrash(const std::filesystem::path& topdir, bool create) {
            const auto shared = topdir / ".Trash";
            if (isStickyRealDir(shared)) {
                const auto mine = shared / std::to_string(currentUid());
                if (ownedRealDir(mine) || (create && ::mkdir(mine.c_str(), 0700) == 0)) {
                    if (!create || ensureTrashDirs(mine).has_value())
                        return mine;
                }
            }

            const auto  personal = topdir / std::format(".Trash-{}", currentUid());
            struct stat st{};
            if (::lstat(personal.c_str(), &st) == 0) {
                if (S_ISDIR(st.st_mode) && st.st_uid == currentUid() && (st.st_mode & 0077) == 0) {
                    if (!create || ensureTrashDirs(personal).has_value())
                        return personal;
                }
                return std::nullopt;
            }
            if (!create)
                return std::nullopt;
            if (::mkdir(personal.c_str(), 0700) != 0)
                return std::nullopt;
            (void)::chmod(personal.c_str(), 0700);
            if (!ensureTrashDirs(personal).has_value())
                return std::nullopt;
            return personal;
        }

        TResult<std::pair<std::filesystem::path, std::optional<std::filesystem::path>>> trashFor(const std::filesystem::path& abs) {
            const auto      home = CTrashService::homeTrash();
            std::error_code ec;
            std::filesystem::create_directories(home, ec);

            struct stat itemSt{};
            if (::lstat(abs.c_str(), &itemSt) != 0)
                return std::unexpected(SError{EErrorCode::NotFound, std::generic_category().message(errno)});

            struct stat homeSt{};
            if (::stat(home.c_str(), &homeSt) == 0 && homeSt.st_dev == itemSt.st_dev) {
                if (auto r = ensureTrashDirs(home); !r.has_value())
                    return std::unexpected(r.error());
                return std::pair{home, std::optional<std::filesystem::path>{}};
            }

            const auto top = topdirOf(abs);
            if (!top.has_value())
                return std::unexpected(SError{EErrorCode::IoError, SMessage::key(EMessageKey::TrashErrorNoMountpoint).toJsonString()});

            if (const auto t = topdirTrash(*top, true); t.has_value())
                return std::pair{*t, top};
            return std::unexpected(SError{EErrorCode::PermissionDenied, SMessage::key(EMessageKey::TrashErrorNoUsable).toJsonString()});
        }

        TResult<std::string> reserveInfo(const std::filesystem::path& root, std::string_view name, std::string_view contents) {
            const auto                  infoDir  = root / "info";
            const auto                  filesDir = root / "files";
            const std::filesystem::path p(name);
            const std::string           stem = p.stem().empty() ? std::string(name) : p.stem().string();
            const std::string           ext  = p.extension().string();

            for (std::uint32_t i = 0;; ++i) {
                const std::string cand = (i == 0) ? std::string(name) : std::format("{}.{}{}", stem, i, ext);
                struct stat       st{};
                if (::lstat((filesDir / cand).c_str(), &st) == 0)
                    continue;
                const auto infoPath = infoDir / std::format("{}.trashinfo", cand);
                CScopedFd  fd(::open(infoPath.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600));
                if (!fd.isValid()) {
                    if (errno == EEXIST)
                        continue;
                    return std::unexpected(SError{EErrorCode::IoError, std::generic_category().message(errno)});
                }
                std::size_t written = 0;
                while (written < contents.size()) {
                    const ssize_t w = ::write(fd.get(), contents.data() + written, contents.size() - written);
                    if (w < 0) {
                        if (errno == EINTR)
                            continue;
                        const int err = errno;
                        fd.reset();
                        (void)::unlink(infoPath.c_str());
                        return std::unexpected(SError{EErrorCode::IoError, std::generic_category().message(err)});
                    }
                    written += static_cast<std::size_t>(w);
                }
                if (::close(fd.release()) != 0) {
                    const int err = errno;
                    (void)::unlink(infoPath.c_str());
                    return std::unexpected(SError{EErrorCode::IoError, std::generic_category().message(err)});
                }
                return cand;
            }
        }

        std::optional<std::filesystem::path> rootTopdir(const std::filesystem::path& root) {
            if (root == CTrashService::homeTrash())
                return std::nullopt;
            const std::string name = root.filename().string();
            if (name.starts_with(".Trash-"))
                return root.parent_path();
            return root.parent_path().parent_path();
        }

        bool pathStartsWith(const std::filesystem::path& p, const std::filesystem::path& prefix) {
            auto ip = p.begin();
            auto ix = prefix.begin();
            for (; ix != prefix.end(); ++ix, ++ip) {
                if (ip == p.end() || *ip != *ix)
                    return false;
            }
            return true;
        }

        std::optional<std::filesystem::path> stripPrefixLexical(const std::filesystem::path& p, const std::filesystem::path& prefix) {
            auto ip = p.begin();
            auto ix = prefix.begin();
            for (; ix != prefix.end(); ++ix, ++ip) {
                if (ip == p.end() || *ip != *ix)
                    return std::nullopt;
            }
            std::filesystem::path rel;
            for (; ip != p.end(); ++ip)
                rel /= *ip;
            return rel;
        }

    } // namespace

    std::filesystem::path CTrashService::homeTrash() {
        return dataHome() / "Trash";
    }

    std::string CTrashService::encodePath(const std::filesystem::path& path) {
        const std::string          raw = path.string();
        std::string                out;
        constexpr std::string_view kSafe = "-_.~/!*'()";
        for (const unsigned char b : raw) {
            if (std::isalnum(b) != 0 || kSafe.find(static_cast<char>(b)) != std::string_view::npos)
                out.push_back(static_cast<char>(b));
            else
                out += std::format("%{:02X}", static_cast<unsigned int>(b));
        }
        return out;
    }

    std::filesystem::path CTrashService::decodePath(std::string_view encoded) {
        auto hexVal = [](char c) -> int {
            if (c >= '0' && c <= '9')
                return c - '0';
            if (c >= 'a' && c <= 'f')
                return 10 + (c - 'a');
            if (c >= 'A' && c <= 'F')
                return 10 + (c - 'A');
            return -1;
        };

        std::string out;
        out.reserve(encoded.size());
        std::size_t i = 0;
        while (i < encoded.size()) {
            if (encoded[i] == '%' && i + 2 < encoded.size()) {
                const int hi = hexVal(encoded[i + 1]);
                const int lo = hexVal(encoded[i + 2]);
                if (hi >= 0 && lo >= 0) {
                    const int decoded = (hi << 4) | lo;
                    if (decoded == 0)
                        return {};
                    out.push_back(static_cast<char>(decoded));
                    i += 3;
                    continue;
                }
            }
            out.push_back(encoded[i]);
            ++i;
        }
        return std::filesystem::path(out);
    }

    std::string CTrashService::localTimestamp() {
        const std::time_t now = std::time(nullptr);
        std::tm           tm{};
        ::localtime_r(&now, &tm);
        return std::format("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec);
    }

    std::string CTrashService::unescapeMount(std::string_view escaped) {
        std::string out;
        out.reserve(escaped.size());
        std::size_t i = 0;
        while (i < escaped.size()) {
            if (escaped[i] == '\\' && i + 3 < escaped.size()) {
                const char d0 = escaped[i + 1];
                const char d1 = escaped[i + 2];
                const char d2 = escaped[i + 3];
                if (d0 >= '0' && d0 <= '7' && d1 >= '0' && d1 <= '7' && d2 >= '0' && d2 <= '7') {
                    const unsigned int val = static_cast<unsigned int>((d0 - '0') * 64 + (d1 - '0') * 8 + (d2 - '0'));
                    if (val <= 255U) {
                        out.push_back(static_cast<char>(val));
                        i += 4;
                        continue;
                    }
                }
            }
            out.push_back(escaped[i]);
            ++i;
        }
        return out;
    }

    bool CTrashService::isVirtualFs(std::string_view fsType) {
        static constexpr std::array<std::string_view, 27> kVirtual = {
            "proc",     "sysfs",   "devtmpfs",   "devpts",  "tmpfs",   "cgroup",    "cgroup2",     "securityfs",      "pstore",
            "debugfs",  "tracefs", "configfs",   "fusectl", "mqueue",  "hugetlbfs", "bpf",         "autofs",          "binfmt_misc",
            "efivarfs", "ramfs",   "rpc_pipefs", "nsfs",    "overlay", "squashfs",  "fuse.portal", "fuse.gvfsd-fuse", "selinuxfs",
        };
        return std::ranges::find(kVirtual, fsType) != kVirtual.end();
    }

    std::optional<std::pair<std::filesystem::path, std::string>> CTrashService::parseInfo(std::string_view content) {
        bool                                 inGroup = false;
        std::optional<std::filesystem::path> path;
        std::string                          date;

        std::istringstream                   iss{std::string(content)};
        std::string                          line;
        while (std::getline(iss, line)) {
            while (!line.empty() && std::isspace(static_cast<unsigned char>(line.back())) != 0)
                line.pop_back();
            std::size_t start = 0;
            while (start < line.size() && std::isspace(static_cast<unsigned char>(line[start])) != 0)
                ++start;
            const std::string_view trimmed = std::string_view(line).substr(start);
            if (trimmed.starts_with('[')) {
                inGroup = (trimmed == "[Trash Info]");
                continue;
            }
            if (!inGroup)
                continue;
            if (trimmed.starts_with("Path="))
                path = decodePath(trimmed.substr(5));
            else if (trimmed.starts_with("DeletionDate="))
                date = std::string(trimmed.substr(13));
        }

        if (!path.has_value() || path->empty())
            return std::nullopt;
        return std::pair{*path, date};
    }

    std::vector<std::filesystem::path> CTrashService::allTrashDirs() {
        std::vector<std::filesystem::path> out = {homeTrash()};
        std::ifstream                      in("/proc/self/mounts");
        std::string                        line;
        while (std::getline(in, line)) {
            std::istringstream ls(line);
            std::string        dev;
            std::string        mnt;
            std::string        fsType;
            if (!(ls >> dev >> mnt >> fsType))
                continue;
            if (isVirtualFs(fsType))
                continue;
            const std::filesystem::path mntPath(unescapeMount(mnt));
            if (const auto t = topdirTrash(mntPath, false); t.has_value()) {
                if (std::ranges::find(out, *t) == out.end())
                    out.push_back(*t);
            }
        }
        return out;
    }

    TResult<STrashedItem> CTrashService::trash(const std::filesystem::path& path) {
        const auto absRes = absoluteNoFollow(path);
        if (!absRes.has_value())
            return std::unexpected(absRes.error());
        const auto&       abs  = absRes.value();
        const std::string name = abs.filename().string();
        if (name.empty())
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::TrashErrorNoFilename).toJsonString()});

        const auto destRes = trashFor(abs);
        if (!destRes.has_value())
            return std::unexpected(destRes.error());
        const auto& [root, topdir] = destRes.value();

        if (pathStartsWith(abs, root))
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::TrashErrorAlready).toJsonString()});
        if (topdir.has_value() && abs == *topdir)
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::TrashErrorNoUsable).toJsonString()});

        std::filesystem::path shownPath = abs;
        if (topdir.has_value()) {
            if (const auto rel = stripPrefixLexical(abs, *topdir); rel.has_value() && !rel->empty())
                shownPath = *rel;
        }

        const std::string deleted  = localTimestamp();
        const std::string contents = std::format("[Trash Info]\nPath={}\nDeletionDate={}\n", encodePath(shownPath), deleted);
        const auto        chosen   = reserveInfo(root, name, contents);
        if (!chosen.has_value())
            return std::unexpected(chosen.error());

        const auto infoPath    = root / "info" / std::format("{}.trashinfo", *chosen);
        const auto trashedPath = root / "files" / *chosen;
        if (const auto renRes = CFileOperationRunner::renameNoReplace(abs, trashedPath); !renRes.has_value()) {
            std::error_code ec;
            std::filesystem::remove(infoPath, ec);
            return std::unexpected(renRes.error());
        }

        return STrashedItem{abs, trashedPath, infoPath, deleted};
    }

    std::vector<STrashedItem> CTrashService::list() {
        return listIn(allTrashDirs());
    }

    std::vector<STrashedItem> CTrashService::listIn(std::span<const std::filesystem::path> roots) {
        std::vector<STrashedItem> out;
        for (const auto& root : roots) {
            if (!usableTrash(root))
                continue;
            const auto      top = rootTopdir(root);
            std::error_code ec;
            auto            it = std::filesystem::directory_iterator(root / "info", ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                const auto entryPath = it->path();
                it.increment(ec);
                const std::string      fname = entryPath.filename().string();
                const std::string_view sv(fname);
                if (!sv.ends_with(".trashinfo"))
                    continue;
                const std::string stem(sv.substr(0, sv.size() - 10));
                const auto        trashed = root / "files" / stem;
                struct stat       st{};
                if (::lstat(trashed.c_str(), &st) != 0)
                    continue;
                std::ifstream in(entryPath);
                if (!in)
                    continue;
                std::ostringstream ss;
                ss << in.rdbuf();
                const auto parsed = parseInfo(ss.str());
                if (!parsed.has_value())
                    continue;

                const auto& [p, deleted] = *parsed;
                bool hasParentDir        = false;
                for (const auto& comp : p) {
                    if (comp == "..") {
                        hasParentDir = true;
                        break;
                    }
                }
                if (hasParentDir)
                    continue;

                std::filesystem::path original;
                if (!top.has_value()) {
                    if (!p.is_absolute())
                        continue;
                    original = p;
                } else {
                    if (!p.is_absolute())
                        original = *top / p;
                    else if (pathStartsWith(p, *top))
                        original = p;
                    else
                        continue;
                }
                out.push_back(STrashedItem{std::move(original), trashed, entryPath, deleted});
            }
        }
        return out;
    }

    std::optional<STrashedItem> CTrashService::lookup(const std::filesystem::path& trashed) {
        for (auto& item : list()) {
            if (item.trashed == trashed)
                return item;
        }
        return std::nullopt;
    }

    TResult<std::filesystem::path> CTrashService::restore(const STrashedItem& item) {
        const auto      parent = item.original.has_parent_path() ? item.original.parent_path() : std::filesystem::path("/");
        std::error_code ec;
        std::filesystem::create_directories(parent, ec);
        if (ec)
            return std::unexpected(SError{EErrorCode::IoError, ec.message()});

        const auto     target = CFileOperationRunner::uniqueName(parent, item.original.filename().string());
        CSilentMonitor silent;
        if (auto r = CFileOperationRunner::movePath(item.trashed, target, silent); !r.has_value())
            return std::unexpected(r.error());
        std::filesystem::remove(item.info, ec);
        return target;
    }

    TResult<void> CTrashService::erase(const STrashedItem& item) {
        if (auto r = CFileOperationRunner::removeTree(item.trashed); !r.has_value())
            return r;
        std::error_code ec;
        std::filesystem::remove(item.info, ec);
        return {};
    }

    TResult<void> CTrashService::emptyAll() {
        return emptyIn(allTrashDirs());
    }

    TResult<void> CTrashService::emptyIn(std::span<const std::filesystem::path> roots) {
        std::optional<SError> firstErr;
        for (const auto& root : roots) {
            if (!usableTrash(root))
                continue;
            const auto      filesDir = root / "files";
            const auto      infoDir  = root / "info";
            std::error_code ec;
            auto            fileIt = std::filesystem::directory_iterator(filesDir, ec);
            while (!ec && fileIt != std::filesystem::directory_iterator{}) {
                const auto entryPath = fileIt->path();
                const auto stem      = entryPath.filename().string();
                if (auto r = CFileOperationRunner::removeTree(entryPath); r.has_value()) {
                    std::error_code rmEc;
                    std::filesystem::remove(infoDir / std::format("{}.trashinfo", stem), rmEc);
                } else if (!firstErr.has_value()) {
                    firstErr = r.error();
                }
                fileIt.increment(ec);
            }
            ec.clear();
            auto infoIt = std::filesystem::directory_iterator(infoDir, ec);
            while (!ec && infoIt != std::filesystem::directory_iterator{}) {
                const auto             infoPath = infoIt->path();
                const std::string      fname    = infoPath.filename().string();
                const std::string_view sv(fname);
                bool                   removeInfo = true;
                if (sv.ends_with(".trashinfo")) {
                    const std::string stem(sv.substr(0, sv.size() - 10));
                    struct stat       st{};
                    if (::lstat((filesDir / stem).c_str(), &st) == 0)
                        removeInfo = false;
                }
                if (removeInfo) {
                    if (auto r = CFileOperationRunner::removeTree(infoPath); !r.has_value() && !firstErr.has_value())
                        firstErr = r.error();
                }
                infoIt.increment(ec);
            }
            std::error_code dsEc;
            std::filesystem::remove(root / "directorysizes", dsEc);
        }
        if (firstErr.has_value())
            return std::unexpected(*firstErr);
        return {};
    }

    bool CTrashService::isInTrash(const std::filesystem::path& path) {
        for (const auto& root : allTrashDirs()) {
            if (pathStartsWith(path, root / "files"))
                return true;
        }
        return false;
    }

} // namespace loaf
