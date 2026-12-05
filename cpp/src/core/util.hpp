#pragma once

#include "error.hpp"

#include "qbytearray.h"
#include "qbytearrayview.h"
#include "qstring.h"
#include "qstringlist.h"

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

class QThreadPool;

namespace loaf {

    // Small RAII wrapper for POSIX file descriptors.
    class CScopedFd {
      public:
        CScopedFd() = default;
        explicit CScopedFd(int fd) noexcept : mFd(fd) {}
        ~CScopedFd();

        CScopedFd(const CScopedFd&)            = delete;
        CScopedFd& operator=(const CScopedFd&) = delete;

        CScopedFd(CScopedFd&& other) noexcept;
        CScopedFd&        operator=(CScopedFd&& other) noexcept;

        [[nodiscard]] int get() const noexcept {
            return mFd;
        }
        [[nodiscard]] bool isValid() const noexcept {
            return mFd >= 0;
        }
        int  release() noexcept;
        void reset(int fd = -1) noexcept;

      private:
        int mFd = -1;
    };

    struct SProcessOutput {
        bool        ok = false;
        std::string stdoutText;
        std::string stderrText;
    };

    [[nodiscard]] std::optional<std::filesystem::path> which(std::string_view name);
    [[nodiscard]] std::optional<std::filesystem::path> whichAny(std::span<const std::string_view> names);
    [[nodiscard]] bool                                 isExecutable(const std::filesystem::path& path);

    [[nodiscard]] bool                                 spawnDetached(const QString& program, const QStringList& args, const QString& workingDir = {});
    [[nodiscard]] SProcessOutput        runCapture(const QString& program, const QStringList& args, std::optional<QByteArrayView> stdinData = std::nullopt, int timeoutMs = -1,
                                                   bool cLocale = false);

    [[nodiscard]] std::string           trimCopy(std::string_view input);
    [[nodiscard]] std::string           toLowerCopy(std::string_view input);

    [[nodiscard]] std::filesystem::path homeDir();
    [[nodiscard]] std::filesystem::path configHome();
    [[nodiscard]] std::filesystem::path dataHome();
    [[nodiscard]] std::filesystem::path cacheHome();
    [[nodiscard]] std::vector<std::filesystem::path> dataDirs();

    [[nodiscard]] TResult<void>                      writeAtomic(const std::filesystem::path& path, std::span<const std::byte> data);
    [[nodiscard]] TResult<void>                      writeAtomic(const std::filesystem::path& path, std::string_view data);

    [[nodiscard]] std::string                        formatSize(std::uint64_t bytes);

    // Separate pools prevent multi-GiB transfers/archives/lsblk from starving interactive scans.
    [[nodiscard]] QThreadPool* interactiveThreadPool();
    [[nodiscard]] QThreadPool* bulkThreadPool();
    void                       shutdownThreadPools(int timeoutMs = 5000);

    // Return freed heap arenas back to the OS on glibc (no-op elsewhere).
    void releaseUnusedHeap();

} // namespace loaf
