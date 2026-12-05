#include "util.hpp"

#include "qcoreapplication.h"
#include "qprocess.h"
#include "qthread.h"
#include "qthreadpool.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <format>
#include <fstream>
#include <mutex>
#ifdef __GLIBC__
#include <malloc.h>
#endif
#include <sys/stat.h>
#include <system_error>
#include <unistd.h>
#include <unordered_map>
#include <utility>

namespace loaf {

    namespace {

        std::mutex                                                            gWhichMutex;
        std::unordered_map<std::string, std::optional<std::filesystem::path>> gWhichCache;

        std::string                                                           envOrEmpty(const char* name) {
            const char* val = std::getenv(name);
            return val ? std::string(val) : std::string();
        }

    } // namespace

    CScopedFd::~CScopedFd() {
        reset();
    }

    CScopedFd::CScopedFd(CScopedFd&& other) noexcept : mFd(std::exchange(other.mFd, -1)) {}

    CScopedFd& CScopedFd::operator=(CScopedFd&& other) noexcept {
        if (this != &other)
            reset(other.release());
        return *this;
    }

    int CScopedFd::release() noexcept {
        return std::exchange(mFd, -1);
    }

    void CScopedFd::reset(int fd) noexcept {
        if (mFd >= 0)
            ::close(mFd);
        mFd = fd;
    }

    bool isExecutable(const std::filesystem::path& path) {
        struct stat st{};
        if (::stat(path.c_str(), &st) != 0)
            return false;
        return S_ISREG(st.st_mode) && (st.st_mode & 0111) != 0;
    }

    std::optional<std::filesystem::path> which(std::string_view name) {
        if (name.empty())
            return std::nullopt;

        const std::string key(name);
        {
            std::scoped_lock lock(gWhichMutex);
            if (const auto it = gWhichCache.find(key); it != gWhichCache.end())
                return it->second;
        }

        std::vector<std::filesystem::path> dirs;
        const std::string                  pathEnv = envOrEmpty("PATH");
        std::size_t                        start   = 0;
        while (start <= pathEnv.size()) {
            const std::size_t colon = pathEnv.find(':', start);
            const std::string part  = (colon == std::string::npos) ? pathEnv.substr(start) : pathEnv.substr(start, colon - start);
            if (!part.empty())
                dirs.emplace_back(part);
            if (colon == std::string::npos)
                break;
            start = colon + 1;
        }

        const std::string home = envOrEmpty("HOME");
        const std::string user = envOrEmpty("USER");
        dirs.emplace_back("/run/current-system/sw/bin");
        dirs.emplace_back("/run/wrappers/bin");
        if (!user.empty())
            dirs.emplace_back(std::format("/etc/profiles/per-user/{}/bin", user));
        if (!home.empty())
            dirs.emplace_back(std::format("{}/.nix-profile/bin", home));
        dirs.emplace_back("/usr/local/bin");
        dirs.emplace_back("/usr/bin");
        dirs.emplace_back("/bin");

        std::optional<std::filesystem::path> found;
        for (const auto& dir : dirs) {
            const auto candidate = dir / key;
            if (isExecutable(candidate)) {
                found = candidate;
                break;
            }
        }

        {
            std::scoped_lock lock(gWhichMutex);
            gWhichCache.insert_or_assign(key, found);
        }
        return found;
    }

    std::optional<std::filesystem::path> whichAny(std::span<const std::string_view> names) {
        for (const auto name : names) {
            if (auto found = which(name); found.has_value())
                return found;
        }
        return std::nullopt;
    }

    bool spawnDetached(const QString& program, const QStringList& args, const QString& workingDir) {
        return QProcess::startDetached(program, args, workingDir);
    }

