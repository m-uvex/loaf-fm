import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf
import "components"

ApplicationWindow {
    id: window
    width: 1080
    height: 720
    minimumWidth: 640
    minimumHeight: 420
    background: null
    title: (nativeBridge.isAdmin ? qsTr("[Administrator] ") : "") + "Loaf - " + (activeView === "settings"
        ? qsTr("Settings")
        : activeView === "pc" ? (core.pc_name || core.hostname || qsTr("This PC"))
        : activeView === "device" ? deviceTitle
        : activeView === "file" ? currentFileTitle()
        : (engine.is_searching_everywhere ? qsTr("Search") : engine.current_dir_name))
    color: theme.windowBackground
    font.family: theme.defaultFontFamily

    // Portal activation (--portal) starts without a main window; it shows
    // up when a normal open request arrives.
    readonly property bool portalOnly: nativeBridge.portalOnly
    visible: !portalOnly

    // Mirror the whole layout for right-to-left languages.
    LayoutMirroring.enabled: Qt.application.layoutDirection === Qt.RightToLeft
    LayoutMirroring.childrenInherit: true
    property string activeView: "files" // "files", "settings", "pc", "device", "file"
    // Settings and This PC are created the first time they're shown.
    property bool settingsOpened: false
    property bool pcOpened: false
    readonly property var pcView: pcLoader.item
    property bool deviceOpened: false
    // Sidebar entry of the phone on the device page, kept after it goes away
    // so the page can still say which one it was.
    property var pageDevice: ({})
    readonly property string deviceTitle: theme.resolveRustMessage(pageDevice.name || "") || qsTr("Device")
    property int settingsTab: 0
    property bool isEditingPath: false
    property bool keyboardNavActive: false
    property bool splitView: false
    readonly property bool showHidden: activePane ? activePane.engine.show_hidden : false

    function toggleShowHidden() {
        viewPrefs.setHidden(!pane0.engine.show_hidden);
    }

    // View preferences resolve by scope: a folder with its own entry uses it,
    // otherwise it inherits the nearest ancestor's entry, falling back to the
    // shared universal set at the filesystem root. Entry modes are "dir"
    // (own set), "universal" (pinned to the universal set) and "parent"
    // (keep climbing, the default). The scope pill at the top of the View
    // menu picks the active folder's mode. Exposed as a property so other
    // components (FilePane, settings tabs) can reach the manager; ids alone
    // are file-scoped.
    readonly property alias viewPrefs: viewPrefsManager

    QtObject {
        id: viewPrefsManager

        readonly property string universalKey: "viewPrefsUniversal"
        readonly property string dirsKey: "viewPrefsDirs"
        readonly property int maxDirs: 500

        property var universal: null
        property var dirs: ({})
        // Effective mode for the active folder: "dir" (own set), "universal"
        // (universal pin) or "parent" (inheriting from an ancestor).
        property string mode: "parent"

        function load() {
            var u = theme.readSetting(universalKey);
            universal = (u && u.length > 0) ? JSON.parse(u) : null;
            if (!universal) {
                universal = liveSnapshot(pane0.engine);
                saveUniversal();
            }
            var d = theme.readSetting(dirsKey);
            dirs = (d && d.length > 0) ? JSON.parse(d) : {};
            refreshMode();
        }

        function liveSnapshot(eng) {
            return {
                view: eng.view_mode, zoom: theme.zoomIndex,
                sort: eng.sort_by, sortAsc: eng.sort_ascending,
                group: eng.group_by, groupAsc: eng.group_ascending,
                folders: eng.folder_position, hidden: eng.show_hidden
            };
        }

        function parentPath(p) {
            if (!p || p.length <= 1)
                return "";
            var i = p.lastIndexOf("/");
            return i <= 0 ? "/" : p.substring(0, i);
        }

        // Nearest entry at path or above it, climbing through "parent"
        // entries and absent folders. Null means nothing pinned anywhere
        // up to the root, i.e. the universal set applies.
        function resolveEntry(path) {
            var cur = path;
            while (cur && cur.length > 0) {
                var e = dirs[cur];
                if (e && e.mode !== "parent")
                    return e;
                if (cur === "/")
                    return null;
                cur = parentPath(cur);
            }
            return null;
        }

        function scopeFor(path, eng) {
            if (eng && eng.location_kind !== "dir")
                return universal;
            var e = resolveEntry(path);
            return (e && e.mode === "dir") ? e.prefs : universal;
        }

        function applyTo(eng, p, withZoom) {
            if (!eng || !p)
                return;
            if (eng.view_mode !== p.view) {
                if (p.transient)
                    eng.view_mode = p.view;
                else
                    eng.set_view(p.view);
            }
            if (eng.sort_by !== p.sort || eng.sort_ascending !== p.sortAsc)
                eng.set_sort(p.sort, p.sortAsc);
            if (eng.group_by !== p.group || eng.group_ascending !== p.groupAsc)
                eng.set_group(p.group, p.groupAsc);
            if (eng.folder_position !== p.folders)
                eng.change_folder_position(p.folders);
            if (withZoom && theme.zoomIndex !== p.zoom)
                theme.zoomIndex = p.zoom;
            if (eng.show_hidden !== p.hidden)
                eng.toggle_show_hidden();
        }

        function syncPane(eng) {
            if (!eng)
                return;
            var p = scopeFor(eng.current_path, eng);
            if (!p) return;
            if (p.view === "bookshelf" && !eng.offers_bookshelf()) {
                // Inherited from a games folder, or saved before the view was limited to them.
                var other = universal && universal.view !== "bookshelf" ? universal.view : "grid";
                p = Object.assign({}, p, { view: other, transient: true });
            } else if (!dirs[eng.current_path] && eng.is_home_games()) {
                p = Object.assign({}, p, { view: "bookshelf", transient: true });
            }
            applyTo(eng, p, eng === window.engine);
            if (eng === window.engine)
                refreshMode();
        }

        function syncAll() {
            syncPane(pane0.engine);
            if (pane1Loader.item)
                syncPane(pane1Loader.item.engine);
            refreshMode();
        }

        // Mode of the active folder's own pin, for the pill display.
        // Inherited scopes stay invisible; resolution lives in resolveEntry.
        function refreshMode() {
            var eng = window.engine;
            var e = eng && eng.location_kind === "dir" ? dirs[eng.current_path] : null;
            mode = e ? e.mode : ((eng && eng.location_kind === "dir") ? "parent" : "universal");
        }

        function saveUniversal() {
            theme.writeSetting(universalKey, JSON.stringify(universal));
        }

        function saveDirs() {
            var keys = Object.keys(dirs);
            if (keys.length > maxDirs) {
                for (var i = 0; i < keys.length - maxDirs; ++i)
                    delete dirs[keys[i]];
            }
            theme.writeSetting(dirsKey, JSON.stringify(dirs));
        }

        function set(key, value) {
            var eng = window.engine;
            if (!eng)
                return;
            var shelf = key === "view" && value === "bookshelf";
            if (shelf && !eng.offers_bookshelf())
                return;
            var path = eng.current_path;
            // Route by this folder's own entry, not the effective mode: an
            // inherited dir scope belongs to an ancestor.
            var selfEntry = eng.location_kind === "dir" ? dirs[path] : null;
            if (selfEntry && selfEntry.mode === "dir") {
                selfEntry.prefs[key] = value;
                saveDirs();
            } else if (selfEntry && selfEntry.mode === "universal" && !shelf) {
                universal[key] = value;
                saveUniversal();
            } else if (eng.location_kind === "dir") {
                // Inheriting (or pinned to parent): editing pins an own set
                // on this folder instead of mutating an ancestor's entry.
                var prefs = liveSnapshot(eng);
                prefs[key] = value;
                dirs[path] = { mode: "dir", prefs: prefs };
                saveDirs();
            } else {
                universal[key] = value;
                saveUniversal();
            }
            syncAll();
        }

        // Switch the active folder between the three modes: "dir" keeps its
        // own set, "universal" pins the shared set, "parent" resumes
        // inheriting from the nearest ancestor with a pin. The folder's
        // stored set is kept through every switch, so flipping back to This
        // folder restores it.
        function setMode(m) {
            var eng = window.engine;
            if (!eng || eng.location_kind !== "dir")
                return;
            var path = eng.current_path;
            var e = dirs[path];
            if (e) {
                e.mode = m;
            } else {
                dirs[path] = { mode: m, prefs: liveSnapshot(eng) };
            }
            saveDirs();
            syncAll();
        }

        function setView(v) { set("view", v); }
        function setZoom(i) { set("zoom", Math.max(0, Math.min(theme.zoomLevels.length - 1, Math.round(i)))); }
        function zoom(dir) { setZoom(theme.zoomIndex + dir); }
        function toggleView() {
            var cur = window.engine.view_mode;
            var next = cur === "grid" ? "list"
                : (cur === "list" && window.engine.offers_bookshelf() ? "bookshelf" : "grid");
            set("view", next);
        }
        function setHidden(v) { set("hidden", v); }

        function sortBy(key, defaultAsc) {
            var eng = window.engine;
            var asc = (eng.sort_by === key) ? !eng.sort_ascending : defaultAsc;
            set("sort", key);
            set("sortAsc", asc);
        }
    }
    property var activePane: pane0
    // The engine (model) of the pane the user is working in.
    readonly property var engine: activePane ? activePane.engine : pane0.engine
    // What typing in the search box does: "filter" this folder, search it and
    // its subfolders ("folder"), or search all of "home".
    property string searchScope: "filter"

    // Advanced search criteria. Values are kept as strings so the fields in
    // the search menu can bind to them directly; they are converted to bytes
    // and Unix seconds before being handed to the Rust search worker.
    property string searchType: "any" // any | files | folders
    property string searchMinSize: ""
    property string searchMaxSize: ""
    property string searchAfter: ""
    property string searchBefore: ""
    property bool searchCaseSensitive: false
    property bool searchRegex: false

    function parseSizeText(value) {
        var t = String(value || "").trim().toLowerCase();
        if (!t.length) return null;
        var m = /^([0-9]+(?:\.[0-9]+)?)\s*([kmgtp]?)b?$/.exec(t);
        if (!m) return null;
        var mult = { "": 1, "k": 1024, "m": 1048576, "g": 1073741824, "t": 1099511627776, "p": 1125899906842624 };
        return Math.round(parseFloat(m[1]) * mult[m[2]]);
    }
    function parseDateValue(value) {
        var t = String(value || "").trim();
        if (!t.length) return null;
        var ms = Date.parse(t);
        return isNaN(ms) ? null : Math.floor(ms / 1000);
    }
    function hasAdvancedCriteria() {
        return searchType !== "any" || parseSizeText(searchMinSize) !== null
            || parseSizeText(searchMaxSize) !== null || parseDateValue(searchAfter) !== null
            || parseDateValue(searchBefore) !== null || searchCaseSensitive || searchRegex;
    }
    function searchCriteriaJson() {
        return JSON.stringify({
            kind: searchType,
            min_size: parseSizeText(searchMinSize),
            max_size: parseSizeText(searchMaxSize),
            modified_after: parseDateValue(searchAfter),
            modified_before: parseDateValue(searchBefore),
            case_sensitive: searchCaseSensitive,
            regex: searchRegex
        });
    }
    // Whether the search box is changing what the active pane shows.
    readonly property bool searchActive: activeView === "files"
        && (engine.is_searching_everywhere || engine.filter_text.length > 0)
    // Only a real folder has subfolders to walk; other lists are filtered.
    readonly property bool canSearchSubfolders: engine.location_kind === "dir" || engine.location_kind === "search"

    // Shows the search box's text and criteria in the active pane.
    function applySearch() {
        searchDebounce.stop();
        var text = searchInput.text;
        var narrowed = hasAdvancedCriteria();
        var walk = searchScope === "home"
            || ((searchScope === "folder" || narrowed) && canSearchSubfolders);
        if (walk && (text.trim().length > 0 || narrowed)) {
            engine.search_advanced(text, searchScope === "home" ? "home" : "folder",
                theme.searchContents, searchCriteriaJson());
            return;
        }
        // Still in the search box, just with nothing to search for.
        emptyingSearch = true;
        if (engine.is_searching_everywhere)
            engine.clear_search();
        engine.set_filter(text);
        emptyingSearch = false;
    }
    property bool emptyingSearch: false
    readonly property bool searchMenuOpen: lazyVisible(searchSettingsMenuLoader)
    function searchTyped() {
        if (activeView === "settings" || activeView === "file")
            return;
        if (activeView === "pc" || activeView === "device") {
            // These pages have no files of their own to filter.
            var typed = searchInput.text;
            showFiles();
            searchScope = "home";
            searchInput.text = typed;
        }
        if (engine.is_searching_everywhere || searchScope !== "filter")
            searchDebounce.restart();
        else
            applySearch();
    }
    function criteriaChanged() {
        if (activeView === "files" && (searchActive || hasAdvancedCriteria()))
            applySearch();
    }
    function setSearchScope(scope) {
        searchScope = scope;
        if (scope !== "home")
            theme.searchSubfolders = scope === "folder";
        if (searchInput.text.trim().length > 0 || searchActive)
            applySearch();
        // The search menu keeps the focus while it is open.
        if (!searchMenuOpen)
            searchInput.forceActiveFocus();
    }
    // The same words in more places, for this search only.
    function searchFurther(scope) {
        searchScope = scope;
        applySearch();
        searchInput.forceActiveFocus();
    }
    function focusSearch() {
        searchInput.forceActiveFocus();
        searchInput.selectAll();
    }
    function resetSearch() {
        searchDebounce.stop();
        searchScope = theme.searchSubfolders ? "folder" : "filter";
        loadCriteria({});
    }
    // Back to the plain folder, with a result found in it still selected.
    function leaveSearch() {
        var pane = activePane;
        var keep = pane.selectedPaths();
        if (engine.is_searching_everywhere)
            engine.clear_search();
        else
            engine.set_filter("");
        searchInput.text = "";
        resetSearch();
        var folder = engine.current_path;
        keep = keep.filter(function(p) { return p.substring(0, p.lastIndexOf("/")) === (folder === "/" ? "" : folder); });
        if (keep.length > 0)
            pane.pendingSelect = keep;
    }
    // The set shortcut plus its fixed extras. Qt runs neither of two equal
    // sequences, so none may be listed twice.
    function keysFor(id, extra) {
        var key = theme.shortcutFor(id);
        return [key].concat(extra.filter(function(k) { return k !== key; }));
    }
    function goBack() {
        if (isAuxView)
            showFiles();
        else if (searchActive)
            leaveSearch();
        else
            engine.go_back();
    }
    function loadCriteria(c) {
        function day(secs) { return secs ? new Date(secs * 1000).toISOString().slice(0, 10) : ""; }
        searchType = c.kind || "any";
        searchMinSize = c.min_size ? String(c.min_size) : "";
        searchMaxSize = c.max_size ? String(c.max_size) : "";
        searchAfter = day(c.modified_after);
        searchBefore = day(c.modified_before);
        searchCaseSensitive = !!c.case_sensitive;
        searchRegex = !!c.regex;
    }
    function savedSearches() {
        try {
            var v = JSON.parse(core.get_setting("savedSearches") || "[]");
            return Array.isArray(v) ? v : [];
        } catch (e) {
            return [];
        }
    }
    function saveSearch(name) {
        var n = String(name || "").trim();
        var q = searchInput.text.trim();
        if (!n.length || !q.length) return false;
        var list = savedSearches();
        list.push({ id: String(Date.now()), name: n, text: q, scope: window.searchScope,
            contents: theme.searchContents, criteria: searchCriteriaJson() });
        core.set_setting("savedSearches", JSON.stringify(list));
        return true;
    }
    function savedSearchRows() {
        var rows = [];
        savedSearches().forEach(function(s) {
            rows.push({ text: s.name || s.text, icon: "magnifying-glass", action: function() { applySavedSearch(s.id); } });
            rows.push({ text: qsTr("Delete") + ": " + (s.name || s.text), icon: "trash",
                action: function() {
                    var rest = savedSearches().filter(function(x) { return x.id !== s.id; });
                    core.set_setting("savedSearches", JSON.stringify(rest));
                    toast("info", qsTr("Saved search removed"));
                } });
        });
        if (rows.length === 0)
            rows.push({ text: qsTr("No saved searches yet"), enabled: false });
        return rows;
    }
    function applySavedSearch(id) {
        var list = savedSearches();
        for (var i = 0; i < list.length; ++i) {
            var s = list[i];
            if (s.id !== id) continue;
            var c = {};
            try { c = JSON.parse(s.criteria || "{}") || {}; } catch (e) { c = {}; }
            window.searchScope = s.scope || "folder";
            loadCriteria(c);
            searchInput.text = s.text;
            applySearch();
            return true;
        }
        return false;
    }

    // Tabs: [{ states: [json, json], split: bool, active: 0|1, title }]
    property var tabs: [{ states: ["", ""], split: false, active: 0, title: "" }]
    property int currentTab: 0
    property bool movingTab: false

    // Async drive mount auto-open tracking
    property var mtpClipboardPaths: []
    property bool mtpClipboardCut: false
    property string pendingMountDevice: ""
    property bool pendingMountInNewTab: false
    property string pendingMountView: ""

    function cancelDriveOpen() {
        pendingMountDevice = "";
        pendingMountInNewTab = false;
        pendingMountView = "";
    }

    // Settings is rebuilt on demand (its tab is kept in settingsTab), so drop
    // the whole view once it has been hidden for a while.
    Timer {
        id: settingsUnloadTimer
        interval: 60000
        onTriggered: if (window.activeView !== "settings") window.settingsOpened = false
    }

    onActiveViewChanged: {
        searchInput.text = "";
        if (activeView === "settings") { settingsUnloadTimer.stop(); settingsOpened = true; }
        else if (settingsOpened) settingsUnloadTimer.restart();
        if (activeView === "pc") pcOpened = true;
        else if (activeView === "device") deviceOpened = true;
        else if (activeView === "files") searchRow.syncSearchBox();
        if (pendingMountDevice.length > 0 && activeView !== pendingMountView)
            cancelDriveOpen();
    }

    onCurrentTabChanged: { searchDebounce.stop(); if (!movingTab) cancelDriveOpen(); }
    onActivePaneChanged: { viewPrefs.refreshMode(); if (window.engine) viewPrefs.syncPane(window.engine); cancelDriveOpen(); }

    Connections {
        target: window.engine
        function onCurrent_pathChanged() { window.cancelDriveOpen(); }
        function onLocation_kindChanged() { window.cancelDriveOpen(); }
    }

    function openDrive(d, inNewTab) {
        if (!d || !d.device)
            return;
        if (d.provider === "mtp") {
            window.cancelDriveOpen();
            if (inNewTab) window.newTab(d.device);
            else {
                window.showFiles();
                searchInput.text = "";
                engine.set_path(d.device);
            }
            return;
        }
        if (d.is_mounted && d.mount_point) {
            window.cancelDriveOpen();
            if (inNewTab) {
                window.newTab(d.mount_point);
                return;
            }
            window.showFiles();
            searchInput.text = "";
            engine.set_path(d.mount_point);
            return;
        }
        if (core.busy)
            return;
        if (window.pendingMountDevice.length > 0)
            return;

        window.pendingMountDevice = d.device || "";
        window.pendingMountInNewTab = !!inNewTab;
        window.pendingMountView = window.activeView;
        window.mountDrive(d);
    }

    function mountDrive(d) {
        if (!d)
            return;
        if (d.provider === "mtp") {
            window.openDrive(d, false);
            return;
        }
        if (core.busy)
            return;
        if (d.is_locked)
            core.unlock_drive(d.device, "", false);
        else
            core.mount_drive(d.device);
    }

    function unmountDrive(d) {
        if (!d)
            return;
        if (core.busy)
            return;
        core.unmount_drive(d.device);
    }

    // Paths currently cut to the clipboard (dimmed in the views).
    property var cutSet: ({})

    property var quickLooks: []
    property real quickLookZCounter: 0
    readonly property var quickLook: quickLooks.length > 0 ? quickLooks[quickLooks.length - 1] : null
    readonly property var propsDialog: propsDialogLoader.item
    readonly property var batchRename: batchRenameLoader.item
    readonly property var conflictDialog: conflictDialogLoader.item
    readonly property var inputModal: inputModalLoader.item
    readonly property var passwordModal: passwordModalLoader.item
    readonly property var confirmDialog: confirmDialogLoader.item
    readonly property var rmbDropMenu: rmbDropMenuLoader.item
    readonly property var viewMenu: viewMenuLoader.item

    function openQuickLook(path, anchor) {
        if (theme.quickLookMode === "fixed") {
            var existing = quickLook;
            if (existing) {
                var keep = [existing];
                for (var i = 0; i < quickLooks.length; ++i) {
                    if (quickLooks[i] !== existing) {
                        quickLooks[i].close();
                    }
                }
                quickLooks = keep;
                window.activateQuickLook(existing);
                existing.showFor(path, anchor ? anchor.x : -1, anchor ? anchor.y : -1, anchor ? anchor.w : 0, anchor ? anchor.h : 0, 0);
                return;
            }
        }
        var preview = quickLookComponent.createObject(window.contentItem);
        if (!preview) {
            console.error("Could not create Quick Look preview");
            return;
        }
        var previews = quickLooks.slice();
        previews.push(preview);
        quickLooks = previews;
        window.activateQuickLook(preview);
        preview.showFor(path, anchor ? anchor.x : -1, anchor ? anchor.y : -1, anchor ? anchor.w : 0, anchor ? anchor.h : 0, previews.length - 1);
    }
    function activateQuickLook(preview) {
        var previews = quickLooks.slice();
        var index = previews.indexOf(preview);
        if (index < 0)
            return;
        previews.splice(index, 1);
        previews.push(preview);
        quickLooks = previews;
        quickLookZCounter += 1;
        preview.z = quickLookZCounter;
    }
    function removeQuickLook(preview) {
        var previews = quickLooks.slice();
        var index = previews.indexOf(preview);
        if (index < 0)
            return;
        previews.splice(index, 1);
        quickLooks = previews;
        if (previews.length === 0)
            quickLookZCounter = 0;
        preview.destroy();
    }
    function cloneQuickLook() {
        if (theme.quickLookMode === "fixed")
            return;
        if (quickLook && quickLook.visible)
            window.openQuickLook(quickLook.sourcePath, window.currentPreviewAnchor());
    }
    function closeQuickLook() {
        if (quickLook && quickLook.visible)
            quickLook.close();
    }
    // Opens a lazily loaded dialog or menu: creates it on first use, then calls fn(args).
    function openLazy(loader, fn, args) {
        loader.active = true;
        var it = loader.item;
        if (it) it[fn].apply(it, args);
    }
    function lazyVisible(loader) { return !!(loader.item && loader.item.visible); }
    function askConfirm(t, msg, action, fn) { openLazy(confirmDialogLoader, "ask", [t, msg, action, fn]); }
    function openPassword(req) { openLazy(passwordModalLoader, "openFor", [req]); }
    function openContextMenu(items, mx, my) {
        contextMenuLoader.active = true;
        var m = contextMenuLoader.item;
        if (!m) return;
        m.model = items;
        m.openAt(mx, my);
    }
    function closeContextMenu() {
        if (contextMenuLoader.item)
            contextMenuLoader.item.close();
    }
    function showRmbDropMenu(px, py, paths, dest, supported) {
        openLazy(rmbDropMenuLoader, "showAt", [px, py, paths, dest, supported]);
    }
    function openPropsDialog(paths, initialAnalysis) {
        propsDialogLoader.active = true;
        propsDialogLoader.item.showFor(paths, !!initialAnalysis);
    }
    function openBatchRename(items) { batchRenameLoader.active = true; batchRenameLoader.item.showFor(items); }
    function openConflictDialog(conflicts, paths, dest, mode, fromCut) { conflictDialogLoader.active = true; conflictDialogLoader.item.showFor(conflicts, paths, dest, mode, fromCut); }

    readonly property bool isAuxView: activeView === "settings" || activeView === "pc" || activeView === "device" || activeView === "file"
    readonly property bool anyModalOpen: !!(inputModalLoader.item && inputModalLoader.item.visible)
        || !!(propsDialog && propsDialog.visible) || !!(conflictDialog && conflictDialog.visible)
        || !!(passwordModalLoader.item && passwordModalLoader.item.visible)
        || !!(commandModalLoader.item && commandModalLoader.item.visible)
        || !!(batchRename && batchRename.visible)
        || !!(confirmDialogLoader.item && confirmDialogLoader.item.visible)
        || !!(updateNotesLoader.item && updateNotesLoader.item.visible)
        || !!(patternModalLoader.item && patternModalLoader.item.visible)
        || !!(placeEditLoader.item && placeEditLoader.item.visible)
        || !!(customizePlacesLoader.item && customizePlacesLoader.item.visible)
        || !!(networkDialogLoader.item && networkDialogLoader.item.visible)
        || !!(symlinkModalLoader.item && symlinkModalLoader.item.visible)
        || !!(addPlacePromptLoader.item && addPlacePromptLoader.item.visible)
        || !!(newCustomTabPromptLoader.item && newCustomTabPromptLoader.item.visible)
        || !!(renameCustomTabPromptLoader.item && renameCustomTabPromptLoader.item.visible)
        || !!(addFolderToTabPromptLoader.item && addFolderToTabPromptLoader.item.visible)
        || !!(customizeContextMenuDialogLoader.item && customizeContextMenuDialogLoader.item.visible)
        || window.isEditingPath
    readonly property bool gridKeyboardReady: activeView === "files" && !searchInput.activeFocus
        && !sidebar.keyboardHasFocus
        && !newTabToolbarButton.activeFocus && !newWindowToolbarButton.activeFocus
        && !refreshToolbarButton.activeFocus
        && !pathInput.activeFocus && !anyModalOpen && !!activePane && activePane.renamingPath === ""
    // helpers used by the panes and dialogs

    // Reloads the visible panes from scratch, for changes a listing diff
    // can't see (a custom icon keeps the same path and mtime).
    function refreshPanes() {
        pane0.engine.refresh_with_reset();
        if (pane1Loader.item) pane1Loader.item.engine.refresh_with_reset();
    }

    // Persistent record of errors and undo offers. Toasts are transient; a
    // long copy can produce several failures that would otherwise vanish.
    property var notifications: []

    function toast(kind, text) {
        toastItem.show(kind, text);
        if (kind !== "error" && kind !== "undo")
            return;
        var entries = window.notifications.slice();
        entries.unshift({
            kind: kind,
            text: theme.resolveRustMessage(text),
            when: new Date().toLocaleTimeString(Qt.locale(), "hh:mm")
        });
        if (entries.length > 40)
            entries.length = 40;
        window.notifications = entries;
    }

    function openNetworkEditor(profile) {
        openLazy(networkDialogLoader, "openFor", [profile]);
    }

    function openSmbEditor(profile) {
        openNetworkEditor(profile);
    }

    function removeNetworkDrive(id, label) {
        window.askConfirm(qsTr("Remove “%1”?").arg(theme.resolveRustMessage(label) || qsTr("this drive")),
            qsTr("Any password Loaf saved will also be removed from the keyring."),
            qsTr("Remove"), function() { core.remove_network_profile(id); });
    }

    function removeSmbShare(id, label) {
        removeNetworkDrive(id, label);
    }

    function systemIcon(name) {
        // Read here so every icon binding re-resolves once the real system
        // theme is known (it is detected off the UI thread at startup).
        void core.icon_theme;
        var source = theme.iconSource === "adwaita" ? "adwaita"
                   : theme.iconSource === "custom" ? theme.customIconTheme
                   : "system";
        return core.resolve_icon(source, name);
    }

    function urlsToPaths(urls) {
        return pane0.urlsToPaths(urls);
    }

    function defocusInputs() {
        if (searchInput.activeFocus)
            searchInput.focus = false;
        if (isEditingPath)
            isEditingPath = false;
        globalKeyHandler.forceActiveFocus();
    }

    function showFiles() {
        if (activeView === "files")
            return;
        if (activeView === "file" && !leaveFileTab())
            return;
        activeView = "files";
        // The tab has to forget it was a PC / Settings tab, otherwise the
        // sidebar keeps finding "the tab that shows This PC" and switching to
        // it does nothing once you have navigated away from it.
        var t = tabs[currentTab];
        if (t && t.view !== "files") {
            t.view = "files";
            tabsChanged();
        }
    }

    function setActivePane(p) {
        if (activePane !== p) {
            activePane = p;
            tabs[currentTab].active = (p === pane0) ? 0 : 1;
        }
    }

    function refreshCutSet() {
        var c = nativeBridge.clipboardFiles();
        var s = {};
        if (c.cut) {
            for (var i = 0; i < c.paths.length; ++i)
                s[c.paths[i]] = true;
        }
        cutSet = s;
    }

    function refreshCurrentView() {
        if (window.activeView === "file") {
            for (var i = 0; i < fileTabsRepeater.count; ++i) {
                var view = fileTabsRepeater.itemAt(i);
                if (view && view.active) view.refresh();
            }
            return;
        }
        if (window.activeView === "pc") {
            core.load_places();
            core.load_drives();
            core.refresh_frequent_dirs();
            core.refresh_smb_discovery();
            return;
        }
        if (window.activeView === "device") {
            if (deviceLoader.item)
                deviceLoader.item.refresh();
            return;
        }
        if (window.activeView !== "files") {
            engine.refresh();
            return;
        }
        pane0.engine.refresh_with_reset();
        if (window.splitView && pane1Loader.item)
            pane1Loader.item.engine.refresh_with_reset();
    }

    Connections {
        target: theme
        function onQuickLookModeChanged() {
            if (theme.quickLookMode !== "fixed")
                return;
            var keep = quickLook;
            var previews = quickLooks.slice();
            for (var i = 0; i < previews.length; ++i) {
                if (previews[i] && previews[i] !== keep)
                    previews[i].close();
            }
        }
    }

    Connections {
        target: nativeBridge
        function onClipboardChanged() {
            window.mtpClipboardPaths = [];
            window.mtpClipboardCut = false;
            window.refreshCutSet();
        }
        function onMtpDevicesChanged() {
            core.load_drives();
            if (pane0.engine.location_kind === "mtp") pane0.engine.refresh();
            if (pane1Loader.item && pane1Loader.item.engine.location_kind === "mtp") pane1Loader.item.engine.refresh();
        }
        function onOpenRequested(paths, mode) { window.handleOpenRequest(paths, mode); }
        function onPickerRequested(handle, spec) { window.openPicker(handle, spec); }
        function onPickerDismissed(handle) { window.closePicker(handle); }
        function onCtrlScroll(delta) {
            if (window.activeView === "files" && !(quickLook && quickLook.visible && quickLook.pointerInside))
                viewPrefs.zoom(delta);
        }
        function onSpacePressed() {
            if (theme.shortcutFor("quickLook") !== "Space")
                return;
            if (searchInput.activeFocus || window.isEditingPath || window.searchMenuOpen)
                return;
            if (window.gridKeyboardReady) {
                window.spaceHeldForQuickLook = true;
                window.toggleQuickLook();
            } else if (quickLook && quickLook.visible) {
                window.spaceHeldForQuickLook = false;
                quickLook.close();
            }
        }
        // Tap (short press): opens and stays. Hold: closes on release.
        // A press shorter than the hold threshold is a toggle, not a hold.
        function onSpaceReleased(heldDuration) {
            if (theme.shortcutFor("quickLook") !== "Space")
                return;
            if (!(quickLook && quickLook.visible) || !window.spaceHeldForQuickLook)
                return;
            if (heldDuration >= 400) {
                window.spaceHeldForQuickLook = false;
                quickLook.close();
            }
        }
    }

    // Active portal picker windows keyed by D-Bus handle.
    property var pickerWindows: ({})

    Component {
        id: pickerComponent
        PickerWindow {}
    }

    function openPicker(handle, specJson) {
        var win = pickerComponent.createObject(null, { "request": JSON.parse(specJson) });
        if (!win)
            return;
        pickerWindows[handle] = win;
        win.finished.connect(window.pickerFinished);
    }

    function pickerFinished(handle) {
        delete pickerWindows[handle];
    }

    function closePicker(handle) {
        var win = pickerWindows[handle];
        if (!win)
            return;
        delete pickerWindows[handle];
        win.dismiss();
    }


    // Whether Loaf is what opens this file: it can show it, and neither the
    // setting nor the type's own default says otherwise.
    function opensInLoaf(path) {
        if (theme.openFilesMode !== "loaf" || core.editor_kind(path) === "")
            return false;
        return outsideTypes().indexOf(nativeBridge.mimeType(path)) < 0;
    }
    function outsideTypes() {
        try {
            return JSON.parse(theme.openFilesOutside) || [];
        } catch (e) {
            return [];
        }
    }
    function setOpensInLoaf(path, on) {
        var mime = nativeBridge.mimeType(path);
        var types = outsideTypes().filter(function(t) { return t !== mime; });
        if (on) {
            theme.openFilesMode = "loaf";
            toast("info", qsTr("Files like this now open in Loaf"));
        } else {
            types.push(mime);
        }
        theme.openFilesOutside = JSON.stringify(types);
    }
    function isLoafApp(app) { return /^(loaf|loaf-editor|io\.github\.m_uvex\.loaf(\.editor)?)(\.desktop)?$/.test(app.id); }

    // Opens an item from a view: folders navigate, archives open as
    // folders when browsing is enabled, files launch their app.
    function openItem(pane, item) {
        if (!item || !item.path)
            return;
        if (item.is_dir) {
            var openMode = theme.openFolderMode || "current";
            if (openMode === "tab") {
                window.newTab(item.path);
            } else if (openMode === "split") {
                if (!window.splitView) {
                    // Keep the folder the user is browsing on the left and show
                    // the new directory in the freshly created right pane.
                    window.toggleSplit(item.path);
                } else {
                    pane.engine.set_path(item.path);
                }
            } else {
                pane.engine.set_path(item.path);
            }
            showFiles();
        } else if (pane.engine.location_kind === "mtp") {
            core.open_item(item.path);
        } else if (pane.engine.location_kind === "trash") {
            openQuickLook(item.path, window.currentPreviewAnchor());
        } else if (core.is_archive_file(item.path) && theme.archiveOpenAction === "extract") {
            core.extract(item.path, true, "");
        } else if (theme.browseArchives && theme.archiveOpenAction === "browse" && core.is_archive_file(item.path)) {
            pane.engine.set_path("archive://" + item.path + "#");
        } else if (pane.engine.location_kind !== "archive" && opensInLoaf(item.path)) {
            if (theme.openFolderMode === "tab")
                window.openFileInTab(item.path);
            else
                window.openFileHere(item.path);
        } else {
            core.open_item(item.path);
        }
    }

    function selectedPaths() {
        return activePane.selectedPaths();
    }

    function copySelection(cut) {
        var paths = selectedPaths();
        if (paths.length === 0 || engine.location_kind === "archive" || engine.location_kind === "trash")
            return;
        if (engine.location_kind === "mtp") {
            if (cut && engine.read_only) return;
            nativeBridge.setClipboardFiles(paths, cut);
            mtpClipboardPaths = paths.slice();
            mtpClipboardCut = cut;
            var selected = {};
            if (cut) paths.forEach(function(path) { selected[path] = true; });
            cutSet = selected;
            toast("info", qsTr("%n phone item(s) copied to Loaf's clipboard", "", paths.length))
            return;
        }
        nativeBridge.setClipboardFiles(paths, cut);
        toast("info", cut ? qsTr("%n item(s) cut", "", paths.length) : qsTr("%n item(s) copied", "", paths.length));
    }

    function copyPathOfSelection() {
        var paths = selectedPaths();
        if (paths.length === 0)
            paths = [engine.current_path];
        nativeBridge.setClipboardText(paths.join("\n"));
        toast("info", qsTr("Path copied"));
    }

    function pasteInto(dest) {
        if (mtpClipboardPaths.length > 0) {
            transfer(mtpClipboardPaths.slice(), dest, mtpClipboardCut ? "move" : "copy", mtpClipboardCut);
            return;
        }
        var c = nativeBridge.clipboardFiles();
        if (!c.paths || c.paths.length === 0 || !dest)
            return;
        transfer(c.paths, dest, c.cut ? "move" : "copy", c.cut);
    }

    function afterCutPaste() {
        nativeBridge.clearClipboardIfOurs();
    }

    // Starts a copy/move, asking first when names clash. `fromCut` is set
    // only when pasting a cut, which is when the clipboard gets used up.
    function transfer(paths, dest, mode, fromCut) {
        if (dest.indexOf("mtp:") === 0 || paths.some(function(path) { return path.indexOf("mtp:") === 0; })) {
            core.transfer(JSON.stringify(paths), dest, mode, "rename");
            return;
        }
        var conflicts = JSON.parse(core.check_conflicts(JSON.stringify(paths), dest) || "[]");
        if (conflicts.length > 0) {
            openConflictDialog(conflicts, paths, dest, mode, !!fromCut);
            return;
        }
        core.transfer(JSON.stringify(paths), dest, mode, "rename");
        if (fromCut)
            afterCutPaste();
    }

    function handleDrop(paths, destDir, asCopy) {
        if (!destDir || paths.length === 0)
            return;
        transfer(paths, destDir, asCopy ? "copy" : "move");
    }

    function canLinkDrop(paths, destDir) {
        return paths && paths.length > 0 && destDir && destDir.indexOf("/") === 0
            && nativeBridge.isDirectory(destDir) && nativeBridge.isWritable(destDir)
            && paths.every(function(path) { return path.indexOf("/") === 0; });
    }

    function handleTabDrop(drop, paths, destDir, px, py) {
        if (!destDir || !paths || paths.length === 0) {
            if (drop) drop.accept(Qt.IgnoreAction);
            return false;
        }
        if (destDir.indexOf("/") === 0) {
            if (!nativeBridge.isWritable(destDir) || !nativeBridge.isDirectory(destDir)) {
                if (drop) drop.accept(Qt.IgnoreAction);
                return false;
            }
        }
        var isInternal = drop && drop.source === dragProxy;
        var supported = ((drop && drop.supportedActions !== undefined) ? drop.supportedActions
            : (Qt.CopyAction | Qt.MoveAction)) & (Qt.CopyAction | Qt.MoveAction | Qt.LinkAction);
        var canLink = window.canLinkDrop(paths, destDir);
        // Loaf owns the asynchronous transfer; external Move acknowledgements can delete the source prematurely.
        var acknowledgement = (supported & Qt.CopyAction) ? Qt.CopyAction
            : ((supported & Qt.LinkAction) && canLink ? Qt.LinkAction
                : (isInternal && (supported & Qt.MoveAction) ? Qt.MoveAction : Qt.IgnoreAction));
        if (acknowledgement === Qt.IgnoreAction) {
            if (drop) drop.accept(Qt.IgnoreAction);
            return false;
        }
        var rightButton = isInternal ? dragManager.isRmb : !!(nativeBridge.dropButtons() & Qt.RightButton);
        if (rightButton) {
            if (drop) drop.accept(acknowledgement);
            window.showRmbDropMenu(px, py, paths, destDir, supported);
            return true;
        }
        var asCopy = isInternal ? dragManager.asCopy : !!(nativeBridge.dropModifiers() & Qt.ControlModifier);
        var mode = asCopy ? ((supported & Qt.CopyAction) ? "copy" : "")
            : ((supported & Qt.MoveAction) ? "move"
                : ((supported & Qt.CopyAction) ? "copy" : (canLink ? "link" : "")));
        if (!mode) {
            if (drop) drop.accept(Qt.IgnoreAction);
            return false;
        }
        if (drop) drop.accept(acknowledgement);
        window.transfer(paths, destDir, mode);
        return true;
    }

    function trashSelection() {
        var paths = selectedPaths();
        if (paths.length === 0)
            return;
        if (engine.location_kind === "trash") {
            deleteSelection();
            return;
        }
        if (engine.location_kind === "mtp") {
            window.deleteSelection();
            return;
        }
        if (engine.location_kind === "archive")
            return;
        core.trash_items(JSON.stringify(paths));
        activePane.clearSelection();
    }

    function deleteSelection() {
        var paths = selectedPaths();
        if (paths.length === 0 || engine.location_kind === "archive" || (engine.location_kind === "mtp" && engine.read_only))
            return;
        var pane = activePane;
        window.askConfirm(
            paths.length === 1 ? qsTr("Permanently delete “%1”?").arg(paths[0].split("/").pop())
                               : qsTr("Permanently delete %n item(s)?", "", paths.length),
            qsTr("Deleted items can't be restored."),
            qsTr("Delete"),
            function() { core.delete_items(JSON.stringify(paths)); pane.clearSelection(); });
    }

    function showProperties(paths, initialAnalysis) {
        if (paths.some(function(path) { return path.indexOf("mtp:") === 0; }))
            return;
        if (paths.length > 0)
            openPropsDialog(paths, !!initialAnalysis);
    }

    function startNewFolder() {
        if (engine.location_kind !== "dir" && !(engine.location_kind === "mtp" && !engine.read_only))
            return;
        window.openLazy(inputModalLoader, "showNewFolder", []);
    }

    function currentPreviewAnchor() {
        if (activePane && activePane.previewAnchor)
            return activePane.previewAnchor();
        return null;
    }

    function previewItem(path) {
        var anchor = window.currentPreviewAnchor();
        if (path.indexOf("mtp:") === 0) core.preview_mtp(path);
        else openQuickLook(path, anchor);
    }

    property bool spaceHeldForQuickLook: false
    property double spacePressedAt: 0

    function toggleQuickLook() {
        var paths = selectedPaths();
        var path = paths.length > 0 ? (activePane.cursorPath || paths[paths.length - 1]) : "";
        if (quickLook && quickLook.visible) {
            // Same file: toggle off. Different file in floating: open another.
            if (path.length > 0 && quickLook.sourcePath !== path) {
                if (theme.quickLookMode === "fixed") {
                    window.previewItem(path);
                    return;
                }
                window.previewItem(path);
                return;
            }
            quickLook.close();
            return;
        }
        if (path.length === 0)
            return;
        window.previewItem(path);
    }
    function saveCurrentTab() {
        var t = tabs[currentTab];
        if (!t) return;
        t.view = window.activeView;
        t.states = [pane0.engine.get_state(), splitView && pane1Loader.item ? pane1Loader.item.engine.get_state() : (t.states[1] || "")];
        t.split = splitView;
        t.active = activePane === pane0 ? 0 : 1;
        if (window.activeView === "file")
            return; // keeps its file name as the title
        if (window.activeView === "settings")
            t.title = qsTr("Settings");
        else if (window.activeView === "pc")
            t.title = core.pc_name || core.hostname || qsTr("This PC");
        else if (window.activeView === "device") {
            t.title = window.deviceTitle;
            t.device = window.pageDevice;
        } else
            t.title = engine.current_dir_name;
    }

    function restoreTab(i) {
        window.cancelDriveOpen();
        var t = tabs[i];
        if (!t) return;
        currentTab = i;
        activePane = pane0;
        pane0.clearSelection();
        pane0.renamingPath = "";
        if (pane1Loader.item) {
            pane1Loader.item.clearSelection();
            pane1Loader.item.renamingPath = "";
        }
        splitView = !!t.split;
        if (t.states && t.states[0])
            pane0.engine.restore_state(t.states[0]);
        if (t.split && t.states && t.states[1]) {
            if (pane1Loader.item)
                pane1Loader.item.engine.restore_state(t.states[1]);
            else
                splitSeedState = t.states[1];
        }
        activePane = (t.split && t.active === 1 && pane1Loader.item) ? pane1Loader.item : pane0;
        if (t.view === "settings")
            window.activeView = "settings";
        else if (t.view === "pc")
            window.activeView = "pc";
        else if (t.view === "file")
            window.activeView = "file";
        else if (t.view === "device" && t.device) {
            window.pageDevice = window.liveDevice(t.device) || t.device;
            window.activeView = "device";
        } else
            showFiles();
    }

    function switchTab(i) {
        if (i === currentTab || i < 0 || i >= tabs.length)
            return;
        saveCurrentTab();
        restoreTab(i);
        tabsChanged();
    }

    function moveTab(from, to) {
        if (from < 0 || to < 0 || from >= tabs.length || to >= tabs.length || from === to)
            return;
        saveCurrentTab();
        var active = tabs[currentTab];
        var list = tabs.slice();
        list.splice(to, 0, list.splice(from, 1)[0]);
        // Reindex the active record without restoring panes or cancelling its pending mount.
        movingTab = true;
        try {
            tabs = list;
            currentTab = list.indexOf(active);
        } finally {
            movingTab = false;
        }
    }

    // "Downloads" from a saved pane state (for tabs not shown yet).
    function titleFromState(stateJson) {
        try {
            var loc = JSON.parse(stateJson).location || "";
            if (loc.indexOf("trash:") === 0)
                return qsTr("Trash");
            if (loc.indexOf("recent:") === 0)
                return qsTr("Recent");
            if (loc.indexOf("starred:") === 0)
                return qsTr("Starred");
            if (loc === core.user_dir("HOME"))
                return qsTr("Home");
            if (loc.indexOf("archive://") === 0)
                loc = loc.substring(10).split("#")[0];
            var parts = loc.split("/").filter(function(p) { return p.length > 0; });
            return parts.length > 0 ? parts[parts.length - 1] : "/";
        } catch (e) {
            return "";
        }
    }

    // Resolves current folder destination for active or inactive tab, targeting
    // left or right pane if split. Virtual non-folder targets return empty string.
    function resolveTabDestination(tabIndex, splitRight) {
        if (tabIndex < 0 || tabIndex >= tabs.length)
            return "";
        if (tabIndex === currentTab) {
            if (window.isAuxView)
                return "";
            if (splitRight && splitView && pane1Loader.item) {
                var rEngine = pane1Loader.item.engine;
                var rk = rEngine.location_kind;
                if (rEngine.read_only)
                    return "";
                return (rk === "dir" || rk === "mtp") ? rEngine.current_path : "";
            }
            var lEngine = pane0.engine;
            var lk = lEngine.location_kind;
            if (lEngine.read_only)
                return "";
            return (lk === "dir" || lk === "mtp") ? lEngine.current_path : "";
        }
        var t = tabs[tabIndex];
        if (!t || t.view === "settings" || t.view === "pc" || t.view === "device" || t.view === "file")
            return "";
        var paneIdx = (splitRight && t.split) ? 1 : 0;
        var stateStr = (t.states && t.states.length > paneIdx) ? t.states[paneIdx] : "";
        if (!stateStr)
            return "";
        try {
            var loc = JSON.parse(stateStr).location || "";
            if (!loc || typeof loc !== "string")
                return "";
            if (loc.indexOf("mtp:") === 0) {
                var rest = loc.substring(4);
                if (rest.indexOf("//loaf/") === 0)
                    rest = rest.substring(7);
                else if (rest.indexOf("//") === 0) {
                    rest = rest.substring(2);
                    if (rest.indexOf("loaf/") === 0)
                        rest = rest.substring(5);
                } else if (rest.indexOf("/") === 0) {
                    rest = rest.substring(1);
                }
                var mtpParts = rest.split("/").filter(function(p) { return p.length > 0; });
                return mtpParts.length >= 2 ? loc : "";
            }
            if (loc.indexOf("file://") === 0) {
                var rawFile = loc.substring(7);
                try {
                    loc = decodeURIComponent(rawFile);
                } catch (e) {
                    loc = rawFile;
                }
            } else if (loc === "~")
                loc = core.user_dir("HOME");
            else if (loc.indexOf("~/") === 0)
                loc = core.user_dir("HOME") + loc.substring(1);
            if (loc.indexOf("/") === 0 && loc.indexOf("trash:") !== 0 && loc.indexOf("recent:") !== 0 && loc.indexOf("starred:") !== 0 && loc.indexOf("archive://") !== 0) {
                if (!nativeBridge.isDirectory(loc))
                    return "";
                return loc;
            }
            return "";
        } catch (e) {
            return "";
        }
    }

    function newTab(path) {
        saveCurrentTab();
        var isSettings = path === "settings://";
        var isPc = path === "pc://";
        var target = (isSettings || isPc) ? "" : (path || core.user_dir("HOME"));
        var list = tabs.slice();
        var state = JSON.stringify({ location: target, back: [], forward: [] });
        var title = isSettings ? qsTr("Settings") : (isPc ? (core.pc_name || core.hostname || qsTr("This PC")) : titleFromState(state));
        list.splice(currentTab + 1, 0, {
            states: [state, ""],
            split: false,
            active: 0,
            title: title,
            view: isSettings ? "settings" : (isPc ? "pc" : "files")
        });
        tabs = list;
        restoreTab(currentTab + 1);
    }

    // Opens a tab next to this one without leaving this one.
    function openBackgroundTab(path) {
        var state = JSON.stringify({ location: path, back: [], forward: [] });
        var list = tabs.slice();
        list.splice(currentTab + 1, 0, {
            states: [state, ""], split: false, active: 0, title: titleFromState(state), view: "files"
        });
        tabs = list;
    }

    // Records what the tab on screen is showing. Without this the strip (and a
    // later switch back) thinks a tab still shows whatever it showed first.
    function markCurrentTab(view, title) {
        var t = tabs[currentTab];
        if (!t)
            return;
        if (t.view === view && t.title === title)
            return;
        t.view = view;
        t.title = title;
        tabsChanged();
    }

    // This PC and Settings take over the current tab instead of stacking a new
    // one on every click. If one of them is already open in another tab, jump
    // there instead.
    function openPc() {
        if (activeView === "pc")
            return;
        for (var p = 0; p < tabs.length; ++p) {
            if (p !== currentTab && tabs[p] && tabs[p].view === "pc") {
                switchTab(p);
                return;
            }
        }
        activeView = "pc";
        markCurrentTab("pc", core.pc_name || core.hostname || qsTr("This PC"));
    }

    function isDeviceDrive(d) {
        return !!d && (d.provider === "mtp" || d.provider === "kdeconnect" || d.provider === "nectarlink");
    }

    // The current sidebar entry of a device seen before. The entry's address
    // changes with the way the phone is connected (cable in, Wi-Fi off), so
    // any connection both have in common counts.
    function liveDevice(device) {
        var drives = [];
        try { drives = JSON.parse(core.drives_json || "[]"); } catch (e) {}
        var routes = (device.routes || []).map(String);
        var shared = null;
        for (var i = 0; i < drives.length; ++i) {
            if (!isDeviceDrive(drives[i]))
                continue;
            if (drives[i].device === device.device)
                return drives[i];
            if (!shared && (drives[i].routes || []).some(function(r) { return routes.indexOf(String(r)) >= 0; }))
                shared = drives[i];
        }
        return shared;
    }

    function openDevicePage(d, inNewTab) {
        window.cancelDriveOpen();
        if (activeView === "device" && pageDevice.device === d.device && !inNewTab)
            return;
        if (inNewTab) {
            newTab("");
        } else {
            for (var p = 0; p < tabs.length; ++p) {
                if (p !== currentTab && tabs[p] && tabs[p].view === "device"
                        && tabs[p].device && tabs[p].device.device === d.device) {
                    switchTab(p);
                    return;
                }
            }
        }
        pageDevice = d;
        activeView = "device";
        tabs[currentTab].device = d;
        markCurrentTab("device", deviceTitle);
    }

    function openSettings() {
        if (activeView === "settings") {
            showFiles();
            return;
        }
        for (var p = 0; p < tabs.length; ++p) {
            if (p !== currentTab && tabs[p] && tabs[p].view === "settings") {
                switchTab(p);
                return;
            }
        }
        activeView = "settings";
        markCurrentTab("settings", qsTr("Settings"));
    }

    function openInNewTab(path) {
        newTab(path);
    }

    // ---- File tabs (v0.6): files open in a Loaf tab as editors/viewers ----
    // A file tab is a tab with view "file", a filePath and a fileId. Its pane
    // state points at the file's folder, so leaving the file (Back) lands
    // there. Each open file has one FileTabView in fileTabsRepeater, kept
    // alive while the tab exists so undo history survives tab switches.
    property int nextFileId: 1
    // One row per tab, keyed so the strip can animate tabs opening, closing
    // and moving. A plain count would rebuild every tab on each change.
    property int nextTabUid: 1
    ListModel { id: tabKeys }
    onTabsChanged: syncTabKeys()
    function syncTabKeys() {
        var want = tabs.map(function(t) {
            if (!t.uid)
                t.uid = window.nextTabUid++;
            return t.uid;
        });
        for (var i = tabKeys.count - 1; i >= 0; --i) {
            if (want.indexOf(tabKeys.get(i).uid) < 0)
                tabKeys.remove(i);
        }
        for (var j = 0; j < want.length; ++j) {
            var at = -1;
            for (var k = j; k < tabKeys.count && at < 0; ++k) {
                if (tabKeys.get(k).uid === want[j])
                    at = k;
            }
            if (at < 0)
                tabKeys.insert(j, { uid: want[j] });
            else if (at !== j)
                tabKeys.move(at, j, 1);
        }
    }
    function tabByUid(uid) {
        for (var i = 0; i < tabs.length; ++i) {
            if (tabs[i] && tabs[i].uid === uid)
                return tabs[i];
        }
        return null;
    }
    property int fileDirtyRev: 0
    property bool quitDiscardOk: false
    ListModel { id: openFilesModel }

    function parentDirOf(path) {
        var i = path.lastIndexOf("/");
        return i > 0 ? path.substring(0, i) : "/";
    }

    function makeFileTab(path, folderState) {
        var fid = nextFileId++;
        openFilesModel.append({ fid: fid, path: path });
        return {
            states: [folderState || JSON.stringify({ location: parentDirOf(path), back: [], forward: [] }), ""],
            split: false,
            active: 0,
            title: path.split("/").pop(),
            view: "file",
            filePath: path,
            fileId: fid
        };
    }

    // Two editors of one file would overwrite each other's changes.
    function focusFileTab(path) {
        for (var i = 0; i < tabs.length; ++i) {
            if (tabs[i] && tabs[i].view === "file" && tabs[i].filePath === path) {
                switchTab(i);
                return true;
            }
        }
        return false;
    }

    // Opens a file in the current tab, the way a folder opens. The tab keeps
    // its folder and goes back to it.
    function openFileHere(path) {
        if (focusFileTab(path))
            return;
        var t = tabs[currentTab];
        if (!t || activeView === "file") {
            openFileInTab(path);
            return;
        }
        saveCurrentTab();
        var fid = nextFileId++;
        openFilesModel.append({ fid: fid, path: path });
        t.view = "file";
        t.filePath = path;
        t.fileId = fid;
        t.title = path.split("/").pop();
        delete t.discardOk;
        activeView = "file";
        tabsChanged();
    }

    function openFileInTab(path) {
        if (focusFileTab(path))
            return;
        saveCurrentTab();
        var list = tabs.slice();
        list.splice(currentTab + 1, 0, makeFileTab(path, ""));
        tabs = list;
        restoreTab(currentTab + 1);
    }

    function fileViewFor(fid) {
        for (var i = 0; i < fileTabsRepeater.count; ++i) {
            var it = fileTabsRepeater.itemAt(i);
            if (it && it.fileId === fid)
                return it;
        }
        return null;
    }

    function dropFileView(fid) {
        for (var i = 0; i < openFilesModel.count; ++i) {
            if (openFilesModel.get(i).fid === fid) {
                openFilesModel.remove(i);
                return;
            }
        }
    }

    function currentFileTitle() {
        var t = tabs[currentTab];
        return t && t.view === "file" ? (t.title || "") : "";
    }

    function isFileTabDirty(i) {
        var _ = fileDirtyRev;
        var t = tabs[i];
        if (!t || t.view !== "file")
            return false;
        var v = fileViewFor(t.fileId);
        return !!(v && v.dirty);
    }

    function dirtyFileViews() {
        var out = [];
        for (var i = 0; i < fileTabsRepeater.count; ++i) {
            var it = fileTabsRepeater.itemAt(i);
            if (it && it.dirty)
                out.push(it);
        }
        return out;
    }

    // Back from a file tab: the tab turns into its folder with the file
    // selected. Returns false (and asks) when there are unsaved changes.
    function leaveFileTab() {
        var t = tabs[currentTab];
        if (!t || t.view !== "file")
            return true;
        var v = fileViewFor(t.fileId);
        if (v && v.dirty) {
            askUnsaved([v], function(ok) {
                if (!ok) return;
                v.discardChanges();
                window.showFiles();
            });
            return false;
        }
        var path = t.filePath;
        var fid = t.fileId;
        t.view = "files";
        delete t.filePath;
        delete t.fileId;
        t.title = engine.current_dir_name;
        Qt.callLater(window.dropFileView, fid);
        activePane.pendingSelect = [path];
        tabsChanged();
        return true;
    }

    // Save / Don't Save / Cancel for one or more editors. done(true) means
    // go ahead (saved or discarded), done(false) means stay.
    function askUnsaved(views, done) {
        unsavedDialogLoader.active = true;
        unsavedDialogLoader.item.ask(views, done);
    }

    function closeTab(i) {
        var ft = tabs[i];
        if (ft && ft.view === "file" && !ft.discardOk) {
            var fv = fileViewFor(ft.fileId);
            if (fv && fv.dirty) {
                if (i !== currentTab)
                    switchTab(i);
                askUnsaved([fv], function(ok) {
                    if (!ok) return;
                    var j = window.tabs.indexOf(ft);
                    if (j < 0) return;
                    ft.discardOk = true;
                    window.closeTab(j);
                });
                return;
            }
        }
        if (ft && ft.view === "file")
            Qt.callLater(window.dropFileView, ft.fileId);
        if (tabs.length <= 1) {
            window.close();
            return;
        }
        if (i === currentTab) {
            var list = tabs.slice();
            list.splice(i, 1);
            tabs = list;
            restoreTab(Math.min(i, tabs.length - 1));
        } else {
            saveCurrentTab();
            var l2 = tabs.slice();
            l2.splice(i, 1);
            tabs = l2;
            if (i < currentTab)
                currentTab -= 1;
        }
    }

    property string splitSeedPath: ""
    // Saved state for the right pane, applied when its Loader creates the item.
    property string splitSeedState: ""

    function seedSplit() {
        if (!pane1Loader.item)
            return;
        if (splitSeedState !== "") {
            var st = splitSeedState;
            splitSeedState = "";
            pane1Loader.item.engine.restore_state(st);
            return;
        }
        if (splitSeedPath === "")
            return;
        var p = splitSeedPath;
        splitSeedPath = "";
        pane1Loader.item.engine.set_path(p);
        activePane = pane1Loader.item;
    }

    function toggleSplit(seedPath) {
        if (window.activeView !== "files")
            return;
        if (splitView) {
            activePane = pane0;
            splitView = false;
            splitSeedPath = "";
            return;
        }
        splitSeedPath = (typeof seedPath === "string" && seedPath.length > 0)
            ? seedPath
            : (engine.location_kind === "dir" ? engine.current_path : core.user_dir("HOME"));
        splitView = true;
        seedSplit();
    }

    function saveSession() {
        saveCurrentTab();
        // Tabs come back on the folder; a search would run again on startup.
        function withoutSearch(state) {
            if (!state)
                return state;
            var s = JSON.parse(state);
            delete s.search;
            delete s.filter;
            return JSON.stringify(s);
        }
        var session = {
            tabs: tabs.map(function(t) { return t.view === "file"
                ? { states: t.states.map(withoutSearch), split: false, active: 0, file: t.filePath }
                : { states: t.states.map(withoutSearch), split: t.split, active: t.active }; }),
            current: currentTab,
            width: window.width,
            height: window.height,
            maximized: window.visibility === Window.Maximized,
            sidebar: slideShow.playing ? slideShow.sidebarWas : sidebar.expanded
        };
        core.set_setting("session", JSON.stringify(session));
    }

    // geometryOnly: started with explicit paths, so open just those.
    function restoreSession(geometryOnly) {
        if (core.get_setting("restoreSession") === "false" || nativeBridge.isAdmin)
            return false;
        var raw = core.get_setting("session");
        if (!raw)
            return false;
        try {
            var s = JSON.parse(raw);
            if (s.width > 300 && s.height > 200) {
                window.width = s.width;
                window.height = s.height;
            }
            // Portal-only windows stay hidden until a real request arrives.
            if (!portalOnly && s.maximized)
                window.showMaximized();
            sidebar.expanded = s.sidebar === true;
            if (!geometryOnly && s.tabs && s.tabs.length > 0) {
                tabs = s.tabs.map(function(t) {
                    if (t.file && nativeBridge.fileExists(t.file))
                        return window.makeFileTab(t.file, t.states ? t.states[0] : "");
                    return { states: t.states || ["", ""], split: !!t.split, active: t.active || 0, title: window.titleFromState(t.states ? t.states[0] : "") };
                });
                restoreTab(Math.max(0, Math.min(s.current || 0, tabs.length - 1)));
                return true;
            }
        } catch (e) {
            console.warn("loaf: could not restore session: " + e);
        }
        return false;
    }

    property bool skipSessionSave: false

    function normalizeTabPath(p) {
        if (!p || typeof p !== "string")
            return "";
        return (p.length > 1 && p.charAt(p.length - 1) === "/") ? p.slice(0, -1) : p;
    }

    function findTabForDir(dir) {
        var target = normalizeTabPath(dir);
        if (!target)
            return null;
        for (var i = 0; i < tabs.length; ++i) {
            if (normalizeTabPath(resolveTabDestination(i, false)) === target)
                return { tab: i, splitRight: false };
            if (tabs[i] && tabs[i].split && normalizeTabPath(resolveTabDestination(i, true)) === target)
                return { tab: i, splitRight: true };
        }
        return null;
    }

    function openOrFocusDir(dir, pickPaths, replaceInitial) {
        if (replaceInitial) {
            pane0.engine.set_path(dir);
            if (pickPaths && pickPaths.length > 0)
                activePane.pendingSelect = pickPaths;
            return;
        }
        var match = findTabForDir(dir);
        if (match) {
            var switched = match.tab !== currentTab;
            if (switched)
                switchTab(match.tab);
            else if (activeView !== "files")
                showFiles();
            activePane = (match.splitRight && splitView && pane1Loader.item) ? pane1Loader.item : pane0;
            if (pickPaths && pickPaths.length > 0) {
                if (switched || activePane.engine.loading)
                    activePane.pendingSelect = pickPaths;
                else
                    activePane.selectPaths(pickPaths);
            }
        } else {
            newTab(dir);
            if (pickPaths && pickPaths.length > 0)
                activePane.pendingSelect = pickPaths;
        }
    }

    function applyOpenPaths(paths, mode, replaceInitial) {
        var dirs = [];
        var picks = {};
        var props = [];
        var edits = [];
        for (var i = 0; i < paths.length; ++i) {
            var p = paths[i];
            if (p.indexOf("mtp://") === 0) {
                if (mode !== "properties" && mode !== "select") {
                    openOrFocusDir(p, [], replaceInitial);
                    replaceInitial = false;
                }
                continue;
            }
            var info = JSON.parse(core.get_item_info(p) || "{}");
            if (!info.exists)
                continue;
            if (mode === "properties") {
                props.push(p);
                continue;
            }
            if (mode === "edit" && !info.is_dir) {
                edits.push(p);
                continue;
            }
            var dir = (info.is_dir && mode !== "select") ? p : (info.parent || "/");
            if (!picks[dir]) {
                picks[dir] = [];
                dirs.push(dir);
            }
            if (dir !== p)
                picks[dir].push(p);
        }
        if (props.length > 0)
            showProperties(props);
        for (var j = 0; j < dirs.length; ++j) {
            var d = dirs[j];
            openOrFocusDir(d, picks[d], replaceInitial);
            replaceInitial = false;
        }
        for (var k = 0; k < edits.length; ++k) {
            if (replaceInitial) {
                tabs = [makeFileTab(edits[k], "")];
                restoreTab(0);
                replaceInitial = false;
            } else {
                openFileInTab(edits[k]);
            }
        }
    }

    // Paths from the command line or D-Bus (another `loaf`, a browser's
    // "Show in folder", ...). The empty start-up emission from queueOpen
    // must not un-hide a portal-only window.
    function handleOpenRequest(paths, mode) {
        // A second `loaf --portal` only checks that we serve the portal.
        if (mode === "portal")
            return;
        if (!visible && (mode === "window" || paths.length > 0))
            visible = true;
        if (mode === "window" || paths.length === 0) {
            if (visible) {
                window.raise();
                window.requestActivate();
            }
            if (mode === "window") {
                openOrFocusDir(core.user_dir("HOME"), [], false);
                if (!skipSessionSave)
                    saveSession();
            }
            return;
        }
        applyOpenPaths(paths, mode, false);
        if (!skipSessionSave)
            saveSession();
        window.raise();
        window.requestActivate();
    }

    onClosing: function(close) {
        var dirty = window.dirtyFileViews();
        if (dirty.length > 0 && !window.quitDiscardOk) {
            close.accepted = false;
            askUnsaved(dirty, function(ok) {
                if (!ok) return;
                window.quitDiscardOk = true;
                window.close();
            });
            return;
        }
        if (!skipSessionSave) saveSession();
    }

    Connections {
        target: pane0.engine
        function onCurrent_pathChanged() { viewPrefs.syncPane(pane0.engine); }
    }
    Connections {
        target: pane1Loader.item ? pane1Loader.item.engine : null
        function onCurrent_pathChanged() { viewPrefs.syncPane(pane1Loader.item.engine); }
    }

    Component.onCompleted: {
        viewPrefs.load();
        refreshCutSet();
        var pending = nativeBridge.takePendingOpen();
        // Explicit new-window launches with target paths stay single-tab without overwriting the main session.
        skipSessionSave = nativeBridge.newWindowOnly && pending.length > 0;
        var restored = restoreSession(skipSessionSave);
        if (nativeBridge.startupMode === "mini") {
            sidebar.expanded = false;
            viewPrefs.setZoom(1);
        }
        if (pending.length > 0)
            applyOpenPaths(pending, nativeBridge.startupMode === "edit" ? "edit" : "", !restored);
        globalKeyHandler.forceActiveFocus();
    }
    Shortcut { sequence: theme.shortcutFor("undo"); enabled: core.can_undo && !window.anyModalOpen && !searchInput.activeFocus && window.activeView !== "file"; onActivated: core.undo() }
    Shortcut { sequences: [theme.shortcutFor("redo"), "Ctrl+Y"]; enabled: core.can_redo && !window.anyModalOpen && !searchInput.activeFocus && window.activeView !== "file"; onActivated: core.redo() }
    Shortcut { sequence: theme.shortcutFor("copy"); enabled: window.gridKeyboardReady; onActivated: window.copySelection(false) }
    Shortcut { sequence: theme.shortcutFor("cut"); enabled: window.gridKeyboardReady; onActivated: window.copySelection(true) }
    Shortcut { sequence: theme.shortcutFor("paste"); enabled: window.gridKeyboardReady && (engine.location_kind === "dir" || (engine.location_kind === "mtp" && !engine.read_only)); onActivated: window.pasteInto(engine.current_path) }
    Shortcut { sequence: theme.shortcutFor("selectAll"); enabled: window.gridKeyboardReady; onActivated: window.activePane.selectAll() }
    Shortcut { sequence: theme.shortcutFor("invertSelection"); enabled: window.gridKeyboardReady; onActivated: window.activePane.invertSelection() }
    Shortcut { sequence: theme.shortcutFor("selectPattern"); enabled: window.gridKeyboardReady; onActivated: window.openLazy(patternModalLoader, "openFor", []) }
    Shortcut { sequence: theme.shortcutFor("toggleHidden"); onActivated: engine.toggle_show_hidden() }
    Shortcut { sequence: theme.shortcutFor("toggleBackup"); enabled: window.gridKeyboardReady; onActivated: engine.toggle_show_backup() }
    Shortcut { sequence: theme.shortcutFor("openTerminal"); enabled: engine.location_kind === "dir" && window.gridKeyboardReady; onActivated: core.open_terminal(engine.current_path) }
    Shortcut { sequence: theme.shortcutFor("propertiesAlt"); enabled: window.activeView === "files" && !window.anyModalOpen && !searchInput.activeFocus; onActivated: window.showProperties(window.selectedPaths().length > 0 ? window.selectedPaths() : [engine.current_path]) }
    Shortcut { sequences: [theme.shortcutFor("editPath"), "Alt+D"]; onActivated: window.startEditingPath() }
    Shortcut { sequence: theme.shortcutFor("search"); enabled: window.activeView !== "file"; onActivated: window.focusSearch() }
    Shortcut { sequence: theme.shortcutFor("searchEverywhere"); enabled: window.activeView !== "file"; onActivated: { window.showFiles(); window.setSearchScope("home"); searchInput.selectAll(); } }
    Shortcut {
        sequence: theme.shortcutFor("rename")
        enabled: window.gridKeyboardReady && (engine.location_kind !== "mtp" || (!engine.read_only && window.selectedPaths().length === 1))
        onActivated: {
            if (window.selectedPaths().length > 1)
                openBatchRename(window.activePane.selectedItems());
            else
                window.activePane.startRename();
        }
    }
    Shortcut {
        sequence: theme.shortcutFor("quickLook")
        enabled: theme.shortcutFor("quickLook") !== "Space" && ((quickLook && quickLook.visible) || window.gridKeyboardReady)
        onActivated: window.toggleQuickLook()
    }
    Shortcut {
        sequence: theme.shortcutFor("cloneQuickLook")
        enabled: quickLooks.length > 0 && !window.anyModalOpen && theme.quickLookMode !== "fixed"
        onActivated: window.cloneQuickLook()
    }
    Shortcut {
        sequence: theme.shortcutFor("closeQuickLook")
        enabled: quickLooks.length > 0 && !window.anyModalOpen
        onActivated: window.closeQuickLook()
    }
    Shortcut { sequence: theme.shortcutFor("trash"); enabled: window.gridKeyboardReady; onActivated: window.trashSelection() }
    Shortcut { sequence: theme.shortcutFor("deletePermanent"); enabled: window.gridKeyboardReady; onActivated: window.deleteSelection() }
    Shortcut {
        sequences: window.keysFor("back", ["Back"])
        enabled: !window.anyModalOpen && (engine.can_go_back || window.isAuxView || window.searchActive)
        onActivated: window.goBack()
    }
    Shortcut {
        sequences: window.keysFor("forward", ["Forward"])
        enabled: !window.anyModalOpen && engine.can_go_forward && !window.isAuxView
        onActivated: engine.go_forward()
    }
    Shortcut { sequence: theme.shortcutFor("up"); onActivated: engine.navigate_up() }
    Shortcut { sequence: theme.shortcutFor("home"); onActivated: { window.showFiles(); engine.set_path(core.user_dir("HOME")); } }
    Shortcut {
        sequence: theme.shortcutFor("backAlt")
        enabled: window.gridKeyboardReady && (engine.can_go_back || window.searchActive)
        onActivated: {
            // Letters typed over the files go to the search box, so Backspace
            // has to take them back out rather than leave the folder.
            if (window.searchActive && sequence === "Backspace" && searchInput.text.length > 0) {
                searchInput.forceActiveFocus();
                searchInput.text = searchInput.text.slice(0, -1);
                window.searchTyped();
            } else {
                window.goBack();
            }
        }
    }
    Shortcut { sequences: [theme.shortcutFor("refresh"), "Ctrl+R"]; onActivated: window.refreshCurrentView() }
    Shortcut { sequence: theme.shortcutFor("newTab"); onActivated: window.newTab((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "") }
    Shortcut { sequence: theme.shortcutFor("closeTab"); onActivated: window.closeTab(window.currentTab) }
    Shortcut { sequences: [theme.shortcutFor("nextTab"), "Ctrl+PgDown"]; onActivated: window.switchTab((window.currentTab + 1) % window.tabs.length) }
    Shortcut { sequences: [theme.shortcutFor("prevTab"), "Ctrl+PgUp"]; onActivated: window.switchTab((window.currentTab + window.tabs.length - 1) % window.tabs.length) }
    Shortcut { sequence: theme.shortcutFor("newWindow"); onActivated: core.open_new_window((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "") }
    Shortcut { sequence: theme.shortcutFor("newFolder"); enabled: !window.anyModalOpen; onActivated: window.startNewFolder() }
    Shortcut { sequence: theme.shortcutFor("toggleSplit"); onActivated: window.toggleSplit() }
    Shortcut { sequence: theme.shortcutFor("toggleSidebar"); onActivated: sidebar.expanded = !sidebar.expanded }
    Shortcut { sequences: window.keysFor("zoomIn", ["Ctrl++"]); enabled: window.activeView !== "file"; onActivated: quickLook && quickLook.visible && quickLook.zoomable ? quickLook.zoomBy(1.25) : viewPrefs.zoom(1) }
    Shortcut { sequences: window.keysFor("zoomOut", ["Ctrl+-"]); enabled: window.activeView !== "file"; onActivated: quickLook && quickLook.visible && quickLook.zoomable ? quickLook.zoomBy(0.8) : viewPrefs.zoom(-1) }
    Shortcut { sequence: theme.shortcutFor("zoomReset"); enabled: window.activeView !== "file"; onActivated: quickLook && quickLook.visible && quickLook.zoomable ? quickLook.resetZoom() : viewPrefs.setZoom(2) }
    Shortcut { sequence: theme.shortcutFor("viewGrid"); onActivated: viewPrefs.setView("grid") }
    Shortcut { sequence: theme.shortcutFor("viewList"); onActivated: viewPrefs.setView("list") }
    Shortcut { sequence: theme.shortcutFor("viewBookshelf"); onActivated: viewPrefs.setView("bookshelf") }
    Shortcut { sequence: theme.shortcutFor("bookmark"); enabled: engine.location_kind === "dir"; onActivated: core.add_bookmark(engine.current_path) }
    Shortcut { sequence: theme.shortcutFor("copyPath"); enabled: window.gridKeyboardReady; onActivated: window.copyPathOfSelection() }
    Shortcut {
        sequences: [theme.shortcutFor("properties"), "Alt+Enter"]
        enabled: window.gridKeyboardReady || !!(window.propsDialog && window.propsDialog.visible)
        onActivated: {
            if (window.propsDialog && window.propsDialog.visible) {
                window.propsDialog.close();
                return;
            }
            var p = window.selectedPaths();
            window.showProperties(p.length > 0 ? p : [engine.current_path]);
        }
    }
    Shortcut { sequence: theme.shortcutFor("quit"); onActivated: window.close() }

    // In-app updates: check at startup and every six hours. With auto-update
    // on (the default), a newer build is downloaded for the next launch.
    function checkForUpdates() {
        core.start_update(core.get_setting("autoUpdate") !== "false");
    }
    function maybeShowUpdateNotes() {
        if (typeof core === "undefined" || !core)
            return;
        var status = {};
        try {
            status = JSON.parse(core.update_status_json() || "{}");
        } catch (e) {
            return;
        }
        var version = status.notes_version || "";
        var notes = status.notes || "";
        if (version.length === 0 || version !== (status.label || "") || notes.trim().length === 0)
            return;
        if ((core.get_setting("seenUpdateNotes") || "") === version)
            return;
        core.set_setting("seenUpdateNotes", version);
        var remote = status.remote || "";
        var url = remote.length === 0 ? "" : "https://github.com/m-uvex/loaf-fm/releases/tag/"
            + (status.channel === "nightly" ? "nightly" : remote);
        openLazy(updateNotesLoader, "showFor", [version, notes, url]);
    }
    property string lastUpdateState: ""
    Timer { interval: 15000; running: true; onTriggered: window.checkForUpdates() }
    Timer { interval: 6 * 60 * 60 * 1000; running: true; repeat: true; onTriggered: window.checkForUpdates() }
    Timer { interval: 3000; running: true; onTriggered: window.maybeShowUpdateNotes() }
    Timer {
        interval: 5000
        running: true
        repeat: true
        onTriggered: {
            var status = JSON.parse(core.update_status_json() || "{}");
            // The first reading only records what was already there; a
            // toast is for an update finished while this window is open.
            if (window.lastUpdateState !== "" && status.state === "ready" && window.lastUpdateState !== "ready")
                window.toast("info", status.message);
            window.lastUpdateState = status.state;
        }
    }
    Shortcut { sequence: "Shift+Up"; enabled: window.gridKeyboardReady; onActivated: { window.keyboardNavActive = true; window.activePane.moveSelection(0, -1, true); } }
    Shortcut { sequence: "Shift+Down"; enabled: window.gridKeyboardReady; onActivated: { window.keyboardNavActive = true; window.activePane.moveSelection(0, 1, true); } }
    Shortcut { sequence: "Shift+Left"; enabled: window.gridKeyboardReady && !window.activePane.isList(); onActivated: { window.keyboardNavActive = true; window.activePane.moveSelection(-1, 0, true); } }
    Shortcut { sequence: "Shift+Right"; enabled: window.gridKeyboardReady && !window.activePane.isList(); onActivated: { window.keyboardNavActive = true; window.activePane.moveSelection(1, 0, true); } }
    Shortcut { sequence: "Shift+Home"; enabled: window.gridKeyboardReady; onActivated: { window.keyboardNavActive = true; window.activePane.selectRow(0, false, true); window.activePane.ensureVisible(0); } }
    Shortcut { sequence: "Shift+End"; enabled: window.gridKeyboardReady; onActivated: { window.keyboardNavActive = true; window.activePane.selectRow(engine.item_count - 1, false, true); window.activePane.ensureVisible(engine.item_count - 1); } }

    // Mouse back / forward buttons.
    MouseArea {
        anchors.fill: parent
        z: 0
        acceptedButtons: Qt.BackButton | Qt.ForwardButton
        onPressed: function(mouse) {
            if (mouse.button === Qt.BackButton)
                window.goBack();
            else if (mouse.button === Qt.ForwardButton && engine.can_go_forward)
                engine.go_forward();
        }
    }

    Item {
        id: globalKeyHandler
        anchors.fill: parent
        focus: true
        z: -100

        Keys.onPressed: function(event) {
            if (window.anyModalOpen)
                return;
            if (event.key === Qt.Key_Escape) {
                if (window.searchActive) {
                    window.leaveSearch();
                } else if (window.activePane.selectedCount > 0) {
                    window.activePane.clearSelection();
                } else if (window.isAuxView) {
                    window.showFiles();
                }
                window.keyboardNavActive = false;
                event.accepted = true;
                return;
            }
            if (window.gridKeyboardReady) {
                var shift = !!(event.modifiers & Qt.ShiftModifier);
                var pane = window.activePane;
                switch (event.key) {
                case Qt.Key_Up:
                    window.keyboardNavActive = true; pane.moveSelection(0, -1, shift); event.accepted = true; return;
                case Qt.Key_Down:
                    window.keyboardNavActive = true; pane.moveSelection(0, 1, shift); event.accepted = true; return;
                case Qt.Key_Left:
                    if (!pane.isList()) { window.keyboardNavActive = true; pane.moveSelection(-1, 0, shift); event.accepted = true; return; }
                    break;
                case Qt.Key_Right:
                    if (!pane.isList()) { window.keyboardNavActive = true; pane.moveSelection(1, 0, shift); event.accepted = true; return; }
                    break;
                case Qt.Key_Home:
                    window.keyboardNavActive = true; pane.selectRow(0, false, shift); pane.ensureVisible(0); event.accepted = true; return;
                case Qt.Key_End:
                    window.keyboardNavActive = true;
                    pane.selectRow(engine.item_count - 1, false, shift);
                    pane.ensureVisible(engine.item_count - 1);
                    event.accepted = true;
                    return;
                case Qt.Key_Return:
                case Qt.Key_Enter:
                    pane.openSelected(); event.accepted = true; return;
                }
            }
            // Printable keys go to the search box, and the start of a path to
            // the path bar. Some layouts only have "~" as a dead key.
            var plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
            if (!plain || searchInput.activeFocus || ["files", "pc", "device"].indexOf(window.activeView) < 0)
                return;
            if (event.text === "/" || event.text === "~" || event.key === Qt.Key_Dead_Tilde) {
                window.startEditingPath(event.text === "/" ? "/" : "~/");
                event.accepted = true;
            } else if (event.text.length > 0 && event.text.charCodeAt(0) > 32 && event.key !== Qt.Key_Delete) {
                searchInput.forceActiveFocus();
                searchInput.text += event.text;
                searchInput.cursorPosition = searchInput.text.length;
                window.searchTyped();
                event.accepted = true;
            }
        }
    }

    LoafCore {
        id: core
        onDrives_jsonChanged: {
            if (window.activeView === "device")
                window.pageDevice = window.liveDevice(window.pageDevice) || window.pageDevice;
            if (window.pendingMountDevice.length > 0) {
                var drives = JSON.parse(core.drives_json || "[]");
                var present = drives.some(function(d) {
                    return d.device === window.pendingMountDevice || d.crypt_device === window.pendingMountDevice;
                });
                if (!present)
                    window.cancelDriveOpen();
            }
        }
        onNotify: function(kind, text) { window.toast(kind, text); }
        onMtp_preview_ready: function(path) { openQuickLook(path, window.currentPreviewAnchor()); }
        onOperation_finished: function(kind, ok, resultJson) {
            var r = null;
            try { r = JSON.parse(resultJson); } catch (e) { r = null; }
            if (kind === "trash" && r && r.failed && r.failed.length > 0) {
                var failed = r.failed;
                window.askConfirm(qsTr("Can't move to the trash"),
                    qsTr("%n item(s) can't be put in the trash on this drive. Delete it permanently instead?", "", failed.length),
                    qsTr("Delete Permanently"),
                    function() { core.delete_items(JSON.stringify(failed)); });
            }
            if (r && r.reload_drives)
                core.load_drives();
            if (r && r.mtp) {
                pane0.engine.refresh();
                if (pane1Loader.item) pane1Loader.item.engine.refresh();
                if (ok && r.mode === "move") {
                    var clip = nativeBridge.clipboardFiles();
                    if (clip.cut && JSON.stringify(clip.paths) === JSON.stringify(r.sources)) nativeBridge.clearClipboardIfOurs();
                }
                if (ok && r.mode === "move" && JSON.stringify(r.sources) === JSON.stringify(window.mtpClipboardPaths)) {
                    window.mtpClipboardPaths = [];
                    window.mtpClipboardCut = false;
                    window.cutSet = {};
                }
            }
            if (kind === "drive") {
                if (r && (r.action === "mount" || r.action === "unlock")
                        && window.pendingMountDevice.length > 0 && r.device === window.pendingMountDevice) {
                    // A wrong password reopens the existing prompt; retain the
                    // user's navigation request for the authenticated retry.
                    var retrying = !ok && r.action === "unlock" && window.lazyVisible(passwordModalLoader)
                        && passwordModalLoader.item.request.device === r.device;
                    if (!retrying) {
                        var inNewTab = window.pendingMountInNewTab;
                        window.cancelDriveOpen();
                        if (ok && r.mount_point) {
                            if (inNewTab)
                                window.newTab(r.mount_point);
                            else {
                                window.showFiles();
                                searchInput.text = "";
                                engine.set_path(r.mount_point);
                            }
                        }
                    }
                }
            }
            if (r && r.created && r.created.length > 0) {
                // Select what was just created in the pane showing its folder.
                var parent = r.created[0].substring(0, r.created[0].lastIndexOf("/"));
                if (window.activePane.engine.current_path === parent)
                    window.activePane.pendingSelect = r.created;
            }
            // Views that aren't watched directly (trash on other drives,
            // recent, starred) refresh after operations.
            var kinds = pane1Loader.item ? [pane0, pane1Loader.item] : [pane0];
            for (var i = 0; i < kinds.length; ++i) {
                var lk = kinds[i].engine.location_kind;
                if (lk !== "dir" && lk !== "search")
                    kinds[i].engine.refresh();
            }
        }
        onPath_completions_ready: function(text, json) { pathInput.showCompletions(text, JSON.parse(json)); }
        onPassword_required: function(json) { window.openPassword(JSON.parse(json)); }
        onSmb_mounted: function(profileId, path) {
            window.showFiles();
            searchInput.text = "";
            engine.set_path(path);
        }
        onShare_link_ready: function(shareId, url) {
            shareDialogLoader.active = true;
            shareDialogLoader.item.showReady(shareId);
        }
        onShare_link_error: function(message) {
            var text = theme.resolveRustMessage(message);
            if (shareDialogLoader.item && shareDialogLoader.item.visible)
                shareDialogLoader.item.showError(text);
            else
                window.toast("error", qsTr("Could not share via link: %1").arg(text));
        }
        onRclone_link_ready: function(url) {
            nativeBridge.setClipboardText(url);
            window.toast("info", qsTr("rclone link copied to clipboard"));
        }
        onStarred_changed: {
            pane0.engine.reload_starred();
            if (pane1Loader.item)
                pane1Loader.item.engine.reload_starred();
        }
    }

    // Re-scan the LAN periodically so a NAS that was asleep at startup still
    // shows up without the user opening Settings.
    Timer {
        interval: 300000
        repeat: true
        running: theme.smbAutoDiscovery
        onTriggered: core.refresh_smb_discovery()
    }

    // Refresh drives periodically to pick up KDE Connect connect/disconnect.
    Timer {
        interval: 15000
        repeat: true
        running: true
        onTriggered: core.load_drives()
    }

    Theme {
        id: theme
        // Archives open like folders on double click.
        property bool browseArchives: true
    }


    // Decorative background blobs (skipped in low-power mode, when background is translucent, or when disabled).
    Item {
        anchors.fill: parent
        visible: !theme.lowPower && theme.showBackgroundShapes && theme.effectiveBackgroundOpacity >= 0.98
        Rectangle {
            width: 420; height: 220; radius: theme.pillRadius(width, height); x: -40; y: -50
            color: theme.primaryContainer
            opacity: theme.isDark ? 0.22 : 0.35
        }
        Rectangle {
            width: 380; height: 380; radius: theme.scaledRadius(190)
            x: parent.width - 280; y: parent.height - 300
            color: theme.secondaryContainer
            opacity: theme.isDark ? 0.18 : 0.28
        }
    }

    // The settings tab is part of the URL: settings://behavior and friends.
    // Order matches the `index` ids in SettingsView.mainTabsModel.
    readonly property var settingsSlugs: ["appearance", "text", "files", "behavior", "apps",
        "accessibility", "network", "share", "shortcuts", "experimental", "about", "sync"]

    // A folder the Sync settings page should offer to add, set from
    // "Sync with Syncthing…" and taken (cleared) by the page.
    property string syncFolderRequest: ""
    function syncWithSyncthing(path) {
        openLazy(syncthingDialogLoader, "openFor", [path]);
    }

    function settingsUrl() {
        return "settings://" + (settingsSlugs[window.settingsTab] || settingsSlugs[0]);
    }

    function settingsTabName() {
        var names = [qsTr("Appearance"), qsTr("Text & Language"), qsTr("Files & Views"), qsTr("Behavior"),
                     qsTr("Default Apps"), qsTr("Accessibility"), qsTr("Network"), qsTr("Share"),
                     qsTr("Shortcuts"), qsTr("Experimental"), qsTr("About Loaf")];
        return names[window.settingsTab] || names[0];
    }

    // `typed` starts a new path instead of editing the current one.
    function startEditingPath(typed) {
        var start = typeof typed === "string" ? typed : "";
        pathInput.text = start || (window.activeView === "pc" ? "pc://"
            : window.activeView === "device" ? ""
            : (window.activeView === "settings" ? window.settingsUrl()
            : (["dir", "mtp", "archive", "search"].indexOf(engine.location_kind) >= 0
                ? engine.current_path : "")));
        pathInput.typedText = pathInput.text;
        isEditingPath = true;
        pathInput.forceActiveFocus();
        if (start) {
            pathInput.cursorPosition = start.length;
            pathInput.requestCompletions();
        } else {
            pathInput.selectAll();
        }
    }

    function stopEditingPath() {
        isEditingPath = false;
        globalKeyHandler.forceActiveFocus();
    }

    function commitPathEdit(path) {
        var raw = typeof path === "string" ? path : pathInput.text.trim();
        if (raw.length === 0) {
            stopEditingPath();
            return;
        }
        if (raw === "pc" || raw === "pc://" || raw === "pc:///" || raw === "thispc://" || raw === "computer:///") {
            window.activeView = "pc";
            window.markCurrentTab("pc", core.pc_name || core.hostname || qsTr("This PC"));
        } else if (raw === "settings" || raw.indexOf("settings://") === 0) {
            window.activeView = "settings";
            window.markCurrentTab("settings", qsTr("Settings"));
            var slug = raw.replace(/^settings:\/*/, "");
            if (slug === "interface") slug = "appearance"; // pre-reorg URL
            window.settingsTab = Math.max(0, window.settingsSlugs.indexOf(slug));
            if (settingsLoader.item)
                settingsLoader.item.activeTab = window.settingsTab;
        } else if (engine.set_path(raw)) {
            showFiles();
        } else {
            var file = engine.typed_file(raw);
            if (file.length > 0) {
                showFiles();
                var folder = file.substring(0, file.lastIndexOf("/")) || "/";
                if (engine.current_path !== folder || engine.location_kind !== "dir")
                    engine.set_path(folder);
                activePane.pendingSelect = [file];
            } else if (!openServerAddress(raw)) {
                // Stays open: a typo is easier to fix than to type again.
                window.toast("error", qsTr("Cannot navigate to “%1”").arg(raw));
                pathInput.forceActiveFocus();
                return;
            }
        }
        stopEditingPath();
    }

    // "sftp://me@host/folder" fills in the network drive form.
    function openServerAddress(address) {
        var m = /^(smb|sftp|ssh|ftps?|davs?|webdavs?):\/\/(?:([^@\/]*)@)?([^\/:]+)(?::(\d+))?\/?(.*)$/i.exec(address);
        if (!m)
            return false;
        var scheme = m[1].toLowerCase();
        var share = m[5];
        try { share = decodeURIComponent(share); } catch (e) { }
        openNetworkEditor({
            protocol: scheme === "ssh" ? "sftp" : (scheme.indexOf("dav") >= 0 ? "webdav" : (scheme === "ftps" ? "ftp" : scheme)),
            // Never a password typed as "user:password@host".
            username: (m[2] || "").split(":")[0],
            server: m[3],
            port: m[4] ? parseInt(m[4]) : 0,
            share: share,
            ssl: /s$/.test(scheme)
        });
        return true;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10
        z: 1
        RowLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.topMargin: 14
            Layout.leftMargin: 20
            Layout.rightMargin: 20
            spacing: window.width < 760 ? 8 : 10

            Rectangle {
                id: adminBadge
                visible: nativeBridge.isAdmin
                Layout.preferredWidth: adminRow.implicitWidth + 24
                Layout.preferredHeight: 42
                radius: theme.pillRadius(width, height)
                color: theme.dangerContainer
                RowLayout {
                    id: adminRow
                    anchors.centerIn: parent
                    spacing: 8
                    LoafIcon { name: "shield-check"; size: 18; color: theme.danger }
                    Text { text: qsTr("Admin"); color: theme.danger; font.pixelSize: theme.fs(14); font.bold: true }
                }
            }
            Rectangle {
                id: navChip
                Layout.preferredHeight: 42
                radius: theme.pillRadius(width, height)
                color: theme.backdropSurface(theme.surfaceContainer)
                // Ruleset: every floating pill carries a 1px outlineVariant
                // border at rest; focus/active upgrades to 2px primary.
                border.width: 1
                border.color: theme.outlineAlpha(theme.outlineVariant)
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                readonly property bool canBack: engine.can_go_back || window.isAuxView || window.searchActive
                readonly property bool canForward: engine.can_go_forward && !window.isAuxView
                readonly property bool showBack: theme.toolbarOperations !== "hidden"
                readonly property bool showForward: theme.toolbarOperations === "always"
                    || (theme.toolbarOperations === "auto" && canForward)
                readonly property bool showRefresh: window.activeView !== "settings"
                readonly property int actionCount: (showBack ? 1 : 0) + (showForward ? 1 : 0) + (showRefresh ? 1 : 0)
                visible: actionCount > 0
                Layout.preferredWidth: actionCount === 1 ? 44 : (36 * actionCount + 10)
                Layout.minimumWidth: Layout.preferredWidth
                opacity: (canBack || canForward || showRefresh) ? 1.0 : 0.45

                RowLayout {
                    anchors.centerIn: parent
                    spacing: 2
                    TopIconButton {
                        visible: navChip.showBack
                        iconName: "caret-left"
                        systemIcon: "go-previous-symbolic"
                        enabled: navChip.canBack
                        accessibleName: qsTr("Back")
                        onClicked: window.goBack()
                    }
                    TopIconButton {
                        visible: navChip.showForward
                        enabled: navChip.canForward
                        iconName: "caret-right"
                        systemIcon: "go-next-symbolic"
                        accessibleName: qsTr("Forward")
                        onClicked: engine.go_forward()
                    }
                    TopIconButton {
                        id: refreshToolbarButton
                        visible: navChip.showRefresh
                        iconName: "arrow-clockwise"
                        systemIcon: "view-refresh-symbolic"
                        accessibleName: qsTr("Refresh")
                        activeFocusOnTab: true
                        Keys.onSpacePressed: clicked()
                        Keys.onReturnPressed: clicked()
                        Keys.onEnterPressed: clicked()
                        onClicked: window.refreshCurrentView()
                    }
                }
            }

            Rectangle {
                id: windowTabsChip
                visible: theme.showNewTabButton || theme.showNewWindowButton
                Layout.preferredHeight: 42
                Layout.preferredWidth: (theme.showNewTabButton && theme.showNewWindowButton) ? 82 : 44
                Layout.minimumWidth: Layout.preferredWidth
                radius: theme.pillRadius(width, height)
                color: theme.backdropSurface(theme.surfaceContainer)
                border.width: 1
                border.color: theme.outlineAlpha(theme.outlineVariant)
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }

                RowLayout {
                    anchors.centerIn: parent
                    spacing: 2
                    TopIconButton {
                        id: newTabToolbarButton
                        visible: theme.showNewTabButton
                        iconName: "tabs"
                        systemIcon: "tab-new-symbolic"
                        accessibleName: qsTr("New tab (Ctrl+T)")
                        activeFocusOnTab: true
                        Keys.onSpacePressed: clicked()
                        Keys.onReturnPressed: clicked()
                        Keys.onEnterPressed: clicked()
                        onClicked: window.newTab((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "")
                    }
                    TopIconButton {
                        id: newWindowToolbarButton
                        visible: theme.showNewWindowButton
                        iconName: "app-window"
                        systemIcon: "window-new-symbolic"
                        accessibleName: qsTr("New window (Ctrl+N)")
                        activeFocusOnTab: true
                        Keys.onSpacePressed: clicked()
                        Keys.onReturnPressed: clicked()
                        Keys.onEnterPressed: clicked()
                        onClicked: core.open_new_window((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "")
                    }
                }
            }

            // Path bar: breadcrumbs, or a text field (Ctrl+L) with Tab completion.
            Rectangle {
                id: pathBar
                Layout.fillWidth: true
                Layout.minimumWidth: 140
                Layout.preferredHeight: 42
                radius: theme.pillRadius(width, height)
                color: theme.backdropSurface(window.isEditingPath ? theme.surfaceContainerHighest : theme.surfaceContainer)
                border.width: window.isEditingPath ? 2 : 1
                border.color: window.isEditingPath ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
                clip: true

                MouseArea {
                    id: pathBarMouse
                    anchors.fill: parent
                    enabled: !window.isEditingPath
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: Qt.IBeamCursor
                    onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                            if (engine.location_kind === "dir") {
                                var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                window.openLazy(crumbMenuLoader, "showFor", [engine.current_path, pt.x, pt.y]);
                            }
                        } else {
                            window.startEditingPath();
                        }
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 6
                    spacing: 8
                    visible: window.isEditingPath || theme.pathBarMode === "text"

                    LoafIcon {
                        name: window.activeView === "pc"
                            ? (core.device_type === "laptop" ? "laptop" : "desktop")
                            : window.activeView === "device" ? (window.pageDevice.icon || "device-mobile")
                            : (window.activeView === "settings"
                                ? "gear"
                                : (engine.location_kind === "search" ? "magnifying-glass" : "folder"))
                        size: 16
                        color: theme.primary
                    }
                    TextInput {
                        id: pathInput
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: window.isEditingPath
                        color: theme.textMain
                        font.pixelSize: theme.fs(13)
                        font.family: theme.monoFont
                        selectByMouse: true
                        verticalAlignment: TextInput.AlignVCenter
                        clip: true
                        Accessible.role: Accessible.EditableText
                        Accessible.name: qsTr("Location")
                        // What was typed, without a completion filled in after it.
                        property string typedText: ""
                        // A letter was added at the end, so there is something to
                        // complete. Filling in after Backspace would undo it.
                        property bool typedForward: false
                        property bool tabWaiting: false

                        function requestCompletions() {
                            var kind = engine.location_kind;
                            core.request_path_completions(typedText,
                                kind === "dir" || kind === "search" ? engine.current_path : "/", engine.show_hidden);
                        }
                        function fill(newText) {
                            text = newText;
                            typedText = newText;
                            typedForward = false;
                            cursorPosition = newText.length;
                            requestCompletions();
                        }
                        function showCompletions(forText, found) {
                            if (!window.isEditingPath || forText !== typedText)
                                return;
                            // Nothing to offer once the only match is all typed.
                            var done = found.items.length === 1 && found.items[0].text === typedText;
                            completions.show(done ? [] : found.items);
                            if (tabWaiting) {
                                tabWaiting = false;
                                if (found.common.length >= typedText.length && found.common !== typedText)
                                    fill(found.common);
                            } else if (typedForward && text === typedText && cursorPosition === text.length
                                    && found.inline.length > typedText.length) {
                                text = found.inline;
                                select(typedText.length, text.length);
                            }
                        }

                        onTextEdited: {
                            typedForward = text.length > typedText.length && cursorPosition === text.length;
                            typedText = text;
                            tabWaiting = false;
                            requestCompletions();
                        }
                        onVisibleChanged: if (!visible) { tabWaiting = false; completions.show([]); }
                        Keys.onReturnPressed: window.commitPathEdit(completions.currentItem ? completions.currentItem.text : undefined)
                        Keys.onEnterPressed: window.commitPathEdit(completions.currentItem ? completions.currentItem.text : undefined)
                        Keys.onEscapePressed: window.stopEditingPath()
                        Keys.onUpPressed: completions.move(-1)
                        Keys.onDownPressed: completions.move(1)
                        Keys.onTabPressed: function(event) {
                            event.accepted = true;
                            if (completions.currentItem) {
                                fill(completions.currentItem.text);
                            } else if (text !== typedText) {
                                fill(text);
                            } else {
                                tabWaiting = true;
                                requestCompletions();
                            }
                        }
                        onActiveFocusChanged: {
                            if (!activeFocus && window.isEditingPath) {
                                Qt.callLater(function() {
                                    // Kept while another window has the focus, so a
                                    // path can be copied over from there.
                                    if (window.isEditingPath && !pathInput.activeFocus && window.active)
                                        window.isEditingPath = false;
                                });
                            }
                        }
                    }
                    // Read-only path mirror for "text only" mode.
                    Text {
                        visible: !window.isEditingPath
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        text: window.activeView === "pc"
                            ? "pc://"
                            : window.activeView === "device" ? window.deviceTitle
                            : (window.activeView === "settings"
                                ? window.settingsUrl()
                                : ((engine.location_kind === "dir" || engine.location_kind === "archive" || engine.location_kind === "mtp")
                                    ? engine.current_path : engine.location_kind + "://"))
                        color: theme.textMain
                        font.pixelSize: theme.fs(13)
                        font.family: theme.monoFont
                        elide: Text.ElideMiddle
                        verticalAlignment: Text.AlignVCenter
                        Accessible.role: Accessible.StaticText
                        Accessible.name: qsTr("Current location")
                    }
                    TopIconButton {
                        visible: window.isEditingPath
                        iconName: "check"
                        accessibleName: qsTr("Go")
                        onClicked: window.commitPathEdit()
                    }
                }

                PathCompletions {
                    id: completions
                    bar: pathBar
                    onPicked: function(item) { window.commitPathEdit(item.text); }
                }

                FontMetrics { id: crumbMetrics; font.pixelSize: theme.fs(12); font.bold: true }

                ListView {
                    id: breadcrumbs
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    orientation: ListView.Horizontal
                    spacing: 4
                    clip: true
                    visible: !window.isEditingPath && window.activeView === "files" && theme.pathBarMode !== "text"
                    model: JSON.parse(engine.breadcrumbs_json || "[]")
                    // The folder being shown; any after it are where "forward" goes.
                    readonly property int currentCrumb: {
                        for (var i = 1; i < model.length; ++i) {
                            if (model[i].is_forward)
                                return i - 1;
                        }
                        return model.length - 1;
                    }
                    // Measured from the names, not the laid out crumbs, which
                    // are shorter once this shortens them.
                    readonly property bool tight: {
                        var w = 0;
                        for (var i = 0; i < model.length; ++i)
                            w += crumbMetrics.advanceWidth(model[i].name) + 41 + (model[i].is_root_place ? 21 : 0);
                        return w > width;
                    }
                    function showCurrent() {
                        positionViewAtEnd();
                        positionViewAtIndex(currentCrumb, ListView.Contain);
                    }
                    onModelChanged: Qt.callLater(showCurrent)
                    onWidthChanged: Qt.callLater(showCurrent)
                    // All crumbs stay loaded, so the width is known, not guessed.
                    cacheBuffer: 100000
                    onContentWidthChanged: Qt.callLater(showCurrent)
                    interactive: contentWidth > width

                    WheelHandler {
                        enabled: breadcrumbs.interactive
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        onWheel: function(event) {
                            var d = event.angleDelta.x || event.angleDelta.y;
                            breadcrumbs.contentX = Math.max(breadcrumbs.originX,
                                Math.min(breadcrumbs.originX + breadcrumbs.contentWidth - breadcrumbs.width, breadcrumbs.contentX - d));
                        }
                    }
                    boundsBehavior: Flickable.StopAtBounds

                    add: Transition {
                        enabled: theme.animate
                        ParallelAnimation {
                            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
                            NumberAnimation { property: "scale"; from: 0.8; to: 1.0; duration: 200; easing.type: Easing.OutBack }
                        }
                    }
                    displaced: Transition {
                        enabled: theme.animate
                        NumberAnimation { properties: "x,y"; duration: 220; easing.type: Easing.OutCubic }
                    }

                    delegate: RowLayout {
                        id: crumbDelegate
                        required property var modelData
                        required property int index
                        height: breadcrumbs.height
                        spacing: 4

                        Item {
                            id: chip
                            Layout.preferredHeight: 32
                            Layout.preferredWidth: chipRow.implicitWidth + 22
                            readonly property var nextCrumb: breadcrumbs.model[crumbDelegate.index + 1]
                            readonly property bool isCurrent: !crumbDelegate.modelData.is_forward && (!nextCrumb || nextCrumb.is_forward)
                            readonly property bool dropHover: crumbDrop.containsDrag && crumbDrop.path === crumbDelegate.modelData.path
                            Accessible.role: Accessible.Button
                            Accessible.name: crumbDelegate.modelData.name

                            Rectangle {
                                anchors.fill: parent
                                radius: theme.pillRadius(width, height)
                                color: chip.dropHover ? theme.primaryContainer
                                    : (crumbDelegate.modelData.is_forward ? "transparent" : (chip.isCurrent ? theme.secondaryContainer : theme.hoverOverlay))
                                border.color: chip.dropHover ? theme.primary : (crumbDelegate.modelData.is_forward ? theme.outlineAlpha(theme.outline) : "transparent")
                                border.width: (chip.dropHover || crumbDelegate.modelData.is_forward) ? 1 : 0
                                opacity: (chip.dropHover || chip.isCurrent || crumbDelegate.modelData.is_forward || chipMouse.containsMouse) ? 1.0 : 0.0
                                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
                            }

                            RowLayout {
                                id: chipRow
                                anchors.centerIn: parent
                                spacing: 6
                                LoafIcon {
                                    visible: crumbDelegate.modelData.is_root_place && theme.iconSource === "phosphor"
                                    name: crumbDelegate.modelData.icon || "folder"
                                    size: 15
                                    color: chip.isCurrent ? theme.secondaryContainerFg : theme.textMain
                                }
                                Image {
                                    visible: crumbDelegate.modelData.is_root_place && theme.iconSource !== "phosphor"
                                    source: visible ? window.systemIcon(crumbDelegate.modelData.system_icon || "folder") : ""
                                    Layout.preferredWidth: 15
                                    Layout.preferredHeight: 15
                                    sourceSize.width: 32
                                    sourceSize.height: 32
                                    fillMode: Image.PreserveAspectFit
                                }
                                Text {
                                    id: chipLabel
                                    text: crumbDelegate.modelData.name
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    Layout.maximumWidth: !breadcrumbs.tight ? -1
                                        : (chip.isCurrent ? Math.max(120, breadcrumbs.width - 140) : theme.fs(12) * 7)
                                    color: crumbDelegate.modelData.is_forward ? theme.textMuted
                                        : (chip.isCurrent ? theme.secondaryContainerFg : (chipMouse.containsMouse ? theme.textMain : theme.textMuted))
                                    font.pixelSize: theme.fs(12)
                                    font.bold: chip.isCurrent
                                }
                            }

                            MouseArea {
                                id: chipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                                onEntered: if (chipLabel.truncated) tooltip.show(chip, crumbDelegate.modelData.name)
                                onExited: tooltip.hide(chip)
                                onClicked: function(m) {
                                    var path = crumbDelegate.modelData.path;
                                    if (m.button === Qt.MiddleButton) {
                                        window.openBackgroundTab(path);
                                    } else if (m.button === Qt.RightButton) {
                                        var pt = mapToItem(window.contentItem, m.x, m.y);
                                        window.openLazy(crumbMenuLoader, "showFor", [path, pt.x, pt.y]);
                                    } else if (m.modifiers & Qt.ControlModifier) {
                                        core.open_new_window(path);
                                    } else if (chip.isCurrent && !window.searchActive) {
                                        window.startEditingPath();
                                    } else {
                                        engine.set_path(path);
                                    }
                                }
                            }
                        }
                        LoafIcon {
                            visible: crumbDelegate.index < breadcrumbs.count - 1
                            name: "caret-right"
                            size: 11
                            color: theme.outline
                            Layout.alignment: Qt.AlignVCenter
                        }
                    }
                }

                // One for all crumbs: opening a folder replaces the crumbs, and a
                // drop area gone from under a resting pointer loses the drop.
                DropArea {
                    id: crumbDrop
                    anchors.fill: breadcrumbs
                    enabled: breadcrumbs.visible
                    keys: ["text/uri-list"]
                    // Folder of the crumb the drag is on.
                    property string path: ""

                    function follow(x) {
                        var i = breadcrumbs.indexAt(x + breadcrumbs.contentX, breadcrumbs.height / 2);
                        // Between two crumbs.
                        if (i < 0 && x < breadcrumbs.contentWidth)
                            return;
                        var p = i < 0 ? "" : breadcrumbs.model[i].path;
                        if (p.indexOf("/") !== 0)
                            p = "";
                        if (p === path)
                            return;
                        path = p;
                        dragManager.hoverTarget = "";
                        // Resting on a crumb opens it, like a folder in the view.
                        if (p.length > 0 && i !== breadcrumbs.currentCrumb)
                            dragManager.hover(p, window.engine);
                    }

                    onEntered: function(drag) { path = ""; follow(drag.x); }
                    onPositionChanged: function(drag) { follow(drag.x); }
                    onExited: {
                        if (dragManager.hoverTarget === path)
                            dragManager.hoverTarget = "";
                    }
                    onDropped: function(drop) {
                        dragManager.hoverTarget = "";
                        var dest = path;
                        var paths = window.urlsToPaths(drop.urls).filter(function(p) { return p !== dest; });
                        if (dest.length === 0 || paths.length === 0)
                            return;
                        var asCopy = (drop.source === dragProxy) ? dragManager.asCopy : (drop.proposedAction === Qt.CopyAction);
                        drop.accept(asCopy ? Qt.CopyAction : Qt.MoveAction);
                        if (dragManager.isRmb) {
                            var pt = crumbDrop.mapToItem(window.contentItem, drop.x, drop.y);
                            window.showRmbDropMenu(pt.x, pt.y, paths, dest);
                        } else {
                            window.handleDrop(paths, dest, asCopy);
                        }
                    }
                }

                // PC / Settings breadcrumbs: the place, then the settings tab.
                RowLayout {
                    id: placeCrumbs
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    // The gear alone says Settings when the tab's name needs the room.
                    readonly property bool tight: placeWord.implicitWidth + curChip.naturalWidth + 44 > width
                    spacing: 6
                    visible: window.activeView !== "files" && !window.isEditingPath && theme.pathBarMode !== "text"

                    RowLayout {
                        visible: window.activeView === "settings"
                        spacing: 6
                        LoafIcon { name: "gear"; size: 15; color: theme.textMuted }
                        Text {
                            id: placeWord
                            visible: !placeCrumbs.tight
                            text: qsTr("Settings")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(12)
                        }
                    }
                    LoafIcon {
                        visible: window.activeView === "settings"
                        name: "caret-right"
                        size: 11
                        color: theme.outline
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Rectangle {
                        id: curChip
                        readonly property real naturalWidth: curCrumb.implicitWidth + 20
                        Layout.preferredHeight: 30
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: naturalWidth
                        Layout.maximumWidth: naturalWidth
                        radius: theme.pillRadius(width, height)
                        color: theme.secondaryContainer
                        RowLayout {
                            id: curCrumb
                            anchors.centerIn: parent
                            width: parent.width - 20
                            spacing: 6
                            LoafIcon {
                                visible: window.activeView === "pc" || window.activeView === "device"
                                name: window.activeView === "device" ? (window.pageDevice.icon || "device-mobile")
                                    : core.device_type === "laptop" ? "laptop" : "desktop"
                                size: 15
                                color: theme.secondaryContainerFg
                            }
                            FileIcon {
                                visible: window.activeView === "file"
                                path: visible && window.tabs[window.currentTab] ? (window.tabs[window.currentTab].filePath || "") : ""
                                size: 16
                                color: theme.secondaryContainerFg
                            }
                            Text {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: window.activeView === "pc"
                                    ? (core.pc_name || core.hostname || qsTr("This PC"))
                                    : window.activeView === "device" ? window.deviceTitle
                                    : window.activeView === "file" ? window.currentFileTitle()
                                    : window.settingsTabName()
                                color: theme.secondaryContainerFg
                                font.pixelSize: theme.fs(12)
                                font.bold: true
                            }
                        }
                    }
                    Item { Layout.fillWidth: true }
                }
            }

            // Search: typing filters this folder; the pills search below
            // this folder or the whole home folder in the background.
            Rectangle {
                id: searchBar
                visible: window.activeView !== "file"
                Layout.fillWidth: true
                Layout.preferredHeight: 42
                Layout.preferredWidth: (searchInput.activeFocus || engine.is_searching_everywhere)
                    ? (window.width < 900 ? 280 : 380) : (window.width < 900 ? 180 : 220)
                Layout.minimumWidth: window.width < 760 ? 80 : 120
                Layout.maximumWidth: searchBar.Layout.preferredWidth
                radius: theme.pillRadius(width, height)
                color: theme.backdropSurface(searchInput.activeFocus ? theme.surfaceContainerHighest : theme.surfaceContainer)
                border.width: searchInput.activeFocus ? 2 : 1
                border.color: searchInput.activeFocus ? theme.primary : theme.outlineAlpha(theme.outlineVariant)

                Behavior on Layout.preferredWidth { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }

                RowLayout {
                    id: searchRow
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 6
                    spacing: 6

                    LoafIcon {
                        name: engine.searching ? "hourglass" : "magnifying-glass"
                        size: 16
                        color: searchInput.activeFocus ? theme.primary : theme.outline
                    }

                    TextInput {
                        id: searchInput
                        Layout.fillWidth: true
                        color: theme.textMain
                        font.pixelSize: theme.fs(13)
                        selectByMouse: true
                        clip: true
                        verticalAlignment: TextInput.AlignVCenter
                        Accessible.role: Accessible.EditableText
                        Accessible.name: qsTr("Search")

                        Text {
                            text: window.activeView === "settings" ? qsTr("Search settings…")
                                : (window.activeView === "pc" || window.activeView === "device" || window.searchScope === "home" ? qsTr("Search everywhere…")
                                : (window.searchScope === "folder" && window.canSearchSubfolders ? qsTr("Search subfolders…")
                                : qsTr("Filter this folder…")))
                            color: theme.outline
                            font.pixelSize: theme.fs(13)
                            visible: !searchInput.text && !searchInput.preeditText
                            width: parent.width
                            elide: Text.ElideRight
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        onTextEdited: window.searchTyped()
                        Keys.onEscapePressed: function(event) {
                            if (window.activeView === "files")
                                window.leaveSearch();
                            else
                                text = "";
                            globalKeyHandler.forceActiveFocus();
                            event.accepted = true;
                        }
                        Keys.onDownPressed: function(event) {
                            if (window.activeView !== "files")
                                return;
                            window.keyboardNavActive = true;
                            // The best match is already selected: step onto it.
                            if (!window.activePane.selectionIsAutomatic)
                                window.activePane.moveSelection(0, 1, false);
                            window.activePane.autoSelected = "";
                            globalKeyHandler.forceActiveFocus();
                            event.accepted = true;
                        }
                        Keys.onEnterPressed: function(event) { openResult(event); }
                        Keys.onReturnPressed: function(event) { openResult(event); }
                        function openResult(event) {
                            event.accepted = true;
                            if (window.activeView !== "files")
                                return;
                            // What is listed still belongs to the text before.
                            if (searchDebounce.running) {
                                window.applySearch();
                                return;
                            }
                            if (window.activePane.selectedCount === 0 && engine.item_count > 0)
                                window.activePane.selectRow(0, false, false);
                            window.activePane.openSelected();
                        }
                    }

                    // Keep the box in step with the pane: navigating clears the
                    // filter in the backend, and each pane/tab has its own.
                    function syncSearchBox() {
                        if (window.activeView !== "files")
                            return;
                        // Not is_searching_everywhere: it changes a moment after
                        // the path does.
                        var running = engine.search_spec();
                        if (running.length > 0) {
                            var spec = JSON.parse(running);
                            // Same words apart from the space being typed after them.
                            if (searchInput.text.trim() !== spec.text.trim())
                                searchInput.text = spec.text;
                            if (spec.criteria !== window.searchCriteriaJson())
                                window.loadCriteria(JSON.parse(spec.criteria || "{}"));
                            window.searchScope = spec.everywhere ? "home" : "folder";
                            return;
                        }
                        if (searchInput.text !== engine.filter_text)
                            searchInput.text = engine.filter_text;
                        // Emptying the box is not leaving it: the next word is
                        // searched for in the same place.
                        if (engine.filter_text.length === 0 && !searchInput.activeFocus)
                            window.resetSearch();
                    }
                    Connections {
                        target: window.engine
                        function onFilter_textChanged() { searchRow.syncSearchBox(); }
                        function onCurrent_pathChanged() {
                            // Opening a folder ends the search, also when Enter
                            // opened it from the search box.
                            if (window.engine.search_spec().length === 0 && !window.emptyingSearch) {
                                if (searchInput.activeFocus)
                                    globalKeyHandler.forceActiveFocus();
                                window.resetSearch();
                            }
                            searchRow.syncSearchBox();
                        }
                        function onSearch_queryChanged() { Qt.callLater(searchRow.syncSearchBox); }
                        function onIs_searching_everywhereChanged() { Qt.callLater(searchRow.syncSearchBox); }
                    }
                    Connections {
                        target: window
                        function onActivePaneChanged() { window.resetSearch(); searchRow.syncSearchBox(); }
                    }
                    Connections {
                        target: theme
                        function onSearchSubfoldersChanged() { if (!window.searchActive) window.resetSearch(); }
                    }

                    Timer {
                        id: searchDebounce
                        interval: 180
                        onTriggered: window.applySearch()
                    }
                    TopIconButton {
                        id: searchSettingsBtn
                        visible: window.activeView === "files"
                        iconName: "sliders-horizontal"
                        small: true
                        accessibleName: qsTr("Search settings")
                        onClicked: {
                            if (window.searchMenuOpen)
                                searchSettingsMenuLoader.item.close();
                            else
                                window.openLazy(searchSettingsMenuLoader, "openMenu", []);
                        }
                        // Criteria narrow results without showing in the text.
                        Rectangle {
                            visible: window.hasAdvancedCriteria()
                            anchors.top: parent.top
                            anchors.right: parent.right
                            width: 7
                            height: 7
                            radius: 3.5
                            color: theme.primary
                        }
                    }

                    TopIconButton {
                        visible: window.searchActive || searchInput.text.length > 0
                        iconName: "x"
                        small: true
                        accessibleName: qsTr("Clear search")
                        onClicked: {
                            if (window.activeView === "files")
                                window.leaveSearch();
                            else
                                searchInput.text = "";
                        }
                    }
                }
            }
            // M3E segmented pair: one pill silhouette, two independent
            // buttons. The group clip gives the outer corners the full pill
            // radius while each half paints its own small radius, so the seam
            // corners read square and the pair reads as connected.
            Rectangle {
                id: viewBtnGroup
                visible: window.activeView === "files"
                Layout.preferredHeight: 42
                Layout.preferredWidth: 42 + 1 + viewTextRow.implicitWidth + 20
                Layout.minimumWidth: 42 + 1 + viewTextRow.implicitWidth + 20
                radius: theme.pillRadius(width, height)
                color: theme.backdropSurface(theme.surfaceContainer)
                readonly property bool ringed: nativeBridge.keyboardNav && (viewIconBtn.activeFocus || viewTextView.activeFocus)
                border.width: ringed ? 2 : 1
                border.color: ringed
                    ? theme.primary
                    : theme.outlineAlpha(theme.outlineVariant)
                clip: true

                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 1
                    spacing: 0

                    Rectangle {
                        id: viewIconBtn
                        Layout.fillHeight: true
                        Layout.preferredWidth: 42
                        Layout.minimumWidth: 42
                        color: "transparent"
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Toggle view mode")
                        Accessible.onPressAction: viewIconBtn.toggleView()
                        Keys.onReturnPressed: viewIconBtn.toggleView()
                        Keys.onEnterPressed: viewIconBtn.toggleView()
                        Keys.onSpacePressed: function(event) { viewIconBtn.toggleView(); event.accepted = true; }

                        function toggleView() {
                            viewPrefs.toggleView();
                        }

                        SideRoundedRect {
                            anchors.fill: parent
                            leftRadius: theme.pillRadius(width, height)
                            rightRadius: Math.min(height / 2, theme.radiusS)
                            color: viewIconArea.containsMouse || viewIconArea.pressed
                                ? theme.secondaryContainer
                                : "transparent"
                        }

                        LoafIcon {
                            anchors.centerIn: parent
                            name: engine.view_mode === "list" ? "list" : (engine.view_mode === "bookshelf" ? "books" : "squares-four")
                            size: 16
                            color: viewIconArea.containsMouse || viewIconArea.pressed
                                ? theme.secondaryContainerFg
                                : theme.primary
                        }

                        MouseArea {
                            id: viewIconArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (typeof tooltip !== "undefined") tooltip.show(viewIconBtn, viewIconBtn.accessibleName)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(viewIconBtn)
                            onClicked: viewIconBtn.toggleView()
                        }
                    }

                    Rectangle {
                        id: viewSeam
                        Layout.fillHeight: true
                        Layout.preferredWidth: 1
                        color: theme.outlineAlpha(theme.outlineVariant)
                    }

                    Rectangle {
                        id: viewTextView
                        Layout.fillHeight: true
                        Layout.preferredWidth: viewTextRow.implicitWidth + 20
                        Layout.minimumWidth: viewTextRow.implicitWidth + 20
                        color: "transparent"
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("View options")
                        Accessible.onPressAction: viewTextView.toggleMenu()
                        Keys.onReturnPressed: viewTextView.toggleMenu()
                        Keys.onEnterPressed: viewTextView.toggleMenu()
                        Keys.onSpacePressed: function(event) { viewTextView.toggleMenu(); event.accepted = true; }

                        readonly property bool viewMenuOpen: !!(viewMenuLoader.item && viewMenuLoader.item.visible)

                        function toggleMenu() {
                            if (viewMenuOpen)
                                viewMenuLoader.item.close();
                            else
                                window.openLazy(viewMenuLoader, "openViewMenu", []);
                        }

                        SideRoundedRect {
                            anchors.fill: parent
                            leftRadius: Math.min(height / 2, theme.radiusS)
                            rightRadius: theme.pillRadius(width, height)
                            color: viewTextArea.containsMouse || viewTextArea.pressed || viewTextView.viewMenuOpen
                                ? theme.secondaryContainer
                                : "transparent"
                        }

                        RowLayout {
                            id: viewTextRow
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                visible: window.width >= 900
                                text: qsTr("View")
                                font.pixelSize: theme.fs(12)
                                font.bold: true
                                color: viewTextArea.containsMouse || viewTextArea.pressed || viewTextView.viewMenuOpen
                                    ? theme.secondaryContainerFg
                                    : theme.textMain
                            }
                            LoafIcon {
                                name: "caret-down"
                                size: 11
                                color: viewTextArea.containsMouse || viewTextArea.pressed || viewTextView.viewMenuOpen
                                    ? theme.secondaryContainerFg
                                    : theme.outline
                                rotation: viewTextView.viewMenuOpen ? 180 : 0
                                Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: 160 } }
                            }
                        }

                        MouseArea {
                            id: viewTextArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (typeof tooltip !== "undefined") tooltip.show(viewTextView, viewTextView.accessibleName)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(viewTextView)
                            onClicked: viewTextView.toggleMenu()
                        }
                    }
                }
            }
            TopIconButton {
                id: notificationsButton
                iconName: "bell"
                accessibleName: qsTr("Notifications")
                visible: window.notifications.length > 0
                onClicked: notificationPopup.open()
            }
            Rectangle {
                id: mainEmptyTrashChip
                visible: window.activeView === "files" && engine.location_kind === "trash" && engine.item_count > 0
                Layout.preferredHeight: 42
                Layout.preferredWidth: emptyTrashRow.implicitWidth + 24
                Layout.minimumWidth: Layout.preferredWidth
                radius: theme.pillRadius(width, height)
                color: emptyTrashMouse.containsMouse ? theme.hoverOverlay : theme.backdropSurface(theme.surfaceContainer)
                border.width: 1
                border.color: emptyTrashMouse.containsMouse || window.emptyTrashArmed ? theme.danger : theme.outlineAlpha(theme.outlineVariant)
                clip: true

                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }

                RowLayout {
                    id: emptyTrashRow
                    anchors.centerIn: parent
                    spacing: 8

                    LoafIcon {
                        name: "broom"
                        size: 16
                        color: emptyTrashMouse.containsMouse || window.emptyTrashArmed ? theme.danger : theme.textMuted
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }

                    Text {
                        visible: window.width >= 900
                        text: window.emptyTrashArmed ? qsTr("Click again to confirm") : qsTr("Empty Trash")
                        color: emptyTrashMouse.containsMouse || window.emptyTrashArmed ? theme.danger : theme.textMain
                        font.pixelSize: theme.fs(13)
                        font.bold: true
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }
                }

                MouseArea {
                    id: emptyTrashMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: window.confirmEmptyTrash(true)
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: 20
            Layout.rightMargin: 20
            Layout.bottomMargin: 20
            spacing: 16

            Sidebar {
                id: sidebar
                Layout.fillHeight: true
                Layout.preferredWidth: implicitWidth
                Behavior on Layout.preferredWidth { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                activeId: {
                    if (window.activeView === "settings")
                        return "settings";
                    if (window.activeView === "pc")
                        return "pc";
                    if (window.activeView === "device")
                        return "device:" + window.pageDevice.device;
                    var kind = engine.location_kind;
                    if (kind === "trash" || kind === "recent" || kind === "starred")
                        return kind;
                    for (var i = 0; i < places.length; ++i) {
                        if (places[i].path && places[i].path === engine.current_path)
                            return places[i].id;
                    }
                    var drives = sidebar.drives || [];
                    for (var d = 0; d < drives.length; ++d) {
                        if (kind === "mtp" && drives[d].provider === "mtp" && engine.current_path.indexOf(drives[d].device) === 0)
                            return "device:" + drives[d].device;
                        if (drives[d].is_mounted && drives[d].mount_point && drives[d].mount_point === engine.current_path)
                            return "device:" + drives[d].device;
                    }
                    return "";
                }
                onPlaceClicked: function(place, inNewTab) {
                    window.cancelDriveOpen();
                    if (place.kind === "pc") {
                        if (inNewTab) {
                            window.newTab("pc://");
                            return;
                        }
                        window.openPc();
                        return;
                    }
                    if (place.kind === "network" || place.kind === "smb") {
                        if (inNewTab && place.connected && place.path) {
                            window.newTab(place.path);
                            return;
                        }
                        window.showFiles();
                        searchInput.text = "";
                        if (place.connected && place.path)
                            engine.set_path(place.path);
                        else
                            core.connect_network(place.profile_id, "", false);
                        return;
                    }
                    if (place.kind === "smb-discovery") {
                        // Discovered entries are not saved profiles yet: open the
                        // editor prefilled so the user can pick a share and name.
                        var shares = place.shares || [];
                        window.openSmbEditor({
                            server: place.server,
                            name: place.name,
                            share: shares.length > 0 ? shares[0] : ""
                        });
                        return;
                    }
                    // Network bookmarks (remote URIs): Loaf can't
                    // browse them internally, so hand them to the system handler.
                    if (place.kind === "network") {
                        if (place.path)
                            core.open_uri(place.path);
                        return;
                    }
                    if (inNewTab && place.path) {
                        window.newTab(place.path);
                        return;
                    }
                    window.showFiles();
                    searchInput.text = "";
                    if (place.kind === "trash")
                        engine.open_trash();
                    else if (place.kind === "recent")
                        engine.open_recent();
                    else if (place.kind === "starred")
                        engine.open_starred();
                    else if (place.missing)
                        window.toast("error", qsTr("“%1” no longer exists").arg(place.path));
                    else
                        engine.set_path(place.path);
                }
                onDriveClicked: function(drive, inNewTab) {
                    if (window.isDeviceDrive(drive))
                        window.openDevicePage(drive, inNewTab);
                    else
                        window.openDrive(drive, inNewTab);
                }
                onDriveMenuRequested: function(drive, x, y) {
                    window.openDriveContextMenu(drive, x, y);
                }
                onSettingsClicked: {
                    window.openSettings();
                }
                onPlaceMenuRequested: function(place, x, y) { window.openLazy(placeMenuLoader, "showFor", [place, x, y]); }
                onSidebarMenuRequested: function(x, y) { window.openLazy(sidebarMenuLoader, "showAt", [x, y]); }
                Component.onCompleted: Qt.callLater(sidebar.updateHighlight)
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8

                // Tab strip sits to the right of the sidebar, moving only mainStage down!
                ListView {
                    id: tabStrip
                    readonly property bool wanted: window.tabs.length > 1 && !slideShow.running
                    visible: wanted || Layout.preferredHeight > 0.5
                    opacity: wanted ? 1 : 0
                    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180 } }
                    Layout.fillWidth: true
                    Layout.preferredHeight: wanted ? 36 : 0
                    Behavior on Layout.preferredHeight { enabled: theme.animate; NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                    orientation: ListView.Horizontal
                    spacing: 8
                    clip: true
                    model: tabKeys
                    Component.onCompleted: window.syncTabKeys()
                    Accessible.role: Accessible.PageTabList
                    // The native wheel filter scrolls this strip; pointer drags reorder tabs.
                    interactive: false
                    boundsBehavior: Flickable.StopAtBounds
                    property int pressedTab: -1
                    // Keep the mouse grabber alive while edge scrolling virtualizes other tabs.
                    currentIndex: pressedTab
                    property int insertionIndex: -1
                    property bool reordering: false
                    readonly property bool visualReorder: reordering && !theme.lowPower
                    property real pressX: 0
                    property real grabOffset: 0
                    property real pointerX: 0
                    property real pointerY: 0

                    function cancelReorder() {
                        reordering = false;
                        pressedTab = -1;
                        insertionIndex = -1;
                    }
                    function beginReorder(index, x, y) {
                        nativeBridge.cancelScrollAnimation();
                        var item = itemAtIndex(index);
                        grabOffset = item ? x + contentX - item.x : 0;
                        insertionIndex = index;
                        pressedTab = index;
                        pressX = pointerX = x;
                        pointerY = y;
                    }
                    function updateInsertion() {
                        var pos = Math.max(0, Math.min(width, pointerX)) + contentX;
                        for (var i = 0; i < count; ++i) {
                            var item = itemAtIndex(i);
                            if (item && pos < item.x + item.width / 2) {
                                insertionIndex = i;
                                return;
                            }
                        }
                        insertionIndex = count;
                    }
                    function updateReorder(x, y, threshold) {
                        if (pressedTab < 0) return;
                        pointerX = x;
                        pointerY = y;
                        if (!reordering && Math.abs(x - pressX) > threshold)
                            reordering = true;
                        if (reordering) updateInsertion();
                    }
                    function dragOffset(index, itemX, itemWidth) {
                        if (!visualReorder) return 0;
                        if (index === pressedTab) {
                            var left = Math.max(0, Math.min(Math.max(0, width - itemWidth), pointerX - grabOffset));
                            return left + contentX - itemX;
                        }
                        var dragged = itemAtIndex(pressedTab);
                        var gap = dragged ? dragged.width + spacing : 0;
                        var to = insertionIndex > pressedTab ? insertionIndex - 1 : insertionIndex;
                        if (index > pressedTab && index <= to) return -gap;
                        if (index >= to && index < pressedTab) return gap;
                        return 0;
                    }
                    function finishReorder() {
                        var to = -1;
                        if (reordering && pointerY >= -12 && pointerY <= height + 12) {
                            to = insertionIndex > pressedTab ? insertionIndex - 1 : insertionIndex;
                            window.moveTab(pressedTab, to);
                        }
                        cancelReorder();
                        // The strip follows the tabs around the moved one, which
                        // can leave the dropped tab itself out of view.
                        if (to >= 0) {
                            forceLayout();
                            positionViewAtIndex(to, ListView.Contain);
                        }
                    }
                    // Keep itemAtIndex lookups in JS; Qt 6.4 qmlcachegen miscompiles QQuickItem* QVariant bindings.
                    function insertionEdge() {
                        var next = itemAtIndex(insertionIndex);
                        var last = itemAtIndex(count - 1);
                        return next ? next.x - spacing / 2
                            : (last ? last.x + last.width + spacing / 2 : 0);
                    }
                    onCountChanged: cancelReorder()
                    onVisibleChanged: if (!visible) cancelReorder()
                    Shortcut {
                        sequence: "Escape"
                        enabled: tabStrip.reordering
                        onActivated: tabStrip.cancelReorder()
                    }
                    Timer {
                        interval: 16
                        repeat: true
                        running: tabStrip.reordering && tabStrip.pointerY >= -12
                            && tabStrip.pointerY <= tabStrip.height + 12
                            && (tabStrip.pointerX < 28 || tabStrip.pointerX > tabStrip.width - 28)
                        onTriggered: {
                            var step = tabStrip.pointerX < 28 ? -12 : 12;
                            var limit = Math.max(tabStrip.originX, tabStrip.originX + tabStrip.contentWidth - tabStrip.width);
                            tabStrip.contentX = Math.max(tabStrip.originX, Math.min(limit, tabStrip.contentX + step));
                            tabStrip.updateInsertion();
                        }
                    }
                    Rectangle {
                        id: tabInsertionMarker
                        parent: tabStrip
                        visible: tabStrip.reordering && !tabStrip.visualReorder
                        width: 3
                        height: tabStrip.height - 4
                        y: 2
                        radius: theme.pillRadius(width, height)
                        color: theme.primary
                        z: 1
                        x: visible ? Math.max(0, Math.min(tabStrip.width - width, tabStrip.insertionEdge() - tabStrip.contentX)) : 0
                    }

                    // One highlight that travels to the open tab, stretching to
                    // its width, instead of each tab lighting up on its own.
                    property Item currentDelegate: null
                    Rectangle {
                        id: tabHighlight
                        parent: tabStrip.contentItem
                        readonly property Item target: tabStrip.currentDelegate
                        property bool settled: false
                        visible: target !== null
                        z: -1
                        x: target ? target.x + target.shift : 0
                        width: target ? target.width : 0
                        height: 34
                        radius: theme.pillRadius(width, height)
                        color: theme.backdropSurface(theme.secondaryContainer)
                        border.width: 1
                        border.color: theme.primary
                        onTargetChanged: if (target && !settled) Qt.callLater(function() { tabHighlight.settled = true; })
                        Behavior on x { enabled: theme.animate && tabHighlight.settled && !tabStrip.reordering; SpringAnimation { spring: theme.springFast; damping: 0.36; epsilon: 0.25 } }
                        Behavior on width { enabled: theme.animate && tabHighlight.settled && !tabStrip.reordering; SpringAnimation { spring: theme.springFast; damping: 0.4; epsilon: 0.25 } }
                    }

                    add: Transition {
                        enabled: theme.animate
                        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 200 }
                        NumberAnimation { property: "scale"; from: 0.6; to: 1.0; duration: 320; easing.type: Easing.OutBack }
                    }
                    remove: Transition {
                        enabled: theme.animate
                        NumberAnimation { property: "opacity"; to: 0.0; duration: 140 }
                        NumberAnimation { property: "scale"; to: 0.6; duration: 180; easing.type: Easing.InCubic }
                    }
                    // Also settles tabs that were still opening when they got moved.
                    displaced: Transition {
                        enabled: theme.animate
                        NumberAnimation { properties: "x,y"; duration: 320; easing.type: Easing.OutQuint }
                        NumberAnimation { properties: "opacity,scale"; to: 1.0; duration: 160 }
                    }

                    delegate: Rectangle {
                        id: tabDelegate
                        required property int index
                        required property int uid
                        // Kept while the tab fades out, after it left the list.
                        property var tab: null
                        Binding on tab { value: window.tabByUid(tabDelegate.uid); when: window.tabByUid(tabDelegate.uid) !== null; restoreMode: Binding.RestoreNone }
                        readonly property bool closing: window.tabByUid(uid) === null
                        readonly property real shift: slide.x
                        onCurrentChanged: if (current) tabStrip.currentDelegate = tabDelegate
                        Component.onCompleted: if (current) tabStrip.currentDelegate = tabDelegate
                        Component.onDestruction: if (tabStrip.currentDelegate === tabDelegate) tabStrip.currentDelegate = null
                        readonly property bool visualDragSource: tabStrip.visualReorder && tabStrip.pressedTab === index
                        opacity: tabStrip.reordering && !tabStrip.visualReorder && tabStrip.pressedTab === index ? 0.55 : 1
                        z: visualDragSource ? 2 : 0
                        transform: Translate {
                            id: slide
                            x: tabStrip.dragOffset(tabDelegate.index, tabDelegate.x, tabDelegate.width)
                            Behavior on x {
                                enabled: theme.animate && tabStrip.visualReorder && !tabDelegate.visualDragSource
                                NumberAnimation { duration: theme.durationFast; easing.type: Easing.OutCubic }
                            }
                        }
                        readonly property bool current: !closing && index === window.currentTab
                        readonly property bool isSplit: view !== "file" && (current ? window.splitView
                            : !!(tab && tab.split))
                        readonly property bool hovered: !tabStrip.reordering
                            && (tabMouse.containsMouse || leadClose.hovered || trailClose.hovered)

                        readonly property string view: current ? window.activeView : (tab ? tab.view || "files" : "files")
                        readonly property string leftName: current
                            ? (window.activeView === "settings" ? qsTr("Settings") : (window.activeView === "pc" ? (core.pc_name || core.hostname || qsTr("This PC"))
                                : window.activeView === "device" ? window.deviceTitle : (window.activeView === "file" ? window.currentFileTitle() + (window.isFileTabDirty(index) ? " •" : "") : pane0.engine.current_dir_name)))
                            : (tab && tab.view === "file")
                                ? (tab.title + (!closing && window.isFileTabDirty(index) ? " •" : ""))
                            : (tab && tab.view === "pc"
                                ? (core.pc_name || core.hostname || qsTr("This PC"))
                                : (tab ? (tab.title || qsTr("Tab")) : ""))
                        readonly property string rightName: current ? (pane1Loader.item ? pane1Loader.item.engine.current_dir_name : (tab ? tab.rightTitle || qsTr("Split") : qsTr("Split")))
                            : (tab ? (tab.rightTitle || qsTr("Split")) : qsTr("Split"))

                        TextMetrics {
                            id: tabLeftMetrics
                            text: tabDelegate.leftName
                            font: tabLeftLabel.font
                        }
                        TextMetrics {
                            id: tabRightMetrics
                            text: tabDelegate.rightName
                            font: tabRightLabel.font
                        }
                        width: isSplit
                            ? Math.min(380, Math.max(220, tabLeftMetrics.advanceWidth + tabRightMetrics.advanceWidth + 88))
                            : Math.min(240, Math.max(120, tabLeftMetrics.advanceWidth + 84))
                        height: 34
                        radius: theme.pillRadius(width, height)
                        border.width: current ? 0 : 1
                        border.color: visualDragSource ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                        Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
                        color: visualDragSource ? (current ? theme.secondaryContainer : theme.surfaceContainerHigh)
                            : (current ? "transparent" : (tabMouse.containsMouse ? theme.hoverOverlay : theme.backdropSurface(theme.surfaceContainer)))
                        Behavior on width { enabled: theme.animate && !tabStrip.reordering; NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                        Behavior on color { enabled: theme.animate && !tabStrip.reordering; ColorAnimation { duration: theme.durationFast } }

                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                            preventStealing: true
                            cursorShape: tabStrip.reordering ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                            property bool suppressClick: false
                            onPressed: function(m) {
                                suppressClick = false;
                                if (m.button === Qt.LeftButton) {
                                    var point = mapToItem(tabStrip, m.x, m.y);
                                    tabStrip.beginReorder(tabDelegate.index, point.x, point.y);
                                }
                            }
                            onPositionChanged: function(m) {
                                if (pressed && (pressedButtons & Qt.LeftButton)) {
                                    var point = mapToItem(tabStrip, m.x, m.y);
                                    tabStrip.updateReorder(point.x, point.y, drag.threshold);
                                    if (tabStrip.reordering) suppressClick = true;
                                }
                            }
                            onReleased: function(m) {
                                if (m.button === Qt.LeftButton) tabStrip.finishReorder();
                            }
                            onCanceled: { suppressClick = true; tabStrip.cancelReorder(); }
                            onClicked: function(m) {
                                if (suppressClick) return;
                                if (m.button === Qt.MiddleButton) {
                                    window.closeTab(tabDelegate.index);
                                    return;
                                }
                                var right = tabDelegate.isSplit
                                    && mapToItem(tabDelegate, m.x, m.y).x > tabRightLabel.mapToItem(tabDelegate, 0, 0).x;
                                window.switchTab(tabDelegate.index);
                                if (right && pane1Loader.item)
                                    window.setActivePane(pane1Loader.item);
                                else
                                    window.setActivePane(pane0);
                            }
                        }

                        DropArea {
                            id: tabDrop
                            anchors.fill: parent
                            keys: ["text/uri-list"]
                            function dropUrls(urls, dropX, dropY, dropEvent) {
                                var isRight = tabDelegate.isSplit
                                    && mapToItem(tabDelegate, dropX, dropY).x > tabRightLabel.mapToItem(tabDelegate, 0, 0).x;
                                var dest = window.resolveTabDestination(tabDelegate.index, isRight);
                                if (!dest) {
                                    if (dropEvent) dropEvent.accept(Qt.IgnoreAction);
                                    return false;
                                }
                                var paths = window.urlsToPaths(urls).filter(function(p) { return p !== dest; });
                                if (paths.length === 0) {
                                    if (dropEvent) dropEvent.accept(Qt.IgnoreAction);
                                    return false;
                                }
                                var pt = tabDrop.mapToItem(window.contentItem, dropX, dropY);
                                return window.handleTabDrop(dropEvent, paths, dest, pt.x, pt.y);
                            }
                            onDropped: function(drop) {
                                dropUrls(drop.urls, drop.x, drop.y, drop);
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 6
                            spacing: 6

                            // The icon turns into the close button under the mouse.
                            // The open tab has its own at the other end.
                            Item {
                                id: lead
                                implicitWidth: 16
                                implicitHeight: 24
                                property real close: tabDelegate.hovered && !tabDelegate.current ? 1 : 0
                                Behavior on close { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            FileIcon {
                                anchors.centerIn: parent
                                visible: tabDelegate.view === "file" && opacity > 0
                                opacity: 1 - lead.close
                                scale: 1 - 0.5 * lead.close
                                rotation: 90 * lead.close
                                path: tabDelegate.view === "file" && tabDelegate.tab ? (tabDelegate.tab.filePath || "") : ""
                                size: 16
                                color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMuted
                            }
                            LoafIcon {
                                anchors.centerIn: parent
                                visible: tabDelegate.view !== "file" && opacity > 0
                                opacity: 1 - lead.close
                                scale: 1 - 0.5 * lead.close
                                rotation: 90 * lead.close
                                name: tabDelegate.view === "settings" ? "gear" : (tabDelegate.view === "pc" ? "desktop"
                                    : tabDelegate.view === "device" ? (tabDelegate.current && window.pageDevice.icon || "device-mobile")
                                    : (tabDelegate.isSplit ? "columns" : "folder"))
                                size: 14
                                color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMuted
                            }
                            TopIconButton {
                                id: leadClose
                                anchors.centerIn: parent
                                iconName: "x"
                                small: true
                                visible: opacity > 0
                                opacity: lead.close
                                scale: 0.5 + 0.5 * lead.close
                                rotation: 90 * (lead.close - 1)
                                accessibleName: qsTr("Close tab")
                                onClicked: window.closeTab(tabDelegate.index)
                            }
                            }
                            Item {
                                Layout.fillWidth: true
                                height: parent.height
                                Text {
                                    id: tabLeftLabel
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width
                                    text: tabDelegate.leftName
                                    color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMain
                                    font.pixelSize: theme.fs(12)
                                    font.bold: tabDelegate.current && (!tabDelegate.isSplit || window.activePane === pane0)
                                    font.weight: theme.fw(tabDelegate.current && (!tabDelegate.isSplit || window.activePane === pane0))
                                    font.family: theme.fontFamily
                                    elide: Text.ElideRight
                                }
                            }
                            Rectangle {
                                visible: tabDelegate.isSplit
                                width: 1
                                height: 16
                                color: tabDelegate.current ? theme.secondaryContainerFg : theme.outlineAlpha(theme.outlineVariant)
                                opacity: 0.35
                            }
                            Item {
                                visible: tabDelegate.isSplit
                                Layout.fillWidth: true
                                height: parent.height
                                Text {
                                    id: tabRightLabel
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width
                                    text: tabDelegate.rightName
                                    color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMain
                                    font.pixelSize: theme.fs(12)
                                    font.bold: tabDelegate.current && tabDelegate.isSplit && pane1Loader.item && window.activePane === pane1Loader.item
                                    font.weight: theme.fw(tabDelegate.current && tabDelegate.isSplit && pane1Loader.item && window.activePane === pane1Loader.item)
                                    font.family: theme.fontFamily
                                    elide: Text.ElideRight
                                }
                            }

                            Item {
                                property real shown: tabDelegate.current ? 1 : 0
                                Behavior on shown { enabled: theme.animate; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                                Layout.preferredWidth: 24 * shown
                                Layout.preferredHeight: 24
                                TopIconButton {
                                    id: trailClose
                                    anchors.centerIn: parent
                                    iconName: "x"
                                    small: true
                                    tonal: true
                                    visible: opacity > 0
                                    enabled: tabDelegate.current
                                    opacity: parent.shown
                                    scale: 0.4 + 0.6 * parent.shown
                                    accessibleName: qsTr("Close tab")
                                    onClicked: window.closeTab(tabDelegate.index)
                                }
                            }
                        }
                    }

                    footer: Item {
                        width: 40
                        height: 34
                        TopIconButton {
                            anchors.centerIn: parent
                            iconName: "plus"
                            accessibleName: qsTr("New tab")
                            onClicked: window.newTab((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "")
                        }
                    }
                }

                Item {
                    id: mainStage
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    Item {
                        id: paneRow
                        anchors.fill: parent
                        visible: window.activeView === "files"
                        readonly property real gap: 14
                        // 0 = single pane, 1 = two equal panes
                        property real split: window.splitView ? 1 : 0
                        Behavior on split { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping; epsilon: 0.002 } }
                        readonly property real rightWidth: Math.max(0, Math.round((width - gap) / 2 * split))
                        readonly property real leftWidth: width - (rightWidth > 0 ? rightWidth + gap * Math.min(1, split) : 0)

                        Rectangle {
                            id: pane0Container
                            x: 0
                            width: paneRow.leftWidth
                            height: parent.height
                            radius: theme.radiusXl
                            color: theme.backdropSurface(theme.surfaceContainerLow)
                            clip: true
                            border.width: (window.splitView && window.activePane === pane0) ? 2 : (window.keyboardNavActive ? 2 : 1)
                            border.color: (window.splitView && window.activePane === pane0) ? theme.primary : (window.keyboardNavActive ? theme.primary : theme.outlineAlpha(theme.outlineVariant))
                            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }

                            FilePane {
                                id: pane0
                                anchors.fill: parent
                                anchors.margins: 14
                                isActive: window.activePane === pane0
                                Keys.forwardTo: [globalKeyHandler]
                                onActivated: window.setActivePane(pane0)
                                opacity: window.splitView && !isActive ? 0.90 : 1.0
                            }
                        }

                        Rectangle {
                            id: pane1Container
                            x: paneRow.width - width
                            width: paneRow.rightWidth
                            height: parent.height
                            visible: width > 2
                            opacity: Math.min(1, paneRow.split * 1.6)
                            radius: theme.radiusXl
                            color: theme.backdropSurface(theme.surfaceContainerLow)
                            clip: true
                            border.width: (window.splitView && pane1Loader.item && window.activePane === pane1Loader.item) ? 2 : 1
                            border.color: (window.splitView && pane1Loader.item && window.activePane === pane1Loader.item) ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }

                            Loader {
                                id: pane1Loader
                                // Keep the pane at its full width while the container animates, so
                                // the contents slide in rather than reflow.
                                x: 14
                                y: 14
                                width: Math.max(0, Math.round((paneRow.width - paneRow.gap) / 2) - 28)
                                height: parent.height - 28
                                readonly property bool wantPane: window.splitView || pane1Container.visible
                                active: false
                                Component.onCompleted: if (wantPane) active = true
                                onWantPaneChanged: {
                                    if (wantPane) {
                                        pane1Unload.stop();
                                        active = true;
                                    } else if (active) {
                                        pane1Unload.restart();
                                    }
                                }
                                Timer {
                                    id: pane1Unload
                                    interval: 80
                                    onTriggered: if (!pane1Loader.wantPane) pane1Loader.active = false
                                }
                                onLoaded: window.seedSplit()
                                sourceComponent: FilePane {
                                    id: pane1
                                    closing: !pane1Loader.wantPane
                                    isActive: window.activePane === pane1
                                    Keys.forwardTo: [globalKeyHandler]
                                    onActivated: window.setActivePane(pane1)
                                    opacity: !isActive ? 0.90 : 1.0
                                }
                            }
                        }
                    }

                    Rectangle {
                        id: settingsContainer
                        anchors.fill: parent
                        radius: theme.radiusXl
                        color: theme.backdropSurface(theme.surfaceContainerLow)
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "settings" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        // Built on first open: keeps startup and memory light.
                        Loader {
                            id: settingsLoader
                            anchors.fill: parent
                            anchors.margins: 22
                            active: window.settingsOpened
                            sourceComponent: SettingsView {
                                id: settingsView
                                searchQuery: window.activeView === "settings" ? searchInput.text.trim() : ""
                                Component.onCompleted: activeTab = window.settingsTab
                                onActiveTabChanged: window.settingsTab = activeTab
                                onSearchCleared: searchInput.text = ""
                                onOpenNetworkEditorRequested: function(p) { window.openNetworkEditor(p); }
                                onRemoveNetworkDriveRequested: function(id, l) { window.removeNetworkDrive(id, l); }
                            }
                        }
                    }

                    Rectangle {
                        id: pcContainer
                        anchors.fill: parent
                        radius: theme.radiusXl
                        color: theme.backdropSurface(theme.surfaceContainerLow)
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "pc" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        Loader {
                            id: pcLoader
                            anchors.fill: parent
                            anchors.margins: 22
                            active: window.pcOpened
                            sourceComponent: PCView {
                                id: pcView
                            }
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: theme.radiusXl
                        color: theme.backdropSurface(theme.surfaceContainerLow)
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "device" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        Loader {
                            id: deviceLoader
                            anchors.fill: parent
                            anchors.margins: 22
                            active: window.deviceOpened
                            sourceComponent: DeviceView {
                                drive: window.pageDevice
                            }
                        }
                    }

                    // File tabs (v0.6): one editor/viewer per open file.
                    Rectangle {
                        id: fileContainer
                        anchors.fill: parent
                        radius: theme.radiusXl
                        color: theme.backdropSurface(theme.surfaceContainerLow)
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "file" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        Repeater {
                            id: fileTabsRepeater
                            model: openFilesModel
                            delegate: FileTabView {
                                required property int fid
                                required property string path
                                readonly property int fileId: fid
                                anchors.fill: parent
                                anchors.margins: 22
                                filePath: path
                                active: window.activeView === "file" && !!window.tabs[window.currentTab]
                                    && window.tabs[window.currentTab].fileId === fid
                                visible: active
                                onDirtyChanged: window.fileDirtyRev++
                            }
                        }
                    }
                }
            }
        }
    }

    // `home` says where the slide sits in `area`; `ended` gets the last slide.
    function playSlides(office, from, area, home, ended, closed) {
        slideShow.office = office;
        slideShow.area = area;
        slideShow.home = home;
        slideShow.onDone = ended;
        slideShow.onClosed = closed;
        slideShow.sidebarWas = sidebar.expanded;
        slideShow.start(from);
        sidebar.expanded = false;
    }
    SlideShow {
        id: slideShow
        // Off as soon as it starts to close, so everything comes back with it.
        readonly property bool running: playing && !closing
        property bool sidebarWas: false
        property var onDone: null
        property var onClosed: null
        onEnded: function(index) {
            sidebar.expanded = sidebarWas;
            if (onDone) onDone(index);
        }
        onPlayingChanged: if (!playing && onClosed) onClosed()
    }

    OperationsPanel {
        id: opsPanel
        z: 50
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: 34
        anchors.bottomMargin: 34
    }

    Toast {
        id: toastItem
        z: 60
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 34
    }

    Popup {
        id: notificationPopup
        width: Math.min(420, window.width - 40)
        height: Math.min(360, window.height - 80)
        anchors.centerIn: Overlay.overlay
        padding: 12
        modal: false
        background: Rectangle {
            radius: theme.radiusL
            color: theme.surfaceContainerHigh
            border.width: 1
            border.color: theme.outlineAlpha(theme.outlineVariant)
        }
        contentItem: ColumnLayout {
            spacing: 8
            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: qsTr("Notifications")
                    color: theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.bold: true
                    Layout.fillWidth: true
                }
                LoafButton {
                    text: qsTr("Clear all")
                    variant: "text"
                    enabled: window.notifications.length > 0
                    onClicked: window.notifications = []
                }
            }
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: window.notifications
                delegate: Item {
                    width: ListView.view.width
                    height: row.implicitHeight + 12
                    RowLayout {
                        id: row
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 8
                        LoafIcon {
                            name: modelData.kind === "error" ? "warning-circle" : "info"
                            size: 18
                            color: modelData.kind === "error" ? theme.danger : theme.primary
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            Text {
                                Layout.fillWidth: true
                                text: modelData.text
                                color: theme.textMain
                                font.pixelSize: theme.fs(12)
                                wrapMode: Text.Wrap
                            }
                            Text {
                                text: modelData.when
                                color: theme.textMuted
                                font.pixelSize: theme.fs(10)
                            }
                        }
                    }
                }
                Text {
                    anchors.centerIn: parent
                    visible: window.notifications.length === 0
                    text: qsTr("No notifications")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                }
            }
        }
    }
    QtObject {
        id: dragManager
        property bool active: false
        property bool asCopy: false
        property bool isRmb: false
        property var paths: []
        property string hoverTarget: ""
        // Engine of the pane the hovered folder is in (split view).
        property var hoverEngine: null
        property point cursorPos: Qt.point(0, 0)

        // Never spring-open a folder that is itself being dragged.
        function hover(path, eng) {
            if (paths.indexOf(path) >= 0)
                return;
            hoverTarget = path;
            hoverEngine = eng;
        }

        function begin(list, mouse) {
            if (!list || list.length === 0)
                return;
            paths = list;
            isRmb = (mouse.button === Qt.RightButton || !!(mouse.buttons & Qt.RightButton));
            asCopy = !!(mouse.modifiers & Qt.ControlModifier);
            active = true;
            hoverTarget = "";
            dragProxy.x = cursorPos.x;
            dragProxy.y = cursorPos.y;
            dragGhost.visible = true;
            dragGhost.grabToImage(function(result) {
                dragProxy.ghostImageSource = result.url;
                dragGhost.visible = false;
                if (dragManager.active)
                    dragProxy.Drag.active = true;
            });
        }

        function end() {
            active = false;
            hoverTarget = "";
            dragProxy.Drag.active = false;
        }
    }

    // Percent-encodes each path segment so names with spaces, '#' or '%'
    // survive as URIs in other applications.
    function fileUri(path) {
        if (path.indexOf("mtp://") === 0) return path;
        return "file://" + path.split("/").map(encodeURIComponent).join("/");
    }

    Item {
        id: dragProxy
        visible: false
        width: 1
        height: 1
        Drag.active: false
        Drag.dragType: Drag.Automatic
        Drag.keys: ["text/uri-list"]
        Drag.source: dragProxy
        Drag.supportedActions: Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
        Drag.proposedAction: dragManager.asCopy ? Qt.CopyAction : Qt.MoveAction
        Drag.hotSpot.x: dragGhost.width / 2
        Drag.hotSpot.y: dragGhost.height / 2
        Drag.imageSource: ghostImageSource
        property url ghostImageSource: ""
        Drag.mimeData: ({
            "text/uri-list": dragManager.paths.map(window.fileUri).join("\r\n"),
            "text/plain": dragManager.paths.join("\n")
        })
        Drag.onDragFinished: dragManager.end()
    }

    Rectangle {
        id: dragGhost
        visible: false
        z: 9999
        width: Math.max(120, ghostRow.implicitWidth + 28)
        height: 52
        radius: theme.radiusL
        color: theme.surfaceContainerHighest
        border.color: theme.primary
        border.width: 1.5
        Row {
            id: ghostRow
            anchors.centerIn: parent
            spacing: 10
            LoafIcon { anchors.verticalCenter: parent.verticalCenter; name: dragManager.paths.length > 1 ? "files" : "file"; size: 22; color: theme.primary }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: dragManager.paths.length > 1 ? qsTr("%n file(s)", "", dragManager.paths.length)
                    : (dragManager.paths.length === 1 ? dragManager.paths[0].split("/").pop() : "")
                color: theme.textMain
                font.pixelSize: theme.fs(12)
                font.bold: true
                elide: Text.ElideRight
                width: Math.min(implicitWidth, 180)
            }
        }
    }

    // Hovering a folder during a drag opens it.
    Timer {
        interval: 750
        running: dragManager.active && dragManager.hoverTarget.length > 0
        onTriggered: {
            if (dragManager.active && dragManager.hoverTarget.length > 0) {
                var t = dragManager.hoverTarget;
                var eng = dragManager.hoverEngine || window.activePane.engine;
                dragManager.hoverTarget = "";
                eng.set_path(t);
            }
        }
    }
    // Two-step empty trash: first click arms, a hint toast follows half a
    // second later if no second click comes, second click empties. The
    // blocking "Empty the trash?" dialog is gone.
    property bool emptyTrashArmed: false
    Timer {
        id: emptyTrashHintTimer
        interval: 500
        onTriggered: if (window.emptyTrashArmed)
            window.toast("info", qsTr("Click again to confirm"))
    }
    Timer {
        id: emptyTrashDisarmTimer
        interval: 4000
        onTriggered: window.emptyTrashArmed = false
    }
    // Two-step empty trash: first click arms, second click empties. Full-size
    // header chip shows the hint on its own label; the mini (icon-only) chip
    // falls back to the confirm dialog; the rail broom gets a toast hint.
    function confirmEmptyTrash(inButtonLabel) {
        if (window.emptyTrashArmed) {
            window.emptyTrashArmed = false;
            emptyTrashHintTimer.stop();
            emptyTrashDisarmTimer.stop();
            core.empty_trash();
            return;
        }
        if (inButtonLabel && window.width < 900) {
            window.askConfirm(qsTr("Empty the trash?"), qsTr("All items in the trash will be permanently deleted."),
                qsTr("Empty Trash"), function() { core.empty_trash(); });
            return;
        }
        window.emptyTrashArmed = true;
        emptyTrashDisarmTimer.restart();
        if (!inButtonLabel)
            emptyTrashHintTimer.restart();
    }

    function menuFromTree(tree, onPick) {
        var out = [];
        for (var i = 0; i < tree.length; ++i) {
            (function(node) {
                if (node.children && node.children.length > 0)
                    out.push({ text: node.name, icon: "folder", submenu: window.menuFromTree(node.children, onPick) });
                else
                    out.push({ text: node.name, icon: "file", action: function() { onPick(node.path); } });
            })(tree[i]);
        }
        return out;
    }

    function openWithData(paths) {
        try {
            return JSON.parse(core.open_with_data(paths[0]) || "{}");
        } catch (e) {
            return {};
        }
    }

    function appRow(app, paths, defaultId, icon) {
        return {
            text: app.name,
            icon: icon || "",
            iconUrl: icon ? "" : (app.icon || ""),
            checkable: app.id === defaultId,
            checked: app.id === defaultId,
            action: function() { core.open_with_app(JSON.stringify(paths), app.id); }
        };
    }

    function openWithMenu(paths, data) {
        // Loaf's own rows come first, so its desktop entries are left out.
        var viewable = paths.filter(function(p) { return core.editor_kind(p) !== ""; });
        var inLoaf = viewable.length > 0 && opensInLoaf(paths[0]);
        var notLoaf = function(app) { return viewable.length === 0 || !isLoafApp(app); };
        var recommended = (data.recommended || []).filter(notLoaf);
        var recent = (data.recent || []).filter(notLoaf);
        var defaultId = inLoaf ? "" : (data.defaultId || "");
        var used = {};
        var sub = [];
        if (viewable.length > 0) {
            sub.push({ text: qsTr("Loaf"), icon: "tabs", checkable: inLoaf, checked: inLoaf, action: function() {
                viewable.forEach(function(p) { window.openFileInTab(p); });
            } });
            sub.push({ text: qsTr("Loaf in a New Window"), icon: "app-window", action: function() {
                viewable.forEach(function(p) { core.open_file_window(p); });
            } });
        }
        for (var r = 0; r < recent.length; ++r) {
            used[recent[r].id] = true;
            sub.push(appRow(recent[r], paths, defaultId, "clock-counter-clockwise"));
        }
        var suggested = [];
        for (var i = 0; i < recommended.length; ++i) {
            if (used[recommended[i].id])
                continue;
            used[recommended[i].id] = true;
            suggested.push(recommended[i]);
        }
        if (suggested.length > 0) {
            if (sub.length > 0)
                sub.push({ text: qsTr("Suggested for this file"), icon: "sparkle", separatorBefore: true, enabled: false });
            for (var s = 0; s < suggested.length; ++s)
                sub.push(appRow(suggested[s], paths, defaultId));
        }
        if (data.hasOthers) {
            sub.push({ text: qsTr("Other Applications…"), icon: "list", separatorBefore: sub.length > 0, submenu: function() {
                var others = JSON.parse(core.all_open_with_apps() || "[]");
                var out = [];
                for (var o = 0; o < others.length; ++o) {
                    if (!used[others[o].id])
                        out.push(appRow(others[o], paths, defaultId));
                }
                return out;
            } });
        }
        sub.push({ text: qsTr("Run Custom Command…"), icon: "terminal", separatorBefore: sub.length > 0, action: function() { window.openLazy(commandModalLoader, "showFor", [paths[0]]); } });
        return sub;
    }

    function defaultAppRow(app, paths, defaultId, icon) {
        return {
            text: app.name,
            icon: icon || "",
            iconUrl: icon ? "" : (app.icon || ""),
            checkable: true,
            checked: app.id === defaultId,
            action: function() {
                core.set_default_app(paths[0], app.id);
                if (core.editor_kind(paths[0]) !== "") window.setOpensInLoaf(paths[0], false);
            }
        };
    }

    function setDefaultMenu(paths, data) {
        var viewable = core.editor_kind(paths[0]) !== "";
        var inLoaf = viewable && opensInLoaf(paths[0]);
        var notLoaf = function(app) { return !viewable || !isLoafApp(app); };
        var recommended = (data.recommended || []).filter(notLoaf);
        var recent = (data.recent || []).filter(notLoaf);
        var defaultId = inLoaf ? "" : (data.defaultId || "");
        var used = {};
        var sub = [];
        if (viewable)
            sub.push({ text: qsTr("Loaf"), icon: "tabs", checkable: true, checked: inLoaf, action: function() { window.setOpensInLoaf(paths[0], true); } });
        for (var r = 0; r < recent.length; ++r) {
            used[recent[r].id] = true;
            sub.push(defaultAppRow(recent[r], paths, defaultId, "clock-counter-clockwise"));
        }
        for (var i = 0; i < recommended.length; ++i) {
            if (used[recommended[i].id])
                continue;
            used[recommended[i].id] = true;
            sub.push(defaultAppRow(recommended[i], paths, defaultId));
        }
        return sub;
    }

    function compressSubmenu(paths) {
        function go(fmt) { core.compress(JSON.stringify(paths), fmt, ""); }
        var sub = [
            { text: qsTr(".zip Archive"), icon: "file-zip", action: function() { go("zip"); } },
            { text: qsTr("Encrypted .zip…"), icon: "lock", action: function() { window.openPassword({ kind: "compress", paths: paths, format: "zip_encrypted" }); } },
            { text: qsTr(".tar.gz Archive"), icon: "archive", separatorBefore: true, action: function() { go("tar.gz"); } },
            { text: qsTr(".7z Archive"), icon: "file-archive", action: function() { go("7z"); } },
            { text: qsTr("Encrypted .7z…"), icon: "lock", action: function() { window.openPassword({ kind: "compress", paths: paths, format: "7z" }); } }
        ];
        if (theme.showAdvancedArchives) {
            sub.push({ text: ".tar.xz", icon: "archive", separatorBefore: true, action: function() { go("tar.xz"); } });
            sub.push({ text: ".tar.zst", icon: "archive", action: function() { go("tar.zst"); } });
            sub.push({ text: ".tar.bz2", icon: "archive", action: function() { go("tar.bz2"); } });
            sub.push({ text: ".cpio", icon: "package", action: function() { go("cpio"); } });
        }
        return sub;
    }

    function sortMenuItems(items) {
        var savedOrder = [];
        try {
            var raw = core.get_setting("contextMenuOrder");
            if (raw && raw.length > 0) savedOrder = JSON.parse(raw);
        } catch (e) {}
        if (savedOrder.length === 0)
            return items;
        var copy = items.slice();
        copy.sort(function(a, b) {
            var ia = a.itemKey ? savedOrder.indexOf(a.itemKey) : -1;
            var ib = b.itemKey ? savedOrder.indexOf(b.itemKey) : -1;
            if (ia === -1 && ib === -1) return 0;
            if (ia === -1) return 1;
            if (ib === -1) return -1;
            return ia - ib;
        });
        return copy;
    }

    function openBookshelfMenu(pane, item, mx, my) {
        setActivePane(pane);
        var paths = [item.path];
        var m = [];
        m.push({ text: qsTr("Open"), icon: item.is_dir ? "folder-open" : "arrow-square-out", action: function() { window.openItem(pane, { path: item.path, is_dir: item.is_dir, name: item.name }); } });
        if (item.launch && item.launch.target) {
            m.push({ text: item.launch.label || qsTr("Play"), icon: "play", action: function() { core.launch_action(item.launch.kind, item.launch.target); } });
        }
        if (item.is_dir) {
            m.push({ text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(item.path); } });
        }
        m.push({ text: qsTr("Copy Location"), icon: "link", separatorBefore: true, action: function() { nativeBridge.setClipboardText(paths.join("\n")); } });
        m.push({ text: qsTr("Properties"), icon: "info", action: function() { window.showProperties(paths); } });
        contextMenu.model = m;
        contextMenu.openAt(mx, my);
    }

    function openItemMenu(pane, row, mx, my) {
        setActivePane(pane);
        var paths = pane.selectedPaths();
        var item = JSON.parse(pane.engine.item_json(row));
        if (paths.length === 0)
            paths = [item.path];
        var kind = pane.engine.location_kind;
        var single = paths.length === 1;
        var m = [];

        if (kind === "mtp") {
            m.push({ text: qsTr("Open"), icon: "folder-open", action: function() { pane.openSelected(); } });
            if (item.is_dir) m.push({ text: qsTr("Open in New Tab"), icon: "tabs", action: function() {
                pane.selectedItems().filter(function(entry) { return entry.is_dir; }).forEach(function(entry) { window.newTab(entry.path); });
            } });
            if (!item.is_dir) m.push({ text: qsTr("Quick Look"), icon: "eye", action: function() { window.previewItem(item.path); } });
            m.push({ text: qsTr("Copy"), icon: "copy", shortcut: "Ctrl+C", action: function() { window.copySelection(false); } });
            if (!pane.engine.read_only) {
                m.push({ text: qsTr("Cut"), icon: "scissors", shortcut: "Ctrl+X", action: function() { window.copySelection(true); } });
                if (single) m.push({ text: qsTr("Rename…"), icon: "pencil-simple", shortcut: "F2", action: function() { pane.startRename(); } });
                m.push({ text: qsTr("Delete Permanently"), icon: "trash", danger: true, action: function() { window.deleteSelection(); } });
            }
            m.push({ text: qsTr("Copy Location"), icon: "link", action: function() { nativeBridge.setClipboardText(paths.join("\n")); } });
            window.openContextMenu(m, mx, my);
            return;
        }
        if (kind === "trash") {
            m.push({ text: qsTr("Restore"), icon: "arrow-counter-clockwise", action: function() { core.restore_items(JSON.stringify(paths)); pane.clearSelection(); } });
            m.push({ text: qsTr("Preview"), icon: "eye", shortcut: "Space", action: function() { openQuickLook(item.path, window.currentPreviewAnchor()); } });
            m.push({ text: qsTr("Delete Permanently"), icon: "trash", danger: true, separatorBefore: true, shortcut: "Del", action: function() { window.deleteSelection(); } });
            m.push({ text: qsTr("Properties"), icon: "info", separatorBefore: true, action: function() { window.showProperties(paths); } });
            if (m.length === 0)
                return;
            window.openContextMenu(m, mx, my);
            return;
        }

        var inArchive = kind === "archive";
        var preloadedOpenData = null;
        if (!inArchive) {
            Qt.callLater(function() {
                preloadedOpenData = openWithData(paths);
            });
        }
        m.push({ text: qsTr("Open"), icon: "arrow-square-out", itemKey: "open", action: function() { pane.openSelected(); } });
        if (item.is_dir && !inArchive)
            m.push({ text: qsTr("Open in New Tab"), icon: "tabs", itemKey: "new_tab", action: function() { for (var i = 0; i < paths.length; ++i) window.newTab(paths[i]); } });
        if ((kind === "search" || kind === "recent" || kind === "starred") && item.parent_path)
            m.push({ text: qsTr("Open Containing Folder"), icon: "folder-open", itemKey: "open_containing", action: function() {
                var target = item.path;
                searchInput.text = "";
                pane.engine.set_path(item.parent_path);
                pane.pendingSelect = [target];
            } });
        if (!inArchive) {
            if (!item.is_dir && single && kind === "dir" && /\.(iso|img|raw|bin)$/i.test(item.name || "")) {
                m.push({
                    text: qsTr("Flash to USB…"),
                    icon: "usb",
                    separatorBefore: true,
                    action: function() {
                        flashImageDialogLoader.active = true;
                        flashImageDialogLoader.item.showFor(item.path);
                    }
                });
            }
            m.push({
                text: qsTr("Open With"),
                icon: "app-window",
                itemKey: "open_with",
                submenu: function() {
                    var openData = preloadedOpenData || openWithData(paths);
                    return openWithMenu(paths, openData);
                }
            });
            m.push({
                text: qsTr("Set Default Application"),
                icon: "check-square",
                itemKey: "set_default",
                submenu: function() {
                    var openData = preloadedOpenData || openWithData(paths);
                    return setDefaultMenu(paths, openData);
                }
            });
            if (!item.is_dir && core.is_archive_file(item.path)) {
                m.push({ text: qsTr("Browse Archive"), icon: "folder-open", itemKey: "browse_archive", action: function() { pane.engine.set_path("archive://" + item.path + "#"); } });
                m.push({ text: qsTr("Extract Here"), icon: "archive", itemKey: "extract", action: function() { core.extract(item.path, false, ""); } });
                m.push({ text: qsTr("Extract to Folder"), icon: "folder-plus", itemKey: "extract", action: function() { core.extract(item.path, true, ""); } });
            }
        }
        m.push({ text: qsTr("Quick Look"), icon: "eye", shortcut: "Space", itemKey: "quick_look", action: function() { openQuickLook(item.path, window.currentPreviewAnchor()); } });
        if (!inArchive) {
            var termDir = item.is_dir ? item.path : (item.parent_path || pane.engine.current_path);
            m.push({ text: qsTr("Open in Terminal"), icon: "terminal", itemKey: "terminal", action: function() { core.open_terminal(termDir); } });
            if (single && !item.is_dir && core.is_runnable(item.path))
                m.push({ text: qsTr("Run Executable"), icon: "play", itemKey: "run", action: function() { core.run_executable(item.path); } });

            m.push({ text: qsTr("Cut"), icon: "scissors", shortcut: "Ctrl+X", itemKey: "cut", separatorBefore: true, action: function() { window.copySelection(true); } });
            m.push({ text: qsTr("Copy"), icon: "copy", shortcut: "Ctrl+C", itemKey: "copy", action: function() { window.copySelection(false); } });
            if (item.is_dir && single && nativeBridge.clipboardHasFiles())
                m.push({ text: qsTr("Paste Into Folder"), icon: "clipboard", itemKey: "paste", action: function() { window.pasteInto(item.path); } });
            m.push({ text: qsTr("Copy Path"), icon: "copy-simple", shortcut: theme.shortcutFor("copyPath"), itemKey: "copy_path", action: function() { window.copyPathOfSelection(); } });
            if (single)
                m.push({ text: qsTr("Rename…"), icon: "pencil-simple", shortcut: "F2", itemKey: "rename", action: function() { pane.startRename(); } });
            else
                m.push({ text: qsTr("Rename %n item(s)…", "", paths.length), icon: "pencil-simple", shortcut: "F2", itemKey: "rename", action: function() { openBatchRename(pane.selectedItems()); } });
            if (kind === "dir") {
                m.push({ text: qsTr("Duplicate"), icon: "copy-simple", itemKey: "duplicate", action: function() { core.transfer(JSON.stringify(paths), pane.engine.current_path, "copy", "rename"); } });
                m.push({ text: qsTr("Make Link"), icon: "link", itemKey: "make_link", action: function() { core.transfer(JSON.stringify(paths), pane.engine.current_path, "link", "rename"); } });
            }
            var shareDevices = [];
            try {
                var allDrives = JSON.parse(core.drives_json || "[]");
                for (var kdi = 0; kdi < allDrives.length; ++kdi) {
                    // One entry per phone; Loaf picks the connection.
                    if (allDrives[kdi].routes && allDrives[kdi].routes.length > 0)
                        shareDevices.push(allDrives[kdi]);
                }
            } catch (e) {}
            {
                var shareSub = [];
                if (theme.shareViaLinkEnabled) {
                    shareSub.push({
                        text: qsTr("Share via Link"),
                        icon: "link",
                        action: function() {
                            if (!core.is_cloudflared_installed()) {
                                window.toast("info", qsTr("Installing Cloudflare Tunnel agent..."));
                                core.install_cloudflared();
                            }
                            shareDialogLoader.active = true;
                            shareDialogLoader.item.showLoading();
                            core.start_share(JSON.stringify(paths));
                        }
                    });
                }
                shareSub.push({
                    text: qsTr("Send with LocalSend…"),
                    icon: "broadcast",
                    action: function() { window.openLazy(localSendDialogLoader, "openFor", [paths]); }
                });
                if (single && item.is_dir && core.syncthing_installed()) {
                    var syncPath = item.path;
                    shareSub.push({ text: qsTr("Sync with Syncthing…"), icon: "arrows-clockwise", action: function() { window.syncWithSyncthing(syncPath); } });
                }
                var firstDevice = true;
                for (var kdj = 0; kdj < shareDevices.length; ++kdj) {
                    (function(dev) {
                        var devName = theme.resolveRustMessage(dev.name || dev.device);
                        shareSub.push({
                            text: qsTr("Send to %1").arg(devName),
                            icon: dev.icon || "device-mobile",
                            separatorBefore: firstDevice,
                            action: function() {
                                core.share_to_device("auto", String(dev.device), JSON.stringify(paths));
                            }
                        });
                        firstDevice = false;
                    })(shareDevices[kdj]);
                }
                m.push({ text: qsTr("Share…"), icon: "share-network", itemKey: "share", submenu: shareSub });
            }
            m.push({ text: qsTr("Compress"), icon: "file-archive", itemKey: "compress", submenu: compressSubmenu(paths) });

            if (single && pane.gitWebLink) {
                var webLink = pane.gitWebLink(item.path, !!item.is_dir);
                if (webLink.length > 0) {
                    m.push({ text: pane.gitWebLabel(), icon: "arrow-square-out", itemKey: "git_web", action: function() { core.open_uri(webLink); } });
                    m.push({ text: qsTr("Copy %1 Link").arg(pane.gitInfo.host || qsTr("Web")), icon: "link", itemKey: "git_web_copy", action: function() {
                        nativeBridge.setClipboardText(webLink);
                        window.toast("info", qsTr("Link copied"));
                    } });
                }
            }
            if (single) {
                var rcCtx = null;
                try { rcCtx = JSON.parse(core.rclone_context(item.path) || "{}"); } catch (e) {}
                if (rcCtx && rcCtx.available) {
                    var rcItems = [];
                    if (rcCtx.in_mount) {
                        rcItems.push({
                            text: qsTr("Copy Public Link"),
                            icon: "link",
                            action: function() {
                                window.toast("info", qsTr("Fetching rclone public link…"));
                                core.rclone_action("copy_link", item.path, "");
                            }
                        });
                        rcItems.push({
                            text: qsTr("Open Link in Browser"),
                            icon: "globe",
                            action: function() {
                                window.toast("info", qsTr("Opening rclone link…"));
                                core.rclone_action("open_link", item.path, "");
                            }
                        });
                        rcItems.push({
                            text: qsTr("Copy Remote Path (%1)").arg(rcCtx.remote),
                            icon: "copy-simple",
                            action: function() {
                                nativeBridge.setClipboardText(rcCtx.remote_path);
                                window.toast("info", qsTr("Remote path copied"));
                            }
                        });
                        if (rcCtx.has_rc) {
                            rcItems.push({
                                text: qsTr("Refresh Folder Cache"),
                                icon: "arrow-clockwise",
                                separatorBefore: true,
                                action: function() {
                                    core.rclone_action("refresh_vfs", item.path, "");
                                }
                            });
                        }
                        rcItems.push({
                            text: qsTr("Remote Size"),
                            icon: "hard-drive",
                            separatorBefore: !rcCtx.has_rc,
                            action: function() {
                                window.toast("info", qsTr("Checking remote size…"));
                                core.rclone_action("size", item.path, "");
                            }
                        });
                        rcItems.push({
                            text: qsTr("Remote Quota / Info"),
                            icon: "info",
                            action: function() {
                                window.toast("info", qsTr("Checking remote quota…"));
                                core.rclone_action("about", item.path, "");
                            }
                        });
                    }
                    if (rcCtx.remotes && rcCtx.remotes.length > 0) {
                        var copyTargets = [];
                        var moveTargets = [];
                        for (var ri = 0; ri < rcCtx.remotes.length; ++ri) {
                            (function(rem) {
                                copyTargets.push({
                                    text: rem,
                                    icon: "cloud",
                                    action: function() { core.rclone_action("copy_to_remote", item.path, rem); }
                                });
                                moveTargets.push({
                                    text: rem,
                                    icon: "cloud",
                                    action: function() { core.rclone_action("move_to_remote", item.path, rem); }
                                });
                            })(rcCtx.remotes[ri]);
                        }
                        rcItems.push({
                            text: qsTr("Copy to Remote"),
                            icon: "upload-simple",
                            separatorBefore: rcItems.length > 0,
                            submenu: copyTargets
                        });
                        rcItems.push({
                            text: qsTr("Move to Remote"),
                            icon: "arrow-right",
                            submenu: moveTargets
                        });
                    }
                    if (rcItems.length > 0)
                        m.push({ text: qsTr("rclone"), icon: "cloud", itemKey: "rclone", submenu: rcItems });
                }
            }

            var starred = item.starred === true;
            m.push({ text: starred ? qsTr("Unstar") : qsTr("Star"), icon: "star", itemKey: "star", separatorBefore: true, action: function() { core.set_starred(JSON.stringify(paths), !starred); } });
            if (item.is_dir && single) {
                var marked = core.is_bookmarked(item.path);
                m.push({ text: marked ? qsTr("Remove from Sidebar") : qsTr("Add to Sidebar"), icon: "push-pin", itemKey: "pin", action: function() {
                    if (marked)
                        core.remove_bookmark(item.path);
                    else
                        core.add_bookmark(item.path);
                } });
            }
            var scripts = JSON.parse(core.scripts_json() || "[]");
            if (scripts.length > 0)
                m.push({ text: qsTr("Scripts"), icon: "scroll", itemKey: "scripts", submenu: menuFromTree(scripts, function(script) {
                    core.run_script(script, kind === "dir" ? pane.engine.current_path : item.parent_path, JSON.stringify(paths));
                }) });
            if (!nativeBridge.isAdmin && item.is_dir && single)
                m.push({ text: qsTr("Open as Administrator"), icon: "shield-check", itemKey: "admin", action: function() { core.open_as_admin(item.path, theme.fontFamily, theme.systemFontFactor); } });

            m.push({ text: qsTr("Move to Trash"), icon: "trash", shortcut: "Del", danger: true, itemKey: "delete", separatorBefore: true, action: function() { window.trashSelection(); } });
            m.push({ text: qsTr("Delete Permanently"), icon: "x-circle", shortcut: "Shift+Del", itemKey: "permanent_delete", danger: true, action: function() { window.deleteSelection(); } });
        }
        m.push({ text: qsTr("Properties"), icon: "info", shortcut: "Alt+Enter", itemKey: "properties", separatorBefore: true, enabled: !inArchive, action: function() { window.showProperties(paths); } });
        if (single && item.is_dir && !item.is_symlink && !inArchive && core.is_disk_usage_supported(item.path))
            m.push({ text: qsTr("Analyze Disk Usage"), icon: "chart-donut", itemKey: "disk_usage", action: function() { window.showProperties(paths, true); } });

        function shouldIncludeItem(row) {
            if (!row || !row.itemKey) return true;
            if (theme.contextMenuMode === "minimal") {
                if (["open", "cut", "copy", "paste", "delete", "permanent_delete", "select_all"].indexOf(row.itemKey) !== -1)
                    return false;
            } else if (theme.contextMenuMode === "custom") {
                if (theme.disabledMenuItems && theme.disabledMenuItems[row.itemKey])
                    return false;
            }
            return true;
        }
        window.openContextMenu(sortMenuItems(m.filter(shouldIncludeItem)), mx, my);
    }

    function openEmptyMenu(pane, mx, my) {
        setActivePane(pane);
        var e = pane.engine;
        var kind = e.location_kind;
        var m = [];
        m.push({
            text: qsTr("Refresh"),
            icon: "arrow-clockwise",
            shortcut: "Ctrl+R",
            itemKey: "refresh",
            action: function() { window.refreshCurrentView(); }
        });
        if (kind === "trash") {
            if (e.item_count > 0) {
                m.push({ text: qsTr("Empty Trash"), icon: "trash", danger: true, itemKey: "empty_trash", action: function() { core.empty_trash(); } });
                m.push({ text: qsTr("Select All"), icon: "selection-all", shortcut: "Ctrl+A", itemKey: "select_all", separatorBefore: true, action: function() { pane.selectAll(); } });
            }
            if (m.length === 0)
                return;
            window.openContextMenu(m, mx, my);
            return;
        }
        if (kind === "dir" || (kind === "mtp" && !e.read_only)) {
            var newSub = [
                { text: qsTr("Folder"), icon: "folder-plus", shortcut: "Ctrl+Shift+N", action: function() { window.openLazy(inputModalLoader, "showNewFolder", []); } },
                { text: qsTr("Empty File"), icon: "file-plus", action: function() { window.openLazy(inputModalLoader, "showNewFile", []); } },
                { text: qsTr("Symlink…"), icon: "link", action: function() { window.openLazy(symlinkModalLoader, "openFor", [e.current_path]); } }
            ];
            if (kind === "dir")
                newSub.push({ text: qsTr("Clone Repository…"), icon: "git-branch", action: function() { window.openLazy(cloneModalLoader, "openFor", [e.current_path]); } });
            if (kind === "mtp") newSub = newSub.filter(function(row) { return row.icon !== "link"; });
            var templates = kind === "dir" ? JSON.parse(core.templates_json() || "[]") : [];
            if (templates.length > 0) {
                newSub.push({ text: qsTr("From Template"), icon: "file-doc", submenu: menuFromTree(templates, function(tpl) {
                    var created = core.create_from_template(tpl, e.current_path);
                    if (created.length > 0) {
                        pane.pendingSelect = [created];
                        pane.pendingRename = true;
                    }
                }) });
            }
            m.push({ text: qsTr("New…"), icon: "plus-circle", itemKey: "new", submenu: newSub });
            if (nativeBridge.clipboardHasFiles() || window.mtpClipboardPaths.length > 0)
                m.push({ text: qsTr("Paste"), icon: "clipboard", shortcut: "Ctrl+V", itemKey: "paste", separatorBefore: true, action: function() { window.pasteInto(e.current_path); } });
        }
        if (e.item_count > 0) {
            m.push({ text: qsTr("Select All"), icon: "selection-all", shortcut: "Ctrl+A", itemKey: "select_all", separatorBefore: kind !== "dir", action: function() { pane.selectAll(); } });
            m.push({ text: qsTr("Select by Pattern…"), icon: "selection", shortcut: "Ctrl+S", itemKey: "select_pattern", action: function() { window.openLazy(patternModalLoader, "openFor", []); } });
        }
        if (kind === "dir") {
            m.push({ text: qsTr("Open Terminal Here"), icon: "terminal", itemKey: "terminal", separatorBefore: true, action: function() { core.open_terminal(e.current_path); } });
            var openPaths = [e.current_path];
            m.push({
                text: qsTr("Open With"),
                icon: "app-window",
                itemKey: "open_with",
                submenu: function() {
                    return openWithMenu(openPaths, openWithData(openPaths));
                }
            });
            m.push({
                text: qsTr("Set Default Application"),
                icon: "check-square",
                itemKey: "set_default",
                submenu: function() {
                    return setDefaultMenu(openPaths, openWithData(openPaths));
                }
            });
            var marked = core.is_bookmarked(e.current_path);
            m.push({ text: marked ? qsTr("Remove from Sidebar") : qsTr("Add to Sidebar"), icon: "push-pin", shortcut: "Ctrl+D", itemKey: "pin", action: function() {
                if (marked)
                    core.remove_bookmark(e.current_path);
                else
                    core.add_bookmark(e.current_path);
            } });
            var scripts = JSON.parse(core.scripts_json() || "[]");
            if (scripts.length > 0)
                m.push({ text: qsTr("Scripts"), icon: "scroll", itemKey: "scripts", submenu: menuFromTree(scripts, function(script) { core.run_script(script, e.current_path, "[]"); }) });
            if (!nativeBridge.isAdmin)
                m.push({ text: qsTr("Open as Administrator"), icon: "shield-check", itemKey: "admin", action: function() { core.open_as_admin(e.current_path, theme.fontFamily, theme.systemFontFactor); } });
            m.push({ text: qsTr("Properties"), icon: "info", itemKey: "properties", separatorBefore: true, action: function() { window.showProperties([e.current_path]); } });
            if (core.is_disk_usage_supported(e.current_path))
                m.push({ text: qsTr("Analyze Disk Usage"), icon: "chart-donut", itemKey: "disk_usage", action: function() { window.showProperties([e.current_path], true); } });
        }

        function shouldIncludeEmpty(row) {
            if (!row || !row.itemKey) return true;
            if (theme.contextMenuMode === "minimal") {
                if (["open", "cut", "copy", "paste", "delete", "permanent_delete", "select_all"].indexOf(row.itemKey) !== -1)
                    return false;
            } else if (theme.contextMenuMode === "custom") {
                if (theme.disabledMenuItems && theme.disabledMenuItems[row.itemKey])
                    return false;
            }
            return true;
        }
        window.openContextMenu(sortMenuItems(m.filter(shouldIncludeEmpty)), mx, my);
    }

    Loader {
        id: contextMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: contextMenu
        menuMinWidth: 230
        menuMaxWidth: 340
    }
        }
        Connections { target: contextMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { contextMenuUnload.restart(); } }
        Timer { id: contextMenuUnload; interval: 5000; onTriggered: if (contextMenuLoader.item && !contextMenuLoader.item.visible) contextMenuLoader.active = false }
    }
    Loader {
        id: crumbMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: crumbMenu
        menuMinWidth: 200
        function showFor(path, x, y) {
            var tab = { text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(path); } };
            // Phones and archives: not a path other actions could use.
            if (path.indexOf("/") !== 0) {
                model = [tab];
                openAt(x, y);
                return;
            }
            model = [
                tab,
                { text: qsTr("Open in New Window"), icon: "app-window", action: function() { core.open_new_window(path); } },
                { text: qsTr("Paste Into Folder"), icon: "clipboard", enabled: nativeBridge.clipboardHasFiles(), action: function() { window.pasteInto(path); } },
                { text: qsTr("Copy Path"), icon: "copy-simple", action: function() { nativeBridge.setClipboardText(path); window.toast("info", qsTr("Path copied")); } },
                { text: qsTr("Add to Sidebar"), icon: "push-pin", action: function() { core.add_bookmark(path); } },
                { text: qsTr("Properties"), icon: "info", separatorBefore: true, action: function() { window.showProperties([path]); } }
            ];
            openAt(x, y);
        }
    }
        }
        Connections { target: crumbMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { crumbMenuUnload.restart(); } }
        Timer { id: crumbMenuUnload; interval: 1500; onTriggered: if (crumbMenuLoader.item && !crumbMenuLoader.item.visible) crumbMenuLoader.active = false }
    }

    Loader {
        id: sidebarMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: sidebarMenu
        menuMinWidth: 210
        function showAt(px, py) {
            model = [
                {
                    text: sidebar.expanded ? qsTr("Collapse Sidebar") : qsTr("Expand Sidebar"),
                    icon: sidebar.expanded ? "sidebar-simple" : "sidebar",
                    action: function() { sidebar.expanded = !sidebar.expanded; }
                },
                {
                    text: qsTr("Customize Sidebar…"),
                    icon: "sliders-horizontal",
                    separatorBefore: true,
                    action: function() { window.openLazy(customizePlacesLoader, "open", []); }
                },
                {
                    text: qsTr("Add Network Share…"),
                    icon: "network",
                    action: function() { window.openNetworkEditor({}); }
                },
                {
                    text: qsTr("Add Cloud Account…"),
                    icon: "cloud",
                    action: function() { window.openLazy(cloudAccountsLoader, "openFor", []); }
                },
                {
                    text: qsTr("Scan for Network Shares"),
                    icon: "arrows-clockwise",
                    enabled: theme.smbAutoDiscovery,
                    action: function() { core.refresh_smb_discovery(); }
                },
                {
                    text: qsTr("New Custom Tab…"),
                    icon: "plus",
                    separatorBefore: true,
                    action: function() { window.openLazy(newCustomTabPromptLoader, "open", []); }
                },
                {
                    text: qsTr("Expand All Sections"),
                    icon: "arrows-out-line-vertical",
                    action: function() { theme.sidebarCollapsedSections = {}; }
                }
            ];
            openAt(px, py);
        }
    }
        }
        Connections { target: sidebarMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { sidebarMenuUnload.restart(); } }
        Timer { id: sidebarMenuUnload; interval: 1500; onTriggered: if (sidebarMenuLoader.item && !sidebarMenuLoader.item.visible) sidebarMenuLoader.active = false }
    }

    Loader {
        id: searchSettingsMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: searchSettingsMenu
        menuMinWidth: 240
        menuMaxWidth: 320
        formKeys: true
        // Leaves room for the top bar and the scope pill in a short window.
        maxMenuHeight: Math.min(Math.round(winHeight() * 0.7), winHeight() - 150)
        model: []

        // Where to look, in the place the View menu has its own scope.
        headerBar: LoafSegmented {
            id: searchScopeToggle
            Accessible.name: qsTr("Search scope")
            options: [
                { value: "filter", label: qsTr("This folder") },
                { value: "folder", label: qsTr("Subfolders") },
                { value: "home", label: qsTr("Everywhere") }
            ]
            onSelected: function(v) { window.setSearchScope(v); }
        }

        function openMenu() {
            // Clicking a segment replaces its binding.
            searchScopeToggle.value = Qt.binding(function() { return window.searchScope; });
            function field(text, icon, placeholder, property, separator) {
                return { text: text, icon: icon, separatorBefore: separator, field: {
                    placeholder: placeholder,
                    value: function() { return window[property]; },
                    edited: function(t) { window[property] = t; window.criteriaChanged(); }
                } };
            }
            // Several are often set in a row, so these keep the menu open.
            function toggle(text, icon, on, flip, separator) {
                return { text: text, icon: icon, separatorBefore: separator, checkable: true, stayOpen: true, checked: on,
                    action: function() { flip(); window.criteriaChanged(); } };
            }
            model = [
                toggle(qsTr("Search File Contents"), "file-magnifying-glass", function() { return theme.searchContents; },
                    function() { theme.searchContents = !theme.searchContents; }),
                { text: qsTr("Type"), icon: "files", separatorBefore: true, submenu: [
                    { value: "any", label: qsTr("Any") }, { value: "files", label: qsTr("Files") }, { value: "folders", label: qsTr("Folders") }
                ].map(function(t) {
                    return toggle(t.label, "", function() { return window.searchType === t.value; }, function() { window.searchType = t.value; });
                }) },
                field(qsTr("Min Size"), "arrow-line-down", qsTr("e.g. 1M"), "searchMinSize", true),
                field(qsTr("Max Size"), "arrow-line-up", qsTr("e.g. 20M"), "searchMaxSize"),
                field(qsTr("Modified After"), "calendar", "2024-01-01", "searchAfter", true),
                field(qsTr("Modified Before"), "calendar-blank", "2025-01-01", "searchBefore"),
                toggle(qsTr("Case Sensitive"), "text-aa", function() { return window.searchCaseSensitive; },
                    function() { window.searchCaseSensitive = !window.searchCaseSensitive; }, true),
                toggle(qsTr("Regular Expression"), "asterisk", function() { return window.searchRegex; },
                    function() { window.searchRegex = !window.searchRegex; }),
                { text: qsTr("Save Search…"), icon: "bookmark", separatorBefore: true,
                    enabled: function() { return searchInput.text.trim().length > 0; },
                    action: function() { saveSearchNameField.text = ""; saveSearchDialog.open(); } },
                { text: qsTr("Saved Searches"), icon: "bookmark-simple", submenu: window.savedSearchRows() }
            ];
            tooltip.hide(searchSettingsBtn);
            // Closing gives the focus back to the item that had it.
            searchInput.forceActiveFocus();
            openBelowRight(searchBar);
        }
    }
        }
        Connections { target: searchSettingsMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { searchSettingsMenuUnload.restart(); } }
        Timer { id: searchSettingsMenuUnload; interval: 1500; onTriggered: if (searchSettingsMenuLoader.item && !searchSettingsMenuLoader.item.visible) searchSettingsMenuLoader.active = false }
    }

    LoafDialog {
        id: saveSearchDialog
        title: qsTr("Save Search")
        dialogWidth: Math.min(window.width - 80, 360)

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 12
            Text {
                text: qsTr("Name this search:")
                color: theme.textMain
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: saveSearchNameField
                Layout.fillWidth: true
                placeholderText: qsTr("e.g. Big PDFs from 2024")
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Item { Layout.fillWidth: true }
                LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: saveSearchDialog.close() }
                LoafButton {
                    text: qsTr("Save")
                    variant: "filled"
                    enabled: saveSearchNameField.text.trim().length > 0
                    onClicked: {
                        if (window.saveSearch(saveSearchNameField.text))
                            window.toast("info", qsTr("Search saved"));
                        saveSearchDialog.close();
                    }
                }
            }
        }
    }

    Loader {
        id: symlinkModalLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: symlinkModal
        title: qsTr("Create Symlink")
        dialogWidth: 420
        property string inDir: ""

        function openFor(dirPath) {
            inDir = dirPath;
            targetField.text = "";
            linkNameField.text = "";
            linkNameField.autoNamed = false;
            open();
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 12

            Text {
                text: qsTr("Target file or folder path:")
                color: theme.textMain
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: targetField
                Layout.fillWidth: true
                placeholderText: "/path/to/target/file"
                onTextChanged: {
                    if (linkNameField.text.length === 0 || linkNameField.autoNamed) {
                        var p = text.trim();
                        var parts = p.split("/").filter(function(x) { return x.length > 0; });
                        if (parts.length > 0) {
                            linkNameField.text = parts[parts.length - 1];
                            linkNameField.autoNamed = true;
                        }
                    }
                }
            }

            Text {
                text: qsTr("Symlink name in %1:").arg(symlinkModal.inDir)
                color: theme.textMain
                font.pixelSize: theme.fs(12)
                elide: Text.ElideMiddle
                Layout.fillWidth: true
            }
            LoafTextField {
                id: linkNameField
                property bool autoNamed: false
                Layout.fillWidth: true
                placeholderText: qsTr("Link name")
                onTextEdited: autoNamed = false
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Cancel")
                    variant: "text"
                    onClicked: symlinkModal.close()
                }
                LoafButton {
                    text: qsTr("Create Link")
                    variant: "filled"
                    enabled: targetField.text.trim().length > 0 && linkNameField.text.trim().length > 0
                    onClicked: {
                        var target = targetField.text.trim();
                        var linkName = linkNameField.text.trim();
                        var fullLink = symlinkModal.inDir + "/" + linkName;
                        symlinkModal.close();
                        if (core.create_symlink(target, fullLink)) {
                            window.activePane.pendingSelect = [fullLink];
                            window.activePane.engine.refresh();
                            window.toast("info", qsTr("Symlink created"));
                        } else {
                            window.toast("error", qsTr("Could not create symlink"));
                        }
                    }
                }
            }
        }
    }
        }
        Connections { target: symlinkModalLoader.item; ignoreUnknownSignals: true; function onClosed() { symlinkModalUnload.restart(); } }
        Timer { id: symlinkModalUnload; interval: 1500; onTriggered: if (symlinkModalLoader.item && !symlinkModalLoader.item.visible) symlinkModalLoader.active = false }
    }
    Loader {
        id: placeMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: placeMenu
        menuMinWidth: 220
        function showFor(place, x, y) {
            var all = JSON.parse(core.all_places_json() || "[]");
            var idx = all.findIndex(function(p) { return p.id === place.id; });
            var m = [];
            if (place.kind === "network" || place.kind === "smb") {
                if (place.path && place.connected)
                    m.push({ text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(place.path); } });
                if (!place.connected)
                    m.push({ text: qsTr("Connect"), icon: "plug", action: function() { core.connect_network(place.profile_id, "", false); } });
                if (place.connected)
                    m.push({ text: qsTr("Disconnect"), icon: "plug-slash", action: function() { core.disconnect_network(place.profile_id); } });
                m.push({ text: qsTr("Edit Drive…"), icon: "pencil-simple", separatorBefore: true, action: function() { window.openNetworkEditor(place); } });
                m.push({ text: qsTr("Remove Drive"), icon: "x", danger: true, action: function() { window.removeNetworkDrive(place.profile_id, place.name); } });
                m.push({ text: qsTr("Move Up"), icon: "arrow-up", separatorBefore: true, enabled: idx > 0, action: function() { core.move_place(place.id, idx - 1); } });
                m.push({ text: qsTr("Move Down"), icon: "arrow-down", enabled: idx >= 0 && idx < all.length - 1, action: function() { core.move_place(place.id, idx + 1); } });
                m.push({ text: qsTr("Add Network Share…"), icon: "plus", separatorBefore: true, action: function() { window.openNetworkEditor({}); } });
                m.push({ text: qsTr("Add Cloud Account…"), icon: "cloud", action: function() { window.openLazy(cloudAccountsLoader, "openFor", []); } });
                model = m;
                openAt(x, y);
                return;
            }
            if (place.kind === "smb-discovery") {
                var shares = place.shares || [];
                var connectTo = function(server, share) {
                    return function() { core.add_smb_discovered(server, share); };
                };
                for (var si = 0; si < shares.length; ++si) {
                    m.push({
                        text: qsTr("Connect to %1").arg(shares[si]),
                        icon: "plug",
                        separatorBefore: si === 0,
                        action: connectTo(place.server, shares[si])
                    });
                }
                m.push({
                    text: qsTr("Add Share…"),
                    icon: "plus",
                    separatorBefore: shares.length === 0,
                    action: function() { window.openSmbEditor({ server: place.server, name: place.name, share: "" }); }
                });
                m.push({
                    text: qsTr("Scan Again"),
                    icon: "arrows-clockwise",
                    action: function() { core.refresh_smb_discovery(); }
                });
                m.push({
                    text: qsTr("Hide Server"),
                    icon: "eye-slash",
                    danger: true,
                    separatorBefore: true,
                    action: function() { core.ignore_smb_server(place.server); }
                });
                model = m;
                openAt(x, y);
                return;
            }
            if (place.path && place.path.indexOf("/") === 0)
                m.push({ text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(place.path); } });
            if (place.kind === "pc")
                m.push({ text: qsTr("Rename This PC…"), icon: "pencil-simple", action: function() {
                    if (!window.pcOpened) window.pcOpened = true;
                    if (window.pcView) window.pcView.requestPcRename();
                } });
            if (place.kind === "trash")
                m.push({ text: qsTr("Empty Trash"), icon: "trash", danger: true, enabled: !core.trash_empty, action: function() { core.empty_trash(); } });
            if (place.kind === "place" || place.kind === "bookmark")
                m.push({ text: qsTr("Rename / Change Folder…"), icon: "pencil-simple", action: function() { window.openLazy(placeEditLoader, "openFor", [place]); } });
            m.push({ text: qsTr("Move Up"), icon: "arrow-up", separatorBefore: true, enabled: idx > 0, action: function() { core.move_place(place.id, idx - 1); } });
            m.push({ text: qsTr("Move Down"), icon: "arrow-down", enabled: idx >= 0 && idx < all.length - 1, action: function() { core.move_place(place.id, idx + 1); } });
            if (place.kind === "custom_place") {
                m.push({ text: qsTr("Remove from Tab"), icon: "trash", danger: true, separatorBefore: true, action: function() {
                    theme.removeCustomTabItem(place.customTabId, place.customItemId);
                } });
            } else if (place.kind === "bookmark")
                m.push({ text: qsTr("Remove from Sidebar"), icon: "x", danger: true, separatorBefore: true, action: function() { core.remove_bookmark(place.path); } });
            else
                m.push({ text: qsTr("Hide from Sidebar"), icon: "eye-slash", separatorBefore: true, action: function() { core.set_place_hidden(place.id, true); } });
            m.push({ text: qsTr("Customize Sidebar…"), icon: "sliders-horizontal", action: function() { window.openLazy(customizePlacesLoader, "open", []); } });
            model = m;
            openAt(x, y);
        }
    }
        }
        Connections { target: placeMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { placeMenuUnload.restart(); } }
        Timer { id: placeMenuUnload; interval: 1500; onTriggered: if (placeMenuLoader.item && !placeMenuLoader.item.visible) placeMenuLoader.active = false }
    }
    function openDriveContextMenu(d, x, y) {
        if (!d)
            return;
        if (!window.pcOpened)
            window.pcOpened = true;
        if (window.pcView) {
            window.pcView.openDriveMenu(d, x, y);
        } else {
            Qt.callLater(function() {
                if (window.pcView)
                    window.pcView.openDriveMenu(d, x, y);
            });
        }
    }
    Loader {
        id: rmbDropMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: rmbDropMenu
        menuMinWidth: 200
        property var dropPaths: []
        property string dropDest: ""
        property int dropSupported: Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
        function showAt(px, py, paths, dest, supported) {
            dropPaths = paths.slice ? paths.slice() : paths;
            dropDest = dest;
            dropSupported = (supported !== undefined) ? supported : (Qt.CopyAction | Qt.MoveAction | Qt.LinkAction);
            if (dest === "trash") {
                model = [
                    { text: qsTr("Move to Trash"), icon: "trash", danger: true, action: function() { core.trash_items(JSON.stringify(rmbDropMenu.dropPaths)); } },
                    { text: qsTr("Cancel"), icon: "x", separatorBefore: true, action: function() {} }
                ];
            } else {
                var canLink = window.canLinkDrop(rmbDropMenu.dropPaths, dest);
                var items = [];
                if (dropSupported & Qt.CopyAction) {
                    items.push({ text: qsTr("Copy Here"), icon: "copy", action: function() { window.transfer(rmbDropMenu.dropPaths, rmbDropMenu.dropDest, "copy"); } });
                }
                if (dropSupported & Qt.MoveAction) {
                    items.push({ text: qsTr("Move Here"), icon: "arrows-out-cardinal", action: function() { window.transfer(rmbDropMenu.dropPaths, rmbDropMenu.dropDest, "move"); } });
                }
                if (canLink) {
                    items.push({ text: qsTr("Link Here"), icon: "link", action: function() { core.transfer(JSON.stringify(rmbDropMenu.dropPaths), rmbDropMenu.dropDest, "link", "rename"); } });
                }
                items.push({ text: qsTr("Cancel"), icon: "x", danger: true, separatorBefore: true, action: function() {} });
                model = items;
            }
            openAt(px, py);
        }
    }
        }
        Connections { target: rmbDropMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { rmbDropMenuUnload.restart(); } }
        Timer { id: rmbDropMenuUnload; interval: 1500; onTriggered: if (rmbDropMenuLoader.item && !rmbDropMenuLoader.item.visible) rmbDropMenuLoader.active = false }
    }
    Loader {
        id: viewMenuLoader
        active: false
        sourceComponent: Component {
    LoafMenu {
        id: viewMenu
        menuMinWidth: 240
        menuMaxWidth: 320
        model: []

        // Scope pill: which scope the active folder's edits land in, and
        // whether it inherits an ancestor's scope at all.
        headerBar: LoafSegmented {
            id: viewScopeToggle
            visible: true
            Accessible.name: qsTr("View options scope")
            options: [
                { value: "universal", label: qsTr("Universal") },
                { value: "dir", label: qsTr("This folder") },
                { value: "parent", label: qsTr("Parent") }
            ]
            value: viewPrefs.mode
            onSelected: function(v) { viewPrefs.setMode(v); }
        }

        // Rebuilt on every open so checkmarks track engine state exactly.
        // Same LoafMenu the RMB context menu uses; the button drops it
        // below itself, right-aligned.
        function openViewMenu() {
            var sortKeys = ["name", "modified", "size", "type"];
            var sortLabels = [qsTr("Name"), qsTr("Date Modified"), qsTr("Size"), qsTr("Type")];
            var groupKeys = ["none", "name", "modified", "size", "type"];
            var groupLabels = [qsTr("None"), qsTr("Name"), qsTr("Date Modified"), qsTr("Size"), qsTr("Type")];

            var m = [];
            m.push({ text: qsTr("Grid"), icon: "squares-four", checkable: true, checked: engine.view_mode === "grid", action: function() { viewPrefs.setView("grid"); } });
            m.push({ text: qsTr("List"), icon: "list", checkable: true, checked: engine.view_mode === "list", action: function() { viewPrefs.setView("list"); } });
            if (engine.offers_bookshelf())
                m.push({ text: qsTr("Bookshelf"), icon: "books", checkable: true, checked: engine.view_mode === "bookshelf", action: function() { viewPrefs.setView("bookshelf"); } });
            m.push({ text: qsTr("Icon Size"), icon: "magnifying-glass", separatorBefore: true, submenu: theme.zoomLevels.map(function(z, i) {
                return { text: Math.round(z * 100) + "%", checkable: true, checked: theme.zoomIndex === i, action: function() { viewPrefs.setZoom(i); } };
            }) });
            m.push({ text: qsTr("Folders"), icon: "folder", separatorBefore: true, submenu: ["first", "last", "mixed"].map(function(v) {
                var label = v === "first" ? qsTr("Folders First") : (v === "last" ? qsTr("Folders Last") : qsTr("Mixed"));
                return { text: label, checkable: true, checked: engine.folder_position === v, action: function() { viewPrefs.set("folders", v); } };
            }) });
            m.push({ text: qsTr("Sort By"), icon: "arrow-down", separatorBefore: true, submenu: sortKeys.map(function(k, i) {
                return { text: sortLabels[i], checkable: true, checked: engine.sort_by === k, action: function() { viewPrefs.set("sort", k); } };
            }) });
            m.push({ text: qsTr("Reverse Order"), icon: "arrows-down-up", checkable: true, checked: !engine.sort_ascending, action: function() { viewPrefs.set("sortAsc", !engine.sort_ascending); } });
            m.push({ text: qsTr("Group By"), icon: "rows", separatorBefore: true, submenu: groupKeys.map(function(k, i) {
                return { text: groupLabels[i], checkable: true, checked: engine.group_by === k, action: function() { viewPrefs.set("group", k); } };
            }) });
            m.push({ text: qsTr("Reverse Group Order"), icon: "arrows-down-up", checkable: true, enabled: engine.group_by !== "none", checked: !engine.group_ascending, action: function() { viewPrefs.set("groupAsc", !engine.group_ascending); } });
            m.push({ text: qsTr("Show Hidden Files"), icon: "eye", separatorBefore: true, checkable: true, checked: window.showHidden, shortcut: theme.shortcutFor("toggleHidden"), action: function() { viewPrefs.setHidden(!window.showHidden); } });
            m.push({ text: qsTr("Split View"), icon: "columns", checkable: true, checked: window.splitView, shortcut: theme.shortcutFor("toggleSplit"), action: function() { window.toggleSplit(); } });
            model = m;
            openBelowRight(viewTextView);
        }
    }
        }
        Connections { target: viewMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { viewMenuUnload.restart(); } }
        Timer { id: viewMenuUnload; interval: 1500; onTriggered: if (viewMenuLoader.item && !viewMenuLoader.item.visible) viewMenuLoader.active = false }
    }
    // One shared hover tooltip for the whole app (see components/LoafTooltip.qml).
    LoafTooltip { id: tooltip }
    Component { id: quickLookComponent; QuickLook {} }

    Timer {
        interval: 1200
        repeat: false
        running: true
        onTriggered: {
            if (window.quickLooks.length > 0)
                return;
            var warm = quickLookComponent.createObject(window.contentItem);
            if (warm)
                warm.destroy();
        }
    }
    // Rarely used dialogs: unloaded again a moment after they close so their
    // item trees (and bindings) don't stay alive for the rest of the session.
    Loader {
        id: propsDialogLoader
        active: false
        sourceComponent: PropertiesDialog {}
        Connections { target: propsDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { propsUnload.restart(); } }
        Timer { id: propsUnload; interval: 1500; onTriggered: if (propsDialogLoader.item && !propsDialogLoader.item.visible) propsDialogLoader.active = false }
    }
    Loader {
        id: flashImageDialogLoader
        active: false
        sourceComponent: FlashImageDialog {}
        Connections { target: flashImageDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { flashImageDialogUnload.restart(); } }
        Timer { id: flashImageDialogUnload; interval: 1500; onTriggered: if (flashImageDialogLoader.item && !flashImageDialogLoader.item.visible) flashImageDialogLoader.active = false }
    }
    Loader {
        id: batchRenameLoader
        active: false
        sourceComponent: BatchRenameDialog {}
        Connections { target: batchRenameLoader.item; ignoreUnknownSignals: true; function onClosed() { batchUnload.restart(); } }
        Timer { id: batchUnload; interval: 1500; onTriggered: if (batchRenameLoader.item && !batchRenameLoader.item.visible) batchRenameLoader.active = false }
    }
    Loader {
        id: cloudAccountsLoader
        active: false
        sourceComponent: CloudAccountsDialog {}
        Connections { target: cloudAccountsLoader.item; ignoreUnknownSignals: true; function onClosed() { cloudAccountsUnload.restart(); } }
        Timer { id: cloudAccountsUnload; interval: 1500; onTriggered: if (cloudAccountsLoader.item && !cloudAccountsLoader.item.visible) cloudAccountsLoader.active = false }
        Connections {
            target: cloudAccountsLoader.item
            ignoreUnknownSignals: true
            function onAdded(name) { window.toast("info", qsTr("%1 added").arg(name)); }
        }
        Connections {
            target: core
            function onCloud_opened(path, error) {
                if (error.length > 0) { window.toast("error", error); return; }
                window.showFiles();
                engine.set_path(path);
            }
        }
    }
    Loader {
        id: localSendDialogLoader
        active: false
        sourceComponent: LocalSendDialog {}
        Connections { target: localSendDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { localSendUnload.restart(); } }
        Timer { id: localSendUnload; interval: 1500; onTriggered: if (localSendDialogLoader.item && !localSendDialogLoader.item.visible) localSendDialogLoader.active = false }
        // A receiver asked for a PIN after the dialog closed: bring it back.
        Connections {
            target: core
            function onLocalsend_pin_needed(deviceId, name, pathsJson, wrong) {
                window.openLazy(localSendDialogLoader, "askPin", [deviceId, name, pathsJson, wrong]);
            }
        }
    }
    Loader {
        id: syncthingDialogLoader
        active: false
        sourceComponent: SyncthingDialog {}
        Connections { target: syncthingDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { syncthingUnload.restart(); } }
        Timer { id: syncthingUnload; interval: 1500; onTriggered: if (syncthingDialogLoader.item && !syncthingDialogLoader.item.visible) syncthingDialogLoader.active = false }
    }
    Loader {
        id: shareDialogLoader
        active: false
        sourceComponent: ShareLinkDialog {}
    }
    Loader {
        id: conflictDialogLoader
        active: false
        sourceComponent: ConflictDialog {}
        Connections { target: conflictDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { conflictUnload.restart(); } }
        Timer { id: conflictUnload; interval: 1500; onTriggered: if (conflictDialogLoader.item && !conflictDialogLoader.item.visible) conflictDialogLoader.active = false }
    }
    Loader {
        id: updateNotesLoader
        active: false
        sourceComponent: UpdateNotesDialog {}
        Connections { target: updateNotesLoader.item; ignoreUnknownSignals: true; function onClosed() { updateNotesUnload.restart(); } }
        Timer { id: updateNotesUnload; interval: 1500; onTriggered: if (updateNotesLoader.item && !updateNotesLoader.item.visible) updateNotesLoader.active = false }
    }

    Loader {
        id: inputModalLoader
        active: false
        sourceComponent: Component {
    LoafTextPrompt {
        id: inputModal
        property string mode: "new_folder"

        function showNewFolder() {
            mode = "new_folder";
            title = qsTr("New Folder");
            label = qsTr("Enter a name for the new folder");
            placeholder = qsTr("Folder name");
            initialText = qsTr("New Folder");
            confirmText = qsTr("Create");
            selectBasename = false;
            open();
        }

        function showNewFile() {
            mode = "new_file";
            title = qsTr("New File");
            label = qsTr("Enter a name for the new file");
            placeholder = qsTr("File name");
            initialText = qsTr("Untitled.txt");
            confirmText = qsTr("Create");
            selectBasename = false;
            open();
        }

        onAccepted: function(text) {
            var val = (text || "").trim();
            if (val.length === 0)
                return;
            var created = mode === "new_folder"
                ? core.create_folder(engine.current_path, val)
                : core.create_file(engine.current_path, val);
            if (created.length > 0)
                window.activePane.pendingSelect = [created];
        }
    }
        }
        Connections { target: inputModalLoader.item; ignoreUnknownSignals: true; function onClosed() { inputModalUnload.restart(); } }
        Timer { id: inputModalUnload; interval: 1500; onTriggered: if (inputModalLoader.item && !inputModalLoader.item.visible) inputModalLoader.active = false }
    }

    Loader {
        id: commandModalLoader
        active: false
        sourceComponent: Component {
    LoafTextPrompt {
        id: commandModal
        property string targetPath: ""
        function showFor(path) {
            targetPath = path;
            title = qsTr("Run Custom Command");
            label = qsTr("Command to open “%1”. Use %f where the file should go (it is appended if omitted).").arg(path.split("/").pop());
            placeholder = "mpv %f";
            initialText = core.get_setting("openWithCustomCommand") || "";
            confirmText = qsTr("Run");
            selectBasename = false;
            open();
        }
        onAccepted: function(text) {
            var cmd = (text || "").trim();
            if (cmd.length === 0)
                return;
            core.set_setting("openWithCustomCommand", cmd);
            core.run_custom_command(cmd, targetPath);
        }
    }
        }
        Connections { target: commandModalLoader.item; ignoreUnknownSignals: true; function onClosed() { commandModalUnload.restart(); } }
        Timer { id: commandModalUnload; interval: 1500; onTriggered: if (commandModalLoader.item && !commandModalLoader.item.visible) commandModalLoader.active = false }
    }

    Loader {
        id: cloneModalLoader
        active: false
        sourceComponent: Component {
    LoafTextPrompt {
        property string dest: ""
        title: qsTr("Clone Repository")
        label: qsTr("Repository address. It's cloned into a new folder here.")
        placeholder: "https://github.com/owner/repo"
        confirmText: qsTr("Clone")
        selectBasename: false
        function openFor(path) { dest = path; initialText = ""; open(); }
        onAccepted: function(text) {
            var url = (text || "").trim();
            if (url.length === 0)
                return;
            window.toast("info", qsTr("Cloning…"));
            core.git_clone(url, dest);
        }
    }
        }
        Connections { target: cloneModalLoader.item; ignoreUnknownSignals: true; function onClosed() { cloneModalUnload.restart(); } }
        Timer { id: cloneModalUnload; interval: 1500; onTriggered: if (cloneModalLoader.item && !cloneModalLoader.item.visible) cloneModalLoader.active = false }
    }

    Loader {
        id: patternModalLoader
        active: false
        sourceComponent: Component {
    LoafTextPrompt {
        id: patternModal
        title: qsTr("Select by Pattern")
        label: qsTr("Wildcards: * matches anything, ? one character (e.g. *.jpg)")
        placeholder: "*.jpg"
        confirmText: qsTr("Select")
        function openFor() { initialText = "*"; open(); }
        onAccepted: function(text) {
            if (text.trim().length > 0)
                window.activePane.selectPattern(text.trim());
        }
    }
        }
        Connections { target: patternModalLoader.item; ignoreUnknownSignals: true; function onClosed() { patternModalUnload.restart(); } }
        Timer { id: patternModalUnload; interval: 1500; onTriggered: if (patternModalLoader.item && !patternModalLoader.item.visible) patternModalLoader.active = false }
    }
    Loader {
        id: passwordModalLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: passwordModal
        dialogWidth: 400
        property var request: ({})
        property bool submitting: false
        title: request.passphrase ? qsTr("Unlock SSH Key") : request.kind === "luks" ? qsTr("Unlock Drive") : (request.kind === "compress" ? qsTr("Encrypted Archive") : ((request.kind === "network" || request.kind === "smb") ? qsTr("Connect to Network Drive") : qsTr("Password Required")))

        function openFor(req) {
            submitting = false;
            request = req;
            pwField.text = "";
            pwRepeat.text = "";
            rememberBox.checked = false;
            open();
        }
        // Focus only works once the popup is really shown.
        onOpened: pwField.forceActiveFocus()
        onClosed: {
            if (!visible && !submitting && request.kind === "luks" && request.device === window.pendingMountDevice)
                window.cancelDriveOpen();
        }
        // A new archive's password is typed twice: a typo would lock the
        // files away for good.
        readonly property bool needsRepeat: request.kind === "compress"
        readonly property bool mismatch: needsRepeat && pwRepeat.text.length > 0 && pwRepeat.text !== pwField.text
        readonly property bool canAccept: pwField.text.length > 0 && (!needsRepeat || pwRepeat.text === pwField.text)
        function accept() {
            var pw = pwField.text;
            if (!canAccept)
                return;
            var r = request;
            submitting = true;
            close();
            if (r.kind === "compress")
                core.compress(JSON.stringify(r.paths), r.format, pw);
            else if (r.kind === "archive")
                core.extract(r.archive, r.into_subfolder, pw);
            else if (r.kind === "luks")
                core.unlock_drive(r.device, pw, rememberBox.checked);
            else if (r.kind === "network" || r.kind === "smb")
                core.connect_network(r.id, pw, rememberBox.checked);
        }

        function promptText() {
            var r = request;
            if (r.error && !r.passphrase)
                return qsTr("Wrong password, try again.");
            if (r.kind === "luks")
                return qsTr("Enter the passphrase for %1").arg(r.device || "");
            if (r.passphrase)
                return r.error ? qsTr("That passphrase didn't unlock %1. Try again.").arg(r.key || qsTr("the key"))
                    : qsTr("Enter the passphrase for your SSH key %1. It stays unlocked in your SSH agent until you log out.").arg(r.key || "");
            if (r.kind === "network" || r.kind === "smb") {
                var user = r.username ? r.username + "@" : "";
                return qsTr("Enter the password for %1").arg(user + (r.server || ""));
            }
            if (r.kind === "compress")
                return qsTr("Set a password to protect the archive");
            return qsTr("“%1” is encrypted").arg((r.archive || "").split("/").pop());
        }

        Text {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: passwordModal.request.error ? theme.danger : theme.textMuted
            font.pixelSize: theme.fs(12)
            text: passwordModal.promptText()
        }
        LoafTextField {
            id: pwField
            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: passwordModal.request.passphrase ? qsTr("Passphrase") : qsTr("Password")
            color: theme.textMain
            onAccepted: passwordModal.needsRepeat ? pwRepeat.forceActiveFocus() : passwordModal.accept()
        }
        LoafTextField {
            id: pwRepeat
            visible: passwordModal.needsRepeat
            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: qsTr("Repeat password")
            color: theme.textMain
            onAccepted: passwordModal.accept()
        }
        Text {
            visible: passwordModal.mismatch
            text: qsTr("The passwords don't match")
            color: theme.danger
            font.pixelSize: theme.fs(11)
        }
        LoafCheckBox {
            id: rememberBox
            visible: !passwordModal.request.passphrase && (passwordModal.request.kind === "luks" || passwordModal.request.kind === "smb" || passwordModal.request.kind === "network")
            text: qsTr("Remember in the keyring")
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: passwordModal.close() }
            LoafButton { text: passwordModal.request.kind === "compress" ? qsTr("Create") : ((passwordModal.request.kind === "smb" || passwordModal.request.kind === "network") ? qsTr("Connect") : qsTr("Unlock")); variant: "filled"; enabled: passwordModal.canAccept; onClicked: passwordModal.accept() }
        }
    }
        }
        Connections { target: passwordModalLoader.item; ignoreUnknownSignals: true; function onClosed() { passwordModalUnload.restart(); } }
        Timer { id: passwordModalUnload; interval: 1500; onTriggered: if (passwordModalLoader.item && !passwordModalLoader.item.visible) passwordModalLoader.active = false }
    }
    Loader {
        id: networkDialogLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: networkDialog
        dialogWidth: 460
        property string editingId: ""
        property string editingProtocol: "smb"
        // SFTP sign-in: "password" or "key", and the key file ("" = automatic).
        property string sshAuth: "password"
        property string sshKey: ""
        property var sshInfo: ({ hosts: [], keys: [], agent: false })
        readonly property var sshKeyOptions: {
            var list = [{ value: "", label: qsTr("Automatic (SSH agent and ~/.ssh/config)") }];
            var keys = networkDialog.sshInfo.keys || [];
            for (var i = 0; i < keys.length; i++) list.push({ value: keys[i].path, label: keys[i].label });
            if (networkDialog.sshKey.length > 0 && !keys.some(function(k) { return k.path === networkDialog.sshKey; }))
                list.push({ value: networkDialog.sshKey, label: networkDialog.sshKey });
            return list;
        }
        title: editingId.length > 0 ? qsTr("Edit Network Drive") : qsTr("Add Network Drive")

        // Fills the form from a ~/.ssh/config host. The alias stays as the
        // server so ssh applies the rest of that host's settings itself.
        function useSshHost(h) {
            networkNameField.text = h.alias;
            networkServerField.text = h.alias;
            networkUserField.text = h.user || "";
            networkPortField.text = "";
            sshAuth = "key";
            sshKey = "";
        }

        function openFor(profile) {
            var p = profile || {};
            editingId = p.profile_id || p.id || "";
            editingProtocol = p.protocol || "smb";
            networkProtocolSelect.value = editingProtocol;
            networkNameField.text = theme.resolveRustMessage(p.name || p.label || "");
            networkServerField.text = p.server || "";
            networkShareField.text = p.share || "";
            networkUserField.text = p.username || "";
            networkDomainField.text = p.domain || "";
            networkPortField.text = (p.port && p.port > 0) ? p.port.toString() : "";
            networkSslSwitch.checked = (p.ssl !== undefined) ? p.ssl : true;
            try { sshInfo = JSON.parse(core.ssh_info_json()); } catch (e) { sshInfo = { hosts: [], keys: [], agent: false }; }
            // New SFTP drives try keys first: most SSH servers use them.
            sshAuth = p.auth === "key" || (!p.id && !p.profile_id) ? "key" : "password";
            sshKey = p.key_file || "";
            open();
        }

        LoafSegmented {
            id: networkProtocolSelect
            Layout.fillWidth: true
            options: [
                { value: "smb", label: qsTr("SMB") },
                { value: "webdav", label: qsTr("WebDAV") },
                { value: "sftp", label: qsTr("SFTP") },
                { value: "ftp", label: qsTr("FTP") }
            ]
            value: networkDialog.editingProtocol
            onSelected: function(v) {
                networkDialog.editingProtocol = v;
                // Most FTP servers have no TLS; WebDAV almost always does.
                if (networkDialog.editingId.length === 0)
                    networkSslSwitch.checked = v !== "ftp";
            }
        }

        Text {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            text: networkDialog.editingProtocol === "webdav"
                ? qsTr("Connect to a WebDAV cloud storage (Nextcloud, ownCloud, Apache) with your credentials.")
                : networkDialog.editingProtocol === "sftp"
                    ? qsTr("Connect to any computer or server you can SSH into. Your SSH keys are used when the server accepts them.")
                    : networkDialog.editingProtocol === "ftp"
                        ? qsTr("Connect to an FTP server. Turn on TLS when the server supports FTPS.")
                        : qsTr("Connect to a Windows, Samba or NAS share with your username and password.")
        }

        ColumnLayout {
            visible: networkDialog.editingProtocol === "sftp" && networkDialog.editingId.length === 0
                && (networkDialog.sshInfo.hosts || []).length > 0
            Layout.fillWidth: true
            spacing: 6
            Text { text: qsTr("From your SSH config"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: networkDialog.sshInfo.hosts || []
                    delegate: LoafButton {
                        required property var modelData
                        text: modelData.alias
                        icon: "terminal-window"
                        variant: networkServerField.text === modelData.alias ? "filled" : "tonal"
                        tooltipText: (modelData.user ? modelData.user + "@" : "") + (modelData.hostname || modelData.alias)
                        onClicked: networkDialog.useSshHost(modelData)
                    }
                }
            }
        }

        Text { text: qsTr("Display name"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
        LoafTextField { id: networkNameField; Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" ? qsTr("My Cloud") : networkDialog.editingProtocol === "sftp" ? qsTr("Home Server") : qsTr("Studio NAS") }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                Text { text: qsTr("Server / Host"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
                LoafTextField { id: networkServerField; Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" || networkDialog.editingProtocol === "ftp" ? "files.example.com" : "192.168.1.20" }
            }
            ColumnLayout {
                Layout.preferredWidth: 90
                spacing: 6
                Text { text: qsTr("Port (opt)"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
                LoafTextField { id: networkPortField; Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" ? (networkSslSwitch.checked ? "443" : "80")
                    : networkDialog.editingProtocol === "sftp" ? "22"
                    : networkDialog.editingProtocol === "ftp" ? "21" : "445" }
            }
        }

        Text {
            text: networkDialog.editingProtocol === "webdav" ? qsTr("Remote path")
                : networkDialog.editingProtocol === "smb" ? qsTr("Share name") : qsTr("Folder to open (optional)")
            color: theme.textMuted; font.pixelSize: theme.fs(12)
        }
        LoafTextField { id: networkShareField; Layout.fillWidth: true; color: theme.textMain
            placeholderText: networkDialog.editingProtocol === "webdav" ? "/remote.php/webdav"
                : networkDialog.editingProtocol === "smb" ? "media"
                : networkDialog.editingProtocol === "sftp" ? "/home/alice" : "/pub" }

        RowLayout {
            visible: networkDialog.editingProtocol === "webdav" || networkDialog.editingProtocol === "ftp"
            Layout.fillWidth: true
            spacing: 12
            Text {
                text: networkDialog.editingProtocol === "ftp" ? qsTr("Use TLS (FTPS)") : qsTr("Use HTTPS (SSL)")
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                Layout.fillWidth: true
            }
            LoafSwitch {
                id: networkSslSwitch
                checked: true
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                Text { text: qsTr("Username (optional)"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
                LoafTextField { id: networkUserField; Layout.fillWidth: true; color: theme.textMain; placeholderText: "alice" }
            }
            ColumnLayout {
                visible: networkDialog.editingProtocol === "smb"
                Layout.fillWidth: true
                spacing: 6
                Text { text: qsTr("Domain (optional)"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
                LoafTextField { id: networkDomainField; Layout.fillWidth: true; color: theme.textMain; placeholderText: "WORKGROUP" }
            }
        }

        ColumnLayout {
            visible: networkDialog.editingProtocol === "sftp"
            Layout.fillWidth: true
            spacing: 6
            Text { text: qsTr("Sign in with"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
            LoafSegmented {
                Layout.fillWidth: true
                options: [
                    { value: "key", label: qsTr("SSH key") },
                    { value: "password", label: qsTr("Password") }
                ]
                value: networkDialog.sshAuth
                onSelected: function(v) { networkDialog.sshAuth = v; }
            }
            LoafSelect {
                visible: networkDialog.sshAuth === "key"
                Layout.fillWidth: true
                options: networkDialog.sshKeyOptions
                value: networkDialog.sshKey
                accessibleName: qsTr("SSH key")
                onSelected: function(v) { networkDialog.sshKey = v; }
            }
            Text {
                visible: networkDialog.sshAuth === "key"
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                text: networkDialog.sshKey.length === 0
                    ? qsTr("Uses the keys in your SSH agent and ~/.ssh/config, like ssh does.")
                    : networkDialog.sshInfo.agent
                        ? qsTr("Loaf adds this key to your SSH agent when connecting, and asks for its passphrase if it has one.")
                        : qsTr("No SSH agent is running, so a chosen key can't be used. Pick Automatic and set the key in ~/.ssh/config instead.")
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: networkDialog.close() }
            LoafButton {
                text: networkDialog.editingId.length > 0 ? qsTr("Save") : qsTr("Add")
                variant: "filled"
                enabled: networkServerField.text.trim().length > 0 && (networkDialog.editingProtocol !== "smb" || networkShareField.text.trim().length > 0)
                onClicked: {
                    var portNum = parseInt(networkPortField.text.trim(), 10);
                    if (isNaN(portNum) || portNum <= 0 || portNum > 65535) portNum = 0;
                    var proto = networkDialog.editingProtocol;
                    var id = core.save_network_profile(
                        networkDialog.editingId,
                        proto,
                        networkNameField.text,
                        networkServerField.text,
                        networkShareField.text,
                        networkUserField.text,
                        networkDomainField.text,
                        portNum,
                        networkSslSwitch.checked
                    );
                    if (id.length === 0) {
                        window.toast("error", qsTr("Server address is required"));
                        return;
                    }
                    core.set_network_ssh(id, proto === "sftp" ? networkDialog.sshAuth : "password", networkDialog.sshKey);
                    networkDialog.editingId = id;
                    networkDialog.close();
                    window.toast("info", qsTr("Network drive saved"));
                }
            }
        }
    }
        }
        Connections { target: networkDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { networkDialogUnload.restart(); } }
        Timer { id: networkDialogUnload; interval: 1500; onTriggered: if (networkDialogLoader.item && !networkDialogLoader.item.visible) networkDialogLoader.active = false }
    }
    Loader {
        id: confirmDialogLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: confirmDialog
        dialogWidth: 420
        property string message: ""
        property string actionText: qsTr("OK")
        property var onConfirm: null
        // Requests that arrive while one is open wait their turn instead of
        // silently replacing it (its button would then do something else).
        property var queue: []
        function ask(t, msg, action, fn) {
            if (visible) {
                queue = queue.concat([[t, msg, action, fn]]);
                return;
            }
            title = t;
            message = msg;
            actionText = action;
            onConfirm = fn;
            open();
        }
        onClosed: {
            if (queue.length > 0) {
                var next = queue[0];
                queue = queue.slice(1);
                Qt.callLater(function() { window.askConfirm(next[0], next[1], next[2], next[3]); });
            }
        }
        Text {
            Layout.fillWidth: true
            text: confirmDialog.message
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: confirmDialog.close() }
            LoafButton {
                text: confirmDialog.actionText
                variant: "danger"
                onClicked: {
                    var fn = confirmDialog.onConfirm;
                    confirmDialog.close();
                    if (fn)
                        fn();
                }
            }
        }
    }
        }
        Connections { target: confirmDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { confirmDialogUnload.restart(); } }
        Timer { id: confirmDialogUnload; interval: 1500; onTriggered: if (confirmDialogLoader.item && !confirmDialogLoader.item.visible && confirmDialogLoader.item.queue.length === 0) confirmDialogLoader.active = false }
    }
    Loader {
        id: placeEditLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: placeEdit
        title: qsTr("Edit Sidebar Entry")
        dialogWidth: 440
        property var place: ({})
        function openFor(p) {
            place = p;
            nameField.text = theme.resolveRustMessage(p.name || "");
            pathField.text = p.path;
            open();
        }
        onOpened: { nameField.forceActiveFocus(); nameField.selectAll(); }
        Text { text: qsTr("Name"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
        LoafTextField { id: nameField; Layout.fillWidth: true; color: theme.textMain }
        Text { text: qsTr("Folder"); color: theme.textMuted; font.pixelSize: theme.fs(12) }
        LoafTextField {
            id: pathField
            Layout.fillWidth: true
            color: theme.textMain
            font.family: theme.monoFont
            Keys.onTabPressed: function(e) { text = core.complete_path(text, true); e.accepted = true; }
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: placeEdit.close() }
            LoafButton {
                text: qsTr("Save")
                variant: "filled"
                onClicked: {
                    core.edit_place(placeEdit.place.id, nameField.text.trim() || theme.resolveRustMessage(placeEdit.place.name || ""), pathField.text.trim());
                    placeEdit.close();
                }
            }
        }
    }
        }
        Connections { target: placeEditLoader.item; ignoreUnknownSignals: true; function onClosed() { placeEditUnload.restart(); } }
        Timer { id: placeEditUnload; interval: 1500; onTriggered: if (placeEditLoader.item && !placeEditLoader.item.visible) placeEditLoader.active = false }
    }
    Loader {
        id: customizePlacesLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: customizePlaces
        title: qsTr("Customize Sidebar")
        dialogWidth: Math.max(280, Math.min(560, window.width - 32))
        property var all: []
        property var allDrives: []
        property string activeTab: "places"
        onOpened: {
            all = JSON.parse(core.all_places_json() || "[]");
            try { allDrives = JSON.parse(core.drives_json || "[]"); } catch (e) { allDrives = []; }
            activeTab = "places";
        }
        Connections {
            target: core
            function onPlaces_jsonChanged() {
                if (customizePlaces.visible)
                    customizePlaces.all = JSON.parse(core.all_places_json() || "[]");
            }
            function onDrives_jsonChanged() {
                if (customizePlaces.visible) {
                    try { customizePlaces.allDrives = JSON.parse(core.drives_json || "[]"); } catch (e) { customizePlaces.allDrives = []; }
                }
            }
        }

        LoafSegmented {
            Layout.fillWidth: true
            options: [
                { value: "places", label: qsTr("Places"), shortLabel: qsTr("Places"), icon: "folder" },
                { value: "custom", label: qsTr("Custom"), shortLabel: qsTr("Custom"), icon: "tag" },
                { value: "drives", label: qsTr("Drives"), shortLabel: qsTr("Drives"), icon: "hard-drives" },
                { value: "network", label: qsTr("Network"), shortLabel: qsTr("Network"), icon: "network" }
            ]
            value: customizePlaces.activeTab
            onSelected: function(v) { customizePlaces.activeTab = v; }
        }

        // 1. PLACES & BOOKMARKS
        ColumnLayout {
            visible: customizePlaces.activeTab === "places"
            Layout.fillWidth: true
            spacing: 8

            ListView {
                id: customizePlacesList
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(380, window.height * 0.42, contentHeight)
                clip: true
                model: customizePlaces.all
                ScrollBar.vertical: ScrollBar {}
                spacing: 4

                delegate: Rectangle {
                    id: placeRow
                    required property var modelData
                    required property int index
                    width: ListView.view.width
                    height: 40
                    radius: theme.radiusM
                    color: dragHandleArea.containsMouse ? theme.hoverOverlay : "transparent"

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 10
                    Item {
                        width: 20; height: 32
                        LoafIcon {
                            anchors.centerIn: parent
                            name: "dots-six-vertical"
                            size: 16
                            color: dragHandleArea.containsMouse ? theme.primary : theme.outline
                        }
                            MouseArea {
                                id: dragHandleArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.SizeVerCursor
                                property int startY: 0
                                property int startIdx: -1
                                onPressed: function(mouse) {
                                    startY = mouse.y;
                                    startIdx = placeRow.index;
                                }
                                onPositionChanged: function(mouse) {
                                    if (pressed) {
                                        var pt = mapToItem(customizePlacesList.contentItem, mouse.x, mouse.y);
                                        var targetIdx = Math.max(0, Math.min(customizePlaces.all.length - 1, Math.floor(pt.y / 44)));
                                        if (targetIdx !== placeRow.index) {
                                            core.move_place(placeRow.modelData.id, targetIdx);
                                        }
                                    }
                                }
                            }
                        }

                    LoafIcon {
                        name: placeRow.modelData.icon || "folder"
                        size: 16
                        color: placeRow.modelData.hidden ? theme.outline : theme.primary
                    }

                    Text {
                        text: theme.resolveRustMessage(placeRow.modelData.name || "")
                        color: placeRow.modelData.hidden ? theme.textMuted : theme.textMain
                        font.pixelSize: theme.fs(13)
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        opacity: placeRow.modelData.hidden ? 0.55 : 1.0
                    }
                    LoafButton {
                        icon: placeRow.modelData.hidden ? "eye-slash" : "eye"
                        variant: "text"
                        Accessible.name: placeRow.modelData.hidden ? qsTr("Show in sidebar") : qsTr("Hide from sidebar")
                        tooltipText: Accessible.name
                        onClicked: core.set_place_hidden(placeRow.modelData.id, !placeRow.modelData.hidden)
                    }
                    LoafButton {
                        icon: "trash"
                        variant: "text"
                        enabled: placeRow.modelData.kind === "bookmark" || (placeRow.modelData.id && placeRow.modelData.id.indexOf("bookmark:") === 0)
                        Accessible.name: qsTr("Remove bookmark")
                        tooltipText: Accessible.name
                        onClicked: {
                            if (placeRow.modelData.path)
                                core.remove_bookmark(placeRow.modelData.path);
                            else
                                core.set_place_hidden(placeRow.modelData.id, true);
                        }
                    }
                }
            }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }
            LoafSwitch {
                label: qsTr("Hide Trash when empty (shows when dragging)")
                checked: theme.hideTrashWhenEmpty
                onToggled: function(c) { theme.hideTrashWhenEmpty = c; }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                LoafButton {
                    text: qsTr("Add Place…")
                    icon: "plus"
                    variant: "tonal"
                    onClicked: window.openLazy(addPlacePromptLoader, "open", [])
                }
                LoafButton {
                    text: qsTr("Reset")
                    variant: "text"
                    onClicked: core.reset_places()
                }
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Done")
                    variant: "filled"
                    onClicked: customizePlaces.close()
                }
            }
        }
        // 2. CUSTOM TABS
        ColumnLayout {
            visible: customizePlaces.activeTab === "custom"
            Layout.fillWidth: true
            spacing: 8
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                    text: qsTr("Create your own sidebar tabs to group folders")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                    Layout.fillWidth: true
                }

                LoafButton {
                    text: qsTr("New Tab…")
                    icon: "plus"
                    variant: "tonal"
                    onClicked: window.openLazy(newCustomTabPromptLoader, "open", [])
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

            Item {
                visible: !theme.sidebarCustomTabs || theme.sidebarCustomTabs.length === 0
                Layout.fillWidth: true
                Layout.preferredHeight: 160

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 8

                    LoafIcon {
                        Layout.alignment: Qt.AlignHCenter
                        name: "folder-plus"
                        size: 34
                        color: theme.outline
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: qsTr("No custom tabs created yet")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(13)
                    }

                    LoafButton {
                        Layout.alignment: Qt.AlignHCenter
                        text: qsTr("Create New Tab…")
                        icon: "plus"
                        variant: "filled"
                        onClicked: window.openLazy(newCustomTabPromptLoader, "open", [])
                    }
                }
            }

            ListView {
                id: customTabsList
                visible: theme.sidebarCustomTabs && theme.sidebarCustomTabs.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(320, window.height * 0.42, contentHeight)
                clip: true
                model: theme.sidebarCustomTabs
                ScrollBar.vertical: ScrollBar {}
                spacing: 8

                delegate: Rectangle {
                    id: tabCard
                    required property var modelData
                    required property int index
                    width: ListView.view.width
                    height: tabCol.implicitHeight
                    color: "transparent"

                    ColumnLayout {
                        id: tabCol
                        anchors.fill: parent
                        spacing: 0

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 40
                            spacing: 10

                            LoafIcon {
                                name: tabCard.modelData.icon || "tag"
                                size: 16
                                color: theme.primary
                            }

                            Text {
                                text: tabCard.modelData.name || ""
                                color: theme.textMain
                                font.pixelSize: theme.fs(13)
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }

                            Text {
                                text: qsTr("%1 items").arg(tabCard.modelData.items ? tabCard.modelData.items.length : 0)
                                color: theme.textMuted
                                font.pixelSize: theme.fs(11)
                            }

                            LoafButton {
                                icon: "plus"
                                variant: "text"
                                Accessible.name: qsTr("Add folder to tab")
                                ToolTip.visible: hovered
                                ToolTip.text: qsTr("Add Folder")
                                onClicked: window.openLazy(addFolderToTabPromptLoader, "openFor", [tabCard.modelData.id])
                            }

                            LoafButton {
                                icon: "pencil-simple"
                                variant: "text"
                                Accessible.name: qsTr("Rename tab")
                                ToolTip.visible: hovered
                                ToolTip.text: qsTr("Rename")
                                onClicked: window.openLazy(renameCustomTabPromptLoader, "openFor", [tabCard.modelData.id])
                            }

                            LoafButton {
                                icon: "trash"
                                variant: "danger"
                                Accessible.name: qsTr("Delete tab")
                                ToolTip.visible: hovered
                                ToolTip.text: qsTr("Delete")
                                onClicked: theme.removeCustomTab(tabCard.modelData.id)
                            }
                        }

                        Repeater {
                            model: tabCard.modelData.items || []

                            delegate: Rectangle {
                                id: folderRow
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                radius: theme.radiusM
                                color: itemHover.containsMouse ? theme.hoverOverlay : "transparent"

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 10

                                    LoafIcon {
                                        name: folderRow.modelData.icon || "folder"
                                        size: 16
                                        color: theme.secondary
                                    }

                                    Text {
                                        text: folderRow.modelData.name || ""
                                        color: theme.textMain
                                        font.pixelSize: theme.fs(13)
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: folderRow.modelData.path || ""
                                        color: theme.textMuted
                                        font.pixelSize: theme.fs(10)
                                        font.family: "monospace"
                                        elide: Text.ElideMiddle
                                        Layout.maximumWidth: 140
                                    }

                                    LoafButton {
                                        icon: "x"
                                        variant: "text"
                                        Accessible.name: qsTr("Remove folder")
                                        onClicked: theme.removeCustomTabItem(tabCard.modelData.id, folderRow.modelData.id)
                                    }
                                }

                                MouseArea {
                                    id: itemHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.NoButton
                                }
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

            RowLayout {
                Layout.fillWidth: true
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Done")
                    variant: "filled"
                    onClicked: customizePlaces.close()
                }
            }
        }

        // 3. STORAGE DRIVES
        ColumnLayout {
            visible: customizePlaces.activeTab === "drives"
            Layout.fillWidth: true
            spacing: 8

            LoafSwitch {
                Layout.fillWidth: true
                label: qsTr("Show internal drives in sidebar")
                checked: theme.sidebarShowInternalDrives
                onToggled: function(c) { theme.sidebarShowInternalDrives = c; }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

            Text {
                visible: customizePlaces.allDrives.length === 0
                Layout.fillWidth: true
                Layout.topMargin: 8
                Layout.bottomMargin: 8
                text: qsTr("No drives are currently available.")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
            }

            ListView {
                id: customizeDrivesList
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(320, window.height * 0.42, contentHeight)
                clip: true
                model: customizePlaces.allDrives
                ScrollBar.vertical: ScrollBar {}
                spacing: 4

                delegate: Rectangle {
                    id: driveRow
                    required property var modelData
                    required property int index
                    width: ListView.view.width
                    height: 40
                    radius: theme.radiusM
                    color: driveRowHover.containsMouse ? theme.hoverOverlay : "transparent"

                    readonly property string driveId: (modelData && (modelData.device || modelData.name)) || ""
                    readonly property bool isInternal: modelData && !modelData.is_external && modelData.provider !== "mtp"
                    readonly property bool isIndividuallyHidden: theme.isDriveHiddenInSidebar(driveId)
                    readonly property bool isEffectivelyHidden: isIndividuallyHidden || (!theme.sidebarShowInternalDrives && isInternal)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 10

                        Item { width: 20; height: 32 }

                        LoafIcon {
                            name: modelData.icon || (modelData.provider === "mtp" ? "device-mobile" : (modelData.is_external ? "usb" : "hard-drive"))
                            size: 16
                            color: driveRow.isEffectivelyHidden ? theme.outline : theme.primary
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: theme.resolveRustMessage((modelData.name && String(modelData.name).length > 0 ? modelData.name : modelData.device) || "")
                                color: driveRow.isEffectivelyHidden ? theme.textMuted : theme.textMain
                                font.pixelSize: theme.fs(13)
                                font.bold: true
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                opacity: driveRow.isEffectivelyHidden ? 0.6 : 1.0
                            }

                            Text {
                                text: (driveRow.isInternal ? qsTr("Internal") : qsTr("External"))
                                    + (modelData.device ? " • " + modelData.device : "")
                                    + (modelData.mount_point ? " • " + modelData.mount_point : "")
                                    + (!theme.sidebarShowInternalDrives && driveRow.isInternal ? " (" + qsTr("hidden by setting") + ")" : "")
                                color: theme.textMuted
                                font.pixelSize: theme.fs(11)
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }

                        LoafButton {
                            icon: driveRow.isEffectivelyHidden ? "eye-slash" : "eye"
                            variant: "text"
                            Accessible.name: driveRow.isEffectivelyHidden ? qsTr("Show in sidebar") : qsTr("Hide from sidebar")
                            tooltipText: Accessible.name
                            onClicked: {
                                if (driveRow.isInternal && !theme.sidebarShowInternalDrives) {
                                    theme.sidebarShowInternalDrives = true;
                                    if (driveRow.isIndividuallyHidden)
                                        theme.setDriveHiddenInSidebar(driveRow.driveId, false);
                                } else {
                                    theme.setDriveHiddenInSidebar(driveRow.driveId, !driveRow.isIndividuallyHidden);
                                }
                            }
                        }

                        MouseArea {
                            id: driveRowHover
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.NoButton
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                LoafButton {
                    text: qsTr("Unhide All Drives")
                    icon: "arrow-counter-clockwise"
                    variant: "tonal"
                    enabled: Object.keys(theme.sidebarHiddenDrives).length > 0 || !theme.sidebarShowInternalDrives
                    onClicked: {
                        theme.sidebarHiddenDrives = {};
                        theme.sidebarShowInternalDrives = true;
                    }
                }

                Item { Layout.fillWidth: true }

                LoafButton {
                    text: qsTr("Done")
                    variant: "filled"
                    onClicked: customizePlaces.close()
                }
            }
        }

        // 4. NETWORK DRIVES
        ColumnLayout {
            visible: customizePlaces.activeTab === "network"
            Layout.fillWidth: true
            spacing: 8

            Text {
                visible: customizeNetworkList.count === 0
                Layout.fillWidth: true
                Layout.topMargin: 8
                Layout.bottomMargin: 8
                text: qsTr("No network locations are currently available.")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
            }

            ListView {
                id: customizeNetworkList
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(320, window.height * 0.42, contentHeight)
                clip: true
                model: {
                    var np = [];
                    for (var i = 0; i < customizePlaces.all.length; ++i) {
                        var p = customizePlaces.all[i];
                        if (p.kind === "network" || p.kind === "smb" || p.kind === "smb-discovery")
                            np.push(p);
                    }
                    return np;
                }
                ScrollBar.vertical: ScrollBar {}
                spacing: 4

                delegate: Rectangle {
                    id: netRow
                    required property var modelData
                    required property int index
                    width: ListView.view.width
                    height: 40
                    radius: theme.radiusM
                    color: netRowHover.containsMouse ? theme.hoverOverlay : "transparent"

                    readonly property string netId: (modelData && (modelData.id || modelData.path || modelData.name)) || ""
                    readonly property bool isHidden: theme.isDriveHiddenInSidebar(netId)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 10

                        Item { width: 20; height: 32 }

                        LoafIcon {
                            name: modelData.icon || "network"
                            size: 16
                            color: netRow.isHidden ? theme.outline : theme.primary
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: theme.resolveRustMessage(modelData.name || modelData.label || modelData.server || "")
                                color: netRow.isHidden ? theme.textMuted : theme.textMain
                                font.pixelSize: theme.fs(13)
                                font.bold: true
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                opacity: netRow.isHidden ? 0.6 : 1.0
                            }

                            Text {
                                text: modelData.path || modelData.server || qsTr("Network share")
                                color: theme.textMuted
                                font.pixelSize: theme.fs(11)
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }

                        LoafButton {
                            icon: netRow.isHidden ? "eye-slash" : "eye"
                            variant: "text"
                            Accessible.name: netRow.isHidden ? qsTr("Show in sidebar") : qsTr("Hide from sidebar")
                            tooltipText: Accessible.name
                            onClicked: theme.setDriveHiddenInSidebar(netRow.netId, !netRow.isHidden)
                        }

                        LoafButton {
                            icon: "trash"
                            variant: "text"
                            enabled: !!modelData.profile_id
                                || modelData.kind === "smb-discovery"
                                || (modelData.kind === "network" && !!modelData.path)
                            Accessible.name: qsTr("Remove network share")
                            tooltipText: enabled ? Accessible.name : ""
                            onClicked: {
                                if (modelData.profile_id) {
                                    window.removeNetworkDrive(modelData.profile_id, modelData.name);
                                } else if (modelData.kind === "smb-discovery") {
                                    core.ignore_smb_server(modelData.server);
                                } else if (modelData.kind === "network" && modelData.path) {
                                    core.remove_bookmark(modelData.path);
                                }
                            }
                        }
                    }

                    MouseArea {
                        id: netRowHover
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                LoafButton {
                    text: qsTr("Add Network Share…")
                    icon: "plus"
                    variant: "tonal"
                    onClicked: {
                        customizePlaces.close();
                        window.openNetworkEditor({});
                    }
                }

                Item { Layout.fillWidth: true }

                LoafButton {
                    text: qsTr("Done")
                    variant: "filled"
                    onClicked: customizePlaces.close()
                }
            }
        }
    }

        }
        Connections { target: customizePlacesLoader.item; ignoreUnknownSignals: true; function onClosed() { customizePlacesUnload.restart(); } }
        Timer { id: customizePlacesUnload; interval: 1500; onTriggered: if (customizePlacesLoader.item && !customizePlacesLoader.item.visible) customizePlacesLoader.active = false }
    }

    Loader {
        id: newCustomTabPromptLoader
        active: false
        sourceComponent: Component {
            LoafTextPrompt {
                id: newCustomTabPrompt
                title: qsTr("New Sidebar Tab")
                label: qsTr("Enter the name for your custom sidebar tab:")
                placeholder: qsTr("e.g. Work, Projects, Media")
                confirmText: qsTr("Create Tab")
                onAccepted: function(text) {
                    var n = (text || "").trim();
                    if (n.length > 0) theme.addCustomTab(n);
                }
            }
        }
        Connections { target: newCustomTabPromptLoader.item; ignoreUnknownSignals: true; function onClosed() { newCustomTabPromptUnload.restart(); } }
        Timer { id: newCustomTabPromptUnload; interval: 1500; onTriggered: if (newCustomTabPromptLoader.item && !newCustomTabPromptLoader.item.visible) newCustomTabPromptLoader.active = false }
    }

    Loader {
        id: renameCustomTabPromptLoader
        active: false
        sourceComponent: Component {
            LoafTextPrompt {
                id: renameCustomTabPrompt
                property string tabId: ""
                title: qsTr("Rename Sidebar Tab")
                label: qsTr("Enter the new name for this tab:")
                confirmText: qsTr("Rename")
                function openFor(id) { tabId = id; open(); }
                onAccepted: function(text) {
                    var n = (text || "").trim();
                    if (n.length > 0 && tabId.length > 0) {
                        theme.renameCustomTab(tabId, n);
                    }
                }
            }
        }
        Connections { target: renameCustomTabPromptLoader.item; ignoreUnknownSignals: true; function onClosed() { renameCustomTabPromptUnload.restart(); } }
        Timer { id: renameCustomTabPromptUnload; interval: 1500; onTriggered: if (renameCustomTabPromptLoader.item && !renameCustomTabPromptLoader.item.visible) renameCustomTabPromptLoader.active = false }
    }

    Loader {
        id: addFolderToTabPromptLoader
        active: false
        sourceComponent: Component {
            LoafTextPrompt {
                id: addFolderToTabPrompt
                property string tabId: ""
                title: qsTr("Add Folder to Tab")
                label: qsTr("Enter the full path of the folder to add:")
                placeholder: "/home/user/folder"
                confirmText: qsTr("Add")
                selectBasename: false
                function openFor(id) { tabId = id; open(); }
                onAccepted: function(pathText) {
                    var p = (pathText || "").trim();
                    if (p.length > 0 && tabId.length > 0) {
                        theme.addCustomTabItem(tabId, { path: p });
                    }
                }
            }
        }
        Connections { target: addFolderToTabPromptLoader.item; ignoreUnknownSignals: true; function onClosed() { addFolderToTabPromptUnload.restart(); } }
        Timer { id: addFolderToTabPromptUnload; interval: 1500; onTriggered: if (addFolderToTabPromptLoader.item && !addFolderToTabPromptLoader.item.visible) addFolderToTabPromptLoader.active = false }
    }

    Loader {
        id: addPlacePromptLoader
        active: false
        sourceComponent: Component {
    LoafTextPrompt {
        id: addPlacePrompt
        title: qsTr("Add Place to Sidebar")
        label: qsTr("Enter the full path of the folder to add:")
        placeholder: "/home/user/my-folder"
        confirmText: qsTr("Add")
        selectBasename: false
        onAccepted: function(pathText) {
            var p = (pathText || "").trim();
            if (p.length > 0) {
                core.add_bookmark(p);
            }
        }
    }
        }
        Connections { target: addPlacePromptLoader.item; ignoreUnknownSignals: true; function onClosed() { addPlacePromptUnload.restart(); } }
        Timer { id: addPlacePromptUnload; interval: 1500; onTriggered: if (addPlacePromptLoader.item && !addPlacePromptLoader.item.visible) addPlacePromptLoader.active = false }
    }
    Loader {
        id: unsavedDialogLoader
        active: false
        sourceComponent: UnsavedChangesDialog {}
    }

    Loader {
        id: customizeContextMenuDialogLoader
        active: false
        sourceComponent: Component {
    LoafDialog {
        id: customizeContextMenuDialog
        title: qsTr("Customize Context Menu Actions")
        dialogWidth: 440

        readonly property var baseActions: [
            { id: "open", name: qsTr("Open"), icon: "arrow-square-out", shortcut: "Enter" },
            { id: "new_tab", name: qsTr("Open in New Tab"), icon: "tabs", shortcut: "" },
            { id: "open_with", name: qsTr("Open With"), icon: "app-window", shortcut: "" },
            { id: "open_containing", name: qsTr("Open Containing Folder"), icon: "folder-open", shortcut: "" },
            { id: "quick_look", name: qsTr("Quick Look"), icon: "eye", shortcut: "Space" },
            { id: "terminal", name: qsTr("Open in Terminal"), icon: "terminal", shortcut: "" },
            { id: "run", name: qsTr("Run Executable"), icon: "play", shortcut: "" },
            { id: "cut", name: qsTr("Cut"), icon: "scissors", shortcut: "Ctrl+X" },
            { id: "copy", name: qsTr("Copy"), icon: "copy", shortcut: "Ctrl+C" },
            { id: "copy_path", name: qsTr("Copy Path"), icon: "copy-simple", shortcut: theme.shortcutFor("copyPath") },
            { id: "paste", name: qsTr("Paste"), icon: "clipboard", shortcut: "Ctrl+V" },
            { id: "rename", name: qsTr("Rename"), icon: "pencil-simple", shortcut: "F2" },
            { id: "duplicate", name: qsTr("Duplicate"), icon: "copy-simple", shortcut: "" },
            { id: "make_link", name: qsTr("Make Link"), icon: "link", shortcut: "" },
            { id: "share", name: qsTr("Share…"), icon: "share-network", shortcut: "" },
            { id: "compress", name: qsTr("Compress"), icon: "file-archive", shortcut: "" },
            { id: "extract", name: qsTr("Extract"), icon: "archive", shortcut: "" },
            { id: "browse_archive", name: qsTr("Browse Archive"), icon: "folder-open", shortcut: "" },
            { id: "star", name: qsTr("Star / Unstar"), icon: "star", shortcut: "" },
            { id: "pin", name: qsTr("Add / Remove from Sidebar"), icon: "push-pin", shortcut: "Ctrl+D" },
            { id: "scripts", name: qsTr("Scripts"), icon: "scroll", shortcut: "" },
            { id: "admin", name: qsTr("Open as Administrator"), icon: "shield-check", shortcut: "" },
            { id: "delete", name: qsTr("Move to Trash"), icon: "trash", shortcut: "Del" },
            { id: "permanent_delete", name: qsTr("Delete Permanently"), icon: "x-circle", shortcut: "Shift+Del" },
            { id: "properties", name: qsTr("Properties"), icon: "info", shortcut: "Alt+Enter" },
            { id: "disk_usage", name: qsTr("Analyze Disk Usage"), icon: "chart-donut", shortcut: "" },
            { id: "new", name: qsTr("New…"), icon: "plus-circle", shortcut: "" },
            { id: "select_all", name: qsTr("Select All"), icon: "selection-all", shortcut: "Ctrl+A" },
            { id: "select_pattern", name: qsTr("Select by Pattern…"), icon: "selection", shortcut: "Ctrl+S" }
        ]

        property var orderedActions: []

        function refreshActions() {
            var savedOrder = [];
            try {
                var raw = core.get_setting("contextMenuOrder");
                if (raw && raw.length > 0) savedOrder = JSON.parse(raw);
            } catch (e) {}

            var list = baseActions.slice();
            if (savedOrder.length > 0) {
                list.sort(function(a, b) {
                    var ia = savedOrder.indexOf(a.id);
                    var ib = savedOrder.indexOf(b.id);
                    if (ia === -1 && ib === -1) return 0;
                    if (ia === -1) return 1;
                    if (ib === -1) return -1;
                    return ia - ib;
                });
            }
            orderedActions = list;
        }

        onOpened: refreshActions()

        function moveAction(fromIdx, toIdx) {
            if (fromIdx === toIdx || fromIdx < 0 || toIdx < 0 || fromIdx >= orderedActions.length || toIdx >= orderedActions.length)
                return;
            var list = orderedActions.slice();
            var item = list.splice(fromIdx, 1)[0];
            list.splice(toIdx, 0, item);
            orderedActions = list;
            var orderIds = list.map(function(x) { return x.id; });
            core.set_setting("contextMenuOrder", JSON.stringify(orderIds));
        }

        ListView {
            id: customizeContextMenuList
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(380, contentHeight)
            clip: true
            model: customizeContextMenuDialog.orderedActions
            ScrollBar.vertical: ScrollBar {}
            spacing: 4

            delegate: Rectangle {
                id: actionRow
                required property var modelData
                required property int index
                width: ListView.view.width
                height: 40
                radius: theme.radiusM
                color: actionDragHandle.containsMouse ? theme.hoverOverlay : "transparent"

                readonly property bool isHidden: !!(theme.disabledMenuItems && theme.disabledMenuItems[modelData.id])

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 10
                    Item {
                        width: 20; height: 32
                        LoafIcon {
                            anchors.centerIn: parent
                            name: "dots-six-vertical"
                            size: 16
                            color: actionDragHandle.containsMouse ? theme.primary : theme.outline
                        }
                        MouseArea {
                            id: actionDragHandle
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.SizeVerCursor
                            onPositionChanged: function(mouse) {
                                if (pressed) {
                                    var pt = mapToItem(customizeContextMenuList.contentItem, mouse.x, mouse.y);
                                    var targetIdx = Math.max(0, Math.min(customizeContextMenuDialog.orderedActions.length - 1, Math.floor(pt.y / 44)));
                                    if (targetIdx !== actionRow.index) {
                                        customizeContextMenuDialog.moveAction(actionRow.index, targetIdx);
                                    }
                                }
                            }
                        }
                    }

                    LoafIcon {
                        name: actionRow.modelData.icon || "circle"
                        size: 16
                        color: actionRow.isHidden ? theme.outline : theme.primary
                    }

                    Text {
                        text: actionRow.modelData.name || ""
                        color: actionRow.isHidden ? theme.textMuted : theme.textMain
                        font.pixelSize: theme.fs(13)
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        opacity: actionRow.isHidden ? 0.55 : 1.0
                    }

                    Text {
                        visible: actionRow.modelData.shortcut && actionRow.modelData.shortcut.length > 0
                        text: actionRow.modelData.shortcut || ""
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                    }
                    LoafButton {
                        icon: actionRow.isHidden ? "eye-slash" : "eye"
                        variant: "text"
                        Accessible.name: actionRow.isHidden ? qsTr("Show in context menu") : qsTr("Hide from context menu")
                        onClicked: {
                            var map = Object.assign({}, theme.disabledMenuItems || {});
                            if (actionRow.isHidden) {
                                delete map[actionRow.modelData.id];
                            } else {
                                map[actionRow.modelData.id] = true;
                            }
                            theme.disabledMenuItems = map;
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            LoafButton {
                text: qsTr("Reset to Default")
                variant: "text"
                onClicked: {
                    theme.disabledMenuItems = {};
                    theme.contextMenuMode = "full";
                    core.set_setting("contextMenuOrder", "[]");
                    customizeContextMenuDialog.refreshActions();
                }
            }
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Done")
                variant: "filled"
                onClicked: customizeContextMenuDialog.close()
            }
        }
    }
        }
        Connections { target: customizeContextMenuDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { customizeContextMenuDialogUnload.restart(); } }
        Timer { id: customizeContextMenuDialogUnload; interval: 1500; onTriggered: if (customizeContextMenuDialogLoader.item && !customizeContextMenuDialogLoader.item.visible) customizeContextMenuDialogLoader.active = false }
    }
}
