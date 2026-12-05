#include "file_pane_model.hpp"

#include "../core/settings_store.hpp"
#include "../core/util.hpp"
#include "../desktop/desktop_integration.hpp"
#include "../desktop/file_info_provider.hpp"
#include "../desktop/icon_resolver.hpp"
#include "../desktop/thumbnail_provider.hpp"
#include "../network/mtp_service.hpp"
#include "../network/network_service.hpp"
#include "archive_service.hpp"
#include "search_service.hpp"
#include "trash_service.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qmetaobject.h"
#include "qpointer.h"
#include "qthreadpool.h"
#include "qtimer.h"
#include "qurl.h"

#include "qtconcurrentrun.h"
#include <algorithm>
#include <filesystem>
#include <format>
#include <set>
#include <sys/stat.h>

namespace loaf {

    namespace {

        constexpr std::string_view kArchiveScheme         = "archive://";
        constexpr std::size_t      kMaxHistory            = 100;
        constexpr std::size_t      kResetLimit            = 2000;
        constexpr std::size_t      kLargeDirTrimThreshold = 5000;
        constexpr std::size_t      kMaxMetadataEntries    = 2000;
        constexpr int              kHeapTrimDelayMs       = 2000;

        void                       applyCustomIcon(SFileEntry& entry, const std::unordered_map<std::string, std::string>& customMap) {
            if (customMap.empty())
                return;
            const auto it = customMap.find(entry.path);
            if (it == customMap.end())
                return;
            if (it->second.starts_with('{')) {
                entry.customIconSpec = it->second;
            } else if (it->second.starts_with('/')) {
                std::error_code ec;
                if (std::filesystem::is_regular_file(it->second, ec) && !ec)
                    entry.customIconImage = it->second;
            }
        }

        bool matchCharClass(std::string_view pattern, std::size_t& pi, char ch) {
            if (pi >= pattern.size() || pattern[pi] != '[')
                return false;
            std::size_t pos    = pi + 1;
            bool        negate = false;
            if (pos < pattern.size() && (pattern[pos] == '!' || pattern[pos] == '^')) {
                negate = true;
                ++pos;
            }
            bool        matched = false;
            bool        first   = true;
            std::size_t close   = std::string_view::npos;
            while (pos < pattern.size()) {
                if (pattern[pos] == ']' && !first) {
                    close = pos;
                    break;
                }
                first = false;
                if (pos + 2 < pattern.size() && pattern[pos + 1] == '-' && pattern[pos + 2] != ']') {
                    if (ch >= pattern[pos] && ch <= pattern[pos + 2])
                        matched = true;
                    pos += 3;
                } else {
                    if (ch == pattern[pos])
                        matched = true;
                    ++pos;
                }
            }
            if (close == std::string_view::npos)
                return false;
            pi = close + 1;
            return negate ? !matched : matched;
        }

        bool globMatchIter(std::string_view pat, std::string_view txt) {
            std::size_t pi      = 0;
            std::size_t ti      = 0;
            std::size_t starPat = std::string_view::npos;
            std::size_t starTxt = 0;

            while (ti < txt.size()) {
                if (pi < pat.size() && pat[pi] == '*') {
                    while (pi < pat.size() && pat[pi] == '*')
                        ++pi;
                    starPat = pi;
                    starTxt = ti;
                } else if (pi < pat.size() && pat[pi] == '?') {
                    ++pi;
                    ++ti;
                } else if (pi < pat.size() && pat[pi] == '[') {
                    std::size_t nextPi = pi;
                    if (matchCharClass(pat, nextPi, txt[ti])) {
                        pi = nextPi;
                        ++ti;
                    } else if (nextPi == pi && txt[ti] == '[') {
                        ++pi;
                        ++ti;
                    } else if (starPat != std::string_view::npos) {
                        pi = starPat;
                        ti = ++starTxt;
                    } else {
                        return false;
                    }
                } else if (pi < pat.size() && pat[pi] == txt[ti]) {
                    ++pi;
                    ++ti;
                } else if (starPat != std::string_view::npos) {
                    pi = starPat;
                    ti = ++starTxt;
                } else {
                    return false;
                }
            }
            while (pi < pat.size() && pat[pi] == '*')
                ++pi;
            return pi == pat.size();
        }

        QString hexEncodePath(const std::string& path) {
            return QString::fromLatin1(QByteArray::fromStdString(path).toHex());
        }

        std::optional<SFileEntry> entryFromPath(const std::filesystem::path& path, std::string detail = {}) {
            struct stat st{};
            if (::lstat(path.c_str(), &st) != 0)
                return std::nullopt;
            const bool    isSymlink = S_ISLNK(st.st_mode);
            bool          isDir     = S_ISDIR(st.st_mode);
            std::uint64_t size      = static_cast<std::uint64_t>(st.st_size);
            if (isSymlink) {
                struct stat targetSt{};
                if (::stat(path.c_str(), &targetSt) == 0) {
                    isDir = S_ISDIR(targetSt.st_mode);
                    size  = static_cast<std::uint64_t>(targetSt.st_size);
                }
            }
            const std::string name = path.filename().string();
            const auto        cls  = CDirectoryScanner::classify(name, isDir);
            return SFileEntry{
                name,
                CDirectoryScanner::lowerFilter(name),
                path.string(),
                isDir,
                isSymlink,
                name.starts_with('.'),
                isDir ? 0ULL : size,
                static_cast<std::int64_t>(st.st_mtim.tv_sec),
                cls.icon,
                cls.systemIcon,
                cls.category,
                cls.thumbable,
                std::move(detail),
                name,
            };
        }

        QJsonObject entryToJson(int rowIndex, const SFileEntry& e, const SDateGroupContext& dateCtx, std::string_view groupBy, bool starred) {
            QJsonObject obj;
            obj.insert(QStringLiteral("index"), rowIndex);
            obj.insert(QStringLiteral("name"), QString::fromStdString(e.name));
            obj.insert(QStringLiteral("path"), QString::fromStdString(e.path));
            obj.insert(QStringLiteral("is_dir"), e.isDir);
            obj.insert(QStringLiteral("is_symlink"), e.isSymlink);
            obj.insert(QStringLiteral("is_hidden"), e.isHidden);
            obj.insert(QStringLiteral("size"), static_cast<qint64>(e.size));
            obj.insert(QStringLiteral("size_str"), e.isDir ? QString{} : QString::fromStdString(formatSize(e.size)));
            obj.insert(QStringLiteral("modified"), static_cast<qint64>(e.modified));
            obj.insert(QStringLiteral("icon"), QString::fromLatin1(e.icon));
            obj.insert(QStringLiteral("system_icon"), QString::fromLatin1(e.systemIcon));
            obj.insert(QStringLiteral("category"), QString::fromLatin1(e.category));
            const bool    hasCustomImg = !e.customIconImage.empty();
            const bool    thumbable    = e.thumbable || hasCustomImg;
            const QString thumbId      = hasCustomImg ? QStringLiteral("%1-0").arg(hexEncodePath(e.customIconImage)) :
                                                        (e.thumbable ? QStringLiteral("%1-%2").arg(hexEncodePath(e.path)).arg(e.modified) : QString{});
            obj.insert(QStringLiteral("thumbable"), thumbable);
            obj.insert(QStringLiteral("thumb_id"), thumbId);
            obj.insert(QStringLiteral("detail"), QString::fromStdString(e.detail));
            obj.insert(QStringLiteral("display_name"), QString::fromStdString(e.displayName));
            obj.insert(QStringLiteral("starred"), starred);
            obj.insert(QStringLiteral("parent_path"), QString::fromStdString(std::filesystem::path(e.path).parent_path().string()));
            obj.insert(QStringLiteral("date_group"), QString::fromStdString(CDirectoryScanner::dateGroupLabel(e.modified, dateCtx)));
            obj.insert(QStringLiteral("group_label"), QString::fromStdString(CDirectoryScanner::groupLabel(e, groupBy, dateCtx)));
            obj.insert(QStringLiteral("custom_icon"), e.customIconSpec.empty() ? QString{} : QString::fromStdString(e.customIconSpec));
            return obj;
        }

        QVariantMap entryToVariant(int rowIndex, const SFileEntry& e, const SDateGroupContext& dateCtx, std::string_view groupBy, bool starred) {
            QVariantMap map;
            map.insert(QStringLiteral("index"), rowIndex);
            map.insert(QStringLiteral("name"), QString::fromStdString(e.name));
            map.insert(QStringLiteral("path"), QString::fromStdString(e.path));
            map.insert(QStringLiteral("is_dir"), e.isDir);
            map.insert(QStringLiteral("is_symlink"), e.isSymlink);
            map.insert(QStringLiteral("is_hidden"), e.isHidden);
            map.insert(QStringLiteral("size"), static_cast<qulonglong>(e.size));
            map.insert(QStringLiteral("size_str"), e.isDir ? QString{} : QString::fromStdString(formatSize(e.size)));
            map.insert(QStringLiteral("modified"), static_cast<qlonglong>(e.modified));
            map.insert(QStringLiteral("icon"), QString::fromLatin1(e.icon));
            map.insert(QStringLiteral("system_icon"), QString::fromLatin1(e.systemIcon));
            map.insert(QStringLiteral("category"), QString::fromLatin1(e.category));
            const bool    hasCustomImg = !e.customIconImage.empty();
            const bool    thumbable    = e.thumbable || hasCustomImg;
            const QString thumbId      = hasCustomImg ? QStringLiteral("%1-0").arg(hexEncodePath(e.customIconImage)) :
                                                        (e.thumbable ? QStringLiteral("%1-%2").arg(hexEncodePath(e.path)).arg(e.modified) : QString{});
            map.insert(QStringLiteral("thumbable"), thumbable);
            map.insert(QStringLiteral("thumb_id"), thumbId);
            map.insert(QStringLiteral("detail"), QString::fromStdString(e.detail));
            map.insert(QStringLiteral("display_name"), QString::fromStdString(e.displayName));
            map.insert(QStringLiteral("starred"), starred);
            map.insert(QStringLiteral("parent_path"), QString::fromStdString(std::filesystem::path(e.path).parent_path().string()));
            map.insert(QStringLiteral("date_group"), QString::fromStdString(CDirectoryScanner::dateGroupLabel(e.modified, dateCtx)));
            map.insert(QStringLiteral("group_label"), QString::fromStdString(CDirectoryScanner::groupLabel(e, groupBy, dateCtx)));
            map.insert(QStringLiteral("custom_icon"), e.customIconSpec.empty() ? QString{} : QString::fromStdString(e.customIconSpec));
            return map;
        }

    } // namespace

