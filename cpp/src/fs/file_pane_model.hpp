#pragma once

#include "../core/gui_dispatcher.hpp"
#include "../desktop/mime_matcher.hpp"
#include "../desktop/portal_service.hpp"
#include "directory_scanner.hpp"
#include "folder_watcher.hpp"
#include "size_totals.hpp"

#include "qabstractitemmodel.h"
#include "qqmlintegration.h"
#include "qstring.h"
#include "qstringlist.h"
#include "qvariant.h"

class QTimer;

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace loaf {

    enum class ELocationKind {
        Dir,
        Trash,
        Recent,
        Starred,
        Search,
        Archive,
        Mtp,
    };

    struct SPaneLocation {
        ELocationKind                                     kind = ELocationKind::Dir;
        std::filesystem::path                             path;
        std::string                                       inner;
        std::string                                       query;
        bool                                              searchContents = false;

        [[nodiscard]] static std::optional<SPaneLocation> parse(std::string_view raw);
        [[nodiscard]] std::string                         toString() const;

        bool                                              operator==(const SPaneLocation&) const = default;
    };

    struct SArchiveListEntry {
        std::string   path;
        bool          isDir = false;
        std::uint64_t size  = 0;
        std::string   modified;
    };

    [[nodiscard]] bool                           fnmatchGlob(std::string_view pattern, std::string_view text);
    [[nodiscard]] std::vector<SFileEntry>        archiveChildren(const std::filesystem::path& archiveFile, std::string_view innerDir, std::span<const SArchiveListEntry> entries);
    [[nodiscard]] std::vector<SArchiveListEntry> withImpliedArchiveDirs(std::vector<SArchiveListEntry> entries);

    // Virtualized visual-row projection for grouped grid view. Owned by CFilePaneModel.
    class CGroupedRowsModel : public QAbstractListModel {
        Q_OBJECT
        Q_PROPERTY(int count READ rowCount NOTIFY layoutUpdated)
        Q_PROPERTY(int revision READ revision NOTIFY layoutUpdated)

      public:
        enum ERole : int {
            IsHeaderRole   = Qt::UserRole,
            TitleRole      = Qt::UserRole + 1,
            GroupIndexRole = Qt::UserRole + 2,
            StartIndexRole = Qt::UserRole + 3,
            CountRole      = Qt::UserRole + 4,
            YRole          = Qt::UserRole + 5,
            HeightRole     = Qt::UserRole + 6,
        };

        struct SVisualRow {
            bool    isHeader = false;
            QString title;
            int     groupIndex = 0;
            int     startIndex = 0;
            int     count      = 0;
            double  y          = 0.0;
            double  height     = 0.0;
        };

        struct SGroupSpan {
            QString title;
            int     start          = 0;
            int     count          = 0;
            int     firstVisualRow = 0;
            int     visualRowCount = 0;
            double  topY           = 0.0;
        };

        explicit CGroupedRowsModel(QObject* parent = nullptr);

        [[nodiscard]] int rowCount(const QModelIndex& parent = QModelIndex()) const override;
        [[nodiscard]] int revision() const {
            return mRevision;
        }
        [[nodiscard]] QVariant               data(const QModelIndex& index, int role = Qt::DisplayRole) const override;
        [[nodiscard]] QHash<int, QByteArray> roleNames() const override;

        void rebuild(const std::vector<EntryPtr>& visibleRows, const SSortSpec& sortSpec, const SDateGroupContext& dateCtx, int cols, double cellH, double sectionHeaderH);
        void clear();

        Q_INVOKABLE QVariantMap mapFile(int fileIndex) const;
        Q_INVOKABLE QVariantMap rowInfo(int visualRow) const;
        Q_INVOKABLE QList<int> visibleFileIndices(double contentY, double viewportH, double cellH) const;
        Q_INVOKABLE QList<int>   filesInRect(double x, double y, double w, double h, double cellW, double cellH) const;
        Q_INVOKABLE int          moveFile(int currentFile, int dx, int dy, int cols) const;
        [[nodiscard]] QList<int> rectFiles(int fromRow, int toRow, int cols) const;
        Q_INVOKABLE double       groupTop(int groupIndex) const;

      signals:
        void layoutUpdated();

      private:
        [[nodiscard]] int       groupIndexForFile(int fileIndex) const;

        std::vector<SVisualRow> mRows;
        std::vector<SGroupSpan> mGroups;
        int                     mCols     = 1;
        int                     mRevision = 0;
    };

    // Ownership: QML-parented when instantiated in FilePane / PickerWindow, or C++-parented in tests.
    class CFilePaneModel : public QAbstractListModel {
        Q_OBJECT

        // Snake-case QML API matching qml/FilePane.qml, qml/main.qml, qml/PickerWindow.qml.
        Q_PROPERTY(QString current_path READ currentPath NOTIFY current_pathChanged)
        Q_PROPERTY(QString current_dir_name READ currentDirName NOTIFY current_dir_nameChanged)
        Q_PROPERTY(QString location_kind READ locationKind NOTIFY location_kindChanged)
        Q_PROPERTY(QString breadcrumbs_json READ breadcrumbsJson NOTIFY breadcrumbs_jsonChanged)
        Q_PROPERTY(bool can_go_back READ canGoBack NOTIFY can_go_backChanged)
        Q_PROPERTY(bool can_go_forward READ canGoForward NOTIFY can_go_forwardChanged)
        Q_PROPERTY(bool show_hidden READ showHidden NOTIFY show_hiddenChanged)
        Q_PROPERTY(QString group_by READ groupBy NOTIFY group_byChanged)
        Q_PROPERTY(bool group_ascending READ groupAscending NOTIFY group_ascendingChanged)
        Q_PROPERTY(QString sort_by READ sortBy NOTIFY sort_byChanged)
        Q_PROPERTY(bool sort_ascending READ sortAscending NOTIFY sort_ascendingChanged)
        Q_PROPERTY(QString folder_position READ folderPosition NOTIFY folder_positionChanged)
        Q_PROPERTY(QString view_mode READ viewMode WRITE setViewModeTransient NOTIFY view_modeChanged)
        Q_PROPERTY(QString filter_text READ filterText NOTIFY filter_textChanged)
        Q_PROPERTY(int item_count READ itemCount NOTIFY item_countChanged)
        Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
        Q_PROPERTY(QString error_text READ errorText NOTIFY error_textChanged)
        Q_PROPERTY(bool read_only READ readOnly NOTIFY read_onlyChanged)
        Q_PROPERTY(QString directory_size_text READ directorySizeText NOTIFY directory_size_textChanged)
        Q_PROPERTY(QString directory_size_state READ directorySizeState NOTIFY directory_size_stateChanged)
        Q_PROPERTY(QString selection_size_text READ selectionSizeText NOTIFY selection_size_textChanged)
        Q_PROPERTY(QString selection_size_state READ selectionSizeState NOTIFY selection_size_stateChanged)
        Q_PROPERTY(bool is_searching_everywhere READ isSearchingEverywhere NOTIFY location_kindChanged)
        Q_PROPERTY(QString search_query READ searchQuery NOTIFY search_queryChanged)
        Q_PROPERTY(bool searching READ searching NOTIFY searchingChanged)
        Q_PROPERTY(int meta_revision READ metaRevision NOTIFY meta_revisionChanged)
        Q_PROPERTY(int selected_count READ selectedCount NOTIFY selection_changed)
        Q_PROPERTY(int selection_revision READ selectionRevision NOTIFY selection_changed)
        Q_PROPERTY(QObject* grouped_rows_model READ groupedRowsModel CONSTANT)

      public:
        enum ERole : int {
            NameRole        = Qt::UserRole,
            PathRole        = Qt::UserRole + 1,
            IsDirRole       = Qt::UserRole + 2,
            IsSymlinkRole   = Qt::UserRole + 3,
            IsHiddenRole    = Qt::UserRole + 4,
            SizeRole        = Qt::UserRole + 5,
            SizeStrRole     = Qt::UserRole + 6,
            ModifiedRole    = Qt::UserRole + 7,
            IconRole        = Qt::UserRole + 8,
            SystemIconRole  = Qt::UserRole + 9,
            CategoryRole    = Qt::UserRole + 10,
            ThumbableRole   = Qt::UserRole + 11,
            ThumbIdRole     = Qt::UserRole + 12,
            DetailRole      = Qt::UserRole + 13,
            DisplayNameRole = Qt::UserRole + 14,
            StarredRole     = Qt::UserRole + 15,
            ParentPathRole  = Qt::UserRole + 16,
            DateGroupRole   = Qt::UserRole + 17,
            GroupLabelRole  = Qt::UserRole + 18,
            CustomIconRole  = Qt::UserRole + 19,
            SelectedRole    = Qt::UserRole + 20,
        };

        explicit CFilePaneModel(QObject* parent = nullptr);
        ~CFilePaneModel() override;

        [[nodiscard]] int                    rowCount(const QModelIndex& parent = QModelIndex()) const override;
        [[nodiscard]] QVariant               data(const QModelIndex& index, int role = Qt::DisplayRole) const override;
        [[nodiscard]] QHash<int, QByteArray> roleNames() const override;

        [[nodiscard]] QString                currentPath() const {
            return mCurrentPath;
        }
        [[nodiscard]] QString currentDirName() const {
            return mCurrentDirName;
        }
        [[nodiscard]] QString locationKind() const;
        [[nodiscard]] QString breadcrumbsJson() const {
            return mBreadcrumbsJson;
        }
        [[nodiscard]] bool canGoBack() const {
            return !mBackHistory.empty();
        }
        [[nodiscard]] bool canGoForward() const {
            return !mForwardHistory.empty();
        }
        [[nodiscard]] bool showHidden() const {
            return mShowHidden;
        }
        [[nodiscard]] QString groupBy() const {
            return QString::fromStdString(mSortSpec.groupBy);
        }
        [[nodiscard]] bool groupAscending() const {
            return mSortSpec.groupAscending;
        }
        [[nodiscard]] QString sortBy() const {
            return QString::fromStdString(mSortSpec.key);
        }
        [[nodiscard]] bool sortAscending() const {
            return mSortSpec.ascending;
        }
        [[nodiscard]] QString folderPosition() const {
            return QString::fromStdString(mSortSpec.folders);
        }
        [[nodiscard]] QString viewMode() const {
            return mViewMode;
        }
        void                  setViewModeTransient(const QString& mode);
        [[nodiscard]] QString filterText() const {
            return mFilterText;
        }
        [[nodiscard]] int itemCount() const {
            return static_cast<int>(mVisibleRows.size());
        }
        [[nodiscard]] bool loading() const {
            return mLoading;
        }
        [[nodiscard]] QString errorText() const {
            return mErrorText;
        }
        [[nodiscard]] bool    readOnly() const;
        [[nodiscard]] QString directorySizeText() const {
            return mDirectorySizeText;
        }
        [[nodiscard]] QString directorySizeState() const {
            return mDirectorySizeState;
        }
        [[nodiscard]] QString selectionSizeText() const {
            return mSelectionSizeText;
        }
        [[nodiscard]] QString selectionSizeState() const {
            return mSelectionSizeState;
        }
        [[nodiscard]] bool isSearchingEverywhere() const {
            return mLocation.kind == ELocationKind::Search;
        }
        [[nodiscard]] QString searchQuery() const {
            return mSearchQuery;
        }
        [[nodiscard]] bool searching() const {
            return mSearching;
        }
        [[nodiscard]] int metaRevision() const {
            return mMetaRevision;
        }
        [[nodiscard]] int selectedCount() const {
            return static_cast<int>(mSelectedPaths.size());
        }
        [[nodiscard]] int selectionRevision() const {
            return mSelectionRevision;
        }
        [[nodiscard]] QObject* groupedRowsModel() const {
            return mGroupedRowsModel;
        }

        // C++ camelCase API (kept for tests and internal C++ callers)
        Q_INVOKABLE void        setPath(const QString& path);
        Q_INVOKABLE void        navigateUp();
        Q_INVOKABLE void        goBack();
        Q_INVOKABLE void        goForward();
        Q_INVOKABLE void        refresh();
        Q_INVOKABLE void        setFilter(const QString& text);
        Q_INVOKABLE void        toggleShowHidden();
        Q_INVOKABLE void        setGroup(const QString& key);
        Q_INVOKABLE void        toggleGroupOrder();
        Q_INVOKABLE void        setSort(const QString& key);
        Q_INVOKABLE void        toggleSortOrder();
        Q_INVOKABLE void        changeFolderPosition(const QString& pos);
        Q_INVOKABLE void        setView(const QString& mode);
        Q_INVOKABLE void        toggleViewMode();
        Q_INVOKABLE QString     pathAt(int row) const;
        Q_INVOKABLE int         rowOf(const QString& path) const;
        Q_INVOKABLE QStringList pathsForRows(const QList<int>& rows) const;
        Q_INVOKABLE QString     getState() const;
        Q_INVOKABLE void        restoreState(const QString& json);
        Q_INVOKABLE void        setSelectedSizePaths(const QStringList& paths);

        // QML snake_case invokables
        Q_INVOKABLE void set_path(const QString& path) {
            setPath(path);
        }
        Q_INVOKABLE void navigate_up() {
            navigateUp();
        }
        Q_INVOKABLE void go_back() {
            goBack();
        }
        Q_INVOKABLE void go_forward() {
            goForward();
        }
        Q_INVOKABLE void refresh_with_reset();
        Q_INVOKABLE void set_filter(const QString& text) {
            setFilter(text);
        }
        Q_INVOKABLE void toggle_show_hidden() {
            toggleShowHidden();
        }
        Q_INVOKABLE void set_group(const QString& key, bool ascending);
        Q_INVOKABLE void set_sort(const QString& key, bool ascending);
        Q_INVOKABLE void change_folder_position(const QString& pos) {
            changeFolderPosition(pos);
        }
        Q_INVOKABLE void set_view(const QString& mode) {
            setView(mode);
        }
        Q_INVOKABLE void    open_trash();
        Q_INVOKABLE void    open_recent();
        Q_INVOKABLE void    open_starred();
        Q_INVOKABLE void    search(const QString& query, const QString& scope, bool contents);
        Q_INVOKABLE void    clear_search();
        Q_INVOKABLE QString path_at(int row) const {
            return pathAt(row);
        }
        Q_INVOKABLE int row_of(const QString& path) const {
            return rowOf(path);
        }
        Q_INVOKABLE QString      paths_in_range(int a, int b) const;
        Q_INVOKABLE QString      rows_matching(const QString& pattern) const;
        Q_INVOKABLE QString      filter_existing(const QString& pathsJson) const;
        Q_INVOKABLE QString      item_json(int row) const;
        Q_INVOKABLE QString      items_json_slice(int start, int count) const;
        Q_INVOKABLE QVariantMap  item_variant(int row) const;
        Q_INVOKABLE QVariantList items_slice(int start, int count) const;
        Q_INVOKABLE QList<int>   rows_matching_list(const QString& pattern) const;
        Q_INVOKABLE QString      groups_json() const;
        Q_INVOKABLE void         apply_view_prefs(const QString& viewMode, const QString& sortBy, bool sortAscending, const QString& groupBy, bool groupAscending,
                                                  const QString& folderPosition, bool showHidden, bool persist);
        Q_INVOKABLE void         set_grouped_layout_metrics(int cols, double cellHeight, double sectionHeaderHeight);
        Q_INVOKABLE void         update_grouped_layout(int cols, double cellH, double sectionHeaderH);
        Q_INVOKABLE void         clear_entries();
        Q_INVOKABLE bool         is_selected(const QString& path) const;
        Q_INVOKABLE QStringList  selected_paths() const;
        Q_INVOKABLE QVariantList selected_items() const;
        Q_INVOKABLE void         clear_selection();
        Q_INVOKABLE void         select_single(const QString& path);
        Q_INVOKABLE void         toggle_selection(const QString& path);
        Q_INVOKABLE void         select_paths(const QStringList& paths);
        Q_INVOKABLE void         select_all();
        Q_INVOKABLE void         invert_selection();
        Q_INVOKABLE void         select_pattern(const QString& pattern);
        Q_INVOKABLE void         select_range(int a, int b);
        Q_INVOKABLE void         select_grid_rect(int fromRow, int toRow, int cols, bool grouped);
        Q_INVOKABLE void         trim_selection();
        Q_INVOKABLE void         begin_band_selection(bool additive);
        Q_INVOKABLE void         update_band_rows(const QList<int>& hitRows);
        Q_INVOKABLE void         end_band_selection();
        Q_INVOKABLE QString      get_state() const {
            return getState();
        }
        Q_INVOKABLE void restore_state(const QString& json) {
            restoreState(json);
        }
        Q_INVOKABLE void    set_selected_size_paths(const QString& pathsJson);
        Q_INVOKABLE void    reload_starred();
        Q_INVOKABLE QString all_columns_json() const;
        Q_INVOKABLE void    set_extra_columns(const QString& columnsJson);
        Q_INVOKABLE QString entry_meta(const QString& path, const QString& key) const;
        Q_INVOKABLE void    set_picker_rules(const QString& filterJson, bool directoriesOnly);
        Q_INVOKABLE bool    is_remote_location() const;

        // Exposed for unit testing incremental model diffs directly.
        void applyRowsForTesting(std::vector<EntryPtr> nextRows);

      signals:
        void current_pathChanged();
        void current_dir_nameChanged();
        void location_kindChanged();
        void breadcrumbs_jsonChanged();
        void can_go_backChanged();
        void can_go_forwardChanged();
        void show_hiddenChanged();
        void group_byChanged();
        void group_ascendingChanged();
        void sort_byChanged();
        void sort_ascendingChanged();
        void folder_positionChanged();
        void view_modeChanged();
        void filter_textChanged();
        void item_countChanged();
        void loadingChanged();
        void error_textChanged();
        void read_onlyChanged();
        void directory_size_textChanged();
        void directory_size_stateChanged();
        void selection_size_textChanged();
        void selection_size_stateChanged();
        void search_queryChanged();
        void searchingChanged();
        void meta_revisionChanged();
        void selection_changed();
        void loaded();

      private:
        void                                                                          navigateTo(SPaneLocation next, bool recordHistory);
        void                                                                          updateLocationProperties();
        void                                                                          startScan(bool resetModel);
        void                                                                          rebuildVisibleRows(bool forceReset, bool preSorted = false);
        void                                                                          applyVisibleDiff(std::vector<EntryPtr> nextRows, bool forceReset);
        void                                                                          syncGroupedRowsModel();
        void                                                                          loadStarredSet();
        void                                                                          startMetadataExtraction();
        void                                                                          notifySelectionChanged();
        void                                                                          updateSelectionSize();
        void                                                                          updateDirectorySizeSummary();
        void                                                                          scheduleHeapTrim();
        void                                                                          releaseRowsIfLarge(std::size_t previousCount);

        SPaneLocation                                                                 mLocation;
        std::optional<SPaneLocation>                                                  mSearchPreviousLocation;
        std::vector<SPaneLocation>                                                    mBackHistory;
        std::vector<SPaneLocation>                                                    mForwardHistory;
        QString                                                                       mCurrentPath;
        QString                                                                       mCurrentDirName;
        QString                                                                       mBreadcrumbsJson;
        bool                                                                          mShowHidden = false;
        SSortSpec                                                                     mSortSpec;
        QString                                                                       mViewMode = QStringLiteral("grid");
        QString                                                                       mFilterText;
        std::string                                                                   mFilterLower;
        bool                                                                          mLoading = false;
        QString                                                                       mErrorText;
        QString                                                                       mDirectorySizeText;
        QString                                                                       mDirectorySizeState;
        QString                                                                       mSelectionSizeText;
        QString                                                                       mSelectionSizeState;
        QString                                                                       mSearchQuery;
        bool                                                                          mSearching      = false;
        int                                                                           mMetaRevision   = 0;
        bool                                                                          mDirsOnlyPicker = false;
        std::optional<portal::SFilter>                                                mPickerFilter;
        std::optional<CMimeFilterMatcher>                                             mPickerMimeMatcher;

        std::vector<EntryPtr>                                                         mAllRows;
        std::vector<EntryPtr>                                                         mVisibleRows;
        std::unordered_set<std::string>                                               mSelectedPaths;
        std::unordered_set<std::string>                                               mBandBasePaths;
        int                                                                           mSelectionRevision = 0;
        std::unordered_set<std::string>                                               mStarredPaths;
        std::vector<std::string>                                                      mExtraColumns;
        std::unordered_map<std::string, std::unordered_map<std::string, std::string>> mEntryMeta;
        SDateGroupContext                                                             mDateCtx;
        std::shared_ptr<std::atomic<std::uint64_t>>                                   mScanGeneration;
        std::shared_ptr<std::atomic<std::uint64_t>>                                   mMetaGeneration;
        CGroupedRowsModel*                                                            mGroupedRowsModel           = nullptr;
        int                                                                           mGroupedCols                = 0;
        double                                                                        mGroupedCellHeight          = 0.0;
        double                                                                        mGroupedSectionHeaderHeight = 0.0;
        bool                                                                          mNavigating                 = false;
        CFolderWatcher*                                                               mWatcher                    = nullptr;
        QTimer*                                                                       mHeapTrimTimer              = nullptr;
        CSizeLane                                                                     mDirSizeLane;
        CSizeLane                                                                     mSelSizeLane;
        CGuiDispatcher                                                                mDispatcher;
    };

} // namespace loaf
