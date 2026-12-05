#include "directory_scanner.hpp"

#include "qstring.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <charconv>
#include <ctime>
#include <dirent.h>
#include <fcntl.h>
#include <flat_map>
#include <format>
#include <fstream>
#include <sys/stat.h>
#include <unordered_map>

namespace loaf {

    namespace {

        class CScopedDir {
          public:
            explicit CScopedDir(DIR* handle) noexcept : mHandle(handle) {}

            ~CScopedDir() {
                if (mHandle != nullptr)
                    (void)::closedir(mHandle);
            }

            CScopedDir(const CScopedDir&)                   = delete;
            CScopedDir&        operator=(const CScopedDir&) = delete;

            [[nodiscard]] DIR* get() const noexcept {
                return mHandle;
            }

          private:
            DIR* mHandle = nullptr;
        };

        [[nodiscard]] constexpr bool isAsciiDigit(unsigned char c) noexcept {
            return c >= '0' && c <= '9';
        }

        [[nodiscard]] constexpr unsigned char toAsciiLower(unsigned char c) noexcept {
            return (c >= 'A' && c <= 'Z') ? static_cast<unsigned char>(c + ('a' - 'A')) : c;
        }

        const SFileEntry& asEntry(const SFileEntry& e) {
            return e;
        }
        const SFileEntry& asEntry(const EntryPtr& p) {
            return *p;
        }

        std::string toLowerUtf8(std::string_view s) {
            bool allAscii = true;
            for (const char ch : s) {
                if (static_cast<unsigned char>(ch) >= 0x80U) {
                    allAscii = false;
                    break;
                }
            }
            if (allAscii) {
                std::string out(s.size(), '\0');
                for (std::size_t idx = 0; idx < s.size(); ++idx)
                    out[idx] = static_cast<char>(toAsciiLower(static_cast<unsigned char>(s[idx])));
                return out;
            }
            return QString::fromUtf8(s.data(), static_cast<qsizetype>(s.size())).toLower().toStdString();
        }

        std::optional<std::tm> checkedLocaltime(std::int64_t ts) {
            if (ts == 0)
                return std::nullopt;
            const auto t = static_cast<std::time_t>(ts);
            std::tm    tm{};
            if (::localtime_r(&t, &tm) == nullptr)
                return std::nullopt;
            return tm;
        }

        std::string formatMonthYear(const std::tm& tm) {
            std::array<char, 64> buf{};
            const std::size_t    len = std::strftime(buf.data(), buf.size(), "%B %Y", &tm);
            if (len > 0)
                return std::string(buf.data(), len);
            static constexpr std::array<const char*, 12> kMonths = {
                "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
            };
            const int idx = std::clamp(tm.tm_mon, 0, 11);
            return std::format("{} {}", kMonths[static_cast<std::size_t>(idx)], tm.tm_year + 1900);
        }

        std::strong_ordering reverseOrder(std::strong_ordering ord) {
            if (ord < 0)
                return std::strong_ordering::greater;
            if (ord > 0)
                return std::strong_ordering::less;
            return std::strong_ordering::equal;
        }

        std::uint8_t sizeBucketRank(const SFileEntry& entry) {
            if (entry.isDir)
                return 0;
            if (entry.size == 0)
                return 1;
            if (entry.size < 1024ULL * 1024ULL)
                return 2;
            if (entry.size < 100ULL * 1024ULL * 1024ULL)
                return 3;
            if (entry.size < 1024ULL * 1024ULL * 1024ULL)
                return 4;
            return 5;
        }

        std::strong_ordering compareNameGroup(std::string_view la, std::string_view lb, bool ascending) {
            auto rank = [](std::string_view l) -> std::uint8_t {
                if (l ==
                        "0\xE2\x80\x93"
                        "9" ||
                    l == "0-9")
                    return 1;
                if (l == "Other")
                    return 2;
                return 0;
            };
            auto ord = rank(la) <=> rank(lb);
            if (ord == 0)
                ord = CDirectoryScanner::naturalCmp(la, lb);
            return ascending ? ord : reverseOrder(ord);
        }

        std::strong_ordering compareSizeGroup(const SFileEntry& a, const SFileEntry& b, const SSortSpec& spec) {
            if (a.isDir && b.isDir)
                return std::strong_ordering::equal;
            if (a.isDir != b.isDir) {
                if (spec.folders == "last")
                    return a.isDir ? std::strong_ordering::greater : std::strong_ordering::less;
                if (spec.folders == "mixed") {
                    const auto ord = a.isDir ? std::strong_ordering::less : std::strong_ordering::greater;
                    return spec.groupAscending ? ord : reverseOrder(ord);
                }
                return a.isDir ? std::strong_ordering::less : std::strong_ordering::greater;
            }
            const auto ord = sizeBucketRank(a) <=> sizeBucketRank(b);
            return spec.groupAscending ? ord : reverseOrder(ord);
        }