    std::optional<SPaneLocation> SPaneLocation::parse(std::string_view raw) {
        if (raw == "trash:///")
            return SPaneLocation{ELocationKind::Trash, {}, {}, {}, false};
        if (raw == "recent:///")
            return SPaneLocation{ELocationKind::Recent, {}, {}, {}, false};
        if (raw == "starred:///")
            return SPaneLocation{ELocationKind::Starred, {}, {}, {}, false};
        if (raw.starts_with(kArchiveScheme)) {
            const std::string_view rest = raw.substr(kArchiveScheme.size());
            const std::size_t      hash = rest.find('#');
            const std::string_view file = (hash == std::string_view::npos) ? rest : rest.substr(0, hash);
            const std::string_view in   = (hash == std::string_view::npos) ? std::string_view{} : rest.substr(hash + 1);
            if (!file.starts_with('/'))
                return std::nullopt;
            return SPaneLocation{ELocationKind::Archive, std::filesystem::path(file), std::string(in), {}, false};
        }
        if (raw.starts_with("mtp://"))
            return SPaneLocation{ELocationKind::Mtp, std::filesystem::path(raw), {}, {}, false};
        if (raw.starts_with('/'))
            return SPaneLocation{ELocationKind::Dir, std::filesystem::path(raw), {}, {}, false};
        return std::nullopt;
    }

    std::string SPaneLocation::toString() const {
        switch (kind) {
            case ELocationKind::Trash: return "trash:///";
            case ELocationKind::Recent: return "recent:///";
            case ELocationKind::Starred: return "starred:///";
            case ELocationKind::Archive:
                if (inner.empty())
                    return std::format("{}{}", kArchiveScheme, path.string());
                return std::format("{}{}#{}", kArchiveScheme, path.string(), inner);
            case ELocationKind::Mtp:
            case ELocationKind::Dir:
            case ELocationKind::Search: return path.string();
        }
        return {};
    }

    bool fnmatchGlob(std::string_view pattern, std::string_view text) {
        return globMatchIter(pattern, text);
    }

    std::vector<SArchiveListEntry> withImpliedArchiveDirs(std::vector<SArchiveListEntry> entries) {
        std::set<std::string> existing;
        for (const auto& e : entries)
            existing.insert(e.path);

        std::vector<SArchiveListEntry> extra;
        for (const auto& e : entries) {
            std::string_view cur(e.path);
            while (!cur.empty() && cur.back() == '/')
                cur.remove_suffix(1);
            for (;;) {
                const std::size_t slash = cur.rfind('/');
                if (slash == std::string_view::npos)
                    break;
                cur = cur.substr(0, slash);
                if (cur.empty())
                    break;
                const std::string dirStr(cur);
                if (existing.insert(dirStr).second)
                    extra.push_back(SArchiveListEntry{dirStr, true, 0, {}});
            }
        }
        for (auto& d : extra)
            entries.push_back(std::move(d));
        return entries;
    }

    std::vector<SFileEntry> archiveChildren(const std::filesystem::path& archiveFile, std::string_view innerDir, std::span<const SArchiveListEntry> entries) {
        std::string prefix(innerDir);
        while (!prefix.empty() && prefix.back() == '/')
            prefix.pop_back();
        if (!prefix.empty())
            prefix.push_back('/');

        std::vector<SFileEntry> out;
        for (const auto& e : entries) {
            std::string_view p(e.path);
            while (!p.empty() && p.back() == '/')
                p.remove_suffix(1);
            if (!prefix.empty()) {
                if (!p.starts_with(prefix))
                    continue;
                p.remove_prefix(prefix.size());
            }
            if (p.empty() || p.find('/') != std::string_view::npos)
                continue;

            const auto cls       = CDirectoryScanner::classify(p, e.isDir);
            const auto entryPath = std::format("{}{}#{}", kArchiveScheme, archiveFile.string(), e.path);
            const auto nameStr   = std::string(p);
            out.push_back(SFileEntry{
                nameStr,
                CDirectoryScanner::lowerFilter(nameStr),
                entryPath,
                e.isDir,
                false,
                nameStr.starts_with('.'),
                e.isDir ? 0ULL : e.size,
                0,
                cls.icon,
                cls.systemIcon,
                cls.category,
                false,
                {},
                nameStr,
            });
        }
        return out;
    }

    CGroupedRowsModel::CGroupedRowsModel(QObject* parent) : QAbstractListModel(parent) {}

    int CGroupedRowsModel::rowCount(const QModelIndex& parent) const {
        if (parent.isValid())
            return 0;
        return static_cast<int>(mRows.size());
    }

    QVariant CGroupedRowsModel::data(const QModelIndex& index, int role) const {
        if (!index.isValid() || index.row() < 0 || static_cast<std::size_t>(index.row()) >= mRows.size())
            return {};
        const SVisualRow& r = mRows[static_cast<std::size_t>(index.row())];
        switch (role) {
            case IsHeaderRole: return r.isHeader;
            case TitleRole: return r.title;
            case GroupIndexRole: return r.groupIndex;
            case StartIndexRole: return r.startIndex;
            case CountRole: return r.count;
            case YRole: return r.y;
            case HeightRole: return r.height;
            default: return {};
        }
    }

    QHash<int, QByteArray> CGroupedRowsModel::roleNames() const {
        return {
            {IsHeaderRole, "isHeader"}, {TitleRole, "title"}, {GroupIndexRole, "groupIndex"}, {StartIndexRole, "startIndex"},
            {CountRole, "count"},       {YRole, "y"},         {HeightRole, "height"},
        };
    }

    void CGroupedRowsModel::clear() {
        if (mRows.empty() && mGroups.empty())
            return;
        beginResetModel();
        mRows.clear();
        mGroups.clear();
        ++mRevision;
        endResetModel();
        emit layoutUpdated();
    }

    void CGroupedRowsModel::rebuild(const std::vector<EntryPtr>& visibleRows, const SSortSpec& sortSpec, const SDateGroupContext& dateCtx, int cols, double cellH,
                                    double sectionHeaderH) {
        const int safeCols = std::max(1, cols);
        mCols              = safeCols;
        if (sortSpec.groupBy == "none" || visibleRows.empty()) {
            clear();
            return;
        }

        std::vector<SGroupSpan> nextGroups;
        std::vector<SVisualRow> nextRows;
        double                  currentY = 0.0;

        auto                    flushGroup = [&](const std::string& title, int start, int count) {
            const int     gIdx           = static_cast<int>(nextGroups.size());
            const QString qTitle         = QString::fromStdString(title);
            const int     firstVisualRow = static_cast<int>(nextRows.size());
            nextRows.push_back(SVisualRow{true, qTitle, gIdx, start, 0, currentY, sectionHeaderH});
            currentY += sectionHeaderH;

            int cardRows = 0;
            for (int offset = 0; offset < count; offset += safeCols) {
                const int rowCountHere = std::min(safeCols, count - offset);
                nextRows.push_back(SVisualRow{false, {}, gIdx, start + offset, rowCountHere, currentY, cellH});
                currentY += cellH;
                ++cardRows;
            }
            nextGroups.push_back(SGroupSpan{qTitle, start, count, firstVisualRow, cardRows, nextRows[static_cast<std::size_t>(firstVisualRow)].y});
        };

        std::string curTitle;
        std::size_t curStart = 0;
        for (std::size_t i = 0; i < visibleRows.size(); ++i) {
            const std::string title = CDirectoryScanner::groupLabel(*visibleRows[i], sortSpec.groupBy, dateCtx);
            if (i == 0) {
                curTitle = title;
                curStart = 0;
            } else if (title != curTitle) {
                flushGroup(curTitle, static_cast<int>(curStart), static_cast<int>(i - curStart));
                curTitle = title;
                curStart = i;
            }
        }
        flushGroup(curTitle, static_cast<int>(curStart), static_cast<int>(visibleRows.size() - curStart));

        beginResetModel();
        mGroups = std::move(nextGroups);
        mRows   = std::move(nextRows);
        ++mRevision;
        endResetModel();
        emit layoutUpdated();
    }

    int CGroupedRowsModel::groupIndexForFile(int fileIndex) const {
        if (fileIndex < 0 || mGroups.empty())
            return -1;
        auto it = std::upper_bound(mGroups.begin(), mGroups.end(), fileIndex, [](int idx, const SGroupSpan& span) { return idx < span.start; });
        if (it == mGroups.begin())
            return -1;
        --it;
        if (fileIndex < it->start || fileIndex >= it->start + it->count)
            return -1;
        return static_cast<int>(std::distance(mGroups.begin(), it));
    }

    QVariantMap CGroupedRowsModel::mapFile(int fileIndex) const {
        const int gIdx = groupIndexForFile(fileIndex);
        if (gIdx < 0)
            return {{QStringLiteral("valid"), false}};
        const SGroupSpan& grp          = mGroups[static_cast<std::size_t>(gIdx)];
        const int         localIdx     = fileIndex - grp.start;
        const int         rowInGroup   = localIdx / mCols;
        const int         col          = localIdx % mCols;
        const int         visualRowIdx = grp.firstVisualRow + 1 + rowInGroup;
        if (visualRowIdx < 0 || static_cast<std::size_t>(visualRowIdx) >= mRows.size())
            return {{QStringLiteral("valid"), false}};
        const SVisualRow& vRow = mRows[static_cast<std::size_t>(visualRowIdx)];
        return {
            {QStringLiteral("valid"), true}, {QStringLiteral("visualRow"), visualRowIdx},     {QStringLiteral("groupIndex"), gIdx},  {QStringLiteral("col"), col},
            {QStringLiteral("y"), vRow.y},   {QStringLiteral("startIndex"), vRow.startIndex}, {QStringLiteral("count"), vRow.count},
        };
    }

    QVariantMap CGroupedRowsModel::rowInfo(int visualRow) const {
        if (visualRow < 0 || static_cast<std::size_t>(visualRow) >= mRows.size())
            return {{QStringLiteral("valid"), false}};
        const SVisualRow& r = mRows[static_cast<std::size_t>(visualRow)];
        return {
            {QStringLiteral("valid"), true},
            {QStringLiteral("isHeader"), r.isHeader},
            {QStringLiteral("title"), r.title},
            {QStringLiteral("groupIndex"), r.groupIndex},
            {QStringLiteral("startIndex"), r.startIndex},
            {QStringLiteral("count"), r.count},
            {QStringLiteral("y"), r.y},
            {QStringLiteral("height"), r.height},
        };
    }

    QList<int> CGroupedRowsModel::visibleFileIndices(double contentY, double viewportH, double cellH) const {
        QList<int> out;
        if (mRows.empty())
            return out;
        const double minY = contentY - cellH;
        const double maxY = contentY + viewportH + cellH;
        auto it = std::lower_bound(mRows.begin(), mRows.end(), minY, [cellH](const SVisualRow& r, double threshold) { return (r.y + std::max(r.height, cellH)) < threshold; });
        for (; it != mRows.end() && it->y <= maxY; ++it) {
            if (it->isHeader)
                continue;
            for (int c = 0; c < it->count; ++c)
                out.append(it->startIndex + c);
        }
        return out;
    }