    SProcessOutput runCapture(const QString& program, const QStringList& args, std::optional<QByteArrayView> stdinData, int timeoutMs, bool cLocale) {
        QProcess proc;
        proc.setProgram(program);
        proc.setArguments(args);
        if (cLocale) {
            QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
            env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C"));
            env.insert(QStringLiteral("LANG"), QStringLiteral("C"));
            proc.setProcessEnvironment(env);
        }
        proc.start();
        if (!proc.waitForStarted(timeoutMs > 0 ? std::min(timeoutMs, 5000) : 5000))
            return {false, {}, proc.errorString().toStdString()};

        if (stdinData.has_value()) {
            proc.write(stdinData->data(), stdinData->size());
            proc.closeWriteChannel();
        } else {
            proc.closeWriteChannel();
        }

        if (!proc.waitForFinished(timeoutMs)) {
            proc.kill();
            proc.waitForFinished(1000);
            return {false, proc.readAllStandardOutput().toStdString(), "Command timed out"};
        }

        const bool ok = proc.exitStatus() == QProcess::NormalExit && proc.exitCode() == 0;
        return {
            ok,
            proc.readAllStandardOutput().toStdString(),
            proc.readAllStandardError().toStdString(),
        };
    }

    std::string trimCopy(std::string_view input) {
        std::size_t start = 0;
        while (start < input.size() && std::isspace(static_cast<unsigned char>(input[start])) != 0)
            ++start;
        std::size_t end = input.size();
        while (end > start && std::isspace(static_cast<unsigned char>(input[end - 1])) != 0)
            --end;
        return std::string(input.substr(start, end - start));
    }

    std::string toLowerCopy(std::string_view input) {
        std::string out(input);
        for (char& c : out)
            c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        return out;
    }

    std::filesystem::path homeDir() {
        const std::string home = envOrEmpty("HOME");
        return home.empty() ? std::filesystem::path("/") : std::filesystem::path(home);
    }

    std::filesystem::path configHome() {
        const std::string xdg = envOrEmpty("XDG_CONFIG_HOME");
        return xdg.empty() ? (homeDir() / ".config") : std::filesystem::path(xdg);
    }

    std::filesystem::path dataHome() {
        const std::string xdg = envOrEmpty("XDG_DATA_HOME");
        return xdg.empty() ? (homeDir() / ".local/share") : std::filesystem::path(xdg);
    }

    std::filesystem::path cacheHome() {
        const std::string xdg = envOrEmpty("XDG_CACHE_HOME");
        return xdg.empty() ? (homeDir() / ".cache") : std::filesystem::path(xdg);
    }

    std::vector<std::filesystem::path> dataDirs() {
        std::string raw = envOrEmpty("XDG_DATA_DIRS");
        if (raw.find_first_not_of(" \t\r\n") == std::string::npos)
            raw = "/usr/local/share:/usr/share";

        std::vector<std::filesystem::path> dirs;
        std::size_t                        start = 0;
        while (start <= raw.size()) {
            const std::size_t colon = raw.find(':', start);
            const std::string part  = (colon == std::string::npos) ? raw.substr(start) : raw.substr(start, colon - start);
            if (!part.empty())
                dirs.emplace_back(part);
            if (colon == std::string::npos)
                break;
            start = colon + 1;
        }

        for (const char* extra : {"/run/current-system/sw/share", "/var/lib/flatpak/exports/share"}) {
            const std::filesystem::path extraPath(extra);
            if (std::find(dirs.begin(), dirs.end(), extraPath) == dirs.end())
                dirs.push_back(extraPath);
        }
        return dirs;
    }