        std::strong_ordering compareGroupBuckets(const SFileEntry& a, const SFileEntry& b, const SSortSpec& spec, const SDateGroupContext& ctx) {
            if (spec.groupBy == "name")
                return compareNameGroup(CDirectoryScanner::nameGroupLabel(a.name), CDirectoryScanner::nameGroupLabel(b.name), spec.groupAscending);
            if (spec.groupBy == "modified")
                return CDirectoryScanner::compareDateGroupKeys(CDirectoryScanner::dateBucketKey(a.modified, ctx), CDirectoryScanner::dateBucketKey(b.modified, ctx),
                                                               spec.groupAscending);
            if (spec.groupBy == "size")
                return compareSizeGroup(a, b, spec);
            if (spec.groupBy == "type") {
                const auto ord = CDirectoryScanner::naturalCmp(CDirectoryScanner::typeGroupLabel(a.category, a.isDir), CDirectoryScanner::typeGroupLabel(b.category, b.isDir));
                return spec.groupAscending ? ord : reverseOrder(ord);
            }
            return std::strong_ordering::equal;
        }

        std::strong_ordering compareIntraBucket(const SFileEntry& a, const SFileEntry& b, const SSortSpec& spec) {
            if (spec.folders != "mixed" && a.isDir != b.isDir) {
                if (spec.folders == "last")
                    return a.isDir ? std::strong_ordering::greater : std::strong_ordering::less;
                return a.isDir ? std::strong_ordering::less : std::strong_ordering::greater;
            }

            auto                 byName = [&]() { return CDirectoryScanner::naturalCmp(a.name, b.name); };

            std::strong_ordering ord = std::strong_ordering::equal;
            if (spec.key == "name") {
                ord = byName();
                if (!spec.ascending)
                    ord = reverseOrder(ord);
            } else if (spec.key == "modified") {
                const bool aUnk = !checkedLocaltime(a.modified).has_value();
                const bool bUnk = !checkedLocaltime(b.modified).has_value();
                if (aUnk && bUnk)
                    ord = std::strong_ordering::equal;
                else if (aUnk)
                    ord = std::strong_ordering::greater;
                else if (bUnk)
                    ord = std::strong_ordering::less;
                else {
                    ord = b.modified <=> a.modified;
                    if (!spec.ascending)
                        ord = reverseOrder(ord);
                }
            } else if (spec.key == "size") {
                ord = a.size <=> b.size;
                if (ord == 0)
                    ord = byName();
                if (!spec.ascending)
                    ord = reverseOrder(ord);
            } else if (spec.key == "type") {
                ord = std::string_view(a.category) <=> std::string_view(b.category);
                if (ord == 0)
                    ord = CDirectoryScanner::extension(a.name) <=> CDirectoryScanner::extension(b.name);
                if (ord == 0)
                    ord = byName();
                if (!spec.ascending)
                    ord = reverseOrder(ord);
            } else {
                ord = byName();
            }

            if (ord == 0)
                ord = byName();
            if (ord == 0)
                ord = a.path <=> b.path;
            return ord;
        }

        bool globMatch(std::string_view pattern, std::string_view text) {
            const QString p    = QString::fromUtf8(pattern.data(), static_cast<qsizetype>(pattern.size()));
            const QString t    = QString::fromUtf8(text.data(), static_cast<qsizetype>(text.size()));
            qsizetype     pi   = 0;
            qsizetype     ti   = 0;
            qsizetype     star = -1;
            qsizetype     mti  = 0;
            while (ti < t.size()) {
                if (pi < p.size() && (p[pi] == QLatin1Char('?') || p[pi] == t[ti])) {
                    ++pi;
                    ++ti;
                } else if (pi < p.size() && p[pi] == QLatin1Char('*')) {
                    star = pi++;
                    mti  = ti;
                } else if (star >= 0) {
                    pi = star + 1;
                    ti = ++mti;
                } else {
                    return false;
                }
            }
            while (pi < p.size() && p[pi] == QLatin1Char('*'))
                ++pi;
            return pi == p.size();
        }

        std::optional<std::pair<std::uint8_t, std::uint64_t>> parseSizeFilter(std::string_view filterLower) {
            std::uint8_t     op = 0;
            std::string_view rest;
            if (filterLower.starts_with(">=")) {
                op   = 0;
                rest = filterLower.substr(2);
            } else if (filterLower.starts_with("<=")) {
                op   = 1;
                rest = filterLower.substr(2);
            } else if (filterLower.starts_with('>')) {
                op   = 2;
                rest = filterLower.substr(1);
            } else if (filterLower.starts_with('<')) {
                op   = 3;
                rest = filterLower.substr(1);
            } else {
                return std::nullopt;
            }

            while (!rest.empty() && std::isspace(static_cast<unsigned char>(rest.front())) != 0)
                rest.remove_prefix(1);

            std::size_t split = 0;
            while (split < rest.size() && (std::isdigit(static_cast<unsigned char>(rest[split])) != 0 || rest[split] == '.'))
                ++split;
            if (split == 0)
                return std::nullopt;

            double     num = 0.0;
            const auto res = std::from_chars(rest.data(), rest.data() + split, num);
            if (res.ec != std::errc{} || res.ptr != rest.data() + split)
                return std::nullopt;

            std::string_view unit = rest.substr(split);
            while (!unit.empty() && std::isspace(static_cast<unsigned char>(unit.front())) != 0)
                unit.remove_prefix(1);
            while (!unit.empty() && std::isspace(static_cast<unsigned char>(unit.back())) != 0)
                unit.remove_suffix(1);

            double mult = 0.0;
            if (unit.empty() || unit == "b")
                mult = 1.0;
            else if (unit == "k" || unit == "kb" || unit == "kib")
                mult = 1024.0;
            else if (unit == "m" || unit == "mb" || unit == "mib")
                mult = 1024.0 * 1024.0;
            else if (unit == "g" || unit == "gb" || unit == "gib")
                mult = 1024.0 * 1024.0 * 1024.0;
            else if (unit == "t" || unit == "tb" || unit == "tib")
                mult = 1024.0 * 1024.0 * 1024.0 * 1024.0;
            else
                return std::nullopt;

            const double scaled = num * mult;
            if (!std::isfinite(scaled) || scaled < 0.0 || scaled >= 18446744073709551616.0)
                return std::nullopt;
            return std::pair{op, static_cast<std::uint64_t>(scaled)};
        }