    QList<int> CGroupedRowsModel::filesInRect(double x, double y, double w, double h, double cellW, double cellH) const {
        QList<int> out;
        if (mRows.empty() || cellW <= 0.0 || cellH <= 0.0)
            return out;
        auto it = std::lower_bound(mRows.begin(), mRows.end(), y, [cellH](const SVisualRow& r, double topY) { return (r.y + std::max(r.height, cellH)) <= topY; });
        for (; it != mRows.end() && it->y < y + h; ++it) {
            if (it->isHeader)
                continue;
            for (int c = 0; c < it->count; ++c) {
                const double cardX = static_cast<double>(c) * cellW + 4.0;
                const double cardY = it->y + 4.0;
                if (x < cardX + cellW - 8.0 && x + w > cardX && y < cardY + cellH - 8.0 && y + h > cardY)
                    out.append(it->startIndex + c);
            }
        }
        return out;
    }

    int CGroupedRowsModel::moveFile(int currentFile, int dx, int dy, int cols) const {
        const int safeCols = std::max(1, cols);
        const int gIdx     = groupIndexForFile(currentFile);
        if (gIdx < 0)
            return currentFile + (dy != 0 ? dy * safeCols : dx);
        if (dy == 0)
            return currentFile + dx;

        const SGroupSpan& grp            = mGroups[static_cast<std::size_t>(gIdx)];
        const int         localIdx       = currentFile - grp.start;
        const int         rowInGroup     = localIdx / safeCols;
        const int         col            = localIdx % safeCols;
        const int         numRowsInGroup = (grp.count + safeCols - 1) / safeCols;
        if (dy > 0) {
            if (rowInGroup + 1 < numRowsInGroup) {
                const int candidate = grp.start + (rowInGroup + 1) * safeCols + col;
                return std::min(candidate, grp.start + grp.count - 1);
            }
            if (static_cast<std::size_t>(gIdx + 1) < mGroups.size()) {
                const SGroupSpan& nextGrp = mGroups[static_cast<std::size_t>(gIdx + 1)];
                return nextGrp.start + std::min(col, nextGrp.count - 1);
            }
            return currentFile;
        }
        if (rowInGroup > 0)
            return grp.start + (rowInGroup - 1) * safeCols + col;
        if (gIdx > 0) {
            const SGroupSpan& prevGrp       = mGroups[static_cast<std::size_t>(gIdx - 1)];
            const int         lastRowInPrev = (prevGrp.count - 1) / safeCols;
            return prevGrp.start + std::min(prevGrp.count - 1, lastRowInPrev * safeCols + col);
        }
        return currentFile;
    }

    QList<int> CGroupedRowsModel::rectFiles(int fromRow, int toRow, int cols) const {
        QList<int> out;
        const int  safeCols = std::max(1, cols);
        const int  g1       = groupIndexForFile(fromRow);
        const int  g2       = groupIndexForFile(toRow);
        if (g1 >= 0 && g1 == g2) {
            const SGroupSpan& grp = mGroups[static_cast<std::size_t>(g1)];
            const int         r1  = (fromRow - grp.start) / safeCols;
            const int         r2  = (toRow - grp.start) / safeCols;
            const int         c1  = (fromRow - grp.start) % safeCols;
            const int         c2  = (toRow - grp.start) % safeCols;
            for (int r = std::min(r1, r2); r <= std::max(r1, r2); ++r) {
                for (int c = std::min(c1, c2); c <= std::max(c1, c2); ++c) {
                    const int idx = grp.start + r * safeCols + c;
                    if (idx < grp.start + grp.count)
                        out.append(idx);
                }
            }
            return out;
        }
        const int lo = std::min(fromRow, toRow);
        const int hi = std::max(fromRow, toRow);
        for (int i = lo; i <= hi; ++i)
            out.append(i);
        return out;
    }

    double CGroupedRowsModel::groupTop(int groupIndex) const {
        if (groupIndex < 0 || static_cast<std::size_t>(groupIndex) >= mGroups.size())
            return 0.0;
        return mGroups[static_cast<std::size_t>(groupIndex)].topY;
    }

    CFilePaneModel::CFilePaneModel(QObject* parent) :
        QAbstractListModel(parent), mLocation{ELocationKind::Dir, homeDir(), {}, {}, false}, mShowHidden(CSettingsStore::getBool("show_hidden", false)),
        mViewMode(QString::fromStdString(CSettingsStore::getOr("view_mode", "grid"))), mDateCtx(SDateGroupContext::create(0)),
        mScanGeneration(std::make_shared<std::atomic<std::uint64_t>>(0)), mMetaGeneration(std::make_shared<std::atomic<std::uint64_t>>(0)),
        mGroupedRowsModel(new CGroupedRowsModel(this)), mDispatcher(this) {
        mSortSpec.groupBy        = CSettingsStore::getOr("group_by", "none");
        mSortSpec.groupAscending = CSettingsStore::getBool("group_ascending", true);
        mSortSpec.key            = CSettingsStore::getOr("sort_by", "name");
        mSortSpec.ascending      = CSettingsStore::getBool("sort_ascending", true);
        mSortSpec.folders        = CSettingsStore::getOr("folder_position", "first");

        mWatcher = new CFolderWatcher(this);
        connect(mWatcher, &CFolderWatcher::directoryChanged, this, &CFilePaneModel::refresh);

        mHeapTrimTimer = new QTimer(this);
        mHeapTrimTimer->setSingleShot(true);
        mHeapTrimTimer->setInterval(kHeapTrimDelayMs);
        connect(mHeapTrimTimer, &QTimer::timeout, this, []() { releaseUnusedHeap(); });

        loadStarredSet();
        updateLocationProperties();
    }

    CFilePaneModel::~CFilePaneModel() {
        mDispatcher.invalidate();
        mScanGeneration->fetch_add(1, std::memory_order_seq_cst);
        mMetaGeneration->fetch_add(1, std::memory_order_seq_cst);
        mDirSizeLane.cancel();
        mSelSizeLane.cancel();
        const std::size_t prevCount = mAllRows.size();
        mAllRows.clear();
        mAllRows.shrink_to_fit();
        mVisibleRows.clear();
        mVisibleRows.shrink_to_fit();
        decltype(mEntryMeta){}.swap(mEntryMeta);
        mSelectedPaths.clear();
        mBandBasePaths.clear();
        releaseRowsIfLarge(prevCount);
    }

    int CFilePaneModel::rowCount(const QModelIndex& parent) const {
        if (parent.isValid())
            return 0;
        return static_cast<int>(mVisibleRows.size());
    }

    QVariant CFilePaneModel::data(const QModelIndex& index, int role) const {
        if (!index.isValid() || index.row() < 0 || static_cast<std::size_t>(index.row()) >= mVisibleRows.size())
            return {};
        const SFileEntry& e = *mVisibleRows[static_cast<std::size_t>(index.row())];
        switch (role) {
            case NameRole: return QString::fromStdString(e.name);
            case PathRole: return QString::fromStdString(e.path);
            case IsDirRole: return e.isDir;
            case IsSymlinkRole: return e.isSymlink;
            case IsHiddenRole: return e.isHidden;
            case SizeRole: return static_cast<qulonglong>(e.size);
            case SizeStrRole: return e.isDir ? QString{} : QString::fromStdString(formatSize(e.size));
            case ModifiedRole: return static_cast<qlonglong>(e.modified);
            case IconRole: return QString::fromLatin1(e.icon);
            case SystemIconRole: return QString::fromLatin1(e.systemIcon);
            case CategoryRole: return QString::fromLatin1(e.category);
            case ThumbableRole: return e.thumbable || !e.customIconImage.empty();
            case ThumbIdRole: {
                if (!e.customIconImage.empty())
                    return QStringLiteral("%1-0").arg(hexEncodePath(e.customIconImage));
                return e.thumbable ? QStringLiteral("%1-%2").arg(hexEncodePath(e.path)).arg(e.modified) : QString{};
            }
            case DetailRole: return QString::fromStdString(e.detail);
            case DisplayNameRole: return QString::fromStdString(e.displayName);
            case StarredRole: return mStarredPaths.contains(e.path);
            case ParentPathRole: return QString::fromStdString(std::filesystem::path(e.path).parent_path().string());
            case DateGroupRole: return QString::fromStdString(CDirectoryScanner::dateGroupLabel(e.modified, mDateCtx));
            case GroupLabelRole: return QString::fromStdString(CDirectoryScanner::groupLabel(e, mSortSpec.groupBy, mDateCtx));
            case CustomIconRole: return e.customIconSpec.empty() ? QString{} : QString::fromStdString(e.customIconSpec);
            case SelectedRole: return mSelectedPaths.contains(e.path);
            default: return {};
        }
    }

    QHash<int, QByteArray> CFilePaneModel::roleNames() const {
        return {
            {NameRole, "name"},
            {PathRole, "path"},
            {IsDirRole, "is_dir"},
            {IsSymlinkRole, "is_symlink"},
            {IsHiddenRole, "is_hidden"},
            {SizeRole, "size"},
            {SizeStrRole, "size_str"},
            {ModifiedRole, "modified"},
            {IconRole, "icon"},
            {SystemIconRole, "system_icon"},
            {CategoryRole, "category"},
            {ThumbableRole, "thumbable"},
            {ThumbIdRole, "thumb_id"},
            {DetailRole, "detail"},
            {DisplayNameRole, "display_name"},
            {StarredRole, "starred"},
            {ParentPathRole, "parent_path"},
            {DateGroupRole, "date_group"},
            {GroupLabelRole, "group_label"},
            {CustomIconRole, "custom_icon"},
            {SelectedRole, "selected"},
        };
    }

    QString CFilePaneModel::locationKind() const {
        switch (mLocation.kind) {
            case ELocationKind::Dir: return QStringLiteral("dir");
            case ELocationKind::Trash: return QStringLiteral("trash");
            case ELocationKind::Recent: return QStringLiteral("recent");
            case ELocationKind::Starred: return QStringLiteral("starred");
            case ELocationKind::Search: return QStringLiteral("search");
            case ELocationKind::Archive: return QStringLiteral("archive");
            case ELocationKind::Mtp: return QStringLiteral("mtp");
        }
        return QStringLiteral("dir");
    }

    void CFilePaneModel::setViewModeTransient(const QString& mode) {
        if (mViewMode == mode)
            return;
        mViewMode = mode;
        emit view_modeChanged();
        syncGroupedRowsModel();
    }

    bool CFilePaneModel::readOnly() const {
        if (mLocation.kind == ELocationKind::Mtp) {
            const auto parsed = SMtpLocation::parse(mLocation.path.string());
            return !parsed || parsed->isRoot();
        }
        return mLocation.kind == ELocationKind::Trash || mLocation.kind == ELocationKind::Recent || mLocation.kind == ELocationKind::Starred ||
            mLocation.kind == ELocationKind::Archive;
    }

    void CFilePaneModel::setPath(const QString& path) {
        if (const auto loc = SPaneLocation::parse(path.toStdString()); loc.has_value())
            navigateTo(*loc, true);
    }