    TResult<void> writeAtomic(const std::filesystem::path& path, std::span<const std::byte> data) {
        std::error_code             ec;
        const std::filesystem::path parent = path.has_parent_path() ? path.parent_path() : std::filesystem::path(".");
        if (path.has_parent_path()) {
            std::filesystem::create_directories(parent, ec);
            if (ec)
                return std::unexpected(SError{EErrorCode::IoError, ec.message()});
        }

        static std::atomic<std::uint64_t> seq{0};
        const std::string                 tmpName = std::format(".{}.loaf-tmp-{}-{}", path.filename().string(), ::getpid(), seq.fetch_add(1, std::memory_order_relaxed));
        const std::filesystem::path       tmpPath = parent / tmpName;

        CScopedFd                         fd(::open(tmpPath.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600));
        if (!fd.isValid())
            return std::unexpected(SError{EErrorCode::IoError, std::format("failed to open temp file {}: {}", tmpPath.string(), std::generic_category().message(errno))});

        std::size_t written = 0;
        while (written < data.size()) {
            const ssize_t n = ::write(fd.get(), data.data() + written, data.size() - written);
            if (n < 0) {
                if (errno == EINTR)
                    continue;
                const int err = errno;
                fd.reset();
                (void)::unlink(tmpPath.c_str());
                return std::unexpected(SError{EErrorCode::IoError, std::format("failed to write temp file {}: {}", tmpPath.string(), std::generic_category().message(err))});
            }
            written += static_cast<std::size_t>(n);
        }

        if (::fsync(fd.get()) != 0 && errno != EINVAL && errno != EROFS && errno != EOPNOTSUPP) {
            const int err = errno;
            fd.reset();
            (void)::unlink(tmpPath.c_str());
            return std::unexpected(SError{EErrorCode::IoError, std::format("failed to fsync temp file {}: {}", tmpPath.string(), std::generic_category().message(err))});
        }

        if (::close(fd.release()) != 0) {
            const int err = errno;
            (void)::unlink(tmpPath.c_str());
            return std::unexpected(SError{EErrorCode::IoError, std::format("failed to close temp file {}: {}", tmpPath.string(), std::generic_category().message(err))});
        }

        if (::rename(tmpPath.c_str(), path.c_str()) != 0) {
            const int err = errno;
            (void)::unlink(tmpPath.c_str());
            return std::unexpected(SError{EErrorCode::IoError, std::generic_category().message(err)});
        }

        CScopedFd dirFd(::open(parent.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC));
        if (dirFd.isValid())
            (void)::fsync(dirFd.get());
        return {};
    }

    TResult<void> writeAtomic(const std::filesystem::path& path, std::string_view data) {
        return writeAtomic(path, std::as_bytes(std::span{data.data(), data.size()}));
    }

    std::string formatSize(std::uint64_t bytes) {
        static constexpr const char* kUnits[] = {"B", "KB", "MB", "GB", "TB"};
        if (bytes < 1024)
            return std::format("{} B", bytes);

        double      value = static_cast<double>(bytes);
        std::size_t idx   = 0;
        while (value >= 1024.0 && idx < 4) {
            value /= 1024.0;
            ++idx;
        }
        return std::format("{:.1f} {}", value, kUnits[idx]);
    }

    QThreadPool* interactiveThreadPool() {
        static QThreadPool pool;
        static const bool  configured = [&]() {
            pool.setMaxThreadCount(std::clamp(QThread::idealThreadCount(), 2, 6));
            pool.setExpiryTimeout(30000);
            qAddPostRoutine([]() {
                pool.clear();
                (void)pool.waitForDone(5000);
            });
            return true;
        }();
        (void)configured;
        return &pool;
    }

    QThreadPool* bulkThreadPool() {
        static QThreadPool pool;
        static const bool  configured = [&]() {
            pool.setMaxThreadCount(std::clamp(QThread::idealThreadCount() / 2, 2, 4));
            pool.setExpiryTimeout(30000);
            qAddPostRoutine([]() {
                pool.clear();
                (void)pool.waitForDone(5000);
            });
            return true;
        }();
        (void)configured;
        return &pool;
    }

    void shutdownThreadPools(int timeoutMs) {
        interactiveThreadPool()->clear();
        bulkThreadPool()->clear();
        QThreadPool::globalInstance()->clear();
        (void)interactiveThreadPool()->waitForDone(timeoutMs);
        (void)bulkThreadPool()->waitForDone(timeoutMs);
        (void)QThreadPool::globalInstance()->waitForDone(timeoutMs);
    }

    void releaseUnusedHeap() {
#ifdef __GLIBC__
        (void)::malloc_trim(0);
#endif
    }

} // namespace loaf