        std::unordered_set<std::string> dotHidden(const std::filesystem::path& dir) {
            std::unordered_set<std::string> out;
            std::ifstream                   in(dir / ".hidden");
            if (!in)
                return out;
            std::string line;
            while (std::getline(in, line)) {
                while (!line.empty() && std::isspace(static_cast<unsigned char>(line.back())) != 0)
                    line.pop_back();
                std::size_t start = 0;
                while (start < line.size() && std::isspace(static_cast<unsigned char>(line[start])) != 0)
                    ++start;
                if (start < line.size())
                    out.insert(line.substr(start));
            }
            return out;
        }

        template <typename T>
        std::vector<TListChange<T>> diffImpl(std::span<const T> oldList, std::span<const T> newList) {
            std::unordered_set<std::string_view> newKeys;
            newKeys.reserve(newList.size());
            for (const auto& item : newList)
                newKeys.insert(asEntry(item).path);

            std::unordered_set<std::string_view> pendingOld;
            pendingOld.reserve(oldList.size());
            for (const auto& item : oldList)
                pendingOld.insert(asEntry(item).path);

            std::vector<TListChange<T>> changes;
            std::size_t                 i = 0;
            std::size_t                 j = 0;
            std::size_t                 k = 0;

            auto                        pushRemove = [&](std::size_t at) {
                if (!changes.empty()) {
                    if (auto* rem = std::get_if<SChangeRemove<T>>(&changes.back()); rem && rem->at == at) {
                        rem->count += 1;
                        return;
                    }
                }
                changes.emplace_back(SChangeRemove<T>{at, 1});
            };

            while (i < oldList.size() || j < newList.size()) {
                if (i < oldList.size() && j < newList.size() && asEntry(oldList[i]).path == asEntry(newList[j]).path) {
                    if (!(asEntry(oldList[i]) == asEntry(newList[j])))
                        changes.emplace_back(SChangeUpdate<T>{k, newList[j]});
                    pendingOld.erase(asEntry(oldList[i]).path);
                    ++i;
                    ++j;
                    ++k;
                } else if (i < oldList.size() && (j >= newList.size() || !newKeys.contains(asEntry(oldList[i]).path) || pendingOld.contains(asEntry(newList[j]).path))) {
                    pendingOld.erase(asEntry(oldList[i]).path);
                    pushRemove(k);
                    ++i;
                } else {
                    const std::size_t at   = k;
                    T                 item = newList[j];
                    if (!changes.empty()) {
                        if (auto* ins = std::get_if<SChangeInsert<T>>(&changes.back()); ins && ins->at + ins->items.size() == at) {
                            ins->items.push_back(std::move(item));
                            ++j;
                            ++k;
                            continue;
                        }
                    }
                    std::vector<T> batch;
                    batch.push_back(std::move(item));
                    changes.emplace_back(SChangeInsert<T>{at, std::move(batch)});
                    ++j;
                    ++k;
                }
            }
            return changes;
        }

        template <typename T>
        void applyImpl(std::vector<T>& list, std::span<const TListChange<T>> changes) {
            for (const auto& change : changes) {
                if (const auto* rem = std::get_if<SChangeRemove<T>>(&change)) {
                    contract_assert(rem->at + rem->count <= list.size());
                    list.erase(list.begin() + static_cast<std::ptrdiff_t>(rem->at), list.begin() + static_cast<std::ptrdiff_t>(rem->at + rem->count));
                } else if (const auto* ins = std::get_if<SChangeInsert<T>>(&change)) {
                    contract_assert(ins->at <= list.size());
                    list.insert(list.begin() + static_cast<std::ptrdiff_t>(ins->at), ins->items.begin(), ins->items.end());
                } else if (const auto* upd = std::get_if<SChangeUpdate<T>>(&change)) {
                    contract_assert(upd->at < list.size());
                    list[upd->at] = upd->item;
                }
            }
        }

    } // namespace

