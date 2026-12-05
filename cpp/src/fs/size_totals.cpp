#include "size_totals.hpp"

#include "../core/util.hpp"

#include "qthreadpool.h"

#include "qtconcurrentrun.h"
#include <algorithm>
#include <fstream>
#include <set>
#include <sstream>
#include <sys/stat.h>
#include <sys/statvfs.h>

namespace loaf {

    namespace {

        std::filesystem::path normalizeNonSymlink(const std::filesystem::path& p) {
            std::error_code ec;
            if (p.has_parent_path() && p.has_filename()) {
                const auto canonParent = std::filesystem::canonical(p.parent_path(), ec);
                if (!ec)
                    return canonParent / p.filename();
            }
            const auto canon = std::filesystem::canonical(p, ec);
            return ec ? p : canon;
        }

        std::size_t pathComponentCount(const std::filesystem::path& p) {
            std::size_t n = 0;
            for (const auto& comp : p) {
                (void)comp;
                ++n;
            }
            return n;
        }

        constexpr int kMaxMeasureDepth = 64;

        void          measureOne(const std::filesystem::path& path, std::function_ref<bool()> cancelled, SMeasureResult& out, int depth = 0) {
            if (cancelled())
                return;
            struct stat lmeta{};
            if (::lstat(path.c_str(), &lmeta) != 0) {
                out.hadErrors = true;
                return;
            }
            if (S_ISLNK(lmeta.st_mode)) {
                out.count += 1;
                return;
            }
            if (S_ISREG(lmeta.st_mode)) {
                out.bytes += static_cast<std::uint64_t>(lmeta.st_size);
                out.count += 1;
                return;
            }
            if (S_ISDIR(lmeta.st_mode)) {
                if (depth >= kMaxMeasureDepth) {
                    out.hadErrors = true;
                    out.count += 1;
                    return;
                }
                std::error_code ec;
                auto            it = std::filesystem::directory_iterator(path, ec);
                if (ec) {
                    out.hadErrors = true;
                    return;
                }
                while (!ec && it != std::filesystem::directory_iterator{}) {
                    if (cancelled())
                        return;
                    measureOne(it->path(), cancelled, out, depth + 1);
                    it.increment(ec);
                }
                if (ec)
                    out.hadErrors = true;
                out.count += 1;
            }
        }

        std::optional<std::filesystem::path> isMountRoot(const std::filesystem::path& dir) {
            std::error_code ec;
            auto            canon = std::filesystem::canonical(dir, ec);
            if (ec)
                canon = dir;
            std::ifstream in("/proc/self/mountinfo");
            if (!in)
                return std::nullopt;
            std::ostringstream ss;
            ss << in.rdbuf();
            if (isMountRootInMountinfo(ss.str(), canon))
                return canon;
            return std::nullopt;
        }

    } // namespace

    std::optional<SFsSpace> queryStatvfs(const std::filesystem::path& path) {
        struct statvfs st{};
        if (::statvfs(path.c_str(), &st) != 0)
            return std::nullopt;
        const std::uint64_t frag  = (st.f_frsize > 0) ? static_cast<std::uint64_t>(st.f_frsize) : static_cast<std::uint64_t>(st.f_bsize);
        const std::uint64_t total = static_cast<std::uint64_t>(st.f_blocks) * frag;
        const std::uint64_t free  = static_cast<std::uint64_t>(st.f_bavail) * frag;
        return SFsSpace{total, free};
    }

    SMeasureResult measureDetailed(std::span<const std::filesystem::path> roots, std::function_ref<bool()> cancelled) {
        SMeasureResult out;
        for (const auto& root : roots) {
            if (cancelled())
                break;
            measureOne(root, cancelled, out);
        }
        return out;
    }

    std::optional<std::vector<std::filesystem::path>> dedupRootsCancellable(std::span<const std::filesystem::path> paths, std::function_ref<bool()> cancelled) {
        std::vector<std::filesystem::path>                                                 symlinks;
        std::vector<std::tuple<std::size_t, std::filesystem::path, std::filesystem::path>> realRoots;

        for (const auto& p : paths) {
            if (cancelled())
                return std::nullopt;
            struct stat st{};
            const bool  isSym = (::lstat(p.c_str(), &st) == 0) && S_ISLNK(st.st_mode);
            if (isSym) {
                symlinks.push_back(p);
            } else {
                const auto norm = normalizeNonSymlink(p);
                realRoots.emplace_back(pathComponentCount(norm), norm, p);
            }
        }

        std::ranges::sort(realRoots, [](const auto& a, const auto& b) {
            if (std::get<0>(a) != std::get<0>(b))
                return std::get<0>(a) < std::get<0>(b);
            return std::get<1>(a) < std::get<1>(b);
        });

        std::set<std::filesystem::path>    keptNorms;
        std::vector<std::filesystem::path> out;
        for (auto& [depth, norm, orig] : realRoots) {
            (void)depth;
            if (cancelled())
                return std::nullopt;
            bool                  covered = false;
            std::filesystem::path cur     = norm;
            for (;;) {
                if (keptNorms.contains(cur)) {
                    covered = true;
                    break;
                }
                const auto parent = cur.parent_path();
                if (parent == cur || parent.empty())
                    break;
                cur = parent;
            }
            if (covered)
                continue;
            keptNorms.insert(norm);
            out.push_back(std::move(orig));
        }

        for (auto& s : symlinks)
            out.push_back(std::move(s));
        return out;
    }

