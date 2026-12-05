#include "file_operation_runner.hpp"

#include "../core/message.hpp"
#include "../core/util.hpp"

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <format>
#include <linux/fs.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <system_error>
#include <unistd.h>
#include <vector>

namespace loaf {

    namespace {

        constexpr std::size_t kCopyChunk = 8 * 1024 * 1024;

        SError                errnoError(int errNo, EErrorCode fallback = EErrorCode::IoError) {
            if (errNo == EEXIST)
                return {EErrorCode::AlreadyExists, std::generic_category().message(errNo)};
            if (errNo == ENOENT)
                return {EErrorCode::NotFound, std::generic_category().message(errNo)};
            if (errNo == EACCES || errNo == EPERM)
                return {EErrorCode::PermissionDenied, std::generic_category().message(errNo)};
            if (errNo == EINTR)
                return {EErrorCode::Cancelled, "cancelled"};
            return {fallback, std::generic_category().message(errNo)};
        }

        void setFdTimes(int fd, const struct stat& st) {
            const struct timespec times[2] = {st.st_atim, st.st_mtim};
            (void)::futimens(fd, times);
        }

        void setPathTimes(const std::filesystem::path& path, const struct stat& st) {
            const struct timespec times[2] = {st.st_atim, st.st_mtim};
            (void)::utimensat(AT_FDCWD, path.c_str(), times, AT_SYMLINK_NOFOLLOW);
        }

        TResult<void> copyData(int srcFd, int dstFd, const std::filesystem::path& srcPath, ITransferMonitor& monitor) {
            bool                   useRange = true;
            std::vector<std::byte> buf;

            for (;;) {
                if (monitor.cancelled())
                    return std::unexpected(SError{EErrorCode::Cancelled, "cancelled"});

                if (useRange) {
                    const ssize_t n = ::copy_file_range(srcFd, nullptr, dstFd, nullptr, kCopyChunk, 0);
                    if (n > 0) {
                        monitor.advance(static_cast<std::uint64_t>(n), srcPath);
                        continue;
                    }
                    if (n == 0)
                        return {};
                    const int err = errno;
                    if (err == EXDEV || err == ENOSYS || err == EINVAL || err == EOPNOTSUPP || err == EPERM) {
                        useRange = false;
                        buf.resize(1024 * 1024);
                    } else if (err == EINTR) {
                        continue;
                    } else {
                        return std::unexpected(errnoError(err));
                    }
                } else {
                    const ssize_t n = ::read(srcFd, buf.data(), buf.size());
                    if (n == 0)
                        return {};
                    if (n < 0) {
                        if (errno == EINTR)
                            continue;
                        return std::unexpected(errnoError(errno));
                    }
                    std::size_t written = 0;
                    while (written < static_cast<std::size_t>(n)) {
                        const ssize_t w = ::write(dstFd, buf.data() + written, static_cast<std::size_t>(n) - written);
                        if (w < 0) {
                            if (errno == EINTR)
                                continue;
                            return std::unexpected(errnoError(errno));
                        }
                        written += static_cast<std::size_t>(w);
                    }
                    monitor.advance(static_cast<std::uint64_t>(n), srcPath);
                }
            }
        }

        TResult<void> copyFile(const std::filesystem::path& src, const std::filesystem::path& dst, const struct stat& st, ITransferMonitor& monitor, bool& createdDst) {
            CScopedFd inFd(::open(src.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC));
            if (!inFd.isValid())
                return std::unexpected(errnoError(errno));

            CScopedFd outFd(::open(dst.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600));
            if (!outFd.isValid())
                return std::unexpected(errnoError(errno));
            createdDst = true;

            auto res = copyData(inFd.get(), outFd.get(), src, monitor);
            if (res.has_value()) {
                if (::fchmod(outFd.get(), st.st_mode & 07777) != 0 && !CFileOperationRunner::isUnsupportedPermErrno(errno))
                    res = std::unexpected(errnoError(errno));
            }
            if (res.has_value())
                setFdTimes(outFd.get(), st);

            const int rawOutFd = outFd.release();
            if (::close(rawOutFd) != 0 && res.has_value())
                res = std::unexpected(errnoError(errno));
            if (!res.has_value()) {
                std::error_code ec;
                std::filesystem::remove(dst, ec);
            }
            return res;
        }