    SDateGroupContext SDateGroupContext::create(std::int64_t nowTs) {
        const std::int64_t now  = (nowTs != 0) ? nowTs : static_cast<std::int64_t>(std::time(nullptr));
        const auto         tNow = static_cast<std::time_t>(now);
        std::tm            tmNow{};
        if (::localtime_r(&tNow, &tmNow) == nullptr)
            return fromCivil(1970, 1, 1, 4, now);
        const std::int32_t year    = tmNow.tm_year + 1900;
        const std::int32_t mon     = tmNow.tm_mon + 1;
        const std::int32_t mday    = tmNow.tm_mday;
        const std::int32_t isoWday = (tmNow.tm_wday == 0) ? 7 : tmNow.tm_wday;
        return fromCivil(year, mon, mday, isoWday, now);
    }

    SDateGroupContext SDateGroupContext::fromCivil(std::int32_t year, std::int32_t mon, std::int32_t mday, std::int32_t isoWday, std::int64_t nowTs) {
        return SDateGroupContext{
            nowTs, year, mon, mday, isoWday, CDirectoryScanner::daysFromCivil(year, static_cast<std::uint32_t>(mon), static_cast<std::uint32_t>(mday)),
        };
    }

    std::string CDirectoryScanner::extension(std::string_view name) {
        const std::size_t dot = name.rfind('.');
        if (dot == std::string_view::npos || dot == 0 || dot + 1 >= name.size())
            return {};
        std::string out(name.substr(dot + 1));
        for (char& ch : out)
            ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
        return out;
    }

    bool CDirectoryScanner::isImageExt(std::string_view ext) {
        static constexpr std::array<std::string_view, 32> kExts = {
            "png",  "jpg",  "jpeg", "jpe", "jfif", "webp", "gif", "bmp", "dib", "ico", "svg", "svgz", "kra", "ora", "tiff", "tif",
            "avif", "heic", "heif", "jxl", "xcf",  "psd",  "raw", "cr2", "nef", "dng", "arw", "tga",  "xpm", "pbm", "pgm",  "ppm",
        };
        return ext == "qoi" || std::ranges::find(kExts, ext) != kExts.end();
    }

    bool CDirectoryScanner::isVideoExt(std::string_view ext) {
        static constexpr std::array<std::string_view, 12> kExts = {
            "mp4", "mkv", "webm", "mov", "avi", "flv", "wmv", "m4v", "mpg", "mpeg", "ogv", "3gp",
        };
        return ext == "ts" || std::ranges::find(kExts, ext) != kExts.end();
    }

    bool CDirectoryScanner::isAudioExt(std::string_view ext) {
        static constexpr std::array<std::string_view, 11> kExts = {
            "mp3", "flac", "wav", "ogg", "oga", "m4a", "aac", "opus", "wma", "aiff", "ape",
        };
        return std::ranges::find(kExts, ext) != kExts.end();
    }