    std::vector<std::filesystem::path> dedupRoots(std::span<const std::filesystem::path> paths) {
        return dedupRootsCancellable(paths, []() { return false; }).value_or(std::vector<std::filesystem::path>{});
    }

    std::string unescapeMountinfoField(std::string_view field) {
        std::string out;
        out.reserve(field.size());
        std::size_t i = 0;
        while (i < field.size()) {
            if (field[i] == '\\' && i + 3 < field.size()) {
                const char d0 = field[i + 1];
                const char d1 = field[i + 2];
                const char d2 = field[i + 3];
                if (d0 >= '0' && d0 <= '7' && d1 >= '0' && d1 <= '7' && d2 >= '0' && d2 <= '7') {
                    const auto val = static_cast<char>(((d0 - '0') << 6) | ((d1 - '0') << 3) | (d2 - '0'));
                    out.push_back(val);
                    i += 4;
                    continue;
                }
            }
            out.push_back(field[i]);
            ++i;
        }
        return out;
    }

    bool isMountRootInMountinfo(std::string_view content, const std::filesystem::path& canonicalDir) {
        std::size_t pos = 0;
        while (pos < content.size()) {
            const std::size_t      nl     = content.find('\n', pos);
            const std::string_view line   = (nl == std::string_view::npos) ? content.substr(pos) : content.substr(pos, nl - pos);
            std::size_t            fStart = 0;
            int                    field  = 0;
            while (fStart <= line.size()) {
                const std::size_t sp = line.find(' ', fStart);
                if (field == 4) {
                    const std::string_view f5 = (sp == std::string_view::npos) ? line.substr(fStart) : line.substr(fStart, sp - fStart);
                    if (std::filesystem::path(unescapeMountinfoField(f5)) == canonicalDir)
                        return true;
                    break;
                }
                if (sp == std::string_view::npos)
                    break;
                fStart = sp + 1;
                ++field;
            }
            if (nl == std::string_view::npos)
                break;
            pos = nl + 1;
        }
        return false;
    }

    CSizeLane::CSizeLane() : mState(std::make_shared<SState>()) {}

    CSizeLane::~CSizeLane() {
        cancel();
    }

    void CSizeLane::cancel() {
        mState->generation->fetch_add(1, std::memory_order_seq_cst);
        std::scoped_lock lock(mState->mutex);
        mState->pending.reset();
    }

    std::uint64_t CSizeLane::currentGeneration() const {
        return mState->generation->load(std::memory_order_seq_cst);
    }

    void CSizeLane::request(std::vector<std::filesystem::path> paths, std::optional<std::filesystem::path> dirRoot, DeliverFn deliver) {
        const std::uint64_t gen = mState->generation->fetch_add(1, std::memory_order_seq_cst) + 1;
        {
            std::scoped_lock lock(mState->mutex);
            mState->pending = SJob{gen, std::move(paths), std::move(dirRoot), std::move(deliver)};
        }

        bool expected = false;
        if (!mState->inFlight.compare_exchange_strong(expected, true, std::memory_order_seq_cst))
            return;

        auto state = mState;
        (void)QtConcurrent::run(bulkThreadPool(), [state = std::move(state)]() {
            struct SInFlightGuard {
                std::shared_ptr<SState> st;
                ~SInFlightGuard() {
                    if (st)
                        st->inFlight.store(false, std::memory_order_seq_cst);
                }
            } guard{state};

            for (;;) {
                std::optional<SJob> job;
                {
                    std::scoped_lock lock(state->mutex);
                    if (!state->pending.has_value()) {
                        state->inFlight.store(false, std::memory_order_seq_cst);
                        guard.st.reset();
                        break;
                    }
                    job = std::move(state->pending);
                    state->pending.reset();
                }

                if (state->generation->load(std::memory_order_seq_cst) != job->generation)
                    continue;

                if (job->dirRoot.has_value()) {
                    if (const auto mountPath = isMountRoot(*job->dirRoot); mountPath.has_value()) {
                        SSizeOutcome outcome;
                        if (const auto sp = queryStatvfs(*mountPath); sp.has_value() && sp->totalBytes > 0) {
                            const std::uint64_t used = (sp->totalBytes > sp->freeBytes) ? (sp->totalBytes - sp->freeBytes) : 0ULL;
                            outcome                  = {formatSize(used), "used"};
                        } else {
                            outcome = {{}, "unavailable"};
                        }
                        if (state->generation->load(std::memory_order_seq_cst) != job->generation)
                            continue;
                        job->deliver(job->generation, state->generation, std::move(outcome));
                        continue;
                    }
                }

                auto       isCancelled = [&]() { return state->generation->load(std::memory_order_seq_cst) != job->generation; };
                const auto roots       = dedupRootsCancellable(job->paths, isCancelled);
                if (!roots.has_value())
                    continue;

                const SMeasureResult res = measureDetailed(*roots, isCancelled);
                if (state->generation->load(std::memory_order_seq_cst) != job->generation)
                    continue;

                SSizeOutcome outcome{formatSize(res.bytes), res.hadErrors ? "partial" : "ready"};
                job->deliver(job->generation, state->generation, std::move(outcome));
            }
        });
    }

} // namespace loaf