    void CFilePaneModel::navigateUp() {
        if (mLocation.kind == ELocationKind::Archive) {
            if (mLocation.inner.empty()) {
                navigateTo(SPaneLocation{ELocationKind::Dir, mLocation.path.parent_path(), {}, {}, false}, true);
            } else {
                std::string inner = mLocation.inner;
                while (!inner.empty() && inner.back() == '/')
                    inner.pop_back();
                const auto slash = inner.rfind('/');
                inner            = (slash == std::string::npos) ? std::string{} : inner.substr(0, slash);
                navigateTo(SPaneLocation{ELocationKind::Archive, mLocation.path, std::move(inner), {}, false}, true);
            }
            return;
        }
        if (mLocation.kind == ELocationKind::Mtp) {
            if (const auto parsed = SMtpLocation::parse(mLocation.path.string()); parsed && parsed->parent())
                navigateTo(SPaneLocation{ELocationKind::Mtp, std::filesystem::path(parsed->parent()->url()), {}, {}, false}, true);
            return;
        }
        if (mLocation.kind != ELocationKind::Dir)
            return;
        const auto parent = mLocation.path.parent_path();
        if (!parent.empty() && parent != mLocation.path)
            navigateTo(SPaneLocation{ELocationKind::Dir, parent, {}, {}, false}, true);
    }

    void CFilePaneModel::goBack() {
        if (mBackHistory.empty())
            return;
        mForwardHistory.push_back(mLocation);
        SPaneLocation prev = std::move(mBackHistory.back());
        mBackHistory.pop_back();
        navigateTo(std::move(prev), false);
        emit can_go_backChanged();
        emit can_go_forwardChanged();
    }

    void CFilePaneModel::goForward() {
        if (mForwardHistory.empty())
            return;
        mBackHistory.push_back(mLocation);
        SPaneLocation next = std::move(mForwardHistory.back());
        mForwardHistory.pop_back();
        navigateTo(std::move(next), false);
        emit can_go_backChanged();
        emit can_go_forwardChanged();
    }

    void CFilePaneModel::refresh() {
        startScan(false);
    }

    void CFilePaneModel::refresh_with_reset() {
        startScan(true);
    }