    SClassifyResult CDirectoryScanner::classify(std::string_view name, bool isDir) {
        if (isDir)
            return {"folder", "folder", "folder", false};
        const std::string ext = extension(name);
        if (isImageExt(ext))
            return {"file-image", "image-x-generic", "image", true};
        if (isVideoExt(ext))
            return {"file-video", "video-x-generic", "video", true};
        if (isAudioExt(ext))
            return {"file-audio", "audio-x-generic", "audio", false};

        static const std::flat_map<std::string_view, SClassifyResult> kExtMap = {
            {"html", {"file-html", "text-html", "code", false}},
            {"htm", {"file-html", "text-html", "code", false}},
            {"xhtml", {"file-html", "text-html", "code", false}},
            {"css", {"file-css", "text-css", "code", false}},
            {"scss", {"file-css", "text-css", "code", false}},
            {"sass", {"file-css", "text-css", "code", false}},
            {"less", {"file-css", "text-css", "code", false}},
            {"rs", {"file-code", "text-x-script", "code", false}},
            {"nix", {"file-code", "text-x-script", "code", false}},
            {"js", {"file-code", "text-x-script", "code", false}},
            {"mjs", {"file-code", "text-x-script", "code", false}},
            {"jsx", {"file-code", "text-x-script", "code", false}},
            {"tsx", {"file-code", "text-x-script", "code", false}},
            {"py", {"file-code", "text-x-script", "code", false}},
            {"c", {"file-code", "text-x-script", "code", false}},
            {"cc", {"file-code", "text-x-script", "code", false}},
            {"cpp", {"file-code", "text-x-script", "code", false}},
            {"h", {"file-code", "text-x-script", "code", false}},
            {"hpp", {"file-code", "text-x-script", "code", false}},
            {"lua", {"file-code", "text-x-script", "code", false}},
            {"go", {"file-code", "text-x-script", "code", false}},
            {"java", {"file-code", "text-x-script", "code", false}},
            {"kt", {"file-code", "text-x-script", "code", false}},
            {"rb", {"file-code", "text-x-script", "code", false}},
            {"php", {"file-code", "text-x-script", "code", false}},
            {"swift", {"file-code", "text-x-script", "code", false}},
            {"zig", {"file-code", "text-x-script", "code", false}},
            {"qml", {"file-code", "text-x-script", "code", false}},
            {"cs", {"file-code", "text-x-script", "code", false}},
            {"dart", {"file-code", "text-x-script", "code", false}},
            {"hs", {"file-code", "text-x-script", "code", false}},
            {"sh", {"code", "text-x-script", "code", false}},
            {"bash", {"code", "text-x-script", "code", false}},
            {"zsh", {"code", "text-x-script", "code", false}},
            {"fish", {"code", "text-x-script", "code", false}},
            {"zip", {"file-zip", "package-x-generic", "archive", false}},
            {"jar", {"file-zip", "package-x-generic", "archive", false}},
            {"apk", {"file-zip", "package-x-generic", "archive", false}},
            {"tar", {"file-archive", "package-x-generic", "archive", false}},
            {"gz", {"file-archive", "package-x-generic", "archive", false}},
            {"xz", {"file-archive", "package-x-generic", "archive", false}},
            {"zst", {"file-archive", "package-x-generic", "archive", false}},
            {"bz2", {"file-archive", "package-x-generic", "archive", false}},
            {"7z", {"file-archive", "package-x-generic", "archive", false}},
            {"rar", {"file-archive", "package-x-generic", "archive", false}},
            {"tgz", {"file-archive", "package-x-generic", "archive", false}},
            {"txz", {"file-archive", "package-x-generic", "archive", false}},
            {"tbz2", {"file-archive", "package-x-generic", "archive", false}},
            {"cab", {"file-archive", "package-x-generic", "archive", false}},
            {"arj", {"file-archive", "package-x-generic", "archive", false}},
            {"lha", {"file-archive", "package-x-generic", "archive", false}},
            {"lzh", {"file-archive", "package-x-generic", "archive", false}},
            {"cpio", {"file-archive", "package-x-generic", "archive", false}},
            {"iso", {"file-archive", "package-x-generic", "archive", false}},
            {"deb", {"file-archive", "package-x-generic", "archive", false}},
            {"rpm", {"file-archive", "package-x-generic", "archive", false}},
            {"pdf", {"file-pdf", "application-pdf", "document", true}},
            {"epub", {"file-text", "x-office-document", "document", true}},
            {"djvu", {"file-text", "x-office-document", "document", true}},
            {"doc", {"file-text", "x-office-document", "document", true}},
            {"docx", {"file-text", "x-office-document", "document", true}},
            {"odt", {"file-text", "x-office-document", "document", true}},
            {"rtf", {"file-text", "x-office-document", "document", true}},
            {"xls", {"file-text", "x-office-spreadsheet", "document", true}},
            {"xlsx", {"file-text", "x-office-spreadsheet", "document", true}},
            {"ods", {"file-text", "x-office-spreadsheet", "document", true}},
            {"csv", {"file-text", "x-office-spreadsheet", "document", true}},
            {"ppt", {"file-text", "x-office-presentation", "document", true}},
            {"pptx", {"file-text", "x-office-presentation", "document", true}},
            {"odp", {"file-text", "x-office-presentation", "document", true}},
            {"md", {"file-text", "text-x-generic", "text", false}},
            {"txt", {"file-text", "text-x-generic", "text", false}},
            {"json", {"file-text", "text-x-generic", "text", false}},
            {"toml", {"file-text", "text-x-generic", "text", false}},
            {"yaml", {"file-text", "text-x-generic", "text", false}},
            {"yml", {"file-text", "text-x-generic", "text", false}},
            {"log", {"file-text", "text-x-generic", "text", false}},
            {"ini", {"file-text", "text-x-generic", "text", false}},
            {"conf", {"file-text", "text-x-generic", "text", false}},
            {"cfg", {"file-text", "text-x-generic", "text", false}},
            {"xml", {"file-text", "text-x-generic", "text", false}},
            {"ttf", {"file", "font-x-generic", "font", true}},
            {"otf", {"file", "font-x-generic", "font", true}},
            {"woff", {"file", "font-x-generic", "font", true}},
            {"woff2", {"file", "font-x-generic", "font", true}},
            {"desktop", {"file", "application-x-desktop", "application", false}},
            {"appimage", {"file", "application-x-executable", "application", false}},
            {"exe", {"file", "application-x-executable", "application", false}},
            {"msi", {"file", "application-x-executable", "application", false}},
        };

        if (const auto it = kExtMap.find(ext); it != kExtMap.end())
            return it->second;
        return {"file", "text-x-generic", "file", false};
    }

    std::optional<SFileEntry> CDirectoryScanner::entryFor(const std::filesystem::path& path, std::string_view name, const std::unordered_set<std::string>& hiddenNames) {
        struct stat lmeta{};
        if (::lstat(path.c_str(), &lmeta) != 0)
            return std::nullopt;
        const bool  isSymlink = S_ISLNK(lmeta.st_mode);
        struct stat meta      = lmeta;
        if (isSymlink) {
            struct stat target{};
            if (::stat(path.c_str(), &target) == 0)
                meta = target;
        }
        const bool            isDir = S_ISDIR(meta.st_mode);
        const SClassifyResult cls   = classify(name, isDir);
        const std::string     nameStr(name);
        return SFileEntry{
            nameStr,
            toLowerUtf8(name),
            path.string(),
            isDir,
            isSymlink,
            name.starts_with('.') || hiddenNames.contains(nameStr),
            isDir ? 0ULL : static_cast<std::uint64_t>(meta.st_size),
            static_cast<std::int64_t>(meta.st_mtime),
            cls.icon,
            cls.systemIcon,
            cls.category,
            cls.thumbable,
            {},
            nameStr,
        };
    }

