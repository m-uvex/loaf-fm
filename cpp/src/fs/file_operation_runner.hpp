#pragma once

#include "../core/error.hpp"

#include <cstdint>
#include <filesystem>
#include <string_view>

namespace loaf {

    class ITransferMonitor {
      public:
        virtual ~ITransferMonitor()                                                                   = default;
        [[nodiscard]] virtual bool cancelled() const                                                  = 0;
        virtual void               advance(std::uint64_t bytes, const std::filesystem::path& current) = 0;
    };

    class CSilentMonitor final : public ITransferMonitor {
      public:
        [[nodiscard]] bool cancelled() const override {
            return false;
        }
        void advance(std::uint64_t, const std::filesystem::path&) override {}
    };

    class CFileOperationRunner {
      public:
        [[nodiscard]] static bool                           isInside(const std::filesystem::path& inner, const std::filesystem::path& outer);
        [[nodiscard]] static bool                           isUnsupportedPermErrno(int errNo);

        [[nodiscard]] static TResult<void>                  copyTree(const std::filesystem::path& src, const std::filesystem::path& dst, ITransferMonitor& monitor);
        [[nodiscard]] static TResult<void>                  movePath(const std::filesystem::path& src, const std::filesystem::path& dst, ITransferMonitor& monitor);
        [[nodiscard]] static TResult<void>                  replace(const std::filesystem::path& src, const std::filesystem::path& dst, bool isMove, ITransferMonitor& monitor);
        [[nodiscard]] static TResult<void>                  replaceWithLink(const std::filesystem::path& src, const std::filesystem::path& dst);
        [[nodiscard]] static TResult<void>                  removeTree(const std::filesystem::path& path);
        static void                                         syncFilesystem(const std::filesystem::path& path);

        [[nodiscard]] static TResult<void>                  renameNoReplace(const std::filesystem::path& from, const std::filesystem::path& to);
        [[nodiscard]] static TResult<std::filesystem::path> placeUnique(const std::filesystem::path& from, const std::filesystem::path& dir, std::string_view name);
        [[nodiscard]] static std::filesystem::path          uniqueName(const std::filesystem::path& dest, std::string_view name);
    };

} // namespace loaf