        void makeTreeWritableForRemoval(const std::filesystem::path& root) {
            struct stat st{};
            if (::lstat(root.c_str(), &st) != 0 || !S_ISDIR(st.st_mode))
                return;
            (void)::chmod(root.c_str(), 0700);
            std::error_code ec;
            auto            it = std::filesystem::directory_iterator(root, ec);
            while (!ec && it != std::filesystem::directory_iterator{}) {
                makeTreeWritableForRemoval(it->path());
                it.increment(ec);
            }
        }

        TResult<void> copyTreeInner(const std::filesystem::path& src, const std::filesystem::path& dst, ITransferMonitor& monitor, bool& createdDst) {
            if (monitor.cancelled())
                return std::unexpected(SError{EErrorCode::Cancelled, "cancelled"});

            struct stat st{};
            if (::lstat(src.c_str(), &st) != 0)
                return std::unexpected(errnoError(errno));

            if (S_ISLNK(st.st_mode)) {
                std::error_code ec;
                const auto      target = std::filesystem::read_symlink(src, ec);
                if (ec)
                    return std::unexpected(SError{EErrorCode::IoError, ec.message()});
                if (::symlink(target.c_str(), dst.c_str()) != 0)
                    return std::unexpected(errnoError(errno));
                createdDst = true;
                setPathTimes(dst, st);
                monitor.advance(0, src);
            } else if (S_ISDIR(st.st_mode)) {
                if (::mkdir(dst.c_str(), 0700) != 0)
                    return std::unexpected(errnoError(errno));
                createdDst = true;
                std::error_code ec;
                auto            it = std::filesystem::directory_iterator(src, ec);
                if (ec)
                    return std::unexpected(SError{EErrorCode::IoError, ec.message()});
                while (!ec && it != std::filesystem::directory_iterator{}) {
                    bool childCreated = false;
                    if (auto r = copyTreeInner(it->path(), dst / it->path().filename(), monitor, childCreated); !r.has_value())
                        return r;
                    it.increment(ec);
                }
                if (ec)
                    return std::unexpected(SError{EErrorCode::IoError, ec.message()});
                if (::chmod(dst.c_str(), st.st_mode & 07777) != 0 && !CFileOperationRunner::isUnsupportedPermErrno(errno))
                    return std::unexpected(errnoError(errno));
                setPathTimes(dst, st);
                monitor.advance(0, src);
            } else if (S_ISREG(st.st_mode)) {
                return copyFile(src, dst, st, monitor, createdDst);
            } else if (S_ISFIFO(st.st_mode)) {
                if (::mkfifo(dst.c_str(), st.st_mode & 07777) != 0)
                    return std::unexpected(errnoError(errno));
                createdDst = true;
                setPathTimes(dst, st);
                monitor.advance(0, src);
            } else {
                return std::unexpected(SError{EErrorCode::Unsupported, "cannot copy special file"});
            }
            return {};
        }

        bool sameDevice(const std::filesystem::path& a, const std::filesystem::path& bParent) {
            struct stat sa{};
            struct stat sb{};
            if (::lstat(a.c_str(), &sa) != 0 || ::stat(bParent.c_str(), &sb) != 0)
                return false;
            return sa.st_dev == sb.st_dev;
        }

        std::filesystem::path stagingName(const std::filesystem::path& dst, std::string_view tag) {
            const auto        parent = dst.has_parent_path() ? dst.parent_path() : std::filesystem::path(".");
            const std::string base   = dst.filename().string();
            const auto        pid    = ::getpid();
            for (std::uint32_t i = 0; i < 1000000U; ++i) {
                const auto  cand = parent / std::format(".loaf-{}-{}-{}-{}", tag, pid, i, base);
                struct stat st{};
                if (::lstat(cand.c_str(), &st) != 0)
                    return cand;
            }
            return parent / std::format(".loaf-{}-{}-overflow-{}", tag, pid, base);
        }

    } // namespace

