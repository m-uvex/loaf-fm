#include "file_pane_model.hpp"

#include "../core/settings_store.hpp"
#include "../core/util.hpp"
#include "../desktop/desktop_integration.hpp"
#include "../desktop/file_info_provider.hpp"
#include "../desktop/icon_resolver.hpp"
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
#include "qurl.h"

#include "qtconcurrentrun.h"
#include <algorithm>
#include <filesystem>
#include <format>
#include <set>
#include <sys/stat.h>

namespace loaf {

    namespace {

        constexpr std::string_view kArchiveScheme = "archive://";
        constexpr std::size_t      kMaxHistory    = 100;
        constexpr std::size_t      kResetLimit    = 2000;

        bool                       matchCharClass(std::string_view pattern, std::size_t& pi, char ch) {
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

        bool globMatchRec(std::string_view pat, std::size_t pi, std::string_view txt, std::size_t ti) {
            while (pi < pat.size() || ti < txt.size()) {
                if (pi < pat.size()) {
                    const char pc = pat[pi];
                    if (pc == '*') {
                        while (pi < pat.size() && pat[pi] == '*')
                            ++pi;
                        if (pi == pat.size())
                            return true;
                        for (std::size_t k = ti; k <= txt.size(); ++k) {
                            if (globMatchRec(pat, pi, txt, k))
                                return true;
                        }
                        return false;
                    }
                    if (pc == '?' && ti < txt.size()) {
                        ++pi;
                        ++ti;
                        continue;
                    }
                    if (pc == '[' && ti < txt.size()) {
                        std::size_t nextPi = pi;
                        if (matchCharClass(pat, nextPi, txt[ti])) {
                            pi = nextPi;
                            ++ti;
                            continue;
                        }
                        // Unterminated '[' is treated as a literal '['
                        if (nextPi == pi && txt[ti] == '[') {
                            ++pi;
                            ++ti;
                            continue;
                        }
                        return false;
                    }
                    if (ti < txt.size() && pc == txt[ti]) {
                        ++pi;
                        ++ti;
                        continue;
                    }
                }
                return false;
            }
            return true;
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
            const auto    customImg  = CCustomIconStore::get(e.path);
            const auto    customSpec = CCustomIconStore::spec(e.path);
            const bool    thumbable  = e.thumbable || customImg.has_value();
            const QString thumbId =
                customImg ? QStringLiteral("%1-0").arg(hexEncodePath(*customImg)) : (e.thumbable ? QStringLiteral("%1-%2").arg(hexEncodePath(e.path)).arg(e.modified) : QString{});
            obj.insert(QStringLiteral("thumbable"), thumbable);
            obj.insert(QStringLiteral("thumb_id"), thumbId);
            obj.insert(QStringLiteral("detail"), QString::fromStdString(e.detail));
            obj.insert(QStringLiteral("display_name"), QString::fromStdString(e.displayName));
            obj.insert(QStringLiteral("starred"), starred);
            obj.insert(QStringLiteral("parent_path"), QString::fromStdString(std::filesystem::path(e.path).parent_path().string()));
            obj.insert(QStringLiteral("date_group"), QString::fromStdString(CDirectoryScanner::dateGroupLabel(e.modified, dateCtx)));
            obj.insert(QStringLiteral("group_label"), QString::fromStdString(CDirectoryScanner::groupLabel(e, groupBy, dateCtx)));
            obj.insert(QStringLiteral("custom_icon"), customSpec ? QString::fromStdString(*customSpec) : QString{});
            return obj;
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
        return globMatchRec(pattern, 0, text, 0);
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

    CFilePaneModel::CFilePaneModel(QObject* parent) :
        QAbstractListModel(parent), mLocation{ELocationKind::Dir, homeDir(), {}, {}, false}, mShowHidden(CSettingsStore::getBool("show_hidden", false)),
        mViewMode(QString::fromStdString(CSettingsStore::getOr("view_mode", "grid"))), mDateCtx(SDateGroupContext::create(0)),
        mScanGeneration(std::make_shared<std::atomic<std::uint64_t>>(0)) {
        mSortSpec.groupBy        = CSettingsStore::getOr("group_by", "none");
        mSortSpec.groupAscending = CSettingsStore::getBool("group_ascending", true);
        mSortSpec.key            = CSettingsStore::getOr("sort_by", "name");
        mSortSpec.ascending      = CSettingsStore::getBool("sort_ascending", true);
        mSortSpec.folders        = CSettingsStore::getOr("folder_position", "first");

        mWatcher = new CFolderWatcher(this);
        connect(mWatcher, &CFolderWatcher::directoryChanged, this, &CFilePaneModel::refresh);

        loadStarredSet();
        updateLocationProperties();
    }

    CFilePaneModel::~CFilePaneModel() {
        mScanGeneration->fetch_add(1, std::memory_order_seq_cst);
        mDirSizeLane.cancel();
        mSelSizeLane.cancel();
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
            case ThumbableRole: return e.thumbable || CCustomIconStore::get(e.path).has_value();
            case ThumbIdRole: {
                if (const auto customImg = CCustomIconStore::get(e.path))
                    return QStringLiteral("%1-0").arg(hexEncodePath(*customImg));
                return e.thumbable ? QStringLiteral("%1-%2").arg(hexEncodePath(e.path)).arg(e.modified) : QString{};
            }
            case DetailRole: return QString::fromStdString(e.detail);
            case DisplayNameRole: return QString::fromStdString(e.displayName);
            case StarredRole: return mStarredPaths.contains(e.path);
            case ParentPathRole: return QString::fromStdString(std::filesystem::path(e.path).parent_path().string());
            case DateGroupRole: return QString::fromStdString(CDirectoryScanner::dateGroupLabel(e.modified, mDateCtx));
            case GroupLabelRole: return QString::fromStdString(CDirectoryScanner::groupLabel(e, mSortSpec.groupBy, mDateCtx));
            case CustomIconRole: {
                const auto icon = CCustomIconStore::spec(e.path);
                return icon ? QString::fromStdString(*icon) : QString{};
            }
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
    }

    bool CFilePaneModel::readOnly() const {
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
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::setGroup(const QString& key) {
        const std::string next = key.toStdString();
        if (mSortSpec.groupBy == next)
            return;
        mSortSpec.groupBy = next;
        CSettingsStore::set("group_by", next);
        emit group_byChanged();
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::toggleGroupOrder() {
        mSortSpec.groupAscending = !mSortSpec.groupAscending;
        CSettingsStore::setBool("group_ascending", mSortSpec.groupAscending);
        emit group_ascendingChanged();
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
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::setSort(const QString& key) {
        const std::string next = key.toStdString();
        if (mSortSpec.key == next)
            return;
        mSortSpec.key = next;
        CSettingsStore::set("sort_by", next);
        emit sort_byChanged();
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::toggleSortOrder() {
        mSortSpec.ascending = !mSortSpec.ascending;
        CSettingsStore::setBool("sort_ascending", mSortSpec.ascending);
        emit sort_ascendingChanged();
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
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::changeFolderPosition(const QString& pos) {
        const std::string next = pos.toStdString();
        if (mSortSpec.folders == next)
            return;
        mSortSpec.folders = next;
        CSettingsStore::set("folder_position", next);
        emit folder_positionChanged();
        rebuildVisibleRows(false);
    }

    void CFilePaneModel::setView(const QString& mode) {
        if (mViewMode == mode)
            return;
        mViewMode = mode;
        CSettingsStore::set("view_mode", mode.toStdString());
        emit view_modeChanged();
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
        if (paths.isEmpty()) {
            mSelSizeLane.cancel();
            mSelectionSizeText.clear();
            mSelectionSizeState.clear();
            emit selection_size_textChanged();
            emit selection_size_stateChanged();
            return;
        }
        std::vector<std::filesystem::path> fsPaths;
        fsPaths.reserve(static_cast<std::size_t>(paths.size()));
        for (const QString& p : paths)
            fsPaths.emplace_back(p.toStdString());

        QPointer<CFilePaneModel> self(this);
        mSelSizeLane.request(std::move(fsPaths), std::nullopt, [self](std::uint64_t gen, std::shared_ptr<std::atomic<std::uint64_t>> cur, SSizeOutcome out) {
            if (!self)
                return;
            QMetaObject::invokeMethod(
                self,
                [self, gen, cur = std::move(cur), out = std::move(out)]() {
                    if (!self || cur->load(std::memory_order_seq_cst) != gen)
                        return;
                    self->mSelectionSizeText  = QString::fromStdString(out.text);
                    self->mSelectionSizeState = QString::fromStdString(out.state);
                    emit self->selection_size_textChanged();
                    emit self->selection_size_stateChanged();
                },
                Qt::QueuedConnection);
        });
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

    QString CFilePaneModel::bookshelf_json() const {
        return QStringLiteral(R"({"shelves":[],"shelved":[]})");
    }

    QString CFilePaneModel::game_info_json() const {
        return QStringLiteral(R"({"is_game":false,"execs":[]})");
    }

    void CFilePaneModel::refresh_bookshelf_metadata() {
        ++mMetaRevision;
        emit meta_revisionChanged();
        emit bookshelf_changed();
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

    bool CFilePaneModel::is_game_location() const {
        return false;
    }

    bool CFilePaneModel::is_games_location() const {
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
        if (mExtraColumns.empty() || mVisibleRows.empty())
            return;
        std::vector<std::string> paths;
        paths.reserve(mVisibleRows.size());
        for (const auto& e : mVisibleRows)
            paths.push_back(e->path);
        const auto               cols = mExtraColumns;
        QPointer<CFilePaneModel> self(this);
        (void)QtConcurrent::run(QThreadPool::globalInstance(), [self, paths = std::move(paths), cols]() {
            auto batch = CFileInfoProvider::extractBatch(paths, cols);
            if (!self)
                return;
            QMetaObject::invokeMethod(
                self,
                [self, batch = std::move(batch)]() mutable {
                    if (!self)
                        return;
                    self->mEntryMeta = std::move(batch);
                    ++self->mMetaRevision;
                    emit self->meta_revisionChanged();
                },
                Qt::QueuedConnection);
        });
    }

    void CFilePaneModel::navigateTo(SPaneLocation next, bool recordHistory) {
        if (recordHistory && next != mLocation) {
            mBackHistory.push_back(mLocation);
            if (mBackHistory.size() > kMaxHistory)
                mBackHistory.erase(mBackHistory.begin());
            mForwardHistory.clear();
            emit can_go_backChanged();
            emit can_go_forwardChanged();
        }
        mLocation = std::move(next);
        if (mLocation.kind == ELocationKind::Dir) {
            CSettingsStore::recordVisit(mLocation.path.string());
            mWatcher->watch(mLocation.path);
        } else {
            mWatcher->unwatch();
        }
        updateLocationProperties();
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

        const SPaneLocation      loc        = mLocation;
        const bool               showHidden = mShowHidden;
        auto                     genPtr     = mScanGeneration;
        QPointer<CFilePaneModel> self(this);

        if (loc.kind == ELocationKind::Search) {
            if (!mSearching) {
                mSearching = true;
                emit searchingChanged();
            }
            (void)QtConcurrent::run(QThreadPool::globalInstance(), [self, loc, showHidden, gen, genPtr]() {
                auto                  cancelled = [&]() { return genPtr->load(std::memory_order_seq_cst) != gen; };
                std::vector<EntryPtr> collected;
                const SSearchQuery    q{loc.query, loc.path, showHidden, loc.searchContents, 1000};
                (void)CSearchService::run(q, cancelled, [&](std::vector<SFileEntry> batch) {
                    for (auto& e : batch)
                        collected.push_back(std::make_shared<const SFileEntry>(std::move(e)));
                });
                if (cancelled() || !self)
                    return;
                QMetaObject::invokeMethod(
                    self,
                    [self, gen, genPtr, collected = std::move(collected)]() mutable {
                        if (!self || genPtr->load(std::memory_order_seq_cst) != gen)
                            return;
                        self->mAllRows = std::move(collected);
                        self->mErrorText.clear();
                        self->mLoading   = false;
                        self->mSearching = false;
                        emit self->error_textChanged();
                        emit self->loadingChanged();
                        emit self->searchingChanged();
                        self->rebuildVisibleRows(true);
                        emit self->loaded();
                    },
                    Qt::QueuedConnection);
            });
            return;
        }

        if (mSearching) {
            mSearching = false;
            emit searchingChanged();
        }

        if (loc.kind == ELocationKind::Dir) {
            mDirSizeLane.request({loc.path}, loc.path, [self](std::uint64_t sizeGen, std::shared_ptr<std::atomic<std::uint64_t>> cur, SSizeOutcome out) {
                if (!self)
                    return;
                QMetaObject::invokeMethod(
                    self,
                    [self, sizeGen, cur = std::move(cur), out = std::move(out)]() {
                        if (!self || cur->load(std::memory_order_seq_cst) != sizeGen)
                            return;
                        self->mDirectorySizeText  = QString::fromStdString(out.text);
                        self->mDirectorySizeState = QString::fromStdString(out.state);
                        emit self->directory_size_textChanged();
                        emit self->directory_size_stateChanged();
                    },
                    Qt::QueuedConnection);
            });
        }

        (void)QtConcurrent::run(QThreadPool::globalInstance(), [self, loc, gen, genPtr, resetModel]() {
            auto                  cancelled = [&]() { return genPtr->load(std::memory_order_seq_cst) != gen; };
            std::vector<EntryPtr> shared;
            QString               errText;

            if (loc.kind == ELocationKind::Dir) {
                const auto res = CDirectoryScanner::scan(loc.path, cancelled);
                if (res.has_value()) {
                    shared.reserve(res->size());
                    for (const auto& e : *res)
                        shared.push_back(std::make_shared<const SFileEntry>(e));
                } else {
                    errText = res.error().toQString();
                }
            } else if (loc.kind == ELocationKind::Trash) {
                const auto items = CTrashService::list();
                shared.reserve(items.size());
                for (const auto& item : items) {
                    if (auto entry = entryFromPath(item.trashed, item.original.string()); entry.has_value()) {
                        entry->displayName = item.original.filename().string();
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
                    }
                }
            } else if (loc.kind == ELocationKind::Recent) {
                const auto items = CDesktopIntegration::recentFiles(200);
                shared.reserve(items.size());
                for (const auto& p : items) {
                    if (auto entry = entryFromPath(p, p.parent_path().string()); entry.has_value())
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
                }
            } else if (loc.kind == ELocationKind::Starred) {
                const auto items = CDesktopIntegration::starred();
                shared.reserve(items.size());
                for (const auto& p : items) {
                    if (auto entry = entryFromPath(p, p.parent_path().string()); entry.has_value())
                        shared.push_back(std::make_shared<const SFileEntry>(std::move(*entry)));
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
            }

            if (cancelled() || !self)
                return;

            QMetaObject::invokeMethod(
                self,
                [self, gen, genPtr, shared = std::move(shared), errText, resetModel]() mutable {
                    if (!self || genPtr->load(std::memory_order_seq_cst) != gen)
                        return;
                    self->mAllRows   = std::move(shared);
                    self->mErrorText = errText;
                    self->mLoading   = false;
                    emit self->error_textChanged();
                    emit self->loadingChanged();
                    self->rebuildVisibleRows(resetModel);
                    self->startMetadataExtraction();
                    emit self->loaded();
                },
                Qt::QueuedConnection);
        });
    }

    void CFilePaneModel::rebuildVisibleRows(bool forceReset) {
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
        CDirectoryScanner::sortShared(next, mSortSpec, mDateCtx);
        applyVisibleDiff(std::move(next), forceReset);
    }

    void CFilePaneModel::applyVisibleDiff(std::vector<EntryPtr> nextRows, bool forceReset) {
        const auto changes = forceReset ? std::vector<TListChange<EntryPtr>>{} : CDirectoryScanner::diffShared(mVisibleRows, nextRows);
        if (forceReset || changes.size() > kResetLimit) {
            beginResetModel();
            mVisibleRows = std::move(nextRows);
            endResetModel();
            emit item_countChanged();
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
    }

} // namespace loaf