    TResult<std::vector<SFileEntry>> CDirectoryScanner::scan(const std::filesystem::path& dir, std::function_ref<bool()> cancelled) {
        std::error_code ec;
        if (!std::filesystem::exists(dir, ec))
            return std::unexpected(SError{EErrorCode::NotFound, "directory not found"});
        if (!std::filesystem::is_directory(dir, ec))
            return std::unexpected(SError{EErrorCode::InvalidArgument, "not a directory"});

        CScopedDir dirHandle(::opendir(dir.c_str()));
        if (dirHandle.get() == nullptr)
            return std::unexpected(SError{EErrorCode::PermissionDenied, "cannot open directory"});

        const int   dirFd     = ::dirfd(dirHandle.get());
        const auto  hidden    = dotHidden(dir);
        std::string dirPrefix = dir.string();
        if (!dirPrefix.empty() && dirPrefix.back() != '/')
            dirPrefix.push_back('/');

        std::vector<SFileEntry> out;
        std::size_t             seenCount = 0;

        while (const dirent* dent = ::readdir(dirHandle.get())) {
            if ((seenCount++ & 63U) == 0U && cancelled())
                return std::unexpected(SError{EErrorCode::Cancelled, "cancelled"});

            const std::string_view name(dent->d_name);
            if (name == "." || name == "..")
                continue;

            struct stat lmeta{};
            if (::fstatat(dirFd, dent->d_name, &lmeta, AT_SYMLINK_NOFOLLOW) != 0)
                continue;

            const bool  isSymlink = S_ISLNK(lmeta.st_mode);
            struct stat meta      = lmeta;
            if (isSymlink) {
                struct stat target{};
                if (::fstatat(dirFd, dent->d_name, &target, 0) == 0)
                    meta = target;
            }

            const bool            isDir = S_ISDIR(meta.st_mode);
            const SClassifyResult cls   = classify(name, isDir);
            std::string           nameStr(name);
            std::string           fullPath;
            fullPath.reserve(dirPrefix.size() + name.size());
            fullPath.append(dirPrefix);
            fullPath.append(name);

            const bool isHidden = name.starts_with('.') || (!hidden.empty() && hidden.contains(nameStr));
            out.push_back(SFileEntry{
                nameStr,
                toLowerUtf8(name),
                std::move(fullPath),
                isDir,
                isSymlink,
                isHidden,
                isDir ? 0ULL : static_cast<std::uint64_t>(meta.st_size),
                static_cast<std::int64_t>(meta.st_mtime),
                cls.icon,
                cls.systemIcon,
                cls.category,
                cls.thumbable,
                {},
                std::move(nameStr),
            });
        }
        return out;
    }

    std::vector<SFileEntry> CDirectoryScanner::entriesForPaths(std::span<const std::filesystem::path> paths) {
        const std::unordered_set<std::string> empty;
        std::vector<SFileEntry>               out;
        out.reserve(paths.size());
        for (const auto& p : paths) {
            const std::string name = p.filename().string();
            if (name.empty())
                continue;
            if (auto entry = entryFor(p, name, empty); entry.has_value()) {
                entry->detail = p.parent_path().string();
                out.push_back(std::move(*entry));
            }
        }
        return out;
    }

    std::strong_ordering CDirectoryScanner::naturalCmp(std::string_view a, std::string_view b) {
        std::size_t ai = 0;
        std::size_t bi = 0;
        while (ai < a.size() && bi < b.size()) {
            const unsigned char ca = static_cast<unsigned char>(a[ai]);
            const unsigned char cb = static_cast<unsigned char>(b[bi]);
            if (isAsciiDigit(ca) && isAsciiDigit(cb)) {
                const std::size_t sa = ai;
                const std::size_t sb = bi;
                while (ai < a.size() && isAsciiDigit(static_cast<unsigned char>(a[ai])))
                    ++ai;
                while (bi < b.size() && isAsciiDigit(static_cast<unsigned char>(b[bi])))
                    ++bi;
                std::string_view ta = a.substr(sa, ai - sa);
                std::string_view tb = b.substr(sb, bi - sb);
                while (!ta.empty() && ta.front() == '0')
                    ta.remove_prefix(1);
                while (!tb.empty() && tb.front() == '0')
                    tb.remove_prefix(1);
                if (ta.size() != tb.size())
                    return ta.size() <=> tb.size();
                if (const auto ord = ta <=> tb; ord != 0)
                    return ord;
            } else {
                const unsigned char la = toAsciiLower(ca);
                const unsigned char lb = toAsciiLower(cb);
                if (la != lb)
                    return la <=> lb;
                ++ai;
                ++bi;
            }
        }
        if (ai == a.size() && bi == b.size())
            return a <=> b;
        return (ai == a.size()) ? std::strong_ordering::less : std::strong_ordering::greater;
    }

