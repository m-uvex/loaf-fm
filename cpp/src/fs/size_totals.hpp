#pragma once

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace loaf {

    struct SMeasureResult {
        std::uint64_t bytes     = 0;
        std::uint64_t count     = 0;
        bool          hadErrors = false;
    };

    struct SSizeOutcome {
        std::string text;
        std::string state;

        bool        operator==(const SSizeOutcome&) const = default;
    };

    struct SFsSpace {
        std::uint64_t totalBytes = 0;
        std::uint64_t freeBytes  = 0;
    };

    [[nodiscard]] std::optional<SFsSpace>                           queryStatvfs(const std::filesystem::path& path);
    [[nodiscard]] SMeasureResult                                    measureDetailed(std::span<const std::filesystem::path> roots, std::function_ref<bool()> cancelled);

    [[nodiscard]] std::optional<std::vector<std::filesystem::path>> dedupRootsCancellable(std::span<const std::filesystem::path> paths, std::function_ref<bool()> cancelled);
    [[nodiscard]] std::vector<std::filesystem::path>                dedupRoots(std::span<const std::filesystem::path> paths);

    [[nodiscard]] std::string                                       unescapeMountinfoField(std::string_view field);
    [[nodiscard]] bool                                              isMountRootInMountinfo(std::string_view content, const std::filesystem::path& canonicalDir);

    class CSizeLane {
      public:
        using DeliverFn = std::move_only_function<void(std::uint64_t, std::shared_ptr<std::atomic<std::uint64_t>>, SSizeOutcome)>;

        CSizeLane();
        ~CSizeLane();

        CSizeLane(const CSizeLane&)                             = delete;
        CSizeLane&                  operator=(const CSizeLane&) = delete;

        void                        cancel();
        void                        request(std::vector<std::filesystem::path> paths, std::optional<std::filesystem::path> dirRoot, DeliverFn deliver);

        [[nodiscard]] std::uint64_t currentGeneration() const;

      private:
        struct SJob {
            std::uint64_t                        generation = 0;
            std::vector<std::filesystem::path>   paths;
            std::optional<std::filesystem::path> dirRoot;
            DeliverFn                            deliver;
        };

        struct SState {
            std::shared_ptr<std::atomic<std::uint64_t>> generation = std::make_shared<std::atomic<std::uint64_t>>(0);
            std::atomic<bool>                           inFlight{false};
            std::mutex                                  mutex;
            std::optional<SJob>                         pending;
        };

        std::shared_ptr<SState> mState;
    };

} // namespace loaf