    bool CFileOperationRunner::isInside(const std::filesystem::path& inner, const std::filesystem::path& outer) {
        auto canon = [](const std::filesystem::path& p) -> std::filesystem::path {
            std::error_code ec;
            const auto      full = std::filesystem::canonical(p, ec);
            if (!ec)
                return full;
            if (p.has_parent_path() && p.has_filename()) {
                ec.clear();
                const auto cp = std::filesystem::canonical(p.parent_path(), ec);
                if (!ec)
                    return cp / p.filename();
            }
            return p.lexically_normal();
        };

        const auto ci = canon(inner);
        const auto co = canon(outer);
        auto       ii = ci.begin();
        auto       io = co.begin();
        for (; io != co.end(); ++io, ++ii) {
            if (ii == ci.end() || *ii != *io)
                return false;
        }
        return true;
    }

    bool CFileOperationRunner::isUnsupportedPermErrno(int errNo) {
        return errNo == EOPNOTSUPP || errNo == ENOSYS || errNo == EINVAL || errNo == EPERM;
    }

    TResult<void> CFileOperationRunner::copyTree(const std::filesystem::path& src, const std::filesystem::path& dst, ITransferMonitor& monitor) {
        if (isInside(dst, src))
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::FsopsErrorCopyIntoSelf).toJsonString()});
        bool createdDst = false;
        auto res        = copyTreeInner(src, dst, monitor, createdDst);
        if (!res.has_value() && createdDst) {
            makeTreeWritableForRemoval(dst);
            (void)removeTree(dst);
        }
        return res;
    }

    TResult<void> CFileOperationRunner::removeTree(const std::filesystem::path& path) {
        struct stat st{};
        if (::lstat(path.c_str(), &st) != 0) {
            if (errno == ENOENT)
                return {};
            return std::unexpected(errnoError(errno));
        }
        std::error_code ec;
        if (S_ISDIR(st.st_mode))
            std::filesystem::remove_all(path, ec);
        else
            std::filesystem::remove(path, ec);
        if (ec)
            return std::unexpected(SError{EErrorCode::IoError, ec.message()});
        return {};
    }

    void CFileOperationRunner::syncFilesystem(const std::filesystem::path& path) {
        std::error_code       ec;
        std::filesystem::path dir = std::filesystem::is_directory(path, ec) ? path : (path.has_parent_path() ? path.parent_path() : path);
        CScopedFd             fd(::open(dir.c_str(), O_RDONLY | O_CLOEXEC));
        if (fd.isValid())
            (void)::syncfs(fd.get());
    }

    TResult<void> CFileOperationRunner::movePath(const std::filesystem::path& src, const std::filesystem::path& dst, ITransferMonitor& monitor) {
        if (isInside(dst, src))
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::FsopsErrorMoveIntoSelf).toJsonString()});

        const auto renRes = renameNoReplace(src, dst);
        if (renRes.has_value()) {
            struct stat         st{};
            const std::uint64_t bytes = (::lstat(dst.c_str(), &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) ? static_cast<std::uint64_t>(st.st_size) : 0ULL;
            monitor.advance(bytes, src);
            return {};
        }
        if (renRes.error().code == EErrorCode::AlreadyExists)
            return std::unexpected(SError{EErrorCode::AlreadyExists, SMessage::key(EMessageKey::FsopsErrorDestExists).toJsonString()});

        const auto parent = dst.has_parent_path() ? dst.parent_path() : std::filesystem::path("/");
        if (sameDevice(src, parent))
            return std::unexpected(renRes.error());

        if (auto r = copyTree(src, dst, monitor); !r.has_value())
            return r;
        syncFilesystem(dst);
        return removeTree(src);
    }

    TResult<void> CFileOperationRunner::replace(const std::filesystem::path& src, const std::filesystem::path& dst, bool isMove, ITransferMonitor& monitor) {
        if (src == dst)
            return {};
        if (isInside(dst, src) || isInside(src, dst))
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::FsopsErrorOverlap).toJsonString()});

        const auto staged = stagingName(dst, "new");
        if (auto r = isMove ? movePath(src, staged, monitor) : copyTree(src, staged, monitor); !r.has_value())
            return r;

        CSilentMonitor silent;
        const auto     old = stagingName(dst, "old");
        if (::rename(dst.c_str(), old.c_str()) != 0) {
            const int err = errno;
            if (isMove)
                (void)movePath(staged, src, silent);
            else
                (void)removeTree(staged);
            return std::unexpected(errnoError(err));
        }

        if (::rename(staged.c_str(), dst.c_str()) != 0) {
            const int err = errno;
            (void)::rename(old.c_str(), dst.c_str());
            if (isMove)
                (void)movePath(staged, src, silent);
            else
                (void)removeTree(staged);
            return std::unexpected(errnoError(err));
        }
        return removeTree(old);
    }

    TResult<void> CFileOperationRunner::replaceWithLink(const std::filesystem::path& src, const std::filesystem::path& dst) {
        std::error_code ec1;
        std::error_code ec2;
        const auto      a = std::filesystem::canonical(src, ec1);
        const auto      b = std::filesystem::canonical(dst, ec2);
        if (!ec1 && !ec2 && a == b)
            return std::unexpected(SError{EErrorCode::InvalidArgument, SMessage::key(EMessageKey::FsopsErrorSameItem).toJsonString()});

        const auto      staged = stagingName(dst, "new");
        std::error_code ec;
        std::filesystem::create_symlink(src, staged, ec);
        if (ec)
            return std::unexpected(SError{EErrorCode::IoError, ec.message()});

        const auto old = stagingName(dst, "old");
        if (::rename(dst.c_str(), old.c_str()) != 0) {
            const int err = errno;
            std::filesystem::remove(staged, ec);
            return std::unexpected(errnoError(err));
        }
        if (::rename(staged.c_str(), dst.c_str()) != 0) {
            const int err = errno;
            (void)::rename(old.c_str(), dst.c_str());
            std::filesystem::remove(staged, ec);
            return std::unexpected(errnoError(err));
        }
        return removeTree(old);
    }

    TResult<void> CFileOperationRunner::renameNoReplace(const std::filesystem::path& from, const std::filesystem::path& to) {
        const long r = ::syscall(SYS_renameat2, AT_FDCWD, from.c_str(), AT_FDCWD, to.c_str(), RENAME_NOREPLACE);
        if (r == 0)
            return {};
        const int err = errno;
        if (err == EINVAL || err == ENOSYS || err == EOPNOTSUPP) {
            struct stat st{};
            if (::lstat(to.c_str(), &st) == 0)
                return std::unexpected(SError{EErrorCode::AlreadyExists, "destination exists"});
            if (::rename(from.c_str(), to.c_str()) != 0)
                return std::unexpected(errnoError(errno));
            return {};
        }
        return std::unexpected(errnoError(err));
    }

    TResult<std::filesystem::path> CFileOperationRunner::placeUnique(const std::filesystem::path& from, const std::filesystem::path& dir, std::string_view name) {
        for (;;) {
            const auto to  = uniqueName(dir, name);
            const auto res = renameNoReplace(from, to);
            if (res.has_value())
                return to;
            if (res.error().code == EErrorCode::AlreadyExists)
                continue;
            return std::unexpected(res.error());
        }
    }

    std::filesystem::path CFileOperationRunner::uniqueName(const std::filesystem::path& dest, std::string_view name) {
        const auto  first = dest / name;
        struct stat st{};
        if (::lstat(first.c_str(), &st) != 0)
            return first;

        std::string lower(name);
        for (char& ch : lower)
            ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));

        static constexpr std::array<std::string_view, 4> kMulti  = {".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2"};
        std::size_t                                      splitAt = name.size();
        bool                                             matched = false;
        for (const auto ext : kMulti) {
            if (lower.ends_with(ext) && name.size() > ext.size()) {
                splitAt = name.size() - ext.size();
                matched = true;
                break;
            }
        }
        if (!matched) {
            const std::size_t dot = name.rfind('.');
            if (dot != std::string_view::npos && dot > 0)
                splitAt = dot;
        }

        const std::string_view stem = name.substr(0, splitAt);
        const std::string_view ext  = name.substr(splitAt);
        for (std::uint32_t n = 2; n < 1000000U; ++n) {
            const auto cand = dest / std::format("{} ({}){}", stem, n, ext);
            if (::lstat(cand.c_str(), &st) != 0)
                return cand;
        }
        return dest / std::format("{} (overflow){}", stem, ext);
    }

} // namespace loaf