    std::int64_t CDirectoryScanner::daysFromCivil(std::int32_t y, std::uint32_t m, std::uint32_t d) {
        y -= (m <= 2U) ? 1 : 0;
        const std::int32_t  era = (y >= 0 ? y : y - 399) / 400;
        const std::uint32_t yoe = static_cast<std::uint32_t>(y - era * 400);
        const std::uint32_t doy = (153U * (m > 2U ? m - 3U : m + 9U) + 2U) / 5U + d - 1U;
        const std::uint32_t doe = yoe * 365U + yoe / 4U - yoe / 100U + doy;
        return static_cast<std::int64_t>(era) * 146097LL + static_cast<std::int64_t>(doe) - 719468LL;
    }

    SDateBucketKey CDirectoryScanner::dateBucketKey(std::int64_t ts, const SDateGroupContext& ctx) {
        const auto tm = checkedLocaltime(ts);
        if (!tm.has_value())
            return SDateBucketKey{};

        const std::int32_t year      = tm->tm_year + 1900;
        const std::int32_t mon       = tm->tm_mon + 1;
        const std::int32_t mday      = tm->tm_mday;
        const std::int64_t civilDays = daysFromCivil(year, static_cast<std::uint32_t>(mon), static_cast<std::uint32_t>(mday));
        const std::int64_t daysDiff  = ctx.civilDays - civilDays;

        if (daysDiff < 0)
            return {-1, false};
        if (daysDiff == 0)
            return {0, false};
        if (daysDiff == 1)
            return {1, false};
        if (daysDiff < ctx.isoWday)
            return {2, false};
        if (daysDiff < ctx.isoWday + 7)
            return {3, false};
        if (year == ctx.year && mon == ctx.mon)
            return {4, false};
        const std::int64_t monthsAgo = (static_cast<std::int64_t>(ctx.year) * 12 + ctx.mon) - (static_cast<std::int64_t>(year) * 12 + mon);
        return {10 + std::max<std::int64_t>(0, monthsAgo), false};
    }

    std::string CDirectoryScanner::dateGroupLabel(std::int64_t ts, const SDateGroupContext& ctx) {
        const auto tm = checkedLocaltime(ts);
        if (!tm.has_value())
            return "Unknown date";

        const std::int32_t year      = tm->tm_year + 1900;
        const std::int32_t mon       = tm->tm_mon + 1;
        const std::int32_t mday      = tm->tm_mday;
        const std::int64_t civilDays = daysFromCivil(year, static_cast<std::uint32_t>(mon), static_cast<std::uint32_t>(mday));
        const std::int64_t daysDiff  = ctx.civilDays - civilDays;

        if (daysDiff < 0)
            return "Future";
        if (daysDiff == 0)
            return "Today";
        if (daysDiff == 1)
            return "Yesterday";
        if (daysDiff < ctx.isoWday)
            return "Earlier this week";
        if (daysDiff < ctx.isoWday + 7)
            return "Last week";
        if (year == ctx.year && mon == ctx.mon)
            return "Earlier this month";
        return formatMonthYear(*tm);
    }

    SDateGroupInfo CDirectoryScanner::dateGroupInfo(std::int64_t ts, std::int64_t nowTs) {
        const auto ctx = SDateGroupContext::create(nowTs);
        const auto key = dateBucketKey(ts, ctx);
        return {dateGroupLabel(ts, ctx), key.order};
    }

    std::strong_ordering CDirectoryScanner::compareDateGroupKeys(SDateBucketKey a, SDateBucketKey b, bool ascending) {
        if (a.isUnknown && b.isUnknown)
            return std::strong_ordering::equal;
        if (a.isUnknown)
            return std::strong_ordering::greater;
        if (b.isUnknown)
            return std::strong_ordering::less;
        const auto cmp = a.order <=> b.order;
        return ascending ? cmp : reverseOrder(cmp);
    }

    std::string CDirectoryScanner::nameGroupLabel(std::string_view name) {
        while (!name.empty() && name.front() == '.')
            name.remove_prefix(1);
        if (name.empty())
            return "Other";
        const QString q = QString::fromUtf8(name.data(), static_cast<qsizetype>(name.size()));
        if (q.isEmpty())
            return "Other";
        const QChar first = q.at(0);
        if (first.isDigit() && first.unicode() < 128)
            return "0\xE2\x80\x93"
                   "9";
        if (first.isLetter())
            return QString(first).toUpper().toStdString();
        return "Other";
    }

    std::string CDirectoryScanner::sizeGroupLabel(const SFileEntry& entry) {
        if (entry.isDir)
            return "Folders";
        if (entry.size == 0)
            return "Empty (0 B)";
        if (entry.size < 1024ULL * 1024ULL)
            return "Small (< 1 MiB)";
        if (entry.size < 100ULL * 1024ULL * 1024ULL)
            return "Medium (1 MiB \xE2\x80\x93 <100 MiB)";
        if (entry.size < 1024ULL * 1024ULL * 1024ULL)
            return "Large (100 MiB \xE2\x80\x93 <1 GiB)";
        return "Huge (\xE2\x89\xA5 1 GiB)";
    }