    void CFilePaneModel::setFilter(const QString& text) {
        if (mFilterText == text)
            return;
        mFilterText  = text;
        mFilterLower = CDirectoryScanner::lowerFilter(text.toStdString());
        emit filter_textChanged();
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::toggleShowHidden() {
        mShowHidden = !mShowHidden;
        CSettingsStore::setBool("show_hidden", mShowHidden);
        emit show_hiddenChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::setGroup(const QString& key) {
        const std::string next = key.toStdString();
        if (mSortSpec.groupBy == next)
            return;
        mSortSpec.groupBy = next;
        CSettingsStore::set("group_by", next);
        emit group_byChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::toggleGroupOrder() {
        mSortSpec.groupAscending = !mSortSpec.groupAscending;
        CSettingsStore::setBool("group_ascending", mSortSpec.groupAscending);
        emit group_ascendingChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::set_group(const QString& key, bool ascending) {
        const std::string next       = key.toStdString();
        const bool        keyChanged = mSortSpec.groupBy != next;
        const bool        ascChanged = mSortSpec.groupAscending != ascending;
        if (!keyChanged && !ascChanged)
            return;
        mSortSpec.groupBy        = next;
        mSortSpec.groupAscending = ascending;
        CSettingsStore::set("group_by", next);
        CSettingsStore::setBool("group_ascending", ascending);
        if (keyChanged)
            emit group_byChanged();
        if (ascChanged)
            emit group_ascendingChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::setSort(const QString& key) {
        const std::string next = key.toStdString();
        if (mSortSpec.key == next)
            return;
        mSortSpec.key = next;
        CSettingsStore::set("sort_by", next);
        emit sort_byChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::toggleSortOrder() {
        mSortSpec.ascending = !mSortSpec.ascending;
        CSettingsStore::setBool("sort_ascending", mSortSpec.ascending);
        emit sort_ascendingChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::set_sort(const QString& key, bool ascending) {
        const std::string next       = key.toStdString();
        const bool        keyChanged = mSortSpec.key != next;
        const bool        ascChanged = mSortSpec.ascending != ascending;
        if (!keyChanged && !ascChanged)
            return;
        mSortSpec.key       = next;
        mSortSpec.ascending = ascending;
        CSettingsStore::set("sort_by", next);
        CSettingsStore::setBool("sort_ascending", ascending);
        if (keyChanged)
            emit sort_byChanged();
        if (ascChanged)
            emit sort_ascendingChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::changeFolderPosition(const QString& pos) {
        const std::string next = pos.toStdString();
        if (mSortSpec.folders == next)
            return;
        mSortSpec.folders = next;
        CSettingsStore::set("folder_position", next);
        emit folder_positionChanged();
        if (!mNavigating)
            rebuildVisibleRows(false);
    }

    void CFilePaneModel::setView(const QString& mode) {
        if (mViewMode == mode)
            return;
        mViewMode = mode;
        CSettingsStore::set("view_mode", mode.toStdString());
        emit view_modeChanged();
        syncGroupedRowsModel();
    }

    void CFilePaneModel::toggleViewMode() {
        setView(mViewMode == QLatin1StringView("grid") ? QStringLiteral("list") : QStringLiteral("grid"));
    }

    void CFilePaneModel::open_trash() {
        navigateTo(SPaneLocation{ELocationKind::Trash, {}, {}, {}, false}, true);
    }

    void CFilePaneModel::open_recent() {
        navigateTo(SPaneLocation{ELocationKind::Recent, {}, {}, {}, false}, true);
    }

    void CFilePaneModel::open_starred() {
        navigateTo(SPaneLocation{ELocationKind::Starred, {}, {}, {}, false}, true);
    }

    void CFilePaneModel::search(const QString& query, const QString& scope, bool contents) {
        const QString trimmed = query.trimmed();
        if (trimmed.isEmpty()) {
            clear_search();
            return;
        }
        if (mLocation.kind != ELocationKind::Search)
            mSearchPreviousLocation = mLocation;

        std::filesystem::path root = homeDir();
        if (scope == QLatin1StringView("folder") && mSearchPreviousLocation.has_value() && mSearchPreviousLocation->kind == ELocationKind::Dir)
            root = mSearchPreviousLocation->path;
        else if (scope.startsWith(QLatin1Char('/')))
            root = std::filesystem::path(scope.toStdString());

        mSearchQuery = trimmed;
        emit search_queryChanged();
        navigateTo(SPaneLocation{ELocationKind::Search, std::move(root), {}, trimmed.toStdString(), contents}, false);
    }

    void CFilePaneModel::clear_search() {
        if (!mSearchQuery.isEmpty()) {
            mSearchQuery.clear();
            emit search_queryChanged();
        }
        if (mSearching) {
            mSearching = false;
            emit searchingChanged();
        }
        if (mLocation.kind == ELocationKind::Search) {
            SPaneLocation prev = mSearchPreviousLocation.value_or(SPaneLocation{ELocationKind::Dir, homeDir(), {}, {}, false});
            mSearchPreviousLocation.reset();
            navigateTo(std::move(prev), false);
        }
    }

    QString CFilePaneModel::pathAt(int row) const {
        if (row < 0 || static_cast<std::size_t>(row) >= mVisibleRows.size())
            return {};
        return QString::fromStdString(mVisibleRows[static_cast<std::size_t>(row)]->path);
    }

    int CFilePaneModel::rowOf(const QString& path) const {
        const std::string needle = path.toStdString();
        for (std::size_t i = 0; i < mVisibleRows.size(); ++i) {
            if (mVisibleRows[i]->path == needle)
                return static_cast<int>(i);
        }
        return -1;
    }

    QStringList CFilePaneModel::pathsForRows(const QList<int>& rows) const {
        QStringList out;
        for (const int r : rows) {
            if (r >= 0 && static_cast<std::size_t>(r) < mVisibleRows.size())
                out.append(QString::fromStdString(mVisibleRows[static_cast<std::size_t>(r)]->path));
        }
        return out;
    }

    QString CFilePaneModel::paths_in_range(int a, int b) const {
        QJsonArray arr;
        if (mVisibleRows.empty())
            return QStringLiteral("[]");
        const int lo = std::max(0, std::min(a, b));
        const int hi = std::min(static_cast<int>(mVisibleRows.size()) - 1, std::max(a, b));
        for (int i = lo; i <= hi; ++i)
            arr.append(QString::fromStdString(mVisibleRows[static_cast<std::size_t>(i)]->path));
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CFilePaneModel::rows_matching(const QString& pattern) const {
        const std::string patLower = CDirectoryScanner::lowerFilter(pattern.toStdString());
        QJsonArray        arr;
        for (std::size_t i = 0; i < mVisibleRows.size(); ++i) {
            if (fnmatchGlob(patLower, mVisibleRows[i]->nameLower))
                arr.append(static_cast<int>(i));
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CFilePaneModel::filter_existing(const QString& pathsJson) const {
        const QJsonDocument doc = QJsonDocument::fromJson(pathsJson.toUtf8());
        QJsonArray          out;
        if (!doc.isArray())
            return QStringLiteral("[]");
        std::unordered_set<std::string> present;
        present.reserve(mVisibleRows.size());
        for (const auto& e : mVisibleRows)
            present.insert(e->path);
        for (const QJsonValue& v : doc.array()) {
            const QString s = v.toString();
            if (present.contains(s.toStdString()))
                out.append(s);
        }
        return QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact));
    }

    QString CFilePaneModel::item_json(int row) const {
        if (row < 0 || static_cast<std::size_t>(row) >= mVisibleRows.size())
            return QStringLiteral("{}");
        const SFileEntry& e = *mVisibleRows[static_cast<std::size_t>(row)];
        return QString::fromUtf8(QJsonDocument(entryToJson(row, e, mDateCtx, mSortSpec.groupBy, mStarredPaths.contains(e.path))).toJson(QJsonDocument::Compact));
    }

    QString CFilePaneModel::items_json_slice(int start, int count) const {
        QJsonArray arr;
        if (start < 0 || count <= 0 || static_cast<std::size_t>(start) >= mVisibleRows.size())
            return QStringLiteral("[]");
        const std::size_t begin = static_cast<std::size_t>(start);
        const std::size_t end   = std::min(mVisibleRows.size(), begin + static_cast<std::size_t>(count));
        for (std::size_t i = begin; i < end; ++i) {
            const SFileEntry& e = *mVisibleRows[i];
            arr.append(entryToJson(static_cast<int>(i), e, mDateCtx, mSortSpec.groupBy, mStarredPaths.contains(e.path)));
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QVariantMap CFilePaneModel::item_variant(int row) const {
        if (row < 0 || static_cast<std::size_t>(row) >= mVisibleRows.size())
            return {};
        const SFileEntry& e = *mVisibleRows[static_cast<std::size_t>(row)];
        return entryToVariant(row, e, mDateCtx, mSortSpec.groupBy, mStarredPaths.contains(e.path));
    }

    QVariantList CFilePaneModel::items_slice(int start, int count) const {
        QVariantList list;
        if (start < 0 || count <= 0 || static_cast<std::size_t>(start) >= mVisibleRows.size())
            return list;
        const std::size_t begin = static_cast<std::size_t>(start);
        const std::size_t end   = std::min(mVisibleRows.size(), begin + static_cast<std::size_t>(count));
        list.reserve(static_cast<qsizetype>(end - begin));
        for (std::size_t i = begin; i < end; ++i) {
            const SFileEntry& e = *mVisibleRows[i];
            list.append(entryToVariant(static_cast<int>(i), e, mDateCtx, mSortSpec.groupBy, mStarredPaths.contains(e.path)));
        }
        return list;
    }

    QList<int> CFilePaneModel::rows_matching_list(const QString& pattern) const {
        const std::string patLower = CDirectoryScanner::lowerFilter(pattern.toStdString());
        QList<int>        out;
        for (std::size_t i = 0; i < mVisibleRows.size(); ++i) {
            if (fnmatchGlob(patLower, mVisibleRows[i]->nameLower))
                out.append(static_cast<int>(i));
        }
        return out;
    }

    void CFilePaneModel::apply_view_prefs(const QString& viewMode, const QString& sortBy, bool sortAscending, const QString& groupBy, bool groupAscending,
                                          const QString& folderPosition, bool showHidden, bool persist) {
        const std::string nextSort    = sortBy.toStdString();
        const std::string nextGroup   = groupBy.toStdString();
        const std::string nextFolders = folderPosition.toStdString();

        const bool        viewChanged     = !viewMode.isEmpty() && mViewMode != viewMode;
        const bool        sortChanged     = !nextSort.empty() && mSortSpec.key != nextSort;
        const bool        sortAscChanged  = mSortSpec.ascending != sortAscending;
        const bool        groupChanged    = !nextGroup.empty() && mSortSpec.groupBy != nextGroup;
        const bool        groupAscChanged = mSortSpec.groupAscending != groupAscending;
        const bool        foldersChanged  = !nextFolders.empty() && mSortSpec.folders != nextFolders;
        const bool        hiddenChanged   = mShowHidden != showHidden;

        if (!viewChanged && !sortChanged && !sortAscChanged && !groupChanged && !groupAscChanged && !foldersChanged && !hiddenChanged)
            return;

        if (viewChanged)
            mViewMode = viewMode;
        if (sortChanged)
            mSortSpec.key = nextSort;
        if (sortAscChanged)
            mSortSpec.ascending = sortAscending;
        if (groupChanged)
            mSortSpec.groupBy = nextGroup;
        if (groupAscChanged)
            mSortSpec.groupAscending = groupAscending;
        if (foldersChanged)
            mSortSpec.folders = nextFolders;
        if (hiddenChanged)
            mShowHidden = showHidden;

        if (persist) {
            if (viewChanged)
                CSettingsStore::set("view_mode", mViewMode.toStdString());
            if (sortChanged)
                CSettingsStore::set("sort_by", mSortSpec.key);
            if (sortAscChanged)
                CSettingsStore::setBool("sort_ascending", mSortSpec.ascending);
            if (groupChanged)
                CSettingsStore::set("group_by", mSortSpec.groupBy);
            if (groupAscChanged)
                CSettingsStore::setBool("group_ascending", mSortSpec.groupAscending);
            if (foldersChanged)
                CSettingsStore::set("folder_position", mSortSpec.folders);
            if (hiddenChanged)
                CSettingsStore::setBool("show_hidden", mShowHidden);
        }

        if (viewChanged)
            emit view_modeChanged();
        if (sortChanged)
            emit sort_byChanged();
        if (sortAscChanged)
            emit sort_ascendingChanged();
        if (groupChanged)
            emit group_byChanged();
        if (groupAscChanged)
            emit group_ascendingChanged();
        if (foldersChanged)
            emit folder_positionChanged();
        if (hiddenChanged)
            emit show_hiddenChanged();

        if (mNavigating)
            return;
        if (sortChanged || sortAscChanged || groupChanged || groupAscChanged || foldersChanged || hiddenChanged)
            rebuildVisibleRows(false);
        else if (viewChanged)
            syncGroupedRowsModel();
    }

    void CFilePaneModel::set_grouped_layout_metrics(int cols, double cellHeight, double sectionHeaderHeight) {
        const int safeCols = std::max(0, cols);
        if (mGroupedCols == safeCols && qFuzzyCompare(mGroupedCellHeight + 1.0, cellHeight + 1.0) && qFuzzyCompare(mGroupedSectionHeaderHeight + 1.0, sectionHeaderHeight + 1.0))
            return;
        mGroupedCols                = safeCols;
        mGroupedCellHeight          = cellHeight;
        mGroupedSectionHeaderHeight = sectionHeaderHeight;
        syncGroupedRowsModel();
    }

    void CFilePaneModel::update_grouped_layout(int cols, double cellH, double sectionHeaderH) {
        mGroupedCols                = std::max(0, cols);
        mGroupedCellHeight          = cellH;
        mGroupedSectionHeaderHeight = sectionHeaderH;
        if (mGroupedCols <= 0) {
            mGroupedRowsModel->clear();
            return;
        }
        mGroupedRowsModel->rebuild(mVisibleRows, mSortSpec, mDateCtx, mGroupedCols, mGroupedCellHeight, mGroupedSectionHeaderHeight);
    }

    void CFilePaneModel::syncGroupedRowsModel() {
        if (mNavigating)
            return;
        if (mViewMode == QLatin1StringView("list") || mSortSpec.groupBy == "none" || mGroupedCols <= 0 || mGroupedCellHeight <= 0.0 || mVisibleRows.empty()) {
            mGroupedRowsModel->clear();
            return;
        }
        mGroupedRowsModel->rebuild(mVisibleRows, mSortSpec, mDateCtx, mGroupedCols, mGroupedCellHeight, mGroupedSectionHeaderHeight);
    }

    void CFilePaneModel::clear_entries() {
        mScanGeneration->fetch_add(1, std::memory_order_seq_cst);
        mMetaGeneration->fetch_add(1, std::memory_order_seq_cst);
        mWatcher->unwatch();
        mDirSizeLane.cancel();
        mSelSizeLane.cancel();

        const std::size_t prevCount = mAllRows.size();
        if (mLoading) {
            mLoading = false;
            emit loadingChanged();
        }
        if (mSearching) {
            mSearching = false;
            emit searchingChanged();
        }
        if (!mDirectorySizeText.isEmpty() || !mDirectorySizeState.isEmpty()) {
            mDirectorySizeText.clear();
            mDirectorySizeState.clear();
            emit directory_size_textChanged();
            emit directory_size_stateChanged();
        }
        if (!mSelectionSizeText.isEmpty() || !mSelectionSizeState.isEmpty()) {
            mSelectionSizeText.clear();
            mSelectionSizeState.clear();
            emit selection_size_textChanged();
            emit selection_size_stateChanged();
        }
        if (!mEntryMeta.empty()) {
            decltype(mEntryMeta){}.swap(mEntryMeta);
            ++mMetaRevision;
            emit meta_revisionChanged();
        }
        mBandBasePaths.clear();
        if (!mSelectedPaths.empty()) {
            mSelectedPaths.clear();
            ++mSelectionRevision;
            emit selection_changed();
        }
        mGroupedRowsModel->clear();
        if (!mVisibleRows.empty()) {
            beginResetModel();
            mVisibleRows.clear();
            mVisibleRows.shrink_to_fit();
            endResetModel();
            emit item_countChanged();
        }
        mAllRows.clear();
        mAllRows.shrink_to_fit();
        releaseRowsIfLarge(prevCount);
    }

    bool CFilePaneModel::is_selected(const QString& path) const {
        if (mSelectedPaths.empty() || path.isEmpty())
            return false;
        return mSelectedPaths.contains(path.toStdString());
    }

    QStringList CFilePaneModel::selected_paths() const {
        QStringList out;
        out.reserve(static_cast<qsizetype>(mSelectedPaths.size()));
        std::unordered_set<std::string_view> added;
        added.reserve(mSelectedPaths.size());
        for (const auto& entry : mVisibleRows) {
            if (mSelectedPaths.contains(entry->path)) {
                out.append(QString::fromStdString(entry->path));
                added.insert(entry->path);
            }
        }
        if (added.size() < mSelectedPaths.size()) {
            for (const std::string& p : mSelectedPaths) {
                if (!added.contains(p))
                    out.append(QString::fromStdString(p));
            }
        }
        return out;
    }

    QVariantList CFilePaneModel::selected_items() const {
        QVariantList out;
        if (mSelectedPaths.empty())
            return out;
        out.reserve(static_cast<qsizetype>(mSelectedPaths.size()));
        for (std::size_t i = 0; i < mVisibleRows.size(); ++i) {
            const SFileEntry& e = *mVisibleRows[i];
            if (mSelectedPaths.contains(e.path))
                out.append(entryToVariant(static_cast<int>(i), e, mDateCtx, mSortSpec.groupBy, mStarredPaths.contains(e.path)));
        }
        return out;
    }

    void CFilePaneModel::clear_selection() {
        if (mSelectedPaths.empty())
            return;
        mSelectedPaths.clear();
        notifySelectionChanged();
    }

    void CFilePaneModel::select_single(const QString& path) {
        const std::string p = path.toStdString();
        if (mSelectedPaths.size() == 1 && mSelectedPaths.contains(p))
            return;
        mSelectedPaths.clear();
        if (!p.empty())
            mSelectedPaths.insert(p);
        notifySelectionChanged();
    }

    void CFilePaneModel::toggle_selection(const QString& path) {
        const std::string p = path.toStdString();
        if (p.empty())
            return;
        if (const auto it = mSelectedPaths.find(p); it != mSelectedPaths.end())
            mSelectedPaths.erase(it);
        else
            mSelectedPaths.insert(p);
        notifySelectionChanged();
    }

    void CFilePaneModel::select_paths(const QStringList& paths) {
        mSelectedPaths.clear();
        mSelectedPaths.reserve(static_cast<std::size_t>(paths.size()));
        for (const QString& p : paths) {
            if (!p.isEmpty())
                mSelectedPaths.insert(p.toStdString());
        }
        notifySelectionChanged();
    }

    void CFilePaneModel::select_all() {
        mSelectedPaths.clear();
        mSelectedPaths.reserve(mVisibleRows.size());
        for (const auto& e : mVisibleRows)
            mSelectedPaths.insert(e->path);
        notifySelectionChanged();
    }

    void CFilePaneModel::invert_selection() {
        std::unordered_set<std::string> next;
        next.reserve(mVisibleRows.size());
        for (const auto& e : mVisibleRows) {
            if (!mSelectedPaths.contains(e->path))
                next.insert(e->path);
        }
        mSelectedPaths = std::move(next);
        notifySelectionChanged();
    }

    void CFilePaneModel::select_pattern(const QString& pattern) {
        const std::string patLower = CDirectoryScanner::lowerFilter(pattern.toStdString());
        mSelectedPaths.clear();
        for (const auto& e : mVisibleRows) {
            if (fnmatchGlob(patLower, e->nameLower))
                mSelectedPaths.insert(e->path);
        }
        notifySelectionChanged();
    }

    void CFilePaneModel::select_range(int a, int b) {
        mSelectedPaths.clear();
        if (!mVisibleRows.empty()) {
            const int lo = std::max(0, std::min(a, b));
            const int hi = std::min(static_cast<int>(mVisibleRows.size()) - 1, std::max(a, b));
            mSelectedPaths.reserve(static_cast<std::size_t>(std::max(0, hi - lo + 1)));
            for (int i = lo; i <= hi; ++i)
                mSelectedPaths.insert(mVisibleRows[static_cast<std::size_t>(i)]->path);
        }
        notifySelectionChanged();
    }

    void CFilePaneModel::select_grid_rect(int fromRow, int toRow, int cols, bool grouped) {
        mSelectedPaths.clear();
        if (mVisibleRows.empty()) {
            notifySelectionChanged();
            return;
        }
        const int safeCols = std::max(1, cols);
        if (grouped) {
            const QList<int> rows = mGroupedRowsModel->rectFiles(fromRow, toRow, safeCols);
            mSelectedPaths.reserve(static_cast<std::size_t>(rows.size()));
            for (const int idx : rows) {
                if (idx >= 0 && static_cast<std::size_t>(idx) < mVisibleRows.size())
                    mSelectedPaths.insert(mVisibleRows[static_cast<std::size_t>(idx)]->path);
            }
        } else {
            const int r1 = fromRow / safeCols;
            const int r2 = toRow / safeCols;
            const int c1 = fromRow % safeCols;
            const int c2 = toRow % safeCols;
            for (int r = std::min(r1, r2); r <= std::max(r1, r2); ++r) {
                for (int c = std::min(c1, c2); c <= std::max(c1, c2); ++c) {
                    const int idx = r * safeCols + c;
                    if (idx >= 0 && static_cast<std::size_t>(idx) < mVisibleRows.size())
                        mSelectedPaths.insert(mVisibleRows[static_cast<std::size_t>(idx)]->path);
                }
            }
        }
        notifySelectionChanged();
    }

    void CFilePaneModel::trim_selection() {
        if (mSelectedPaths.empty())
            return;
        std::unordered_set<std::string> present;
        present.reserve(mVisibleRows.size());
        for (const auto& e : mVisibleRows)
            present.insert(e->path);
        const std::size_t before = mSelectedPaths.size();
        std::erase_if(mSelectedPaths, [&](const std::string& p) { return !present.contains(p); });
        if (mSelectedPaths.size() != before)
            notifySelectionChanged();
    }

    void CFilePaneModel::begin_band_selection(bool additive) {
        if (additive)
            mBandBasePaths = mSelectedPaths;
        else
            mBandBasePaths.clear();
    }

    void CFilePaneModel::update_band_rows(const QList<int>& hitRows) {
        std::unordered_set<std::string> next = mBandBasePaths;
        next.reserve(next.size() + static_cast<std::size_t>(hitRows.size()));
        for (const int row : hitRows) {
            if (row >= 0 && static_cast<std::size_t>(row) < mVisibleRows.size())
                next.insert(mVisibleRows[static_cast<std::size_t>(row)]->path);
        }
        if (next == mSelectedPaths)
            return;
        mSelectedPaths = std::move(next);
        notifySelectionChanged();
    }

    void CFilePaneModel::end_band_selection() {
        mBandBasePaths.clear();
    }

    void CFilePaneModel::notifySelectionChanged() {
        ++mSelectionRevision;
        emit selection_changed();
        updateSelectionSize();
    }

    void CFilePaneModel::updateSelectionSize() {
        mSelSizeLane.cancel();
        if (mSelectedPaths.empty()) {
            if (!mSelectionSizeText.isEmpty() || !mSelectionSizeState.isEmpty()) {
                mSelectionSizeText.clear();
                mSelectionSizeState.clear();
                emit selection_size_textChanged();
                emit selection_size_stateChanged();
            }
            return;
        }

        // Shallow in-memory regular-file sum: never recursively walk selected folders on click.
        // Full recursive folder sizes remain available on-demand in Properties (start_dir_size).
        std::uint64_t totalBytes   = 0;
        bool          hasDirectory = false;
        bool          hasRegular   = false;
        for (const auto& entry : mVisibleRows) {
            if (!mSelectedPaths.contains(entry->path))
                continue;
            if (entry->isDir) {
                hasDirectory = true;
            } else if (!entry->isSymlink) {
                totalBytes += entry->size;
                hasRegular = true;
            }
        }

        const QString nextText  = (!hasDirectory && hasRegular) ? QString::fromStdString(formatSize(totalBytes)) : QString{};
        const QString nextState = QStringLiteral("ready");
        if (mSelectionSizeText != nextText || mSelectionSizeState != nextState) {
            mSelectionSizeText  = nextText;
            mSelectionSizeState = nextState;
            emit selection_size_textChanged();
            emit selection_size_stateChanged();
        }
    }

    void CFilePaneModel::updateDirectorySizeSummary() {
        // Compute immediate regular-file byte total directly from scanned rows (0 extra syscalls).
        std::uint64_t totalBytes = 0;
        bool          hasRegular = false;
        for (const auto& entry : mVisibleRows) {
            if (!entry->isDir && !entry->isSymlink) {
                totalBytes += entry->size;
                hasRegular = true;
            }
        }

        const QString nextText  = hasRegular ? QString::fromStdString(formatSize(totalBytes)) : QString{};
        const QString nextState = QStringLiteral("ready");
        if (mDirectorySizeText != nextText || mDirectorySizeState != nextState) {
            mDirectorySizeText  = nextText;
            mDirectorySizeState = nextState;
            emit directory_size_textChanged();
            emit directory_size_stateChanged();
        }
    }

    void CFilePaneModel::scheduleHeapTrim() {
        if (mHeapTrimTimer != nullptr)
            mHeapTrimTimer->start();
    }

    void CFilePaneModel::releaseRowsIfLarge(std::size_t previousCount) {
        if (previousCount > kLargeDirTrimThreshold)
            releaseUnusedHeap();
    }

    QString CFilePaneModel::groups_json() const {
        if (mSortSpec.groupBy == "none" || mVisibleRows.empty())
            return QStringLiteral("[]");
        QJsonArray  arr;
        std::string curTitle;
        std::size_t curStart = 0;
        for (std::size_t i = 0; i < mVisibleRows.size(); ++i) {
            const std::string title = CDirectoryScanner::groupLabel(*mVisibleRows[i], mSortSpec.groupBy, mDateCtx);
            if (i == 0) {
                curTitle = title;
                curStart = 0;
            } else if (title != curTitle) {
                QJsonObject g;
                g.insert(QStringLiteral("title"), QString::fromStdString(curTitle));
                g.insert(QStringLiteral("start"), static_cast<int>(curStart));
                g.insert(QStringLiteral("count"), static_cast<int>(i - curStart));
                arr.append(g);
                curTitle = title;
                curStart = i;
            }
        }
        QJsonObject g;
        g.insert(QStringLiteral("title"), QString::fromStdString(curTitle));
        g.insert(QStringLiteral("start"), static_cast<int>(curStart));
        g.insert(QStringLiteral("count"), static_cast<int>(mVisibleRows.size() - curStart));
        arr.append(g);
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CFilePaneModel::getState() const {
        QJsonObject obj;
        obj.insert(QStringLiteral("location"), QString::fromStdString(mLocation.toString()));
        QJsonArray back;
        for (const auto& l : mBackHistory)
            back.append(QString::fromStdString(l.toString()));
        QJsonArray fwd;
        for (const auto& l : mForwardHistory)
            fwd.append(QString::fromStdString(l.toString()));
        obj.insert(QStringLiteral("back"), back);
        obj.insert(QStringLiteral("forward"), fwd);
        return QString::fromUtf8(QJsonDocument(obj).toJson(QJsonDocument::Compact));
    }

    void CFilePaneModel::restoreState(const QString& json) {
        const QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
        if (!doc.isObject())
            return;
        const QJsonObject obj = doc.object();
        mBackHistory.clear();
        for (const QJsonValue& v : obj.value(QStringLiteral("back")).toArray()) {
            if (const auto l = SPaneLocation::parse(v.toString().toStdString()); l.has_value())
                mBackHistory.push_back(*l);
        }
        mForwardHistory.clear();
        for (const QJsonValue& v : obj.value(QStringLiteral("forward")).toArray()) {
            if (const auto l = SPaneLocation::parse(v.toString().toStdString()); l.has_value())
                mForwardHistory.push_back(*l);
        }
        if (const auto loc = SPaneLocation::parse(obj.value(QStringLiteral("location")).toString().toStdString()); loc.has_value())
            navigateTo(*loc, false);
        emit can_go_backChanged();
        emit can_go_forwardChanged();
    }

    void CFilePaneModel::setSelectedSizePaths(const QStringList& paths) {
        mSelSizeLane.cancel();
        if (paths.isEmpty()) {
            mSelectionSizeText.clear();
            mSelectionSizeState.clear();
            emit selection_size_textChanged();
            emit selection_size_stateChanged();
            return;
        }
        std::uint64_t totalBytes   = 0;
        bool          hasDirectory = false;
        bool          hasRegular   = false;
        for (const QString& qPath : paths) {
            const std::string path = qPath.toStdString();
            struct stat       st{};
            if (::lstat(path.c_str(), &st) != 0)
                continue;
            if (S_ISDIR(st.st_mode)) {
                hasDirectory = true;
            } else if (S_ISREG(st.st_mode)) {
                totalBytes += static_cast<std::uint64_t>(st.st_size);
                hasRegular = true;
            }
        }
        mSelectionSizeText  = (!hasDirectory && hasRegular) ? QString::fromStdString(formatSize(totalBytes)) : QString{};
        mSelectionSizeState = QStringLiteral("ready");
        emit selection_size_textChanged();
        emit selection_size_stateChanged();
    }

    void CFilePaneModel::set_selected_size_paths(const QString& pathsJson) {
        const QJsonDocument doc = QJsonDocument::fromJson(pathsJson.toUtf8());
        QStringList         list;
        if (doc.isArray()) {
            for (const QJsonValue& v : doc.array())
                list.append(v.toString());
        }
        setSelectedSizePaths(list);
    }

    void CFilePaneModel::reload_starred() {
        loadStarredSet();
        if (!mVisibleRows.empty())
            emit dataChanged(index(0, 0), index(static_cast<int>(mVisibleRows.size()) - 1, 0), {StarredRole});
    }

    QString CFilePaneModel::all_columns_json() const {
        return QString::fromStdString(CFileInfoProvider::metadataCatalogJson());
    }

    void CFilePaneModel::set_extra_columns(const QString& columnsJson) {
        std::vector<std::string> next;
        const QJsonDocument      doc = QJsonDocument::fromJson(columnsJson.toUtf8());
        if (doc.isArray()) {
            for (const QJsonValue& v : doc.array()) {
                const std::string key = v.toString().toStdString();
                if (CFileInfoProvider::isExtraColumn(key))
                    next.push_back(key);
            }
        }
        if (next == mExtraColumns)
            return;
        mExtraColumns = std::move(next);
        startMetadataExtraction();
    }

    QString CFilePaneModel::entry_meta(const QString& path, const QString& key) const {
        const auto it = mEntryMeta.find(path.toStdString());
        if (it == mEntryMeta.end())
            return {};
        const auto kit = it->second.find(key.toStdString());
        if (kit == it->second.end())
            return {};
        return QString::fromStdString(kit->second);
    }

    void CFilePaneModel::set_picker_rules(const QString& filterJson, bool directoriesOnly) {
        mDirsOnlyPicker = directoriesOnly;
        mPickerFilter.reset();
        mPickerMimeMatcher.reset();
        if (!filterJson.isEmpty()) {
            const QJsonDocument doc = QJsonDocument::fromJson(filterJson.toUtf8());
            if (doc.isObject()) {
                QJsonObject obj = doc.object();
                if (!obj.contains(QStringLiteral("name")))
                    obj.insert(QStringLiteral("name"), QStringLiteral("filter"));
                if (auto parsed = portal::SFilter::fromJson(obj); parsed.has_value()) {
                    mPickerFilter = std::move(*parsed);
                } else if (obj.value(QStringLiteral("patterns")).isArray()) {
                    portal::SFilter fallback;
                    fallback.name = obj.value(QStringLiteral("name")).toString().toStdString();
                    for (const QJsonValue& v : obj.value(QStringLiteral("patterns")).toArray()) {
                        if (v.isString()) {
                            fallback.patterns.push_back(portal::SFilterPattern::create(portal::EFilterKind::Glob, v.toString().toStdString()));
                        } else if (v.isArray()) {
                            const QJsonArray pair = v.toArray();
                            if (pair.size() == 2 && pair.at(0).isString() && pair.at(1).isString()) {
                                const QString kindStr = pair.at(0).toString();
                                if (kindStr == QLatin1StringView("glob"))
                                    fallback.patterns.push_back(portal::SFilterPattern::create(portal::EFilterKind::Glob, pair.at(1).toString().toStdString()));
                                else if (kindStr == QLatin1StringView("mime"))
                                    fallback.patterns.push_back(portal::SFilterPattern::create(portal::EFilterKind::MimeType, pair.at(1).toString().toStdString()));
                            }
                        }
                    }
                    if (!fallback.patterns.empty())
                        mPickerFilter = std::move(fallback);
                }
            }
        }
        if (mPickerFilter.has_value()) {
            QStringList mimes;
            for (const portal::SFilterPattern& pat : mPickerFilter->patterns) {
                if (pat.kind == portal::EFilterKind::MimeType)
                    mimes.append(QString::fromStdString(pat.pattern));
            }
            if (!mimes.isEmpty())
                mPickerMimeMatcher.emplace(mimes);
        }
        rebuildVisibleRows(false);
    }

    bool CFilePaneModel::is_remote_location() const {
        if (mLocation.kind == ELocationKind::Mtp)
            return true;
        if (mLocation.kind == ELocationKind::Dir)
            return CNetworkService::isRemotePath(mLocation.path);
        return false;
    }

    void CFilePaneModel::applyRowsForTesting(std::vector<EntryPtr> nextRows) {
        applyVisibleDiff(std::move(nextRows), false);
    }

    void CFilePaneModel::loadStarredSet() {
        mStarredPaths.clear();
        for (const auto& p : CDesktopIntegration::starred())
            mStarredPaths.insert(p.string());
    }

    void CFilePaneModel::startMetadataExtraction() {
        const std::uint64_t metaGen = mMetaGeneration->fetch_add(1, std::memory_order_seq_cst) + 1;
        if (mExtraColumns.empty() || mVisibleRows.empty()) {
            if (!mEntryMeta.empty()) {
                mEntryMeta.clear();
                ++mMetaRevision;
                emit meta_revisionChanged();
            }
            return;
        }
        const std::size_t        extractCount = std::min(mVisibleRows.size(), kMaxMetadataEntries);
        std::vector<std::string> paths;
        paths.reserve(extractCount);
        for (std::size_t idx = 0; idx < extractCount; ++idx)
            paths.push_back(mVisibleRows[idx]->path);
        const auto cols   = mExtraColumns;
        auto       genPtr = mMetaGeneration;
        const auto token  = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, metaGen, genPtr, paths = std::move(paths), cols]() {
            auto cancelled = [&]() { return genPtr->load(std::memory_order_seq_cst) != metaGen; };
            if (cancelled())
                return;
            auto batch = CFileInfoProvider::extractBatch(paths, cols, cancelled);
            if (cancelled())
                return;
            CGuiDispatcher::post(token, [this, metaGen, genPtr, batch = std::move(batch)]() mutable {
                if (genPtr->load(std::memory_order_seq_cst) != metaGen)
                    return;
                mEntryMeta = std::move(batch);
                ++mMetaRevision;
                emit meta_revisionChanged();
            });
        });
    }

    void CFilePaneModel::navigateTo(SPaneLocation next, bool recordHistory) {
        mMetaGeneration->fetch_add(1, std::memory_order_seq_cst);
        decltype(mEntryMeta){}.swap(mEntryMeta);
        if (mAllRows.size() > kLargeDirTrimThreshold) {
            const std::size_t prevCount = mAllRows.size();
            mAllRows.clear();
            mAllRows.shrink_to_fit();
            releaseRowsIfLarge(prevCount);
        }
        scheduleHeapTrim();
        const bool changingLocation = (next != mLocation);
        if (changingLocation && mLocation.kind == ELocationKind::Dir)
            CThumbnailProvider::cancelDirectory(mLocation.path.string());
        if (recordHistory && changingLocation) {
            mBackHistory.push_back(mLocation);
            if (mBackHistory.size() > kMaxHistory)
                mBackHistory.erase(mBackHistory.begin());
            mForwardHistory.clear();
            emit can_go_backChanged();
            emit can_go_forwardChanged();
        }
        mLocation = std::move(next);
        if (mLocation.kind == ELocationKind::Dir) {
            const std::string visitPath = mLocation.path.string();
            (void)QtConcurrent::run(bulkThreadPool(), [visitPath]() { CSettingsStore::recordVisit(visitPath); });
            mWatcher->watch(mLocation.path);
        } else {
            mWatcher->unwatch();
        }
        // Defer row/grouped rebuilds while view-preference slots sync for the incoming folder.
        mNavigating = true;
        updateLocationProperties();
        mNavigating = false;
        startScan(true);
    }

    void CFilePaneModel::updateLocationProperties() {
        mCurrentPath = QString::fromStdString(mLocation.toString());
        if (mLocation.kind == ELocationKind::Dir) {
            const std::string fname = mLocation.path.filename().string();
            mCurrentDirName         = fname.empty() ? QStringLiteral("/") : QString::fromStdString(fname);
        } else if (mLocation.kind == ELocationKind::Trash) {
            mCurrentDirName = QStringLiteral("Trash");
        } else if (mLocation.kind == ELocationKind::Recent) {
            mCurrentDirName = QStringLiteral("Recent");
        } else if (mLocation.kind == ELocationKind::Starred) {
            mCurrentDirName = QStringLiteral("Starred");
        } else if (mLocation.kind == ELocationKind::Search) {
            mCurrentDirName = QStringLiteral("Search");
        } else if (mLocation.kind == ELocationKind::Archive) {
            mCurrentDirName = mLocation.inner.empty() ? QString::fromStdString(mLocation.path.filename().string()) :
                                                        QString::fromStdString(std::filesystem::path(mLocation.inner).filename().string());
        } else if (mLocation.kind == ELocationKind::Mtp) {
            const auto parsed = SMtpLocation::parse(mLocation.path.string());
            mCurrentDirName   = parsed ? QString::fromStdString(parsed->title()) : QStringLiteral("Phone");
        } else {
            mCurrentDirName = mCurrentPath;
        }

        QJsonArray crumbs;
        if (mLocation.kind == ELocationKind::Dir) {
            const auto            home = homeDir();
            std::filesystem::path acc;
            bool                  first = true;
            for (const auto& part : mLocation.path) {
                acc /= part;
                QJsonObject       c;
                const std::string name   = part.string();
                const bool        isHome = (acc == home);
                c.insert(QStringLiteral("name"), QString::fromStdString(name));
                c.insert(QStringLiteral("path"), QString::fromStdString(acc.string()));
                c.insert(QStringLiteral("is_forward"), false);
                c.insert(QStringLiteral("is_root_place"), first || isHome);
                c.insert(QStringLiteral("icon"), isHome ? QStringLiteral("house") : (first ? QStringLiteral("hard-drive") : QStringLiteral("folder")));
                c.insert(QStringLiteral("system_icon"), isHome ? QStringLiteral("user-home") : (first ? QStringLiteral("drive-harddisk") : QStringLiteral("folder")));
                crumbs.append(c);
                first = false;
            }
        } else if (mLocation.kind == ELocationKind::Archive) {
            QJsonObject root;
            root.insert(QStringLiteral("name"), QString::fromStdString(mLocation.path.filename().string()));
            root.insert(QStringLiteral("path"), QString::fromStdString(std::format("{}{}#", kArchiveScheme, mLocation.path.string())));
            root.insert(QStringLiteral("is_forward"), false);
            root.insert(QStringLiteral("is_root_place"), true);
            root.insert(QStringLiteral("icon"), QStringLiteral("file-zip"));
            root.insert(QStringLiteral("system_icon"), QStringLiteral("package-x-generic"));
            crumbs.append(root);
            if (!mLocation.inner.empty()) {
                std::string acc;
                std::size_t pos = 0;
                while (pos < mLocation.inner.size()) {
                    const std::size_t slash = mLocation.inner.find('/', pos);
                    const std::string part  = (slash == std::string::npos) ? mLocation.inner.substr(pos) : mLocation.inner.substr(pos, slash - pos);
                    if (!part.empty()) {
                        if (!acc.empty())
                            acc.push_back('/');
                        acc += part;
                        QJsonObject c;
                        c.insert(QStringLiteral("name"), QString::fromStdString(part));
                        c.insert(QStringLiteral("path"), QString::fromStdString(std::format("{}{}#{}", kArchiveScheme, mLocation.path.string(), acc)));
                        c.insert(QStringLiteral("is_forward"), false);
                        c.insert(QStringLiteral("is_root_place"), false);
                        c.insert(QStringLiteral("icon"), QStringLiteral("folder"));
                        c.insert(QStringLiteral("system_icon"), QStringLiteral("folder"));
                        crumbs.append(c);
                    }
                    if (slash == std::string::npos)
                        break;
                    pos = slash + 1;
                }
            }
        } else if (mLocation.kind == ELocationKind::Mtp) {
            if (const auto parsed = SMtpLocation::parse(mLocation.path.string())) {
                const auto mtpCrumbs = parsed->breadcrumbs();
                for (std::size_t idx = 0; idx < mtpCrumbs.size(); ++idx) {
                    QJsonObject c;
                    c.insert(QStringLiteral("name"), QString::fromStdString(mtpCrumbs[idx].first));
                    c.insert(QStringLiteral("path"), QString::fromStdString(mtpCrumbs[idx].second));
                    c.insert(QStringLiteral("is_forward"), false);
                    c.insert(QStringLiteral("is_root_place"), idx == 0);
                    c.insert(QStringLiteral("icon"), idx == 0 ? QStringLiteral("device-mobile") : QStringLiteral("folder"));
                    c.insert(QStringLiteral("system_icon"), idx == 0 ? QStringLiteral("phone-symbolic") : QStringLiteral("folder"));
                    crumbs.append(c);
                }
            }
        }
        mBreadcrumbsJson = QString::fromUtf8(QJsonDocument(crumbs).toJson(QJsonDocument::Compact));

        emit current_pathChanged();
        emit current_dir_nameChanged();
        emit location_kindChanged();
        emit breadcrumbs_jsonChanged();
        emit read_onlyChanged();
    }

    void CFilePaneModel::startScan(bool resetModel) {
        const std::uint64_t gen = mScanGeneration->fetch_add(1, std::memory_order_seq_cst) + 1;

        mDirSizeLane.cancel();
        mDirectorySizeText.clear();
        mDirectorySizeState.clear();
        emit directory_size_textChanged();
        emit directory_size_stateChanged();

        if (!mLoading) {
            mLoading = true;
            emit loadingChanged();
        }

        const SPaneLocation loc        = mLocation;
        const bool          showHidden = mShowHidden;
        const SSortSpec     sortSpec   = mSortSpec;
        const auto          dateCtx    = SDateGroupContext::create(0);
        auto                genPtr     = mScanGeneration;
        const auto          token      = mDispatcher.token();

        if (loc.kind == ELocationKind::Search) {
            if (!mSearching) {
                mSearching = true;
                emit searchingChanged();
            }
            (void)QtConcurrent::run(bulkThreadPool(), [this, token, loc, showHidden, gen, genPtr]() {
                auto                  cancelled = [&]() { return genPtr->load(std::memory_order_seq_cst) != gen; };
                const auto            customMap = CCustomIconStore::snapshot();
                std::vector<EntryPtr> collected;
                const SSearchQuery    q{loc.query, loc.path, showHidden, loc.searchContents, 1000};
                (void)CSearchService::run(q, cancelled, [&](std::vector<SFileEntry> batch) {
                    for (auto& e : batch) {
                        applyCustomIcon(e, customMap);
                        collected.push_back(std::make_shared<const SFileEntry>(std::move(e)));
                    }
                });
                if (cancelled())
                    return;
                CGuiDispatcher::post(token, [this, gen, genPtr, collected = std::move(collected)]() mutable {
                    if (genPtr->load(std::memory_order_seq_cst) != gen)
                        return;
                    const std::size_t prevCount = mAllRows.size();
                    {
                        auto oldRows = std::move(mAllRows);
                        mAllRows     = std::move(collected);
                    }
                    mErrorText.clear();
                    mLoading   = false;
                    mSearching = false;
                    emit error_textChanged();
                    emit loadingChanged();
                    emit searchingChanged();
                    rebuildVisibleRows(true);
                    releaseRowsIfLarge(prevCount);
                    emit loaded();
                });
            });
            return;
        }

        if (mSearching) {
            mSearching = false;
            emit searchingChanged();
        }

        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, loc, sortSpec, dateCtx, gen, genPtr, resetModel]() {
            auto                  cancelled = [&]() { return genPtr->load(std::memory_order_seq_cst) != gen; };
            const auto            customMap = CCustomIconStore::snapshot();
            std::vector<EntryPtr> shared;
            QString               errText;

            if (loc.kind == ELocationKind::Dir) {
                auto res = CDirectoryScanner::scan(loc.path, cancelled);
                if (res.has_value()) {
                    shared.reserve(res->size());
                    for (auto& e : *res) {
                        applyCustomIcon(e, customMap);
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(e)));
                    }
                } else {
                    errText = res.error().toQString();
                }
            } else if (loc.kind == ELocationKind::Trash) {
                const auto items = CTrashService::list();
                shared.reserve(items.size());
                for (const auto& item : items) {
                    if (auto entry = entryFromPath(item.trashed, item.original.string()); entry.has_value()) {
                        entry->displayName = item.original.filename().string();
                        applyCustomIcon(*entry, customMap);
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
                    }
                }
            } else if (loc.kind == ELocationKind::Recent) {
                const auto items = CDesktopIntegration::recentFiles(200);
                shared.reserve(items.size());
                for (const auto& p : items) {
                    if (auto entry = entryFromPath(p, p.parent_path().string()); entry.has_value()) {
                        applyCustomIcon(*entry, customMap);
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
                    }
                }
            } else if (loc.kind == ELocationKind::Starred) {
                const auto items = CDesktopIntegration::starred();
                shared.reserve(items.size());
                for (const auto& p : items) {
                    if (auto entry = entryFromPath(p, p.parent_path().string()); entry.has_value()) {
                        applyCustomIcon(*entry, customMap);
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
                    }
                }
            } else if (loc.kind == ELocationKind::Archive) {
                const auto listed = CArchiveService::list(loc.path, {});
                if (listed.has_value()) {
                    const auto implied  = withImpliedArchiveDirs(*listed);
                    const auto children = archiveChildren(loc.path, loc.inner, implied);
                    shared.reserve(children.size());
                    for (const auto& e : children)
                        shared.push_back(std::make_shared<const SFileEntry>(e));
                } else {
                    errText = listed.error().toQString();
                }
            } else if (loc.kind == ELocationKind::Mtp) {
                const auto parsed = SMtpLocation::parse(loc.path.string());
                if (!parsed) {
                    errText = QStringLiteral("Invalid MTP path");
                } else if (auto listed = CMtpService::listLocation(*parsed); listed.has_value()) {
                    shared.reserve(listed->size());
                    for (auto& e : *listed)
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(e)));
                } else {
                    errText = listed.error().toQString();
                }
            }

            if (cancelled())
                return;

            // Pre-sort on the worker thread so large directories do not block the GUI thread.
            CDirectoryScanner::sortShared(shared, sortSpec, dateCtx);
            if (cancelled())
                return;

            CGuiDispatcher::post(token, [this, gen, genPtr, shared = std::move(shared), errText, resetModel, sortSpec, dateCtx]() mutable {
                if (genPtr->load(std::memory_order_seq_cst) != gen)
                    return;
                const std::size_t prevCount = mAllRows.size();
                {
                    auto oldRows = std::move(mAllRows);
                    mAllRows     = std::move(shared);
                    if (oldRows.size() > kResetLimit) {
                        (void)QtConcurrent::run(bulkThreadPool(), [rows = std::move(oldRows)]() mutable {
                            rows.clear();
                            rows.shrink_to_fit();
                        });
                    }
                }
                mErrorText = errText;
                mLoading   = false;
                emit       error_textChanged();
                emit       loadingChanged();
                const bool stillMatchesSort = (mSortSpec == sortSpec);
                mDateCtx                    = dateCtx;
                rebuildVisibleRows(resetModel, stillMatchesSort);
                releaseRowsIfLarge(prevCount);
                startMetadataExtraction();
                if (!mSelectedPaths.empty())
                    updateSelectionSize();
                emit loaded();
            });
        });
    }

    void CFilePaneModel::rebuildVisibleRows(bool forceReset, bool preSorted) {
        if (!preSorted)
            mDateCtx = SDateGroupContext::create(0);
        std::vector<EntryPtr> next;
        next.reserve(mAllRows.size());
        for (const auto& entry : mAllRows) {
            if (!CDirectoryScanner::visible(*entry, mShowHidden, mFilterLower))
                continue;
            if (mDirsOnlyPicker && !entry->isDir)
                continue;
            if (mPickerFilter.has_value() && !mPickerFilter->patterns.empty() && !entry->isDir) {
                const bool match = mPickerFilter->matches(entry->name, [&](std::string_view fname, const portal::SFilter&) {
                    return mPickerMimeMatcher.has_value() && mPickerMimeMatcher->matches(QString::fromUtf8(fname.data(), static_cast<qsizetype>(fname.size())));
                });
                if (!match)
                    continue;
            }
            next.push_back(entry);
        }
        if (!preSorted)
            CDirectoryScanner::sortShared(next, mSortSpec, mDateCtx);
        applyVisibleDiff(std::move(next), forceReset);
        updateDirectorySizeSummary();
    }

    void CFilePaneModel::applyVisibleDiff(std::vector<EntryPtr> nextRows, bool forceReset) {
        const auto changes = forceReset ? std::vector<TListChange<EntryPtr>>{} : CDirectoryScanner::diffShared(mVisibleRows, nextRows);
        if (forceReset || changes.size() > kResetLimit) {
            beginResetModel();
            mVisibleRows = std::move(nextRows);
            endResetModel();
            emit item_countChanged();
            syncGroupedRowsModel();
            return;
        }

        const std::size_t oldCount = mVisibleRows.size();
        for (const auto& change : changes) {
            if (const auto* rem = std::get_if<SChangeRemove<EntryPtr>>(&change)) {
                const int first = static_cast<int>(rem->at);
                const int last  = static_cast<int>(rem->at + rem->count - 1);
                beginRemoveRows(QModelIndex(), first, last);
                mVisibleRows.erase(mVisibleRows.begin() + static_cast<std::ptrdiff_t>(rem->at), mVisibleRows.begin() + static_cast<std::ptrdiff_t>(rem->at + rem->count));
                endRemoveRows();
            } else if (const auto* ins = std::get_if<SChangeInsert<EntryPtr>>(&change)) {
                const int first = static_cast<int>(ins->at);
                const int last  = static_cast<int>(ins->at + ins->items.size() - 1);
                beginInsertRows(QModelIndex(), first, last);
                mVisibleRows.insert(mVisibleRows.begin() + static_cast<std::ptrdiff_t>(ins->at), ins->items.begin(), ins->items.end());
                endInsertRows();
            } else if (const auto* upd = std::get_if<SChangeUpdate<EntryPtr>>(&change)) {
                mVisibleRows[upd->at] = upd->item;
                const QModelIndex idx = index(static_cast<int>(upd->at), 0);
                emit              dataChanged(idx, idx);
            }
        }
        if (mVisibleRows.size() != oldCount)
            emit item_countChanged();
        syncGroupedRowsModel();
    }

} // namespace loaf
