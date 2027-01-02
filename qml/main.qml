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
        viewPrefs.setHidden(!showHidden);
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
            eng.apply_view_prefs(JSON.stringify(p));
            if (withZoom && theme.zoomIndex !== p.zoom)
                theme.zoomIndex = p.zoom;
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
            window.focusSearchInput();
    }
    // The same words in more places, for this search only.
    function searchFurther(scope) {
        searchScope = scope;
        applySearch();
        window.focusSearchInput();
    }
    // A hidden search or path bar shows only while it is in use.
    property bool searchRevealed: false
    readonly property bool searchBarShown: activeView !== "file"
        && (theme.showSearchBar || searchRevealed || searchActive || searchInput.text.length > 0)
    readonly property bool pathBarShown: theme.showPathBar || isEditingPath
    function focusSearchInput() {
        searchRevealed = true;
        searchInput.forceActiveFocus();
    }
    function releaseSearchBar() {
        if (!searchInput.activeFocus && !searchMenuOpen && window.active)
            searchRevealed = false;
    }

    // Where each top bar part sits. Neighbouring buttons of one family share a pill.
    readonly property var topBarLayout: {
        var hidden = {
            nav: theme.toolbarOperations === "hidden",
            refresh: !theme.showRefreshButton,
            newTab: !theme.showNewTabButton,
            newWindow: !theme.showNewWindowButton
        };
        var family = { nav: "nav", refresh: "nav", newTab: "tabs", newWindow: "tabs" };
        var out = { pills: [], columns: {} };
        var keys = theme.topBarKeys();
        var column = 0;
        var last = "";
        for (var i = 0; i < keys.length; ++i) {
            var key = keys[i];
            if (family[key]) {
                if (hidden[key])
                    continue;
                if (family[key] === last) {
                    out.pills[out.pills.length - 1].buttons.push(key);
                } else {
                    out.pills.push({ column: ++column, buttons: [key] });
                    last = family[key];
                }
            } else {
                out.columns[key] = ++column;
                // A hidden part takes no room, so its neighbours can join up.
                if (!((key === "pathBar" && !theme.showPathBar) || (key === "search" && !theme.showSearchBar)
                        || (key === "notifications" && theme.notificationsButton === "off")))
                    last = "";
            }
        }
        return out;
    }

    function topBarAction(key) {
        var dir = (engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "";
        if (key === "nav")
            goBack();
        else if (key === "refresh")
            refreshCurrentView();
        else if (key === "newTab")
            newTab(dir);
        else
            core.open_new_window(dir);
    }

    function focusSearch() {
        window.focusSearchInput();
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
    // Filters and orders every right-click menu by the user's settings.
    readonly property MenuCatalog menus: MenuCatalog {}
    function openContextMenu(items, mx, my) {
        items = menus.apply(items);
        if (items.length === 0)
            return;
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
    readonly property bool anyModalOpen: paneTools.dialogOpen || !!(inputModalLoader.item && inputModalLoader.item.visible)
        || !!(propsDialog && propsDialog.visible) || !!(conflictDialog && conflictDialog.visible)
        || !!(passwordModalLoader.item && passwordModalLoader.item.visible)
        || !!(commandModalLoader.item && commandModalLoader.item.visible)
        || !!(openWithDialogLoader.item && openWithDialogLoader.item.visible)
        || !!(batchRename && batchRename.visible)
        || !!(extractDialogLoader.item && extractDialogLoader.item.visible)
        || !!(compressDialogLoader.item && compressDialogLoader.item.visible)
        || !!(confirmDialogLoader.item && confirmDialogLoader.item.visible)
        || !!(updateNotesLoader.item && updateNotesLoader.item.visible)
        || !!(updateAvailableLoader.item && updateAvailableLoader.item.visible)
        || !!(shareDialogLoader.item && shareDialogLoader.item.visible)
        || !!(flashImageDialogLoader.item && flashImageDialogLoader.item.visible)
        || !!(cloudAccountsLoader.item && cloudAccountsLoader.item.visible)
        || !!(localSendDialogLoader.item && localSendDialogLoader.item.visible)
        || !!(syncthingDialogLoader.item && syncthingDialogLoader.item.visible)
        || !!(unsavedDialogLoader.item && unsavedDialogLoader.item.visible)
        || saveSearchDialog.visible
        || !!(patternModalLoader.item && patternModalLoader.item.visible)
        || !!(placeEditLoader.item && placeEditLoader.item.visible)
        || !!(customizePlacesLoader.item && customizePlacesLoader.item.visible)
        || !!(networkDialogLoader.item && networkDialogLoader.item.visible)
        || !!(symlinkModalLoader.item && symlinkModalLoader.item.visible)
        || !!(addPlacePromptLoader.item && addPlacePromptLoader.item.visible)
        || !!(newCustomTabPromptLoader.item && newCustomTabPromptLoader.item.visible)
        || !!(renameCustomTabPromptLoader.item && renameCustomTabPromptLoader.item.visible)
        || !!(addFolderToTabPromptLoader.item && addFolderToTabPromptLoader.item.visible)
        || window.isEditingPath
    readonly property bool gridKeyboardReady: !(terminalLoader.open && terminalLoader.activeFocus) && activeView === "files" && !searchInput.activeFocus
        && !sidebar.keyboardHasFocus
        && !(activeFocusItem && activeFocusItem.topBarButton === true)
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
    ListModel { id: notificationLog }
    // How many arrived since the list was last open.
    property int unseenNotifications: 0

    function toast(kind, text) {
        toastItem.show(kind, text);
        if (kind !== "error" && kind !== "undo")
            return;
        notificationLog.insert(0, {
            kind: kind,
            text: theme.resolveRustMessage(text),
            when: new Date().toLocaleTimeString(Qt.locale(), "hh:mm")
        });
        if (notificationLog.count > 40)
            notificationLog.remove(40, notificationLog.count - 40);
        if (!notificationPopup.visible)
            window.unseenNotifications++;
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
        return theme.systemIcon(name);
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
        function onShareDialogRequested(shareId) {
            if (!window.visible)
                window.visible = true;
            window.raise();
            window.requestActivate();
            shareDialogLoader.active = true;
            shareDialogLoader.item.showShare(shareId);
        }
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
        if (!item.is_dir)
            core.set_setting("statsFilesOpened", String(Number(core.get_setting("statsFilesOpened") || "0") + 1));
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

    // Starts a copy/move, checking for name clashes off the UI thread first.
    function transfer(paths, dest, mode, fromCut) {
        if (dest.indexOf("archive://") === 0) {
            // Adding always copies, and only real files can be added.
            if (paths.every(function(path) { return path.indexOf("/") === 0; }))
                core.transfer(JSON.stringify(paths), dest, "copy", "rename");
            else
                window.toast("error", qsTr("Extract these first to add them to an archive"));
            return;
        }
        if (dest.indexOf("mtp:") === 0 || paths.some(function(path) { return path.indexOf("mtp:") === 0; })) {
            core.transfer(JSON.stringify(paths), dest, mode, "rename");
            return;
        }
        core.check_and_transfer(JSON.stringify(paths), dest, mode, !!fromCut);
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
        if (engine.location_kind === "archive") {
            // There is no trash inside an archive.
            window.deleteSelection();
            return;
        }
        core.trash_items(JSON.stringify(paths));
        activePane.clearSelection();
    }

    function deleteSelection() {
        var paths = selectedPaths();
        if (paths.length === 0 || ((engine.location_kind === "archive" || engine.location_kind === "mtp") && engine.read_only))
            return;
        var pane = activePane;
        window.askConfirm(
            paths.length === 1 ? qsTr("Permanently delete “%1”?").arg(paths[0].split(paths[0].startsWith("archive://") ? /[\/#]/ : "/").pop())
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
        if (engine.location_kind !== "dir" && !((engine.location_kind === "mtp" || engine.location_kind === "archive") && !engine.read_only))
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
        paneTools.linked = false;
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
        paneRow.mirrored = false;
        paneRow.openingLeft = false;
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
                return (rk === "dir" || rk === "mtp" || rk === "archive") ? rEngine.current_path : "";
            }
            var lEngine = pane0.engine;
            var lk = lEngine.location_kind;
            if (lEngine.read_only)
                return "";
            return (lk === "dir" || lk === "mtp" || lk === "archive") ? lEngine.current_path : "";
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

    function duplicateTab(index) {
        saveCurrentTab();
        var source = tabs[index];
        // An open file stays in one tab, so its edits have one owner.
        if (!source || source.view === "settings" || source.view === "pc" || source.view === "file")
            return;
        var list = tabs.slice();
        // The copy gets its own id from syncTabKeys.
        list.splice(index + 1, 0, Object.assign({}, source, { uid: 0, states: source.states.slice() }));
        tabs = list;
        restoreTab(index + 1);
        Qt.callLater(function() { tabStrip.positionViewAtIndex(window.currentTab, ListView.Contain); });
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

    function currentFilePath() {
        var t = tabs[currentTab];
        return t && t.view === "file" ? (t.filePath || "") : "";
    }

    function fileCrumbs(path) {
        var home = core.user_dir("HOME");
        var inHome = path.indexOf(home + "/") === 0;
        var at = inHome ? home : "";
        var list = [{ name: inHome ? qsTr("Home") : "/", path: inHome ? home : "/",
            icon: inHome ? "house" : "hard-drive", system_icon: inHome ? "user-home" : "drive-harddisk",
            is_root_place: true }];
        path.substring(at.length).split("/").forEach(function(part) {
            if (part.length === 0)
                return;
            at += "/" + part;
            list.push({ name: part, path: at, icon: "", system_icon: "", is_root_place: false });
        });
        return list;
    }

    // From a file tab, a folder crumb leaves the file first.
    function openCrumb(path) {
        if (window.activeView === "file") {
            window.showFiles();
            if (window.activeView === "file")
                return;
        }
        engine.set_path(path);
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

    // side 0 is the left pane, 1 the right one.
    function closeSplitHalf(i, side) {
        if (i === currentTab) {
            showFiles();
            if (!splitView || !pane1Loader.item)
                return;
            setActivePane(side === 0 ? pane1Loader.item : pane0);
            toggleSplit();
            tabsChanged();
            return;
        }
        var t = tabs[i];
        if (!t || !t.split)
            return;
        var state = t.states[1 - side];
        var list = tabs.slice();
        list[i] = Object.assign({}, t, { states: [state, ""], split: false, active: 0,
            title: titleFromState(state) });
        tabs = list;
    }

    property string splitSeedPath: ""
    // Side of the last closed pane; the next split opens there.
    property bool newPaneOnLeft: false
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
            newPaneOnLeft = activePane !== pane0;
            paneRow.openingLeft = false;
            // The focused pane survives. When it is the right one, the two trade folders
            // and sides, so pane0 takes over and grows from where the focused pane was.
            if (activePane !== pane0) {
                paneTools.linked = false;
                var kept = activePane.engine.get_state();
                var dropped = pane0.engine.get_state();
                var keptSelection = activePane.selectedPaths();
                activePane.clearSelection();
                pane0.clearSelection();
                pane0.renamingPath = "";
                paneRow.mirrored = true;
                activePane.engine.restore_state(dropped);
                pane0.pendingSelect = keptSelection;
                pane0.engine.restore_state(kept);
            }
            activePane = pane0;
            splitView = false;
            splitSeedPath = "";
            return;
        }
        splitSeedPath = (typeof seedPath === "string" && seedPath.length > 0)
            ? seedPath
            : (engine.location_kind === "dir" ? engine.current_path : core.user_dir("HOME"));
        paneRow.mirrored = false;
        if (newPaneOnLeft) {
            // pane0 is always the left one, so what is on screen moves over to
            // pane1 and pane0 becomes the new pane.
            var seed = splitSeedPath;
            splitSeedPath = "";
            splitSeedState = pane0.engine.get_state();
            pane0.clearSelection();
            pane0.renamingPath = "";
            // Set only now: this shows pane1, which loads and takes the seed at once.
            paneRow.openingLeft = true;
            splitView = true;
            seedSplit();
            pane0.engine.restore_state(JSON.stringify({ location: seed }));
            activePane = pane0;
            return;
        }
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
        if (window.visible) core.save_session(JSON.stringify(session));
    }

    // geometryOnly: started with explicit paths, so open just those.
    function restoreSession(geometryOnly, hasPaths) {
        var raw = core.startup_session(geometryOnly, hasPaths, portalOnly);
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
                if (s.pc) openPc();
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
            var info = JSON.parse(core.probe_path(p) || "{}");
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
        if (!core.get_setting("statsFirstRun"))
            core.set_setting("statsFirstRun", String(Date.now()));
        viewPrefs.load();
        Qt.callLater(core.resume_jobs);
        refreshCutSet();
        var pending = nativeBridge.takePendingOpen();
        // Explicit new-window launches with target paths stay single-tab without overwriting the main session.
        skipSessionSave = nativeBridge.newWindowOnly && pending.length > 0;
        var restored = restoreSession(skipSessionSave, pending.length > 0);
        if (nativeBridge.startupMode === "mini") {
            sidebar.expanded = false;
            viewPrefs.setZoom(1);
        }
        if (pending.length > 0)
            applyOpenPaths(pending, nativeBridge.startupMode === "edit" ? "edit" : "", !restored);
        globalKeyHandler.forceActiveFocus();
    }
    Shortcut { sequence: "F4"; enabled: window.activeView === "files" && !window.anyModalOpen && !nativeBridge.isAdmin && !theme.conflictsFor("embeddedTerminal", "F4").length && (window.gridKeyboardReady || (terminalLoader.open && terminalLoader.activeFocus)); onActivated: window.toggleTerminal() }

    function toggleTerminal() {
        if (window.activeView !== "files" || nativeBridge.isAdmin) return;
        if (terminalLoader.open) {
            terminalLoader.shown = false;
            window.defocusInputs();
        } else {
            if (terminalLoader.ending) terminalLoader.finish();
            terminalLoader.shown = true;
            terminalLoader.active = true;
            if (terminalLoader.item) terminalLoader.forceActiveFocus();
        }
    }

    function closeTerminal() {
        if (terminalLoader.open) window.defocusInputs();
        terminalLoader.shown = false;
        if (terminalSlot.reveal <= 0.001) terminalLoader.finish();
        else terminalLoader.ending = true;
    }

    Shortcut { sequence: theme.shortcutFor("undo"); enabled: core.can_undo && !window.anyModalOpen && !searchInput.activeFocus && window.activeView !== "file" && !(terminalLoader.open && terminalLoader.activeFocus); onActivated: core.undo() }
    Shortcut { sequences: [theme.shortcutFor("redo"), "Ctrl+Y"]; enabled: core.can_redo && !window.anyModalOpen && !searchInput.activeFocus && window.activeView !== "file" && !(terminalLoader.open && terminalLoader.activeFocus); onActivated: core.redo() }
    Shortcut { sequence: theme.shortcutFor("copy"); enabled: window.gridKeyboardReady; onActivated: window.copySelection(false) }
    Shortcut { sequence: theme.shortcutFor("cut"); enabled: window.gridKeyboardReady; onActivated: window.copySelection(true) }
    Shortcut { sequence: theme.shortcutFor("paste"); enabled: window.gridKeyboardReady && (engine.location_kind === "dir" || ((engine.location_kind === "mtp" || engine.location_kind === "archive") && !engine.read_only)); onActivated: window.pasteInto(engine.current_path) }
    Shortcut { sequence: theme.shortcutFor("selectAll"); enabled: window.gridKeyboardReady; onActivated: window.activePane.selectAll() }
    Shortcut { sequence: theme.shortcutFor("invertSelection"); enabled: window.gridKeyboardReady; onActivated: window.activePane.invertSelection() }
    Shortcut { sequence: theme.shortcutFor("selectPattern"); enabled: window.gridKeyboardReady; onActivated: window.openLazy(patternModalLoader, "openFor", []) }
    Shortcut { sequence: theme.shortcutFor("toggleHidden"); onActivated: window.toggleShowHidden() }
    Shortcut { sequence: theme.shortcutFor("toggleBackup"); enabled: window.gridKeyboardReady; onActivated: engine.toggle_show_backup() }
    Shortcut { sequence: theme.shortcutFor("openTerminal"); enabled: engine.location_kind === "dir" && window.gridKeyboardReady; onActivated: core.open_terminal(engine.current_path) }
    Shortcut { sequence: theme.shortcutFor("propertiesAlt"); enabled: window.activeView === "files" && !window.anyModalOpen && !searchInput.activeFocus; onActivated: window.showProperties(window.selectedPaths().length > 0 ? window.selectedPaths() : [engine.current_path]) }
    Shortcut { sequences: [theme.shortcutFor("editPath"), "Alt+D"]; onActivated: window.startEditingPath() }
    Shortcut { sequence: theme.shortcutFor("search"); enabled: window.activeView !== "file"; onActivated: window.focusSearch() }
    Shortcut { sequence: theme.shortcutFor("searchEverywhere"); enabled: window.activeView !== "file"; onActivated: { window.showFiles(); window.setSearchScope("home"); searchInput.selectAll(); } }
    Shortcut {
        sequence: theme.shortcutFor("rename")
        enabled: window.gridKeyboardReady && ((engine.location_kind !== "mtp" && engine.location_kind !== "archive") || (!engine.read_only && window.selectedPaths().length === 1))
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
                window.focusSearchInput();
                searchInput.text = searchInput.text.slice(0, -1);
                window.searchTyped();
            } else {
                window.goBack();
            }
        }
    }
    Shortcut {
        sequences: [theme.shortcutFor("refresh"), "Ctrl+R"].filter(key => key !== "F5" || !paneTools.canTransfer)
        onActivated: window.refreshCurrentView()
    }
    Shortcut { sequence: "F5"; enabled: paneTools.canTransfer && !theme.conflictsFor("refresh", "F5").length; onActivated: paneTools.transfer("copy") }
    Shortcut { sequence: "F6"; enabled: paneTools.canTransfer && !theme.conflictsFor("moveToPane", "F6").length; onActivated: paneTools.transfer("move") }
    Shortcut { sequence: theme.shortcutFor("newTab"); onActivated: window.newTab((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "") }
    Shortcut { sequence: theme.shortcutFor("closeTab"); onActivated: window.closeTab(window.currentTab) }
    Shortcut { sequences: [theme.shortcutFor("nextTab"), "Ctrl+PgDown"]; onActivated: window.switchTab((window.currentTab + 1) % window.tabs.length) }
    Shortcut { sequences: [theme.shortcutFor("prevTab"), "Ctrl+PgUp"]; onActivated: window.switchTab((window.currentTab + window.tabs.length - 1) % window.tabs.length) }
    Shortcut { sequence: theme.shortcutFor("newWindow"); onActivated: core.open_new_window((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "") }
    Shortcut { sequence: theme.shortcutFor("newFolder"); enabled: !window.anyModalOpen; onActivated: window.startNewFolder() }
    Shortcut { sequence: theme.shortcutFor("toggleSplit"); onActivated: window.toggleSplit() }

    // Two-finger gestures, set up under Settings > Behavior.
    readonly property bool gesturesLive: !anyModalOpen && (activeView === "files" || activeView === "pc" || activeView === "device" || activeView === "file")
        && !(quickLook && quickLook.visible && quickLook.pointerInside)
    GestureRecognizer {
        id: gestures
        onSwiped: function(direction) {
            // A view that scrolls sideways keeps the swipe for itself.
            if (window.activeView === "files" && window.activePane.scrollsSideways)
                return;
            if (theme.gestureSwipe === "history") {
                if (window.activeView === "file") {
                    var tab = window.tabs[window.currentTab];
                    var fileView = tab ? window.fileViewFor(tab.fileId) : null;
                    if (fileView && fileView.navigateWithAltArrow(direction > 0 ? -1 : 1))
                        return;
                }
                if (direction > 0)
                    window.goBack();
                else if (engine.can_go_forward && !window.isAuxView)
                    engine.go_forward();
            } else if (theme.gestureSwipe === "tabs" && window.tabs.length > 1) {
                window.switchTab((window.currentTab + window.tabs.length - direction) % window.tabs.length);
            }
        }
        onCircled: function(clockwise) { window.runGestureAction(clockwise ? theme.gestureCircle : theme.gestureCircleBack); }
        onShaken: window.runGestureAction(theme.gestureShake)
    }
    function runGestureAction(action) {
        var inFolder = activeView === "files";
        if (action === "reload")
            refreshCurrentView();
        else if (action === "new_tab")
            newTab("");
        else if (action === "close_tab")
            closeTab(currentTab);
        else if (!inFolder)
            return;
        else if (action === "parent")
            engine.navigate_up();
        else if (action === "hidden")
            window.toggleShowHidden();
        else if (action === "view_toggle")
            viewPrefs.toggleView();
        else if (action === "search")
            focusSearch();
        else if (action === "split")
            toggleSplit();
        else if (action === "new_folder" && engine.location_kind === "dir")
            openLazy(inputModalLoader, "showNewFolder", []);
    }
    // Stands in for a lifted finger when the platform sends no end phase.
    Timer { id: gestureIdle; interval: 200; onTriggered: gestures.end() }
    Connections {
        target: nativeBridge
        function onTouchpadScroll(dx, dy, phase) {
            if (!window.gesturesLive || phase === Qt.ScrollMomentum)
                return;
            if (phase === Qt.ScrollBegin)
                gestures.begin();
            if (phase === Qt.ScrollEnd) {
                gestureIdle.stop();
                gestures.end();
                return;
            }
            gestures.feed(dx, dy);
            gestureIdle.restart();
        }
    }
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

    // In-app updates: check at startup and every six hours. By default, offer
    // the release notes and let the user choose whether to install.
    property string lastPromptedUpdateVersion: ""
    property string deferredUpdateVersion: ""
    function checkForUpdates() {
        var now = Date.now();
        var last = Number(core.get_setting("updateCheckedAt") || "0");
        // Opening several windows in a row only asks GitHub once.
        if (now - last < 15 * 60 * 1000)
            return;
        core.set_setting("updateCheckedAt", String(now));
        core.start_update(core.get_setting("autoUpdate") === "true");
    }
    function maybeShowAvailableUpdate() {
        if (typeof core === "undefined" || !core)
            return;
        var status = {};
        try {
            status = JSON.parse(core.update_status_json() || "{}");
        } catch (e) {
            return;
        }
        if (status.state !== "available")
            return;
        var version = status.remote || "";
        if (!version
                || version === (core.get_setting("ignoredUpdateVersion") || "")
                || version === window.deferredUpdateVersion
                || version === window.lastPromptedUpdateVersion)
            return;
        window.lastPromptedUpdateVersion = version;
        openLazy(updateAvailableLoader, "showFor", [
            version, status.update_notes || "", status.update_url || ""
        ]);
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
        var url = status.notes_url || "";
        openLazy(updateNotesLoader, "showFor", [version, notes, url]);
    }
    property string lastUpdateState: ""
    Timer { interval: 15000; running: true; triggeredOnStart: true; onTriggered: window.checkForUpdates() }
    Timer { interval: 6 * 60 * 60 * 1000; running: true; repeat: true; onTriggered: window.checkForUpdates() }
    Timer {
        interval: 3000; running: true; repeat: true
        onTriggered: {
            window.maybeShowUpdateNotes();
            // Notes for this version may still be on their way.
            if (JSON.parse(core.update_status_json() || "{}").notes_state !== "loading") stop();
        }
    }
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
            window.maybeShowAvailableUpdate();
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
                window.focusSearchInput();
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
        onConflicts_found: function(conflictsJson, pathsJson, dest, mode, fromCut) {
            var conflicts = [];
            var paths = [];
            try { conflicts = JSON.parse(conflictsJson || "[]"); } catch (e) { conflicts = []; }
            try { paths = JSON.parse(pathsJson || "[]"); } catch (e) { paths = []; }
            if (conflicts.length > 0)
                openConflictDialog(conflicts, paths, dest, mode, fromCut);
        }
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
                if (ok && r.mode === "move" && JSON.stringify(r.sources) === JSON.stringify(window.mtpClipboardPaths)) {
                    window.mtpClipboardPaths = [];
                    window.mtpClipboardCut = false;
                    window.cutSet = {};
                }
            }
            if (ok && r && r.mode === "move" && r.sources) {
                var clip = nativeBridge.clipboardFiles();
                if (clip.cut && JSON.stringify(clip.paths) === JSON.stringify(r.sources)) {
                    window.afterCutPaste();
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
            if (ok && r && r.open_dir && r.open_dir.length > 0) {
                window.showFiles();
                searchInput.text = "";
                engine.set_path(r.open_dir);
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
        onShare_links_changed: function(shareId) {
            if (shareDialogLoader.item && shareDialogLoader.item.visible)
                shareDialogLoader.item.refreshLinks(shareId);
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
        onPaletteLost: function(name) {
            window.toast("info", qsTr("The palette “%1” is not available, so Loaf switched to another").arg(name));
        }
    }


    // The settings tab is part of the URL: settings://behavior and friends.
    // Order matches the `index` ids in SettingsView.mainTabsModel.
    readonly property var settingsSlugs: ["appearance", "text", "files", "behavior", "apps",
        "accessibility", "network", "share", "shortcuts", "experimental", "about", "sync", "devoptions"]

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
                     qsTr("Shortcuts"), qsTr("Experimental"), qsTr("About Loaf"), qsTr("Sync"),
                     qsTr("Dev Options")];
        return names[window.settingsTab] || names[0];
    }

    // `typed` starts a new path instead of editing the current one.
    function startEditingPath(typed) {
        var start = typeof typed === "string" ? typed : "";
        pathInput.text = start || (window.activeView === "pc" ? "pc://"
            : window.activeView === "file" ? window.currentFilePath()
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

    // The frame: top bar, tabs and sidebar share this one surface.
    Rectangle {
        anchors.fill: parent
        color: theme.backdropSurface(theme.surfaceContainer)
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10
        z: 1
        GridLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            id: topBar
            Layout.topMargin: 14
            Layout.leftMargin: 20
            Layout.rightMargin: 20
            columnSpacing: 8
            rows: 1

            LoafJoinedRect {
                Layout.row: 0
                Layout.column: 0
                id: adminBadge
                leftEnd: true
                rightEnd: true
                visible: nativeBridge.isAdmin
                Layout.preferredWidth: adminRow.implicitWidth + 24
                Layout.preferredHeight: 42
                color: theme.dangerContainer
                RowLayout {
                    id: adminRow
                    anchors.centerIn: parent
                    spacing: 8
                    LoafIcon { name: "shield-check"; size: 18; color: theme.danger }
                    Text { text: qsTr("Admin"); color: theme.danger; font.pixelSize: theme.fs(14); font.bold: true }
                }
            }
            Repeater {
                model: window.topBarLayout.pills
                delegate: LoafJoinedRect {
                    id: pill
                    leftEnd: true
                    rightEnd: true
                    required property var modelData
                    readonly property bool canBack: engine.can_go_back || window.isAuxView || window.searchActive
                    readonly property bool canForward: engine.can_go_forward && !window.isAuxView
                    readonly property bool showForward: modelData.buttons.indexOf("nav") >= 0
                        && (theme.toolbarOperations === "always"
                            || (theme.toolbarOperations === "auto" && canForward))
                    readonly property bool showRefresh: window.activeView !== "settings"
                    readonly property int actionCount: modelData.buttons.length + (showForward ? 1 : 0)
                        - (!showRefresh && modelData.buttons.indexOf("refresh") >= 0 ? 1 : 0)
                    Layout.row: 0
                    Layout.column: modelData.column
                    visible: actionCount > 0
                    Layout.preferredHeight: 42
                    Layout.preferredWidth: actionCount === 1 ? 44 : (36 * actionCount + 10)
                    Layout.minimumWidth: Layout.preferredWidth
                    color: theme.surfaceContainerHigh
                    opacity: (modelData.buttons.join() !== "nav" || canBack || canForward) ? 1.0 : 0.38
                    Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                    RowLayout {
                        anchors.centerIn: parent
                        spacing: 2
                        Repeater {
                            model: pill.modelData.buttons
                            delegate: RowLayout {
                                id: slot
                                required property string modelData
                                readonly property bool history: modelData === "nav"
                                spacing: 2
                                visible: modelData !== "refresh" || pill.showRefresh
                                TopIconButton {
                                    // Back and forward leave the file grid its keys.
                                    property bool topBarButton: !slot.history
                                    iconName: ({ nav: "caret-left", refresh: "arrow-clockwise", newTab: "tabs", newWindow: "app-window" })[slot.modelData]
                                    systemIcon: ({ nav: "go-previous-symbolic", refresh: "view-refresh-symbolic", newTab: "tab-new-symbolic", newWindow: "window-new-symbolic" })[slot.modelData]
                                    accessibleName: ({ nav: qsTr("Back"), refresh: qsTr("Refresh"), newTab: qsTr("New tab (Ctrl+T)"), newWindow: qsTr("New window (Ctrl+N)") })[slot.modelData]
                                    enabled: !slot.history || pill.canBack
                                    activeFocusOnTab: !slot.history
                                    Keys.onSpacePressed: clicked()
                                    Keys.onReturnPressed: clicked()
                                    Keys.onEnterPressed: clicked()
                                    onClicked: window.topBarAction(slot.modelData)
                                }
                                TopIconButton {
                                    visible: slot.history && pill.showForward
                                    enabled: pill.canForward
                                    iconName: "caret-right"
                                    systemIcon: "go-next-symbolic"
                                    accessibleName: qsTr("Forward")
                                    onClicked: engine.go_forward()
                                }
                            }
                        }
                    }
                }
            }

            // Tabs take the top bar's wide slot; the path heads the sheet.
            ListView {
                id: tabStrip
                readonly property bool wanted: !slideShow.running
                visible: wanted || Layout.preferredHeight > 0.5
                opacity: wanted ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Layout.row: 0
                Layout.column: window.topBarLayout.columns.pathBar
                Layout.fillWidth: true
                Layout.minimumWidth: 140
                Layout.preferredHeight: wanted ? 40 : 0
                Behavior on Layout.preferredHeight { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                orientation: ListView.Horizontal
                spacing: 2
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
                    parent: tabStrip
                    z: -2
                    width: Math.max(0, Math.min(tabStrip.width, tabStrip.contentWidth - 46))
                    height: 40
                    radius: theme.pillRadius(width, height)
                    color: theme.surfaceContainerHigh
                }
                Rectangle {
                    id: tabHighlight
                    parent: tabStrip.contentItem
                    readonly property Item target: tabStrip.currentDelegate
                    property bool settled: false
                    visible: target !== null
                    z: -1
                    x: target ? target.x + target.shift + 3 : 0
                    y: 3
                    width: target ? target.width - 6 : 0
                    height: 34
                    radius: theme.pillRadius(width, height)
                    color: theme.secondaryContainer
                    onTargetChanged: if (target && !settled) Qt.callLater(function() { tabHighlight.settled = true; })
                    Behavior on x { enabled: theme.animate && tabHighlight.settled && !tabStrip.reordering; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    Behavior on width { enabled: theme.animate && tabHighlight.settled && !tabStrip.reordering; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                }

                add: Transition {
                    enabled: theme.animate
                    NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                    NumberAnimation { property: "scale"; from: 0.6; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                }
                remove: Transition {
                    enabled: theme.animate
                    NumberAnimation { property: "opacity"; to: 0.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                    NumberAnimation { property: "scale"; to: 0.6; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                }
                // Also settles tabs that were still opening when they got moved.
                displaced: Transition {
                    enabled: theme.animate
                    NumberAnimation { properties: "x,y"; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                    NumberAnimation { properties: "opacity,scale"; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                }

                delegate: LoafJoinedRect {
                    id: tabDelegate
                    leftEnd: index === 0 || current
                    rightEnd: current || index === tabStrip.count - 1
                    innerRadius: theme.scaledRadius(5)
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
                            NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                        }
                    }
                    readonly property bool current: !closing && index === window.currentTab
                    readonly property bool isSplit: view !== "file" && (current ? window.splitView
                        : !!(tab && tab.split))
                    readonly property bool hovered: !tabStrip.reordering
                        && (tabMouse.containsMouse || leadClose.hovered || trailClose.hovered)
                    Accessible.role: Accessible.Button
                    Accessible.name: leftName + (isSplit ? " / " + rightName : "")
                    Accessible.onPressAction: window.switchTab(tabDelegate.index)

                    readonly property string view: current ? window.activeView : (tab ? tab.view || "files" : "files")
                    readonly property string leftName: current
                        ? (window.activeView === "settings" ? qsTr("Settings") : (window.activeView === "pc" ? (core.pc_name || core.hostname || qsTr("This PC"))
                            : window.activeView === "device" ? window.deviceTitle : (window.activeView === "file" ? window.currentFileTitle() + (window.isFileTabDirty(index) ? " •" : "") : pane0.engine.current_dir_name)))
                        : (tab && tab.view === "file")
                            ? (tab.title + (!closing && window.isFileTabDirty(index) ? " •" : ""))
                        : (tab && tab.view === "pc"
                            ? (core.pc_name || core.hostname || qsTr("This PC"))
                            : (tab ? ((tab.split ? window.titleFromState(tab.states[0]) : tab.title) || qsTr("Tab")) : ""))
                    readonly property string rightName: current && pane1Loader.item
                        ? pane1Loader.item.engine.current_dir_name
                        : ((tab && tab.split ? window.titleFromState(tab.states[1]) : "") || qsTr("Split"))

                    // A split tab stacks its panes, the focused one on top.
                    readonly property bool focusRight: isSplit && (current
                        ? !!pane1Loader.item && window.activePane === pane1Loader.item
                        : !!(tab && tab.active === 1))
                    readonly property string leftIcon: view === "settings" ? "gear" : (view === "pc" ? core.pc_icon
                        : view === "device" ? (current && window.pageDevice.icon || "device-mobile") : "folder")
                    // 0 with the left name on top, 1 with the right one there.
                    property real swap: focusRight ? 1 : 0
                    Behavior on swap { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial + 120; easing.type: Easing.InOutCubic } }

                    TextMetrics {
                        id: tabLeftMetrics
                        text: tabDelegate.leftName
                        // Always measured bold, so a swap never resizes the tab.
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                        font.bold: tabDelegate.current
                    }
                    TextMetrics {
                        id: tabRightMetrics
                        text: tabDelegate.rightName
                        // Always measured bold, so a swap never resizes the tab.
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                        font.bold: tabDelegate.current
                    }
                    width: isSplit
                        ? Math.min(260, Math.max(140, Math.max(tabLeftMetrics.advanceWidth, tabRightMetrics.advanceWidth) + 98))
                        : Math.min(240, Math.max(120, tabLeftMetrics.advanceWidth + 84))
                    height: 40
                    border.width: visualDragSource ? 1 : 0
                    border.color: theme.primary
                    Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                    color: visualDragSource ? (current ? theme.secondaryContainer : theme.surfaceContainerHigh)
                        : (!current && tabMouse.containsMouse ? theme.surfaceContainerHighest : "transparent")
                    Behavior on width { enabled: theme.animate && !tabStrip.reordering; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                    Behavior on color { enabled: theme.animate && !tabStrip.reordering; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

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
                        onDoubleClicked: function(m) {
                            if (m.button !== Qt.LeftButton || suppressClick) return;
                            // Undo the first click's pane swap.
                            if (tabDelegate.isSplit && pane1Loader.item)
                                window.setActivePane(window.activePane === pane0 ? pane1Loader.item : pane0);
                            window.duplicateTab(tabDelegate.index);
                        }
                        onClicked: function(m) {
                            if (suppressClick) return;
                            if (m.button === Qt.MiddleButton) {
                                window.closeTab(tabDelegate.index);
                                return;
                            }
                            // Clicking the open split tab swaps the focused pane.
                            var wasCurrent = tabDelegate.current;
                            window.switchTab(tabDelegate.index);
                            if (!tabDelegate.isSplit)
                                window.setActivePane(pane0);
                            else if (wasCurrent && pane1Loader.item)
                                window.setActivePane(window.activePane === pane0 ? pane1Loader.item : pane0);
                        }
                    }

                    DropArea {
                        id: tabDrop
                        anchors.fill: parent
                        keys: ["text/uri-list"]
                        function dropUrls(urls, dropX, dropY, dropEvent) {
                            // The lower line takes drops for the other pane.
                            var isRight = tabDelegate.isSplit
                                && (dropY > tabDelegate.height / 2) !== tabDelegate.focusRight;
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
                            implicitWidth: tabDelegate.isSplit ? 30 : 16
                            implicitHeight: 24
                            property real close: tabDelegate.hovered && !tabDelegate.current ? 1 : 0
                            Behavior on close { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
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
                        Item {
                            anchors.fill: parent
                            visible: tabDelegate.isSplit && opacity > 0
                            opacity: 1 - lead.close
                            // Left pane top-left, right pane bottom-right.
                            Repeater {
                                model: 2
                                LoafIcon {
                                    required property int index
                                    readonly property bool focused: (index === 1) === tabDelegate.focusRight
                                    x: index * 11 + 3
                                    y: index * 8 + 1
                                    name: index === 1 ? "folder" : tabDelegate.leftIcon
                                    size: 14
                                    scale: focused ? 1.1 : 0.82
                                    color: focused ? theme.primary : theme.textMuted
                                    Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects } }
                                }
                            }
                        }
                        LoafIcon {
                            anchors.centerIn: parent
                            visible: !tabDelegate.isSplit && tabDelegate.view !== "file" && opacity > 0
                            opacity: 1 - lead.close
                            scale: 1 - 0.5 * lead.close
                            rotation: 90 * lead.close
                            name: tabDelegate.leftIcon
                            size: 14
                            color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMuted
                        }
                        TopIconButton {
                            id: leadClose
                            fg: tabDelegate.current ? theme.secondaryContainerFg : theme.textMain
                            implicitWidth: 24
                            implicitHeight: 24
                            anchors.centerIn: parent
                            iconName: "x"
                            small: true
                            visible: opacity > 0
                            opacity: lead.close
                            scale: 0.5 + 0.5 * lead.close
                            rotation: 90 * (lead.close - 1)
                            accessibleName: tabDelegate.isSplit ? qsTr("Close focused pane") : qsTr("Close tab")
                            onClicked: tabDelegate.isSplit ? window.closeSplitHalf(tabDelegate.index, tabDelegate.focusRight ? 1 : 0)
                                : window.closeTab(tabDelegate.index)
                        }
                        }
                        Item {
                            Layout.fillWidth: true
                            height: parent.height
                            // Each name keeps its own line of text and travels between the
                            // two lines. The one going down steps aside and fades, so it
                            // passes behind the one coming up.
                            component PaneName: Text {
                                id: paneName
                                property real low: 0 // 0 is the top line, 1 the bottom
                                property bool sinking: false
                                readonly property real dip: sinking ? Math.sin(Math.PI * low) : 0
                                x: 16 * dip
                                y: tabDelegate.isSplit ? 13 + 14 * low - height / 2 : (parent.height - height) / 2
                                z: sinking ? 0 : 1
                                width: parent.width - x
                                scale: 1 - 0.17 * low - 0.1 * dip
                                transformOrigin: Item.Left
                                opacity: (1 - 0.3 * low) * (1 - 0.85 * dip)
                                color: tabDelegate.current ? theme.secondaryContainerFg : theme.textMain
                                font.pixelSize: theme.fs(12)
                                font.bold: tabDelegate.current && low < 0.5
                                font.weight: theme.fw(tabDelegate.current && low < 0.5)
                                font.family: theme.fontFamily
                                elide: Text.ElideRight
                            }
                            PaneName {
                                id: tabLeftLabel
                                text: tabDelegate.leftName
                                low: tabDelegate.isSplit ? tabDelegate.swap : 0
                                sinking: tabDelegate.focusRight
                            }
                            PaneName {
                                id: tabRightLabel
                                visible: tabDelegate.isSplit
                                text: tabDelegate.rightName
                                low: 1 - tabDelegate.swap
                                sinking: !tabDelegate.focusRight
                            }
                        }

                        Item {
                            property real shown: tabDelegate.current ? 1 : 0
                            Behavior on shown { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                            Layout.preferredWidth: 24 * shown
                            Layout.preferredHeight: 24
                            TopIconButton {
                                id: trailClose
                                fg: tabDelegate.current ? theme.secondaryContainerFg : theme.textMain
                                implicitWidth: 24
                                implicitHeight: 24
                                anchors.centerIn: parent
                                iconName: "x"
                                small: true
                                tonal: true
                                visible: opacity > 0
                                enabled: tabDelegate.current
                                opacity: parent.shown
                                scale: 0.4 + 0.6 * parent.shown
                                accessibleName: tabDelegate.isSplit ? qsTr("Close focused pane") : qsTr("Close tab")
                                onClicked: tabDelegate.isSplit ? window.closeSplitHalf(tabDelegate.index, tabDelegate.focusRight ? 1 : 0)
                                    : window.closeTab(tabDelegate.index)
                            }
                        }
                    }
                }

                footer: Item {
                    width: 46
                    height: 40
                    Rectangle {
                        anchors.right: parent.right
                        width: 40
                        height: 40
                        radius: theme.pillRadius(width, height)
                        color: theme.surfaceContainerHigh
                    }
                    TopIconButton {
                        anchors.right: parent.right
                        anchors.rightMargin: 2
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "plus"
                        accessibleName: qsTr("New tab")
                        onClicked: window.newTab((engine.location_kind === "dir" || engine.location_kind === "mtp") ? engine.current_path : "")
                    }
                }
            }

            // Search: typing filters this folder; the pills search below
            // this folder or the whole home folder in the background.
            LoafJoinedRect {
                id: searchBar
                leftEnd: true
                rightEnd: true
                visible: window.searchBarShown
                Layout.row: 0
                Layout.column: window.topBarLayout.columns.search
                Layout.fillWidth: false
                Layout.preferredHeight: 42
                // The tabs need the room: below a wide window search is a button until used.
                readonly property bool inUse: window.width >= 1400 || searchInput.activeFocus
                    || searchInput.text.length > 0 || window.searchActive || window.searchMenuOpen
                Layout.preferredWidth: !inUse ? 44 : searchInput.activeFocus ? (window.width < 900 ? 280 : 340) : 220
                Layout.minimumWidth: !inUse ? 44 : (window.width < 760 ? 80 : 120)
                Layout.maximumWidth: searchBar.Layout.preferredWidth
                color: searchInput.activeFocus ? theme.surfaceContainerHighest : theme.surfaceContainerHigh
                clip: true
                border.width: searchInput.activeFocus ? 2 : 0
                border.color: theme.primary

                Behavior on Layout.preferredWidth { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                MouseArea {
                    anchors.fill: parent
                    z: 2
                    visible: !searchBar.inUse
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Search")
                    Accessible.onPressAction: window.focusSearchInput()
                    onClicked: window.focusSearchInput()
                }

                RowLayout {
                    id: searchRow
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 3
                    spacing: 6

                    LoafIcon {
                        name: engine.searching ? "hourglass" : "magnifying-glass"
                        size: 16
                        color: searchInput.activeFocus ? theme.primary : theme.textMuted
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
                        onActiveFocusChanged: if (!activeFocus) Qt.callLater(window.releaseSearchBar)

                        Text {
                            text: window.activeView === "settings" ? qsTr("Search settings…")
                                : (window.activeView === "pc" || window.activeView === "device" || window.searchScope === "home" ? qsTr("Search everywhere…")
                                : (window.searchScope === "folder" && window.canSearchSubfolders ? qsTr("Search subfolders…")
                                : qsTr("Filter this folder…")))
                            color: theme.textMuted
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

                    LoafButton {
                        id: searchSettingsBtn
                        visible: window.activeView === "files" && searchBar.inUse
                        icon: "sliders-horizontal"
                        variant: window.searchMenuOpen ? "tonal" : "text"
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
                }
            }
            LoafJoinedRect {
                id: viewBtnGroup
                leftEnd: true
                rightEnd: true
                visible: window.activeView === "files"
                Layout.row: 0
                Layout.column: window.topBarLayout.columns.view
                Layout.preferredHeight: 42
                Layout.preferredWidth: viewBtnRow.implicitWidth + 8
                Layout.minimumWidth: Layout.preferredWidth
                color: theme.surfaceContainerHigh

                RowLayout {
                    id: viewBtnRow
                    anchors.centerIn: parent
                    spacing: 2

                    TopIconButton {
                        iconName: engine.view_mode === "list" ? "list" : (engine.view_mode === "bookshelf" ? "books" : "squares-four")
                        accessibleName: qsTr("Toggle view mode")
                        activeFocusOnTab: true
                        Keys.onSpacePressed: clicked()
                        Keys.onReturnPressed: clicked()
                        Keys.onEnterPressed: clicked()
                        onClicked: viewPrefs.toggleView()
                    }
                    LoafButton {
                        id: viewTextView
                        readonly property bool viewMenuOpen: !!(viewMenuLoader.item && viewMenuLoader.item.visible)
                        text: window.width >= 900 ? qsTr("View") : ""
                        icon: window.width >= 900 ? "" : "sliders-horizontal"
                        variant: viewMenuOpen ? "tonal" : "text"
                        accessibleName: qsTr("View options")
                        onClicked: {
                            if (viewMenuOpen)
                                viewMenuLoader.item.close();
                            else
                                window.openLazy(viewMenuLoader, "openViewMenu", []);
                        }
                    }
                }
            }
            LoafJoinedRect {
                id: notificationsChip
                leftEnd: true
                rightEnd: true
                visible: theme.notificationsButton === "always"
                    || (theme.notificationsButton !== "off" && notificationLog.count > 0)
                Layout.row: 0
                Layout.column: window.topBarLayout.columns.notifications
                Layout.preferredHeight: 42
                Layout.preferredWidth: 44
                Layout.minimumWidth: 44
                color: theme.surfaceContainerHigh

                TopIconButton {
                    id: notificationsButton
                    anchors.centerIn: parent
                    iconName: "bell"
                    systemIcon: "preferences-system-notifications-symbolic"
                    accessibleName: qsTr("Notifications")
                    activeFocusOnTab: true
                    Keys.onSpacePressed: clicked()
                    Keys.onReturnPressed: clicked()
                    Keys.onEnterPressed: clicked()
                    onClicked: notificationPopup.toggle(notificationsChip)
                }
                Rectangle {
                    x: parent.width / 2 + 3
                    y: 6
                    width: Math.max(16, unseenCount.implicitWidth + 8)
                    height: 16
                    radius: 8
                    color: theme.danger
                    scale: window.unseenNotifications > 0 ? 1 : 0
                    visible: scale > 0
                    Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    Text {
                        id: unseenCount
                        anchors.centerIn: parent
                        text: Math.max(1, window.unseenNotifications)
                        color: theme.surface
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(10)
                        font.weight: Font.Bold
                    }
                }
            }
            LoafJoinedRect {
                id: mainEmptyTrashChip
                leftEnd: true
                rightEnd: true
                Layout.row: 0
                Layout.column: 99
                visible: window.activeView === "files" && engine.location_kind === "trash" && engine.item_count > 0
                Layout.preferredHeight: 42
                Layout.preferredWidth: emptyTrashRow.implicitWidth + 24
                Layout.minimumWidth: Layout.preferredWidth
                color: emptyTrashMouse.containsMouse ? theme.hoverOverlay : theme.backdropSurface(theme.surfaceContainer)
                border.width: window.emptyTrashArmed ? 2 : 0
                border.color: theme.danger
                clip: true

                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                RowLayout {
                    id: emptyTrashRow
                    anchors.centerIn: parent
                    spacing: 8

                    LoafIcon {
                        name: "broom"
                        size: 16
                        color: emptyTrashMouse.containsMouse || window.emptyTrashArmed ? theme.danger : theme.textMuted
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Text {
                        visible: window.width >= 900
                        text: window.emptyTrashArmed ? qsTr("Click again to confirm") : qsTr("Empty Trash")
                        color: emptyTrashMouse.containsMouse || window.emptyTrashArmed ? theme.danger : theme.textMain
                        font.pixelSize: theme.fs(13)
                        font.bold: true
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }
                }

                MouseArea {
                    id: emptyTrashMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: window.emptyTrashArmed ? qsTr("Click again to confirm") : qsTr("Empty Trash")
                    Accessible.onPressAction: window.confirmEmptyTrash(true)
                    onEntered: if (window.width < 900 && typeof tooltip !== "undefined")
                        tooltip.show(emptyTrashMouse, window.emptyTrashArmed ? qsTr("Click again to confirm") : qsTr("Empty Trash"))
                    onExited: if (typeof tooltip !== "undefined") tooltip.hide(emptyTrashMouse)
                    onClicked: window.confirmEmptyTrash(true)
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: 20
            spacing: 12

            Sidebar {
                id: sidebar
                Layout.fillHeight: true
                Layout.preferredWidth: implicitWidth
                Behavior on Layout.preferredWidth { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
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
                spacing: 0

                Item {
                    id: mainStage
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    readonly property bool splitFiles: window.activeView === "files" && window.splitView && !!pane1Loader.item
                    readonly property var focusedHalf: window.activePane === pane0 ? pane0Container : pane1Container
                    readonly property var otherHalf: window.activePane === pane0 ? pane1Container : pane0Container
                    readonly property var otherPane: window.activePane === pane0 ? pane1Loader.item : pane0

                    RowLayout {
                        id: sheetHeader
                        // Heads the sheet on the pane's own badge row, so no height is lost.
                        z: 1
                        x: mainStage.splitFiles ? mainStage.focusedHalf.x + 14 : 14
                        y: 14
                        height: 42
                        visible: window.pathBarShown
                        width: (mainStage.splitFiles ? mainStage.focusedHalf.width : parent.width) - 28
                            - (window.activeView === "files" && window.activePane ? window.activePane.badgesWidth + 8 : 0)

                        LoafJoinedRect {
                            id: pathBar
                            leftEnd: true
                            rightEnd: true
                            visible: window.pathBarShown
                            Layout.fillWidth: true
                            Layout.minimumWidth: 140
                            Layout.preferredHeight: 42
                            color: window.isEditingPath ? theme.backdropSurface(theme.surfaceContainerHighest) : "transparent"
                            border.width: window.isEditingPath ? 2 : 0
                            border.color: theme.primary
                            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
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
                                        ? core.pc_icon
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
                                        : window.activeView === "file" ? window.currentFilePath()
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
                                spacing: 2
                                clip: true
                                readonly property bool fileView: window.activeView === "file"
                                visible: !window.isEditingPath && (window.activeView === "files" || fileView) && theme.pathBarMode !== "text"
                                model: fileView ? window.fileCrumbs(window.currentFilePath())
                                    : JSON.parse(engine.breadcrumbs_json || "[]")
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
                                        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                                        NumberAnimation { property: "scale"; from: 0.8; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                                    }
                                }
                                displaced: Transition {
                                    enabled: theme.animate
                                    NumberAnimation { properties: "x,y"; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                                }

                                delegate: RowLayout {
                                    id: crumbDelegate
                                    required property var modelData
                                    required property int index
                                    height: breadcrumbs.height
                                    spacing: 0
                                    // A long path folds its middle folders into one "…".
                                    readonly property bool folded: breadcrumbs.tight && index > 0 && index < breadcrumbs.currentCrumb - 1
                                    readonly property bool foldMark: folded && index === 1
                                    visible: !folded || foldMark
                                    // A list keeps a hidden item's room unless told otherwise.
                                    width: visible ? implicitWidth : -breadcrumbs.spacing

                                    Item {
                                        id: chip
                                        Layout.preferredHeight: 36
                                        Layout.preferredWidth: chipRow.implicitWidth + 28
                                        readonly property var nextCrumb: breadcrumbs.model[crumbDelegate.index + 1]
                                        readonly property bool isCurrent: !crumbDelegate.modelData.is_forward && (!nextCrumb || nextCrumb.is_forward)
                                        readonly property bool dropHover: crumbDrop.containsDrag && crumbDrop.path === crumbDelegate.modelData.path
                                        Accessible.role: Accessible.Button
                                        Accessible.name: crumbDelegate.modelData.name
                                        readonly property bool isFile: breadcrumbs.fileView && isCurrent
                                        Accessible.onPressAction: {
                                            if (chip.isCurrent && !window.searchActive)
                                                window.startEditingPath();
                                            else
                                                window.openCrumb(crumbDelegate.modelData.path);
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: chip.isCurrent ? theme.pillRadius(width, height) : theme.scaledRadius(10)
                                            color: chip.dropHover ? theme.primaryContainer
                                                : (crumbDelegate.modelData.is_forward ? "transparent" : (chip.isCurrent ? theme.secondaryContainer
                                                : theme.backdropSurface(chipMouse.containsMouse ? theme.surfaceContainerHighest : theme.surfaceContainerHigh)))
                                            border.color: chip.dropHover ? theme.primary : (crumbDelegate.modelData.is_forward ? theme.outlineAlpha(theme.outline) : "transparent")
                                            border.width: (chip.dropHover || crumbDelegate.modelData.is_forward) ? 1 : 0
                                        }

                                        RowLayout {
                                            id: chipRow
                                            anchors.centerIn: parent
                                            spacing: 6
                                            LoafIcon {
                                                visible: crumbDelegate.modelData.is_root_place && theme.glyphIcons
                                                name: crumbDelegate.modelData.icon || "folder"
                                                size: 15
                                                color: chip.isCurrent ? theme.secondaryContainerFg : theme.textMain
                                            }
                                            Image {
                                                visible: crumbDelegate.modelData.is_root_place && !theme.glyphIcons
                                                source: visible ? window.systemIcon(crumbDelegate.modelData.system_icon || "folder") : ""
                                                Layout.preferredWidth: 15
                                                Layout.preferredHeight: 15
                                                sourceSize.width: 32
                                                sourceSize.height: 32
                                                fillMode: Image.PreserveAspectFit
                                            }
                                            Text {
                                                id: chipLabel
                                                text: crumbDelegate.foldMark ? "…" : crumbDelegate.modelData.name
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
                                                if (chip.isFile && m.button !== Qt.LeftButton)
                                                    return;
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
                                                    window.openCrumb(path);
                                                }
                                            }
                                        }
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
                                    if (p.indexOf("/") !== 0 || (breadcrumbs.fileView && i === breadcrumbs.count - 1))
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
                                visible: window.activeView !== "files" && window.activeView !== "file" && !window.isEditingPath && theme.pathBarMode !== "text"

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
                                    color: theme.textMuted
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
                                                : core.pc_icon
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
                    }

                    Item {
                        id: otherBar
                        z: 1
                        visible: mainStage.splitFiles && window.pathBarShown
                        x: mainStage.otherHalf.x + 14
                        y: 14
                        height: 42
                        width: mainStage.otherHalf.width - 28
                            - (mainStage.otherPane ? mainStage.otherPane.badgesWidth + 8 : 0)
                        opacity: 0.55
                        clip: true

                        readonly property var eng: mainStage.otherPane ? mainStage.otherPane.engine : null
                        readonly property var crumbs: eng ? JSON.parse(eng.breadcrumbs_json || "[]").filter(function(c) { return !c.is_forward; }) : []
                        readonly property bool tight: {
                            var w = 0;
                            for (var i = 0; i < crumbs.length; ++i)
                                w += crumbMetrics.advanceWidth(crumbs[i].name) + 30 + (crumbs[i].is_root_place ? 21 : 0);
                            return w > width;
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: window.setActivePane(mainStage.otherPane)
                        }

                        Text {
                            visible: theme.pathBarMode === "text"
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            text: otherBar.eng ? otherBar.eng.current_path : ""
                            color: theme.textMain
                            font.pixelSize: theme.fs(13)
                            font.family: theme.monoFont
                            elide: Text.ElideMiddle
                            verticalAlignment: Text.AlignVCenter
                        }

                        Row {
                            visible: theme.pathBarMode !== "text"
                            // A path too long for its half keeps the current folder in view.
                            x: Math.min(12, otherBar.width - implicitWidth)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2
                            Repeater {
                                model: otherBar.crumbs
                                Rectangle {
                                    id: otherCrumb
                                    required property var modelData
                                    required property int index
                                    readonly property bool last: index === otherBar.crumbs.length - 1
                                    readonly property bool folded: otherBar.tight && index > 0 && index < otherBar.crumbs.length - 2
                                    visible: !folded || index === 1
                                    height: 36
                                    width: otherRow.implicitWidth + 28
                                    radius: last ? theme.pillRadius(width, height) : theme.scaledRadius(10)
                                    color: otherDrop.containsDrag ? theme.primaryContainer : theme.backdropSurface(theme.surfaceContainerHigh)
                                    Accessible.role: Accessible.Button
                                    Accessible.name: modelData.name
                                    Row {
                                        id: otherRow
                                        anchors.centerIn: parent
                                        spacing: 6
                                        LoafIcon {
                                            visible: otherCrumb.modelData.is_root_place
                                            anchors.verticalCenter: parent.verticalCenter
                                            name: otherCrumb.modelData.icon || "folder"
                                            size: 15
                                            color: theme.textMain
                                        }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: otherCrumb.folded ? "…" : otherCrumb.modelData.name
                                            textFormat: Text.PlainText
                                            color: theme.textMain
                                            font.pixelSize: theme.fs(12)
                                            font.bold: otherCrumb.last
                                        }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                                        onClicked: function(m) {
                                            var path = otherCrumb.modelData.path;
                                            if (m.button === Qt.MiddleButton) {
                                                window.openBackgroundTab(path);
                                                return;
                                            }
                                            var pt = mapToItem(window.contentItem, m.x, m.y);
                                            var last = otherCrumb.last;
                                            var pane = mainStage.otherPane;
                                            window.setActivePane(pane);
                                            if (m.button === Qt.RightButton)
                                                window.openLazy(crumbMenuLoader, "showFor", [path, pt.x, pt.y]);
                                            else if (!last)
                                                pane.engine.set_path(path);
                                        }
                                    }
                                    DropArea {
                                        id: otherDrop
                                        anchors.fill: parent
                                        keys: ["text/uri-list"]
                                        onDropped: function(drop) {
                                            var dest = otherCrumb.modelData.path;
                                            var paths = window.urlsToPaths(drop.urls).filter(function(p) { return p !== dest; });
                                            if (dest.indexOf("/") !== 0 || paths.length === 0)
                                                return;
                                            var asCopy = (drop.source === dragProxy) ? dragManager.asCopy : (drop.proposedAction === Qt.CopyAction);
                                            drop.accept(asCopy ? Qt.CopyAction : Qt.MoveAction);
                                            if (dragManager.isRmb) {
                                                var pt = mapToItem(window.contentItem, drop.x, drop.y);
                                                window.showRmbDropMenu(pt.x, pt.y, paths, dest);
                                            } else {
                                                window.handleDrop(paths, dest, asCopy);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // One sheet in split view: a thin line parts the halves.
                    Rectangle {
                        z: 1
                        visible: mainStage.splitFiles
                        x: Math.round(paneRow.leftWidth + paneRow.gap / 2)
                        y: 14
                        width: 1
                        height: parent.height - 28
                        color: theme.outlineAlpha(theme.outlineVariant)
                    }

                    Rectangle {
                        id: sheet
                        anchors.fill: parent
                        color: theme.backdropSurface(theme.surfaceContainerLow)
                        // Qt older than 6.7 has no per-corner radius and stays square.
                        Component.onCompleted: {
                            if (!("topLeftRadius" in sheet))
                                return;
                            // The first tab runs straight into this corner.
                            sheet["topLeftRadius"] = Qt.binding(function() { return theme.radiusXl; });
                            sheet["topRightRadius"] = Qt.binding(function() { return theme.radiusXl; });
                            sheet["bottomLeftRadius"] = Qt.binding(function() { return theme.radiusXl; });
                        }
                    }

                    Item {
                        id: paneRow
                        anchors.fill: parent
                        anchors.rightMargin: window.splitView ? 8 : 0
                        anchors.bottomMargin: window.splitView ? 8 : 0
                        visible: window.activeView === "files"
                        readonly property real gap: 14
                        // Set while closing onto the right pane: pane0 is drawn on the right.
                        property bool mirrored: false
                        // Set while the left pane is the one sliding in.
                        property bool openingLeft: false
                        // Where the panes meet (left share of the row) and how far down the toolbar sits.
                        property real ratio: 0.5
                        property real toolPosition: 0.5
                        property real dragRatio
                        property real dragPosition
                        readonly property real fullNewWidth: (width - gap) * (openingLeft || mirrored ? ratio : 1 - ratio)
                        // 0 = single pane, 1 = both panes at their share
                        property real split: window.splitView ? 1 : 0
                        Behavior on split { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                        readonly property real newWidth: Math.max(0, Math.round(fullNewWidth * split))
                        readonly property real oldWidth: width - (newWidth > 0 ? newWidth + gap * Math.min(1, split) : 0)
                        readonly property real leftWidth: openingLeft ? newWidth : oldWidth
                        readonly property real rightWidth: openingLeft ? oldWidth : newWidth

                        Rectangle {
                            id: pane0Container
                            x: paneRow.mirrored ? paneRow.width - width : 0
                            width: paneRow.leftWidth
                            height: parent.height
                            visible: width > 2
                            opacity: (paneRow.openingLeft ? Math.min(1, paneRow.split * 1.6) : 1)
                                * (window.splitView && window.activePane !== pane0 ? 0.8 : 1)
                            radius: theme.radiusXl
                            color: "transparent"
                            clip: true
                            border.width: window.keyboardNavActive && (!window.splitView || window.activePane === pane0) ? 2 : 0
                            border.color: theme.primary

                            FilePane {
                                id: pane0
                                anchors.fill: parent
                                anchors.margins: 14
                                isActive: window.activePane === pane0
                                Keys.forwardTo: [globalKeyHandler]
                                onActivated: window.setActivePane(pane0)
                            }

                        }

                        Rectangle {
                            id: pane1Container
                            x: paneRow.mirrored ? 0 : paneRow.width - width
                            width: paneRow.rightWidth
                            height: parent.height
                            visible: width > 2
                            opacity: (paneRow.openingLeft ? 1 : Math.min(1, paneRow.split * 1.6))
                                * (window.splitView && window.activePane === pane0 ? 0.8 : 1)
                            radius: theme.radiusXl
                            color: "transparent"
                            clip: true
                            border.width: window.keyboardNavActive && window.splitView && window.activePane !== pane0 ? 2 : 0
                            border.color: theme.primary

                            Loader {
                                id: pane1Loader
                                // Keep the pane at its full width while the container animates, so
                                // the contents slide in rather than reflow.
                                x: 14
                                y: 14
                                width: Math.max(0, Math.round(paneRow.openingLeft ? pane1Container.width : paneRow.fullNewWidth) - 28)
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
                                    // Breaks the binding to the app-wide default.
                                }
                            }
                        }

                        PaneTools {
                            id: paneTools
                            x: Math.round(paneRow.leftWidth + paneRow.gap / 2 - width / 2)
                            y: Math.round(Math.max(0, Math.min(paneRow.height - height, paneRow.toolPosition * paneRow.height - height / 2)))
                            onDragStarted: {
                                paneRow.dragRatio = paneRow.ratio;
                                paneRow.dragPosition = paneRow.toolPosition;
                            }
                            onDragMoved: (dx, dy) => {
                                const space = paneRow.width - paneRow.gap;
                                const least = Math.min(260, space / 2) / space;
                                const edge = 36 / paneRow.height;
                                paneRow.ratio = Math.max(least, Math.min(1 - least, paneRow.dragRatio + dx / space));
                                paneRow.toolPosition = Math.max(edge, Math.min(1 - edge, paneRow.dragPosition + dy / paneRow.height));
                            }
                            visible: window.activeView === "files" && window.splitView && !!pane1Loader.item
                        }
                    }

                    Rectangle {
                        id: settingsContainer
                        anchors.fill: parent
                        color: "transparent"
                        visible: opacity > 0.01
                        opacity: window.activeView === "settings" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                        // Built on first open: keeps startup and memory light.
                        Loader {
                            id: settingsLoader
                            anchors.fill: parent
                            anchors.margins: 12
                            anchors.topMargin: window.pathBarShown ? 62 : 12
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
                        color: "transparent"
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "pc" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                        Loader {
                            id: pcLoader
                            anchors.fill: parent
                            anchors.margins: 22
                            anchors.topMargin: window.pathBarShown ? 62 : 22
                            active: window.pcOpened
                            sourceComponent: PCView {
                                id: pcView
                            }
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: theme.radiusXl
                        color: "transparent"
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "device" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                        Loader {
                            id: deviceLoader
                            anchors.fill: parent
                            anchors.margins: 22
                            anchors.topMargin: window.pathBarShown ? 62 : 22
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
                        color: "transparent"
                        clip: true
                        visible: opacity > 0.01
                        opacity: window.activeView === "file" ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                        Repeater {
                            id: fileTabsRepeater
                            model: openFilesModel
                            delegate: FileTabView {
                                required property int fid
                                required property string path
                                readonly property int fileId: fid
                                anchors.fill: parent
                                anchors.margins: 22
                                anchors.topMargin: window.pathBarShown ? 62 : 22
                                filePath: path
                                active: window.activeView === "file" && !!window.tabs[window.currentTab]
                                    && window.tabs[window.currentTab].fileId === fid
                                visible: active
                                onDirtyChanged: window.fileDirtyRev++
                            }
                        }
                    }
                }

                Item {
                    id: terminalSlot
                    // 0 = closed, 1 = fully open
                    property real reveal: terminalLoader.open ? 1 : 0
                    // Half the column, and never so short that full-screen programs give up.
                    readonly property real fullHeight: Math.round(Math.min(parent.height * 0.65, Math.max(parent.height * 0.5, 420)))
                    Behavior on reveal { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                    onRevealChanged: if (terminalLoader.ending && reveal <= 0.001) terminalLoader.finish()
                    visible: reveal > 0.001
                    clip: true
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.round(fullHeight * reveal)
                    Layout.topMargin: Math.round((Math.min(1, reveal) - 1) * parent.spacing)
                    Layout.rightMargin: 12
                    Layout.bottomMargin: Math.round(12 * Math.min(1, reveal))

                    // Kept at full height so the shell is not resized on every frame.
                    Loader {
                        id: terminalLoader
                        property bool shown: false
                        property bool ending: false
                        readonly property bool open: shown && window.activeView === "files"
                        function finish() { ending = false; active = false; }
                        width: parent.width
                        height: terminalSlot.fullHeight
                        opacity: Math.min(1, terminalSlot.reveal)
                        active: false
                        source: "TerminalPanel.qml"
                        onStatusChanged: if (status === Loader.Error) {
                            window.toast("error", qsTr("Install QMLTermWidget for Qt 6 to use the terminal."));
                            window.closeTerminal();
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
        anchors.bottomMargin: 34 + (terminalSlot.visible && !expanded ? terminalSlot.height : 0)
    }

    Toast {
        id: toastItem
        z: 60
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 34 + (terminalSlot.visible ? terminalSlot.height : 0)
    }

    NotificationsPopup {
        id: notificationPopup
        entries: notificationLog
        onAboutToShow: window.unseenNotifications = 0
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
                    : (dragManager.paths.length === 1
                        ? nativeBridge.elideFileName(dragManager.paths[0].split("/").pop(), font, 180, 1, !theme.showExtensions)
                        : "")
                textFormat: Text.PlainText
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

    // Ticked in the Open With submenu: the app picked next becomes the default.
    property bool openWithAsDefault: false

    function openWithLoaf(paths, asDefault) {
        if (asDefault)
            setOpensInLoaf(paths[0], true);
        paths.filter(function(p) { return core.editor_kind(p) !== ""; })
             .forEach(function(p) { window.openFileInTab(p); });
    }

    function openWithExternal(paths, appId, asDefault) {
        if (asDefault) {
            core.set_default_app(paths[0], appId);
            if (core.editor_kind(paths[0]) !== "") setOpensInLoaf(paths[0], false);
        }
        core.open_with_app(JSON.stringify(paths), appId);
    }

    function appRow(app, paths, defaultId) {
        return {
            block: "apps",
            text: app.name,
            icon: app.icon ? "" : "app-window",
            iconUrl: app.icon || "",
            checkable: app.id === defaultId,
            checked: app.id === defaultId,
            action: function() { window.openWithExternal(paths, app.id, window.openWithAsDefault); }
        };
    }

    function openWithMenu(paths, data) {
        // Loaf's own row comes first, so its desktop entries are left out.
        var viewable = paths.filter(function(p) { return core.editor_kind(p) !== ""; });
        var inLoaf = viewable.length > 0 && opensInLoaf(paths[0]);
        var notLoaf = function(app) { return viewable.length === 0 || !isLoafApp(app); };
        var defaultId = inLoaf ? "" : (data.defaultId || "");
        openWithAsDefault = false;
        var sub = [];
        if (viewable.length > 0)
            sub.push({ itemKey: "open_with.loaf", text: qsTr("Loaf"), icon: "tabs", checkable: inLoaf, checked: inLoaf,
                action: function() { window.openWithLoaf(paths, window.openWithAsDefault); } });
        var capable = (data.recommended || []).filter(notLoaf);
        for (var i = 0; i < capable.length; ++i)
            sub.push(appRow(capable[i], paths, defaultId));
        sub.push({ itemKey: "open_with.other", text: qsTr("Other Apps…"), icon: "list", separatorBefore: sub.length > 0,
            action: function() { window.showOpenWithDialog(paths, window.openWithAsDefault); } });
        sub.push({ itemKey: "open_with.default", text: qsTr("Use as Default"), icon: "square", stayOpen: true, checkable: true,
            checked: function() { return window.openWithAsDefault; },
            action: function() { window.openWithAsDefault = !window.openWithAsDefault; } });
        return sub;
    }

    function showOpenWithDialog(paths, asDefault) {
        var rows = [];
        var viewable = paths.filter(function(p) { return core.editor_kind(p) !== ""; });
        if (viewable.length > 0) {
            rows.push({ name: qsTr("Loaf"), icon: "tabs", run: function(d) { window.openWithLoaf(paths, d); } });
            rows.push({ name: qsTr("Loaf in a New Window"), icon: "app-window", run: function(d) {
                if (d) window.setOpensInLoaf(paths[0], true);
                viewable.forEach(function(p) { core.open_file_window(p); });
            } });
        }
        var others = JSON.parse(core.all_open_with_apps() || "[]");
        others.forEach(function(app) {
            if (viewable.length > 0 && window.isLoafApp(app))
                return;
            rows.push({ name: app.name, iconUrl: app.icon || "", run: function(d) { window.openWithExternal(paths, app.id, d); } });
        });
        openLazy(openWithDialogLoader, "showFor", [paths, rows, asDefault]);
    }

    function compressSubmenu(paths) {
        function go(fmt) { core.compress(JSON.stringify(paths), fmt, ""); }
        var sub = [
            { itemKey: "compress.dialog", text: qsTr("Compress…"), icon: "sliders-horizontal", action: function() { window.openLazy(compressDialogLoader, "openFor", [paths]); } },
            { itemKey: "compress.zip", text: qsTr(".zip Archive"), icon: "file-zip", separatorBefore: true, action: function() { go("zip"); } },
            { itemKey: "compress.zip_encrypted", text: qsTr("Encrypted .zip…"), icon: "lock", action: function() { window.openPassword({ kind: "compress", paths: paths, format: "zip_encrypted" }); } },
            { itemKey: "compress.tar_gz", text: qsTr(".tar.gz Archive"), icon: "archive", separatorBefore: true, action: function() { go("tar.gz"); } },
            { itemKey: "compress.7z", text: qsTr(".7z Archive"), icon: "file-archive", action: function() { go("7z"); } },
            { itemKey: "compress.7z_encrypted", text: qsTr("Encrypted .7z…"), icon: "lock", action: function() { window.openPassword({ kind: "compress", paths: paths, format: "7z" }); } }
        ];
        if (theme.showAdvancedArchives) {
            sub.push({ itemKey: "compress.tar_xz", text: ".tar.xz", icon: "archive", separatorBefore: true, action: function() { go("tar.xz"); } });
            sub.push({ itemKey: "compress.tar_zst", text: ".tar.zst", icon: "archive", action: function() { go("tar.zst"); } });
            sub.push({ itemKey: "compress.tar_bz2", text: ".tar.bz2", icon: "archive", action: function() { go("tar.bz2"); } });
            sub.push({ itemKey: "compress.cpio", text: ".cpio", icon: "package", action: function() { go("cpio"); } });
        }
        return sub;
    }

    // Copy file, name and path under one row. copyFile is null where the
    // files themselves cannot go on the clipboard.
    function copySubmenu(paths, copyFile) {
        var rows = [];
        if (copyFile)
            rows.push({ itemKey: "copy.file", text: qsTr("Copy File"), icon: "copy", action: copyFile });
        rows.push({ itemKey: "copy.name", text: qsTr("Copy Name"), icon: "text-aa", action: function() {
            nativeBridge.setClipboardText(paths.map(function(p) {
                return p.replace(/\/+$/, "").split("/").pop();
            }).join("\n"));
            window.toast("info", qsTr("Name copied"));
        } });
        rows.push({ itemKey: "copy.path", text: qsTr("Copy Path"), icon: "copy-simple", action: function() {
            nativeBridge.setClipboardText(paths.join("\n"));
            window.toast("info", qsTr("Path copied"));
        } });
        return rows;
    }

    function openBookshelfMenu(pane, item, mx, my) {
        setActivePane(pane);
        var paths = [item.path];
        var m = [];
        m.push({ itemKey: "open", text: qsTr("Open"), icon: item.is_dir ? "folder-open" : "arrow-square-out", action: function() { window.openItem(pane, { path: item.path, is_dir: item.is_dir, name: item.name }); } });
        if (item.launch && item.launch.target) {
            m.push({ itemKey: "play", text: item.launch.label || qsTr("Play"), icon: "play", action: function() { core.launch_action(item.launch.kind, item.launch.target); } });
        }
        if (item.is_dir) {
            m.push({ itemKey: "new_tab", text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(item.path); } });
        }
        m.push({ itemKey: "copy", text: qsTr("Copy"), icon: "copy", submenu: copySubmenu(paths, null) });
        m.push({ itemKey: "properties", text: qsTr("Properties"), icon: "info", action: function() { window.showProperties(paths); } });
        window.openContextMenu(m, mx, my);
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
            m.push({ itemKey: "open", text: qsTr("Open"), icon: "folder-open", action: function() { pane.openSelected(); } });
            if (item.is_dir) m.push({ itemKey: "new_tab", text: qsTr("Open in New Tab"), icon: "tabs", action: function() {
                pane.selectedItems().filter(function(entry) { return entry.is_dir; }).forEach(function(entry) { window.newTab(entry.path); });
            } });
            if (!item.is_dir) m.push({ itemKey: "quick_look", shortcutId: "quickLook", text: qsTr("Quick Look"), icon: "eye", action: function() { window.previewItem(item.path); } });
            m.push({ itemKey: "copy", text: qsTr("Copy"), icon: "copy", submenu: copySubmenu(paths, function() { window.copySelection(false); }) });
            if (!pane.engine.read_only) {
                if (paths.length > 0 && core.is_adb_url(paths[0]))
                    m.push({ itemKey: "compress", text: qsTr("Compress"), icon: "file-archive", submenu: compressSubmenu(paths) });
                m.push({ itemKey: "cut", shortcutId: "cut", text: qsTr("Cut"), icon: "scissors", action: function() { window.copySelection(true); } });
                if (single) m.push({ itemKey: "rename", shortcutId: "rename", text: qsTr("Rename…"), icon: "pencil-simple", action: function() { pane.startRename(); } });
                m.push({ itemKey: "delete", shortcutId: "trash", text: qsTr("Delete Permanently"), icon: "trash", danger: true, action: function() { window.deleteSelection(); } });
            }
            window.openContextMenu(m, mx, my);
            return;
        }
        if (kind === "trash") {
            m.push({ itemKey: "restore", text: qsTr("Restore"), icon: "arrow-counter-clockwise", action: function() { core.restore_items(JSON.stringify(paths)); pane.clearSelection(); } });
            m.push({ itemKey: "quick_look", shortcutId: "quickLook", text: qsTr("Preview"), icon: "eye", action: function() { openQuickLook(item.path, window.currentPreviewAnchor()); } });
            m.push({ itemKey: "trash_delete", shortcutId: "trash", text: qsTr("Delete Permanently"), icon: "trash", danger: true, action: function() { window.deleteSelection(); } });
            m.push({ itemKey: "properties", shortcutId: "properties", text: qsTr("Properties"), icon: "info", action: function() { window.showProperties(paths); } });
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
        if (inArchive)
            m.push({ text: qsTr("Extract Selected"), icon: "archive", itemKey: "extract", action: function() { core.extract_selected(JSON.stringify(paths), ""); } });
        if (inArchive && !pane.engine.read_only) {
            if (item.is_dir && single && nativeBridge.clipboardHasFiles())
                m.push({ text: qsTr("Paste Into Folder"), icon: "clipboard", itemKey: "paste", action: function() { window.pasteInto(item.path); } });
            if (single)
                m.push({ text: qsTr("Rename…"), icon: "pencil-simple", shortcut: "F2", itemKey: "rename", separatorBefore: true, action: function() { pane.startRename(); } });
            m.push({ text: qsTr("Delete Permanently"), icon: "x-circle", shortcut: "Del", itemKey: "permanent_delete", danger: true, action: function() { window.deleteSelection(); } });
        }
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
                    itemKey: "flash",
                    icon: "usb",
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
            if (!item.is_dir && core.is_archive_file(item.path)) {
                m.push({ text: qsTr("Extract Here"), icon: "archive", itemKey: "extract", action: function() { core.extract(item.path, false, ""); } });
                m.push({ text: qsTr("Extract to Folder"), icon: "folder-plus", itemKey: "extract", action: function() { core.extract(item.path, true, ""); } });
                m.push({ text: qsTr("Extract To…"), icon: "folder-open", itemKey: "extract", action: function() { window.openLazy(extractDialogLoader, "openFor", [item.path]); } });
            }
        }
        m.push({ text: qsTr("Quick Look"), icon: "eye", itemKey: "quick_look", shortcutId: "quickLook", action: function() { openQuickLook(item.path, window.currentPreviewAnchor()); } });
        if (!inArchive) {
            if (item.is_dir)
                m.push({ text: qsTr("Open in Terminal"), icon: "terminal", itemKey: "terminal", action: function() { core.open_terminal(item.path); } });
            if (single && !item.is_dir && core.is_runnable(item.path))
                m.push({ text: qsTr("Run"), icon: "play", itemKey: "run", action: function() { core.run_executable(item.path); } });

            m.push({ text: qsTr("Cut"), icon: "scissors", itemKey: "cut", shortcutId: "cut", action: function() { window.copySelection(true); } });
            m.push({ text: qsTr("Copy"), icon: "copy", itemKey: "copy", submenu: copySubmenu(paths, function() { window.copySelection(false); }) });
            if (item.is_dir && single && nativeBridge.clipboardHasFiles())
                m.push({ text: qsTr("Paste Into Folder"), icon: "clipboard", itemKey: "paste_into", action: function() { window.pasteInto(item.path); } });
            if (single)
                m.push({ text: qsTr("Rename…"), icon: "pencil-simple", itemKey: "rename", shortcutId: "rename", action: function() { pane.startRename(); } });
            else
                m.push({ text: qsTr("Rename %n item(s)…", "", paths.length), icon: "pencil-simple", itemKey: "rename", shortcutId: "rename", action: function() { openBatchRename(pane.selectedItems()); } });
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
                shareSub.push({
                    itemKey: "share.link",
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
                shareSub.push({
                    itemKey: "share.localsend",
                    text: qsTr("Send with LocalSend…"),
                    icon: "broadcast",
                    action: function() { window.openLazy(localSendDialogLoader, "openFor", [paths]); }
                });
                if (single && item.is_dir && core.syncthing_installed()) {
                    var syncPath = item.path;
                    shareSub.push({ itemKey: "share.syncthing", text: qsTr("Sync with Syncthing…"), icon: "arrows-clockwise", action: function() { window.syncWithSyncthing(syncPath); } });
                }
                var firstDevice = true;
                for (var kdj = 0; kdj < shareDevices.length; ++kdj) {
                    (function(dev) {
                        var devName = theme.resolveRustMessage(dev.name || dev.device);
                        shareSub.push({
                            text: qsTr("Send to %1").arg(devName),
                            icon: dev.icon || "device-mobile",
                            block: "devices",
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
                    m.filter(function(row) { return row.itemKey === "copy"; })[0].submenu.push({ itemKey: "copy.web_link", text: qsTr("Copy %1 Link").arg(pane.gitInfo.host || qsTr("Web")), icon: "link", action: function() {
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
                            itemKey: "rclone.copy_link",
                            text: qsTr("Copy Public Link"),
                            icon: "link",
                            action: function() {
                                window.toast("info", qsTr("Fetching rclone public link…"));
                                core.rclone_action("copy_link", item.path, "");
                            }
                        });
                        rcItems.push({
                            itemKey: "rclone.open_link",
                            text: qsTr("Open Link in Browser"),
                            icon: "globe",
                            action: function() {
                                window.toast("info", qsTr("Opening rclone link…"));
                                core.rclone_action("open_link", item.path, "");
                            }
                        });
                        rcItems.push({
                            itemKey: "rclone.remote_path",
                            text: qsTr("Copy Remote Path (%1)").arg(rcCtx.remote),
                            icon: "copy-simple",
                            action: function() {
                                nativeBridge.setClipboardText(rcCtx.remote_path);
                                window.toast("info", qsTr("Remote path copied"));
                            }
                        });
                        if (rcCtx.has_rc) {
                            rcItems.push({
                                itemKey: "rclone.refresh_cache",
                                text: qsTr("Refresh Folder Cache"),
                                icon: "arrow-clockwise",
                                action: function() {
                                    core.rclone_action("refresh_vfs", item.path, "");
                                }
                            });
                        }
                        rcItems.push({
                            itemKey: "rclone.size",
                            text: qsTr("Remote Size"),
                            icon: "hard-drive",
                            separatorBefore: !rcCtx.has_rc,
                            action: function() {
                                window.toast("info", qsTr("Checking remote size…"));
                                core.rclone_action("size", item.path, "");
                            }
                        });
                        rcItems.push({
                            itemKey: "rclone.about",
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
                            itemKey: "rclone.copy_to",
                            text: qsTr("Copy to Remote"),
                            icon: "upload-simple",
                            separatorBefore: rcItems.length > 0,
                            submenu: copyTargets
                        });
                        rcItems.push({
                            itemKey: "rclone.move_to",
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
            m.push({ text: starred ? qsTr("Unstar") : qsTr("Star"), icon: "star", itemKey: "star", action: function() { core.set_starred(JSON.stringify(paths), !starred); } });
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
                m.push({ text: qsTr("Open as Admin"), icon: "shield-check", itemKey: "admin", action: function() { core.open_as_admin(item.path, theme.fontFamily, theme.systemFontFactor); } });

            m.push({ text: qsTr("Move to Trash"), icon: "trash", danger: true, itemKey: "delete", shortcutId: "trash", action: function() { window.trashSelection(); } });
            m.push({ text: qsTr("Delete Permanently"), icon: "x-circle", itemKey: "permanent_delete", shortcutId: "deletePermanent", danger: true, action: function() { window.deleteSelection(); } });
        }
        m.push({ text: qsTr("Properties"), icon: "info", itemKey: "properties", shortcutId: "properties", enabled: !inArchive, action: function() { window.showProperties(paths); } });

        window.openContextMenu(m, mx, my);
    }

    function openEmptyMenu(pane, mx, my) {
        setActivePane(pane);
        var e = pane.engine;
        var kind = e.location_kind;
        var m = [];
        m.push({
            text: qsTr("Refresh"),
            icon: "arrow-clockwise",
            itemKey: "refresh",
            shortcutId: "refresh",
            action: function() { window.refreshCurrentView(); }
        });
        if (kind === "trash") {
            if (e.item_count > 0) {
                m.push({
                    text: qsTr("Empty Trash"),
                    icon: "trash",
                    danger: true,
                    itemKey: "empty_trash",
                    action: function() {
                        window.askConfirm(
                            qsTr("Empty Trash?"),
                            qsTr("Permanently delete every item in the Trash? This cannot be undone."),
                            qsTr("Empty Trash"),
                            function() { core.empty_trash(); }
                        );
                    }
                });
                m.push({ text: qsTr("Select All"), icon: "selection-all", itemKey: "select_all", shortcutId: "selectAll", action: function() { pane.selectAll(); } });
            }
            window.openContextMenu(m, mx, my);
            return;
        }
        if (kind === "dir" || ((kind === "mtp" || kind === "archive") && !e.read_only)) {
            var newSub = [
                { itemKey: "new.folder", shortcutId: "newFolder", text: qsTr("Folder"), icon: "folder-plus", action: function() { window.openLazy(inputModalLoader, "showNewFolder", []); } },
                { itemKey: "new.file", text: qsTr("Empty File"), icon: "file-plus", action: function() { window.openLazy(inputModalLoader, "showNewFile", []); } },
                { itemKey: "new.symlink", text: qsTr("Symlink…"), icon: "link", action: function() { window.openLazy(symlinkModalLoader, "openFor", [e.current_path]); } }
            ];
            if (kind === "dir")
                newSub.push({ itemKey: "new.clone", text: qsTr("Clone Repository…"), icon: "git-branch", action: function() { window.openLazy(cloneModalLoader, "openFor", [e.current_path]); } });
            if (kind !== "dir") newSub = newSub.filter(function(row) { return row.icon !== "link"; });
            var templates = kind === "dir" ? JSON.parse(core.templates_json() || "[]") : [];
            // Templates sit at the bottom, under a divider.
            var rows = menuFromTree(templates, function(tpl) {
                var created = core.create_from_template(tpl, e.current_path);
                if (created.length > 0) {
                    pane.pendingSelect = [created];
                    pane.pendingRename = true;
                }
            });
            for (var t = 0; t < rows.length; ++t)
                newSub.push(Object.assign(rows[t], { itemKey: "new.template", separatorBefore: t === 0 }));
            m.push({ text: qsTr("New…"), icon: "plus-circle", itemKey: "new", submenu: newSub });
            if (nativeBridge.clipboardHasFiles() || window.mtpClipboardPaths.length > 0)
                m.push({ text: qsTr("Paste"), icon: "clipboard", itemKey: "paste", shortcutId: "paste", action: function() { window.pasteInto(e.current_path); } });
        }
        if (e.item_count > 0) {
            m.push({ text: qsTr("Select All"), icon: "selection-all", itemKey: "select_all", shortcutId: "selectAll", action: function() { pane.selectAll(); } });
            m.push({ text: qsTr("Select by Pattern…"), icon: "selection", itemKey: "select_pattern", shortcutId: "selectPattern", action: function() { window.openLazy(patternModalLoader, "openFor", []); } });
        }
        if (kind === "dir") {
            m.push({ text: qsTr("Open Terminal Here"), icon: "terminal", itemKey: "terminal_here", shortcutId: "openTerminal", action: function() { core.open_terminal(e.current_path); } });
            var openPaths = [e.current_path];
            m.push({
                text: qsTr("Open With"),
                icon: "app-window",
                itemKey: "folder_open_with",
                submenu: function() {
                    return openWithMenu(openPaths, openWithData(openPaths));
                }
            });
            var marked = core.is_bookmarked(e.current_path);
            m.push({ text: marked ? qsTr("Remove from Sidebar") : qsTr("Add to Sidebar"), icon: "push-pin", itemKey: "folder_pin", shortcutId: marked ? "" : "bookmark", action: function() {
                if (marked)
                    core.remove_bookmark(e.current_path);
                else
                    core.add_bookmark(e.current_path);
            } });
            var scripts = JSON.parse(core.scripts_json() || "[]");
            if (scripts.length > 0)
                m.push({ text: qsTr("Scripts"), icon: "scroll", itemKey: "folder_scripts", submenu: menuFromTree(scripts, function(script) { core.run_script(script, e.current_path, "[]"); }) });
            if (!nativeBridge.isAdmin)
                m.push({ text: qsTr("Open as Admin"), icon: "shield-check", itemKey: "folder_admin", action: function() { core.open_as_admin(e.current_path, theme.fontFamily, theme.systemFontFactor); } });
            m.push({ text: qsTr("Properties"), icon: "info", itemKey: "folder_properties", shortcutId: "properties", action: function() { window.showProperties([e.current_path]); } });
        }

        window.openContextMenu(m, mx, my);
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
            var tab = { itemKey: "path_new_tab", text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(path); } };
            // Phones and archives: not a path other actions could use.
            if (path.indexOf("/") !== 0) {
                model = window.menus.apply([tab]);
                if (model.length > 0)
                    openAt(x, y);
                return;
            }
            model = [
                tab,
                { itemKey: "path_new_window", text: qsTr("Open in New Window"), icon: "app-window", action: function() { core.open_new_window(path); } },
                { itemKey: "path_paste", text: qsTr("Paste Into Folder"), icon: "clipboard", enabled: nativeBridge.clipboardHasFiles(), action: function() { window.pasteInto(path); } },
                { itemKey: "path_copy", text: qsTr("Copy Path"), icon: "copy-simple", action: function() { nativeBridge.setClipboardText(path); window.toast("info", qsTr("Path copied")); } },
                { itemKey: "path_pin", text: qsTr("Add to Sidebar"), icon: "push-pin", action: function() { core.add_bookmark(path); } },
                { itemKey: "path_properties", text: qsTr("Properties"), icon: "info", action: function() { window.showProperties([path]); } }
            ];
            model = window.menus.apply(model);
            if (model.length > 0)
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
                    itemKey: "sidebar_toggle", shortcutId: "toggleSidebar",
                    text: sidebar.expanded ? qsTr("Collapse Sidebar") : qsTr("Expand Sidebar"),
                    icon: sidebar.expanded ? "sidebar-simple" : "sidebar",
                    action: function() { sidebar.expanded = !sidebar.expanded; }
                },
                {
                    itemKey: "sidebar_customize",
                    text: qsTr("Customize Sidebar…"),
                    icon: "sliders-horizontal",
                    action: function() { window.openLazy(customizePlacesLoader, "open", []); }
                },
                {
                    itemKey: "add_share",
                    text: qsTr("Add Network Share…"),
                    icon: "network",
                    action: function() { window.openNetworkEditor({}); }
                },
                {
                    itemKey: "add_cloud",
                    text: qsTr("Add Cloud Account…"),
                    icon: "cloud",
                    action: function() { window.openLazy(cloudAccountsLoader, "openFor", []); }
                },
                {
                    itemKey: "sidebar_scan",
                    text: qsTr("Scan for Network Shares"),
                    icon: "arrows-clockwise",
                    enabled: theme.smbAutoDiscovery,
                    action: function() { core.refresh_smb_discovery(); }
                },
                {
                    itemKey: "sidebar_new_tab",
                    text: qsTr("New Custom Tab…"),
                    icon: "plus",
                    action: function() { window.openLazy(newCustomTabPromptLoader, "open", []); }
                },
                {
                    itemKey: "sidebar_expand",
                    text: qsTr("Expand All Sections"),
                    icon: "arrows-out-line-vertical",
                    action: function() { theme.sidebarCollapsedSections = {}; }
                }
            ];
            model = window.menus.apply(model);
            if (model.length > 0)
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
            window.focusSearchInput();
            // Not the button: it moves while the search box opens out.
            openBelowRight(searchBar, topBar);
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
            LoafTextField {
                id: saveSearchNameField
                label: qsTr("Name this search")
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

            LoafTextField {
                id: targetField
                label: qsTr("Target file or folder path")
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
                    m.push({ itemKey: "place_new_tab", text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(place.path); } });
                if (!place.connected)
                    m.push({ itemKey: "place_connect", text: qsTr("Connect"), icon: "plug", action: function() { core.connect_network(place.profile_id, "", false); } });
                if (place.connected)
                    m.push({ itemKey: "place_disconnect", text: qsTr("Disconnect"), icon: "plug-slash", action: function() { core.disconnect_network(place.profile_id); } });
                m.push({ itemKey: "place_edit_drive", text: qsTr("Edit Drive…"), icon: "pencil-simple", action: function() { window.openNetworkEditor(place); } });
                m.push({ itemKey: "place_remove_drive", text: qsTr("Remove Drive"), icon: "x", danger: true, action: function() { window.removeNetworkDrive(place.profile_id, place.name); } });
                m.push({ itemKey: "place_move_up", text: qsTr("Move Up"), icon: "arrow-up", enabled: idx > 0, action: function() { core.move_place(place.id, idx - 1); } });
                m.push({ itemKey: "place_move_down", text: qsTr("Move Down"), icon: "arrow-down", enabled: idx >= 0 && idx < all.length - 1, action: function() { core.move_place(place.id, idx + 1); } });
                m.push({ itemKey: "add_share", text: qsTr("Add Network Share…"), icon: "plus", action: function() { window.openNetworkEditor({}); } });
                m.push({ itemKey: "add_cloud", text: qsTr("Add Cloud Account…"), icon: "cloud", action: function() { window.openLazy(cloudAccountsLoader, "openFor", []); } });
                model = window.menus.apply(m);
                if (model.length > 0)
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
                        itemKey: "place_shares",
                        text: qsTr("Connect to %1").arg(shares[si]),
                        icon: "plug",
                        action: connectTo(place.server, shares[si])
                    });
                }
                m.push({
                    itemKey: "place_add_found",
                    text: qsTr("Add Share…"),
                    icon: "plus",
                    action: function() { window.openSmbEditor({ server: place.server, name: place.name, share: "" }); }
                });
                m.push({
                    itemKey: "place_scan_again",
                    text: qsTr("Scan Again"),
                    icon: "arrows-clockwise",
                    action: function() { core.refresh_smb_discovery(); }
                });
                m.push({
                    itemKey: "place_hide_server",
                    text: qsTr("Hide Server"),
                    icon: "eye-slash",
                    danger: true,
                    action: function() { core.ignore_smb_server(place.server); }
                });
                model = window.menus.apply(m);
                if (model.length > 0)
                    openAt(x, y);
                return;
            }
            if (place.path && place.path.indexOf("/") === 0)
                m.push({ itemKey: "place_new_tab", text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(place.path); } });
            if (place.kind === "pc")
                m.push({ itemKey: "pc_rename", text: qsTr("Rename This PC…"), icon: "pencil-simple", action: function() {
                    if (!window.pcOpened) window.pcOpened = true;
                    if (window.pcView) window.pcView.requestPcRename();
                } });
            if (place.kind === "trash")
                m.push({
                    itemKey: "place_empty_trash",
                    text: qsTr("Empty Trash"),
                    icon: "trash",
                    danger: true,
                    enabled: !core.trash_empty,
                    action: function() {
                        window.askConfirm(
                            qsTr("Empty Trash?"),
                            qsTr("Permanently delete every item in the Trash? This cannot be undone."),
                            qsTr("Empty Trash"),
                            function() { core.empty_trash(); }
                        );
                    }
                });
            if (place.kind === "place" || place.kind === "bookmark")
                m.push({ itemKey: "place_rename", text: qsTr("Rename / Change Folder…"), icon: "pencil-simple", action: function() { window.openLazy(placeEditLoader, "openFor", [place]); } });
            m.push({ itemKey: "place_move_up", text: qsTr("Move Up"), icon: "arrow-up", enabled: idx > 0, action: function() { core.move_place(place.id, idx - 1); } });
            m.push({ itemKey: "place_move_down", text: qsTr("Move Down"), icon: "arrow-down", enabled: idx >= 0 && idx < all.length - 1, action: function() { core.move_place(place.id, idx + 1); } });
            if (place.kind === "custom_place") {
                m.push({ itemKey: "place_remove", text: qsTr("Remove from Tab"), icon: "trash", danger: true, action: function() {
                    theme.removeCustomTabItem(place.customTabId, place.customItemId);
                } });
            } else if (place.kind === "bookmark")
                m.push({ itemKey: "place_remove", text: qsTr("Remove from Sidebar"), icon: "x", danger: true, action: function() { core.remove_bookmark(place.path); } });
            else
                m.push({ itemKey: "place_remove", text: qsTr("Hide from Sidebar"), icon: "eye-slash", action: function() { core.set_place_hidden(place.id, true); } });
            m.push({ itemKey: "sidebar_customize", text: qsTr("Customize Sidebar…"), icon: "sliders-horizontal", action: function() { window.openLazy(customizePlacesLoader, "open", []); } });
            model = window.menus.apply(m);
            if (model.length > 0)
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
                    { itemKey: "drop_trash", text: qsTr("Move to Trash"), icon: "trash", danger: true, action: function() { core.trash_items(JSON.stringify(rmbDropMenu.dropPaths)); } },
                    { itemKey: "drop_cancel", text: qsTr("Cancel"), icon: "x", action: function() {} }
                ];
            } else {
                var canLink = window.canLinkDrop(rmbDropMenu.dropPaths, dest);
                var items = [];
                if (dropSupported & Qt.CopyAction) {
                    items.push({ itemKey: "drop_copy", text: qsTr("Copy Here"), icon: "copy", action: function() { window.transfer(rmbDropMenu.dropPaths, rmbDropMenu.dropDest, "copy"); } });
                }
                if (dropSupported & Qt.MoveAction) {
                    items.push({ itemKey: "drop_move", text: qsTr("Move Here"), icon: "arrows-out-cardinal", action: function() { window.transfer(rmbDropMenu.dropPaths, rmbDropMenu.dropDest, "move"); } });
                }
                if (canLink) {
                    items.push({ itemKey: "drop_link", text: qsTr("Link Here"), icon: "link", action: function() { core.transfer(JSON.stringify(rmbDropMenu.dropPaths), rmbDropMenu.dropDest, "link", "rename"); } });
                }
                items.push({ itemKey: "drop_cancel", text: qsTr("Cancel"), icon: "x", danger: true, action: function() {} });
                model = items;
            }
            model = window.menus.apply(model);
            if (model.length > 0)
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
            m.push({ text: qsTr("Show File Extensions"), icon: "file", checkable: true, checked: theme.showExtensions, action: function() { theme.showExtensions = !theme.showExtensions; } });
            if (!nativeBridge.isAdmin)
                m.push({ text: qsTr("Terminal"), icon: "terminal-window", checkable: true, checked: terminalLoader.open, shortcut: "F4", action: function() { window.toggleTerminal(); } });
            m.push({ text: qsTr("Split View"), icon: "columns", checkable: true, checked: window.splitView, shortcut: theme.shortcutFor("toggleSplit"), action: function() { window.toggleSplit(); } });
            m.push({ text: qsTr("Find Duplicates"), icon: "files", enabled: paneTools.localFolders, action: function() { paneTools.scan("duplicates"); } });
            m.push({ text: qsTr("Compare Files"), icon: "git-diff", enabled: paneTools.localFolders, action: function() { paneTools.compareFiles(); } });
            model = m;
            openBelowRight(viewTextView, viewTextView);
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
        id: extractDialogLoader
        active: false
        sourceComponent: ExtractDialog {}
        Connections { target: extractDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { extractDialogUnload.restart(); } }
        Timer { id: extractDialogUnload; interval: 1500; onTriggered: if (extractDialogLoader.item && !extractDialogLoader.item.visible) extractDialogLoader.active = false }
    }
    Loader {
        id: compressDialogLoader
        active: false
        sourceComponent: CompressDialog {}
        Connections { target: compressDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { compressDialogUnload.restart(); } }
        Timer { id: compressDialogUnload; interval: 1500; onTriggered: if (compressDialogLoader.item && !compressDialogLoader.item.visible) compressDialogLoader.active = false }
    }
    Loader {
        id: updateNotesLoader
        active: false
        sourceComponent: UpdateNotesDialog {}
        Connections { target: updateNotesLoader.item; ignoreUnknownSignals: true; function onClosed() { updateNotesUnload.restart(); } }
        Timer { id: updateNotesUnload; interval: 1500; onTriggered: if (updateNotesLoader.item && !updateNotesLoader.item.visible) updateNotesLoader.active = false }
    }
    Loader {
        id: updateAvailableLoader
        active: false
        sourceComponent: UpdateAvailableDialog {}
        Connections {
            target: updateAvailableLoader.item
            ignoreUnknownSignals: true
            function onIgnoreRequested(version) { core.set_setting("ignoredUpdateVersion", version); }
            function onLaterRequested(version) { window.deferredUpdateVersion = version; }
            function onClosed() { updateAvailableUnload.restart(); }
        }
        Timer { id: updateAvailableUnload; interval: 1500; onTriggered: if (updateAvailableLoader.item && !updateAvailableLoader.item.visible) updateAvailableLoader.active = false }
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
        id: openWithDialogLoader
        active: false
        sourceComponent: Component {
            OpenWithDialog {
                onCustomCommand: function(path) { window.openLazy(commandModalLoader, "showFor", [path]); }
            }
        }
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
            else if (r.kind === "archive") {
                if (r.destination && r.destination.length > 0)
                    core.extract_to(r.archive, r.destination, r.into_subfolder, pw, !!r.open_after);
                else
                    core.extract(r.archive, r.into_subfolder, pw);
            } else if (r.kind === "archive_add")
                core.add_to_archive_with_password(JSON.stringify(r.paths), r.dest, pw);
            else if (r.kind === "archive_members")
                core.extract_selected(JSON.stringify(r.paths), pw);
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

        LoafTextField { id: networkNameField; label: qsTr("Display name"); Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" ? qsTr("My Cloud") : networkDialog.editingProtocol === "sftp" ? qsTr("Home Server") : qsTr("Studio NAS") }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                LoafTextField { id: networkServerField; label: qsTr("Server / Host"); Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" || networkDialog.editingProtocol === "ftp" ? "files.example.com" : "192.168.1.20" }
            }
            ColumnLayout {
                Layout.preferredWidth: 90
                Layout.fillWidth: false
                spacing: 6
                LoafTextField { id: networkPortField; label: qsTr("Port (opt)"); Layout.fillWidth: true; color: theme.textMain; placeholderText: networkDialog.editingProtocol === "webdav" ? (networkSslSwitch.checked ? "443" : "80")
                    : networkDialog.editingProtocol === "sftp" ? "22"
                    : networkDialog.editingProtocol === "ftp" ? "21" : "445" }
            }
        }

        LoafTextField { id: networkShareField; Layout.fillWidth: true; color: theme.textMain
            label: networkDialog.editingProtocol === "webdav" ? qsTr("Remote path")
                : networkDialog.editingProtocol === "smb" ? qsTr("Share name") : qsTr("Folder to open (optional)")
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
                Layout.preferredWidth: 1
                spacing: 6
                LoafTextField { id: networkUserField; label: qsTr("Username (optional)"); Layout.fillWidth: true; color: theme.textMain; placeholderText: "alice" }
            }
            ColumnLayout {
                visible: networkDialog.editingProtocol === "smb"
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: 6
                LoafTextField { id: networkDomainField; label: qsTr("Domain (optional)"); Layout.fillWidth: true; color: theme.textMain; placeholderText: "WORKGROUP" }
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
        onOpened: confirmCancelBtn.forceActiveFocus()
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
            textFormat: Text.PlainText
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton { id: confirmCancelBtn; text: qsTr("Cancel"); variant: "text"; onClicked: confirmDialog.close() }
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
        LoafTextField { label: qsTr("Name"); id: nameField; Layout.fillWidth: true; color: theme.textMain }
        LoafTextField {
            label: qsTr("Folder")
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

        SidebarEditor {
            id: customizeSidebarEditor
            onLeaving: customizePlaces.close()
        }
        onClosed: customizeSidebarEditor.resetTrashConfirm()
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

}