    std::string CDirectoryScanner::typeGroupLabel(std::string_view category, bool isDir) {
        if (isDir || category == "folder")
            return "Folders";
        if (category == "document")
            return "Documents";
        if (category == "image")
            return "Images";
        if (category == "video")
            return "Videos";
        if (category == "audio")
            return "Audio";
        if (category == "code")
            return "Code & Scripts";
        if (category == "archive")
            return "Archives";
        if (category == "text")
            return "Plain Text";
        if (category == "font")
            return "Fonts";
        if (category == "application")
            return "Applications";
        return "Other Files";
    }

    std::string CDirectoryScanner::groupLabel(const SFileEntry& entry, std::string_view groupBy, const SDateGroupContext& ctx) {
        if (groupBy == "name")
            return nameGroupLabel(entry.name);
        if (groupBy == "modified")
            return dateGroupLabel(entry.modified, ctx);
        if (groupBy == "size")
            return sizeGroupLabel(entry);
        if (groupBy == "type")
            return typeGroupLabel(entry.category, entry.isDir);
        return {};
    }

    std::strong_ordering CDirectoryScanner::compare(const SFileEntry& a, const SFileEntry& b, const SSortSpec& spec) {
        return compareWithCtx(a, b, spec, SDateGroupContext::create(0));
    }

    std::strong_ordering CDirectoryScanner::compareWithCtx(const SFileEntry& a, const SFileEntry& b, const SSortSpec& spec, const SDateGroupContext& ctx) {
        if (!spec.groupBy.empty() && spec.groupBy != "none") {
            if (const auto g = compareGroupBuckets(a, b, spec, ctx); g != 0)
                return g;
        }
        return compareIntraBucket(a, b, spec);
    }

    void CDirectoryScanner::sort(std::span<SFileEntry> entries, const SSortSpec& spec) {
        sortWithCtx(entries, spec, SDateGroupContext::create(0));
    }

    void CDirectoryScanner::sortWithCtx(std::span<SFileEntry> entries, const SSortSpec& spec, const SDateGroupContext& ctx) {
        std::ranges::sort(entries, [&](const SFileEntry& a, const SFileEntry& b) { return compareWithCtx(a, b, spec, ctx) < 0; });
    }

    void CDirectoryScanner::sortShared(std::span<EntryPtr> entries, const SSortSpec& spec, const SDateGroupContext& ctx) {
        std::ranges::sort(entries, [&](const EntryPtr& a, const EntryPtr& b) { return compareWithCtx(*a, *b, spec, ctx) < 0; });
    }

    std::string CDirectoryScanner::lowerFilter(std::string_view filter) {
        return QString::fromUtf8(filter.data(), static_cast<qsizetype>(filter.size())).trimmed().toLower().toStdString();
    }

    bool CDirectoryScanner::visible(const SFileEntry& entry, bool showHidden, std::string_view filterLower) {
        if (entry.isHidden && !showHidden && !filterLower.starts_with('.'))
            return false;
        if (filterLower.empty())
            return true;
        if (const auto sz = parseSizeFilter(filterLower); sz.has_value()) {
            if (entry.isDir)
                return false;
            switch (sz->first) {
                case 0: return entry.size >= sz->second;
                case 1: return entry.size <= sz->second;
                case 2: return entry.size > sz->second;
                case 3: return entry.size < sz->second;
                default: return false;
            }
        }
        if (filterLower.find('*') != std::string_view::npos || filterLower.find('?') != std::string_view::npos)
            return globMatch(filterLower, entry.nameLower);
        return entry.nameLower.find(filterLower) != std::string::npos;
    }

    std::vector<TListChange<SFileEntry>> CDirectoryScanner::diff(std::span<const SFileEntry> oldList, std::span<const SFileEntry> newList) {
        return diffImpl(oldList, newList);
    }

    void CDirectoryScanner::apply(std::vector<SFileEntry>& list, std::span<const TListChange<SFileEntry>> changes) {
        applyImpl(list, changes);
    }

    std::vector<TListChange<EntryPtr>> CDirectoryScanner::diffShared(std::span<const EntryPtr> oldList, std::span<const EntryPtr> newList) {
        return diffImpl(oldList, newList);
    }

    void CDirectoryScanner::applyShared(std::vector<EntryPtr>& list, std::span<const TListChange<EntryPtr>> changes) {
        applyImpl(list, changes);
    }

    void CDirectoryScanner::disambiguate(std::span<SFileEntry> entries) {
        std::unordered_map<std::string, std::size_t> counts;
        for (const auto& e : entries)
            counts[e.name] += 1;
        for (auto& e : entries) {
            if (counts[e.name] > 1) {
                const std::string parent = std::filesystem::path(e.path).parent_path().filename().string();
                e.displayName            = std::format("{}/{}", parent, e.name);
            }
        }
    }

    void CDirectoryScanner::disambiguateShared(std::span<EntryPtr> entries) {
        std::unordered_map<std::string, std::size_t> counts;
        for (const auto& e : entries)
            counts[e->name] += 1;
        for (auto& e : entries) {
            if (counts[e->name] <= 1 || e->displayName != e->name)
                continue;
            const std::string parent = std::filesystem::path(e->path).parent_path().filename().string();
            auto              copy   = std::make_shared<SFileEntry>(*e);
            copy->displayName        = std::format("{}/{}", parent, e->name);
            e                        = std::move(copy);
        }
    }

} // namespace loaf
