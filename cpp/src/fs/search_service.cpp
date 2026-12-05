#include "search_service.hpp"

#include "trash_service.hpp"

#include "qstring.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <deque>
#include <fstream>
#include <set>
#include <sstream>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unordered_set>

namespace loaf {

    namespace {

        constexpr std::array<std::string_view, 9> kNoiseDirs = {
            ".git", "node_modules", "target", ".cache", ".direnv", "__pycache__", ".npm", ".cargo", ".rustup",
        };

        std::unordered_set<dev_t> excludedDevices() {
            std::unordered_set<dev_t> out;
            std::ifstream             in("/proc/self/mountinfo");
            std::string               line;
            while (std::getline(in, line)) {
                const std::size_t sep = line.find(" - ");
                if (sep == std::string::npos)
                    continue;
                std::istringstream pre(line.substr(0, sep));
                std::string        mountId;
                std::string        parentId;
                std::string        majorMinor;
                if (!(pre >> mountId >> parentId >> majorMinor))
                    continue;
                const std::size_t colon = majorMinor.find(':');
                if (colon == std::string::npos)
                    continue;
                std::istringstream post(line.substr(sep + 3));
                std::string        fs;
                if (!(post >> fs))
                    continue;

                static constexpr std::array<std::string_view, 10> kRemote = {
                    "nfs", "nfs4", "cifs", "smb3", "smbfs", "sshfs", "9p", "afs", "ceph", "glusterfs",
                };
                const bool isFuseRemote = fs.starts_with("fuse.") && fs != "fuse.ntfs-3g" && fs != "fuse.ntfs" && fs != "fuse.exfat";
                const bool isRemote     = (std::ranges::find(kRemote, fs) != kRemote.end()) || isFuseRemote;
                const bool isVirtual    = CTrashService::isVirtualFs(fs) && fs != "tmpfs";
                if (!isRemote && !isVirtual)
                    continue;
                try {
                    const unsigned int maj = static_cast<unsigned int>(std::stoul(majorMinor.substr(0, colon)));
                    const unsigned int min = static_cast<unsigned int>(std::stoul(majorMinor.substr(colon + 1)));
                    out.insert(makedev(maj, min));
                } catch (...) {}
            }
            return out;
        }

        bool fileContains(const std::filesystem::path& path, std::string_view needleLower, std::uint64_t size) {
            if (size == 0 || size > 4ULL * 1024 * 1024 || needleLower.empty())
                return false;
            std::ifstream in(path, std::ios::binary);
            if (!in)
                return false;
            std::string buf(static_cast<std::size_t>(size), '\0');
            in.read(buf.data(), static_cast<std::streamsize>(buf.size()));
            const std::size_t got = static_cast<std::size_t>(in.gcount());
            buf.resize(got);
            const std::size_t checkLen = std::min<std::size_t>(got, 8192);
            if (buf.substr(0, checkLen).find('\0') != std::string::npos)
                return false;
            const std::string low = CDirectoryScanner::lowerFilter(buf);
            return low.find(needleLower) != std::string::npos;
        }

    } // namespace

    std::size_t CSearchService::run(const SSearchQuery& query, std::function_ref<bool()> cancelled, std::function_ref<void(std::vector<SFileEntry>)> onBatch) {
        const std::string needle = CDirectoryScanner::lowerFilter(query.text);
        if (needle.empty())
            return 0;

        const auto                                                excluded = excludedDevices();
        std::vector<SFileEntry>                                   batch;
        std::size_t                                               total    = 0;
        auto                                                      lastEmit = std::chrono::steady_clock::now();
        std::deque<std::pair<std::filesystem::path, std::size_t>> queue;
        queue.emplace_back(query.root, 0);
        std::set<std::pair<dev_t, ino_t>>     visitedDirs;
        const std::unordered_set<std::string> emptyHidden;

        while (!queue.empty()) {
            if (cancelled() || total >= query.maxResults)
                break;
            auto [dir, depth] = std::move(queue.front());
            queue.pop_front();

            std::error_code ec;
            auto            it = std::filesystem::directory_iterator(dir, ec);
            if (ec)
                continue;
            while (!ec && it != std::filesystem::directory_iterator{}) {
                if (total >= query.maxResults || cancelled())
                    break;
                const auto        entryPath = it->path();
                const std::string name      = entryPath.filename().string();
                it.increment(ec);
                if (!query.showHidden && name.starts_with('.') && !needle.starts_with('.'))
                    continue;

                struct stat lmeta{};
                if (::lstat(entryPath.c_str(), &lmeta) != 0)
                    continue;

                const std::string nameLower = CDirectoryScanner::lowerFilter(name);
                const bool        nameHit   = nameLower.find(needle) != std::string::npos;

                if (S_ISDIR(lmeta.st_mode)) {
                    const bool isNoise = std::ranges::find(kNoiseDirs, name) != kNoiseDirs.end();
                    if (!isNoise && depth < 24 && !excluded.contains(lmeta.st_dev) && visitedDirs.insert({lmeta.st_dev, lmeta.st_ino}).second)
                        queue.emplace_back(entryPath, depth + 1);
                }

                const bool contentHit =
                    !nameHit && query.contents && S_ISREG(lmeta.st_mode) && lmeta.st_size >= 0 && fileContains(entryPath, needle, static_cast<std::uint64_t>(lmeta.st_size));
                if (nameHit || contentHit) {
                    if (auto item = CDirectoryScanner::entryFor(entryPath, name, emptyHidden); item.has_value()) {
                        item->detail = dir.string();
                        batch.push_back(std::move(*item));
                        ++total;
                    }
                }

                const auto now = std::chrono::steady_clock::now();
                if (!batch.empty() && (now - lastEmit) >= std::chrono::milliseconds(150)) {
                    onBatch(std::move(batch));
                    batch.clear();
                    lastEmit = now;
                }
            }
        }

        if (!batch.empty() && !cancelled())
            onBatch(std::move(batch));
        return total;
    }

} // namespace loaf
