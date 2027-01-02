import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf
import "components"

// PC Dashboard: hostname header with device type icon, plus reorderable /
// customizable sections (places, frequent, internal drives, external drives).
// Drives are compact DriveCard rows grouped on one surface; all
// controls come from the shared component library (SectionHeader, LoafButton,
// MaterialShape, UsageBar, LoafMenu, LoafTextPrompt).
Item {
    id: pcView

    readonly property var knownSections: ["places", "frequent", "games", "internal", "external", "remotes", "network"]

    property var sectionOrder: ["places", "frequent", "games", "internal", "external", "remotes", "network"]

    property var recentGames: []
    property string gameArt: theme.readSetting("bookshelfArt") === "icon" ? "icon" : "cover"

    function reloadRecentGames() {
        try {
            pcView.recentGames = JSON.parse(core.recent_games_json(20));
        } catch (e) {
            pcView.recentGames = [];
        }
        if (pcView.recentGames.length > 0) {
            core.check_sgdb_key(false);
            if (core.sgdb_status === "ok" && pcView.gameArt === "cover")
                core.refresh_recent_games_metadata(20);
        }
    }

    function setGameArt(mode) {
        pcView.gameArt = mode;
        theme.writeSetting("bookshelfArt", mode);
        if (mode === "cover" && core.sgdb_status === "ok" && pcView.recentGames.length > 0)
            core.refresh_recent_games_metadata(20);
    }

    Connections {
        target: core
        function onRecent_games_changed() {
            pcView.reloadRecentGames();
        }
        function onSgdb_statusChanged() {
            if (core.sgdb_status === "ok" && pcView.gameArt === "cover" && pcView.recentGames.length > 0)
                core.refresh_recent_games_metadata(20);
        }
    }

    onVisibleChanged: if (visible) { reloadRecentGames(); gameArt = theme.readSetting("bookshelfArt") === "icon" ? "icon" : "cover"; }
    property var sectionConfig: pcView.defaultConfig()
    property bool isCustomizing: false

    readonly property bool customizing: pcView.isCustomizing

    // 0..1 for the controls outside the sections; sections run their own,
    // staggered, copy of it.
    property real editHero: pcView.customizing ? 1 : 0
    Behavior on editHero { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

    property bool renamingPc: false
    // The drive just renamed, so its rebuilt row can animate in.
    property var renamedDrive: null

    signal sectionMoved(string key)

    // Position among the sections on screen, for staggering.
    function sectionRank(key) {
        var n = 0;
        for (var i = 0; i < pcView.sectionOrder.length && pcView.sectionOrder[i] !== key; ++i) {
            if (pcView.sectionExists(pcView.sectionOrder[i]))
                ++n;
        }
        return n;
    }

    function defaultConfig() {
        return {
            "places": { visible: true, view: "grid" },
            "frequent": { visible: true, view: "carousel" },
            "games": { visible: true, view: "carousel" },
            "internal": { visible: true, view: "cards" },
            "external": { visible: true, view: "cards" },
            "remotes": { visible: true, view: "grid" },
            "network": { visible: true, view: "grid" }
        };
    }

    function normalizeOrder(saved) {
        var out = [];
        if (saved && saved.length) {
            for (var i = 0; i < saved.length; i++) {
                if (pcView.knownSections.indexOf(saved[i]) !== -1 && out.indexOf(saved[i]) === -1)
                    out.push(saved[i]);
            }
        }
        for (var j = 0; j < pcView.knownSections.length; j++) {
            if (out.indexOf(pcView.knownSections[j]) === -1)
                out.push(pcView.knownSections[j]);
        }
        return out;
    }

    function normalizeConfig(saved) {
        var base = pcView.defaultConfig();
        if (saved && typeof saved === "object") {
            for (var k in base) {
                if (saved[k] && typeof saved[k] === "object") {
                    if (saved[k].visible !== undefined)
                        base[k].visible = saved[k].visible !== false;
                    if (saved[k].view === "carousel" || saved[k].view === "grid")
                        base[k].view = saved[k].view;
                }
            }
        }
        return base;
    }

    function sectionVisible(secKey) {
        var cfg = pcView.sectionConfig[secKey];
        return cfg ? cfg.visible !== false : true;
    }

    function sectionView(secKey) {
        var cfg = pcView.sectionConfig[secKey];
        return (cfg && cfg.view === "carousel") ? "carousel" : "grid";
    }

    // A section only exists when it has something to show. External Storage in
    // particular must never appear (not even while customizing) with no drives.
    function sectionExists(secKey) {
        if (secKey === "games")
            return pcView.recentGames.length > 0;
        if (secKey === "external")
            return pcView.externalDrives.length > 0;
        if (secKey === "internal")
            return pcView.internalDrives.length > 0;
        if (secKey === "remotes")
            return pcView.remoteItems.length > 0;
        if (secKey === "network")
            return theme.smbAutoDiscovery && pcView.discoveredServers.length > 0;
        return true;
    }

    function sectionIcon(key) {
        switch (key) {
        case "games": return "game-controller";
        case "places": return "folder";
        case "frequent": return "clock";
        case "internal": return "hard-drives";
        case "external": return "usb";
        case "remotes": return "plugs-connected";
        default: return "network";
        }
    }

    function sectionTitle(key) {
        switch (key) {
        case "games": return qsTr("Recently Played");
        case "places": return qsTr("Places");
        case "frequent": return qsTr("Frequent");
        case "internal": return qsTr("Internal Storage");
        case "external": return qsTr("External Storage");
        case "remotes": return qsTr("Remotes");
        default: return qsTr("Network Shares");
        }
    }

    // Sections that can switch between a grid and a carousel.
    function sectionHasViews(key) {
        return key === "places" || key === "frequent" || key === "games";
    }

    function setSectionView(secId, view) {
        if (pcView.sectionView(secId) !== view)
            pcView.toggleSectionView(secId);
    }

    function saveCustomization() {
        core.set_setting("pcSectionOrder", JSON.stringify(pcView.sectionOrder));
        core.set_setting("pcSectionConfig", JSON.stringify(pcView.sectionConfig));
    }

    // Index in sectionOrder of the next section on screen in that direction.
    // Sections with nothing to show are skipped, or a move would do nothing
    // visible.
    function neighbourSection(secId, direction) {
        var idx = pcView.sectionOrder.indexOf(secId);
        if (idx === -1)
            return -1;
        for (var j = idx + direction; j >= 0 && j < pcView.sectionOrder.length; j += direction) {
            if (pcView.sectionExists(pcView.sectionOrder[j]))
                return j;
        }
        return -1;
    }

    function moveSection(secId, direction) {
        var to = pcView.neighbourSection(secId, direction);
        if (to === -1)
            return;
        var copy = pcView.sectionOrder.slice();
        copy.splice(copy.indexOf(secId), 1);
        copy.splice(to, 0, secId);
        sectionColumn.reordering = true;
        reorderDone.restart();
        pcView.sectionOrder = copy;
        pcView.saveCustomization();
        pcView.sectionMoved(secId);
    }

    // Rows are moved, never rebuilt, so sections keep their state and can
    // slide to their new place.
    function syncSections() {
        for (var i = 0; i < pcView.sectionOrder.length; ++i) {
            var from = -1;
            for (var j = i; j < sectionModel.count; ++j) {
                if (sectionModel.get(j).key === pcView.sectionOrder[i]) {
                    from = j;
                    break;
                }
            }
            if (from < 0)
                sectionModel.insert(i, { key: pcView.sectionOrder[i] });
            else if (from !== i)
                sectionModel.move(from, i, 1);
        }
    }

    onSectionOrderChanged: pcView.syncSections()

    ListModel { id: sectionModel }

    function toggleSectionVisibility(secId) {
        var copy = Object.assign({}, pcView.sectionConfig);
        var entry = Object.assign({}, copy[secId]);
        entry.visible = !(entry.visible !== false);
        copy[secId] = entry;
        pcView.sectionConfig = copy;
        pcView.saveCustomization();
    }

    function toggleSectionView(secId) {
        var copy = Object.assign({}, pcView.sectionConfig);
        var entry = Object.assign({}, copy[secId]);
        entry.view = (entry.view === "carousel") ? "grid" : "carousel";
        copy[secId] = entry;
        pcView.sectionConfig = copy;
        pcView.saveCustomization();
    }

    readonly property var allDrives: {
        try {
            return JSON.parse(core.drives_json || "[]");
        } catch (e) {
            return [];
        }
    }
    readonly property var internalDrives: pcView.allDrives.filter(function (d) {
        return !d.is_external;
    })
    readonly property var externalDrives: pcView.allDrives.filter(function (d) {
        return d.is_external;
    })
    readonly property var frequentDirs: {
        try {
            return JSON.parse(core.frequent_dirs_json || "[]");
        } catch (e) {
            return [];
        }
    }
    readonly property var discoveredServers: {
        try {
            return JSON.parse(core.smb_discovered_json || "[]").filter(function (d) {
                return d.ignored !== true;
            });
        } catch (e) {
            return [];
        }
    }
    readonly property var remoteItems: {
        var out = [];
        try {
            var profiles = JSON.parse(core.network_profiles_json || "[]");
            for (var i = 0; i < profiles.length; ++i) {
                var p = profiles[i];
                out.push({
                    id: p.id,
                    kind: "profile",
                    protocol: p.protocol || "smb",
                    name: p.label || p.name || p.server || qsTr("Network Drive"),
                    server: p.server || "",
                    share: p.share || "",
                    username: p.username || "",
                    domain: p.domain || "",
                    port: p.port || 0,
                    ssl: p.ssl !== false,
                    connected: p.connected === true,
                    path: p.path || "",
                    icon: p.icon || (p.protocol === "webdav" ? "globe" : "network"),
                    total_bytes: Number(p.total_bytes) || 0,
                    used_bytes: Number(p.used_bytes) || 0,
                    free_bytes: Number(p.free_bytes) || 0,
                    percent: Number(p.percent) || 0,
                    total_str: p.total_str || "",
                    used_str: p.used_str || "",
                    free_str: p.free_str || ""
                });
            }
        } catch (e) {}
        try {
            var places = JSON.parse(core.places_json || "[]");
            for (var j = 0; j < places.length; ++j) {
                var pl = places[j];
                if (pl.kind !== "network" || pl.profile_id)
                    continue;
                out.push({
                    id: pl.id,
                    kind: "bookmark",
                    protocol: "",
                    name: pl.name || pl.path || qsTr("Remote URL"),
                    server: "",
                    share: "",
                    username: "",
                    domain: "",
                    port: 0,
                    ssl: false,
                    connected: false,
                    path: pl.path || "",
                    icon: pl.icon || "globe"
                });
            }
        } catch (e) {}
        return out;
    }
    function serverSubtitle(entry) {
        var parts = [];
        if (entry.server && entry.server !== entry.name)
            parts.push(entry.server);
        if (entry.address)
            parts.push(entry.address);
        return parts.join("  ·  ");
    }

    function addDiscoveredShare(server, share) {
        if (typeof core !== "undefined" && core && share)
            core.add_smb_discovered(server, share);
    }

    readonly property real totalInternalBytes: pcView.internalDrives.reduce(function (acc, d) {
        return acc + (d.total_bytes || 0);
    }, 0)
    readonly property real usedInternalBytes: pcView.internalDrives.reduce(function (acc, d) {
        return acc + (d.used_bytes || 0);
    }, 0)
    readonly property real freeInternalBytes: Math.max(0, pcView.totalInternalBytes - pcView.usedInternalBytes)
    readonly property real overallUsage: pcView.totalInternalBytes > 0 ? (pcView.usedInternalBytes / pcView.totalInternalBytes) : 0

    function formatBytes(bytes) {
        var b = Number(bytes) || 0;
        var gb = 1024 * 1024 * 1024;
        var tb = 1024 * gb;
        var mb = 1024 * 1024;
        if (b >= tb)
            return (b / tb).toFixed(1) + " TB";
        if (b >= gb)
            return (b / gb).toFixed(1) + " GB";
        if (b >= mb)
            return (b / mb).toFixed(1) + " MB";
        if (b > 0)
            return (b / 1024).toFixed(0) + " KB";
        return "0 B";
    }
    // Places cycle through expressive shapes and the three tonal containers.
    readonly property var placeShapes: [
        MaterialShape.Cookie9Sided,
        MaterialShape.Clover4Leaf,
        MaterialShape.Sunny,
        MaterialShape.Cookie6Sided,
        MaterialShape.Flower,
        MaterialShape.Burst,
        MaterialShape.Clover8Leaf,
        MaterialShape.Cookie4Sided,
        MaterialShape.Cookie12Sided
    ]
    readonly property var placeHoverShapes: [
        MaterialShape.Cookie12Sided,
        MaterialShape.Clover8Leaf,
        MaterialShape.VerySunny,
        MaterialShape.Cookie9Sided,
        MaterialShape.SoftBurst,
        MaterialShape.Sunny,
        MaterialShape.Cookie12Sided,
        MaterialShape.Clover4Leaf,
        MaterialShape.Flower
    ]
    function placeShape(i) {
        return pcView.placeShapes[i % pcView.placeShapes.length];
    }
    function placeHoverShape(i) {
        return pcView.placeHoverShapes[i % pcView.placeHoverShapes.length];
    }
    function placeContainer(i) {
        return [theme.primaryContainer, theme.secondaryContainer, theme.tertiaryContainer][i % 3];
    }
    function placeOnContainer(i) {
        return [theme.primaryContainerFg, theme.secondaryContainerFg, theme.textMain][i % 3];
    }

    function columnCount(minCellWidth) {
        return Math.max(1, Math.floor(pcFlick.width / minCellWidth));
    }

    function isMounted(d) {
        if (!d)
            return false;
        if (d.mounted !== undefined)
            return d.mounted === true;
        return d.is_mounted === true;
    }

    function openDrive(d) {
        window.openDrive(d, false);
    }

    function mountDrive(d) {
        window.mountDrive(d);
    }

    function unmountDrive(d) {
        window.unmountDrive(d);
    }

    // Folder shortcuts: the user's real (localized) folders.
    readonly property var quickPlaces: {
        try {
            return JSON.parse(core.places_json || "[]").filter(function(p) { return p.kind === "place"; });
        } catch (e) {
            return [];
        }
    }

    property string renameDevice: ""
    property var menuDrive: ({})

    function openPopupMenu(items, sceneX, sceneY) {
        pcPopupMenuLoader.active = true;
        var m = pcPopupMenuLoader.item;
        if (!m) return;
        items = window.menus.apply(items);
        if (items.length === 0) return;
        m.model = items;
        m.openAt(sceneX, sceneY);
    }

    function requestRename(d) {
        if (!d)
            return;
        pcView.renameDevice = d.device;
        renamePromptLoader.active = true;
        var p = renamePromptLoader.item;
        if (!p) return;
        p.initialText = theme.resolveRustMessage(d.name || "");
        p.label = theme.resolveRustMessage(d.name || "");
        p.open();
    }

    function requestFormat(d) {
        if (!d || !d.device)
            return;
        formatDriveDialogLoader.active = true;
        var dialog = formatDriveDialogLoader.item;
        if (!dialog)
            return;
        dialog.showFor(d);
    }

    function requestBtrfs(d) {
        if (!d || !d.mount_point)
            return;
        btrfsDialogLoader.active = true;
        var dialog = btrfsDialogLoader.item;
        if (!dialog)
            return;
        dialog.showFor(d);
    }

    function requestPcRename() {
        pcView.renamingPc = true;
    }

    // A closing menu hands focus back, which would end the edit at once.
    Timer {
        id: renameAfterMenu
        interval: 220
        onTriggered: pcView.requestPcRename()
    }

    readonly property var pcIconSpec: {
        try {
            return core.pc_icon_spec ? JSON.parse(core.pc_icon_spec) : null;
        } catch (e) {
            return null;
        }
    }
    readonly property string pcIcon: core.pc_icon || (core.device_type === "laptop" ? "laptop" : "desktop")

    function requestPcIcon() {
        pcIconPickerLoader.active = true;
        if (pcIconPickerLoader.item)
            pcIconPickerLoader.item.showForPc(pcView.pcIconSpec);
    }

    function openPcMenu(px, py) {
        openPopupMenu([
            {
                "itemKey": "pc_rename",
                "text": qsTr("Rename This PC…"),
                "icon": "pencil-simple",
                "action": function () { renameAfterMenu.restart(); }
            },
            {
                "itemKey": "pc_icon",
                "text": qsTr("Change Icon…"),
                "icon": "image",
                "action": function () { pcView.requestPcIcon(); }
            },
            {
                "itemKey": "pc_reset",
                "text": qsTr("Reset to Hostname"),
                "icon": "arrow-counter-clockwise",
                "enabled": core.pc_name.length > 0,
                "action": function () { core.set_pc_custom_name(""); }
            }
        ], px, py);
    }

    function driveMenuModel(d) {
        var mounted = pcView.isMounted(d);
        var external = d && d.is_external === true;
        var isMtp = d && d.provider === "mtp";
        var isKdeConnect = d && d.provider === "kdeconnect";
        var isNectarLink = d && d.provider === "nectarlink";
        var isCloud = d && d.provider === "rclone";
        var isVirtual = isMtp || isKdeConnect || isNectarLink || isCloud;
        var items = [];

        items.push({
            "itemKey": "drive_open",
            "text": qsTr("Open"),
            "icon": "folder-open",
            "enabled": mounted || isVirtual,
            "action": function () { pcView.openDrive(d); }
        });
        if (!mounted && !isNectarLink) {
            items.push({
                "itemKey": "drive_mount",
                "text": isMtp ? qsTr("Browse") : isCloud ? qsTr("Connect") : qsTr("Mount"),
                "icon": isMtp ? "plugs-connected" : "download",
                "action": function () { pcView.mountDrive(d); }
            });
        }
        if (mounted && !isVirtual && d.mount_point && d.mount_point.indexOf("/") === 0 && core.is_disk_usage_supported(d.mount_point)) {
            items.push({
                "itemKey": "drive_disk_usage",
                "text": qsTr("Analyze Disk Usage"),
                "icon": "chart-donut",
                "action": function () { window.showProperties([d.mount_point], true); }
            });
        }
        if (mounted && !isMtp && !isNectarLink) {
            items.push({
                "itemKey": "drive_unmount",
                "text": isCloud ? qsTr("Disconnect") : qsTr("Unmount"),
                "icon": "eject",
                "action": function () { pcView.unmountDrive(d); }
            });
        }
        if (external && d.disk && !isVirtual) {
            items.push({
                "itemKey": "drive_eject",
                "text": qsTr("Eject (Safely Remove)"),
                "icon": "eject",
                "action": function () { core.eject_drive(d.disk); }
            });
        }
        if (d.is_encrypted && d.crypt_device && !isVirtual) {
            items.push({
                "itemKey": "drive_lock",
                "text": qsTr("Lock Encrypted Drive"),
                "icon": "lock",
                "enabled": !mounted,
                "action": function () { core.lock_drive(d.crypt_device); }
            });
        }
        if (!isVirtual) {
            items.push({
                "itemKey": "drive_rename",
                "text": qsTr("Rename"),
                "icon": "pencil-simple",
                "action": function () { pcView.requestRename(d); }
            });
            items.push({
                "itemKey": "drive_format",
                "text": qsTr("Format…"),
                "icon": "eraser",
                "danger": true,
                "action": function () { pcView.requestFormat(d); }
            });
            if (mounted && d.fs_type === "btrfs") {
                items.push({
                    "itemKey": "drive_btrfs",
                    "text": qsTr("Btrfs Subvolumes…"),
                    "icon": "tree-structure",
                    "action": function () { pcView.requestBtrfs(d); }
                });
            }
        }
        var driveId = (d && (d.device || d.name)) || "";
        if (driveId.length > 0) {
            var isHiddenInSidebar = theme.isDriveHiddenInSidebar(driveId);
            items.push({
                "itemKey": "drive_sidebar",
                "text": isHiddenInSidebar ? qsTr("Show in Sidebar") : qsTr("Hide from Sidebar"),
                "icon": isHiddenInSidebar ? "eye" : "eye-slash",
                "action": function () {
                    theme.setDriveHiddenInSidebar(driveId, !isHiddenInSidebar);
                }
            });
        }
        return items;
    }

    function openDriveMenu(d, sceneX, sceneY) {
        pcView.menuDrive = d;
        openPopupMenu(pcView.driveMenuModel(d), sceneX, sceneY);
    }

    function openRemote(r) {
        if (!r)
            return;
        if (r.kind === "bookmark") {
            if (r.path)
                core.open_uri(r.path);
            return;
        }
        if (r.connected && r.path) {
            window.showFiles();
            engine.set_path(r.path);
            return;
        }
        core.connect_network(r.id, "", false);
    }

    function remoteMenuModel(r) {
        var items = [];
        if (!r)
            return items;
        if (r.kind === "bookmark") {
            items.push({
                "itemKey": "drive_open",
                "text": qsTr("Open"),
                "icon": "folder-open",
                "action": function () { pcView.openRemote(r); }
            });
            return items;
        }
        items.push({
            "itemKey": "drive_open",
            "text": qsTr("Open"),
            "icon": "folder-open",
            "enabled": r.connected === true,
            "action": function () { pcView.openRemote(r); }
        });
        if (!r.connected) {
            items.push({
                "itemKey": "drive_mount",
                "text": qsTr("Connect"),
                "icon": "plug",
                "action": function () { core.connect_network(r.id, "", false); }
            });
        } else {
            items.push({
                "itemKey": "drive_unmount",
                "text": qsTr("Disconnect"),
                "icon": "plug-slash",
                "action": function () { core.disconnect_network(r.id); }
            });
        }
        items.push({
            "itemKey": "remote_edit",
            "text": qsTr("Edit Remote…"),
            "icon": "pencil-simple",
            "action": function () { window.openSmbEditor(r); }
        });
        items.push({
            "itemKey": "remote_remove",
            "text": qsTr("Remove Remote"),
            "icon": "x",
            "danger": true,
            "action": function () { window.removeNetworkDrive(r.id, r.name); }
        });
        return items;
    }

    function openRemoteMenu(r, sceneX, sceneY) {
        openPopupMenu(pcView.remoteMenuModel(r), sceneX, sceneY);
    }

    Component.onCompleted: {
        pcView.syncSections();
        pcView.reloadRecentGames();
        try {
            var order = core.get_setting("pcSectionOrder");
            if (order && order.length > 0)
                pcView.sectionOrder = pcView.normalizeOrder(JSON.parse(order));
        } catch (e) {}
        try {
            var cfg = core.get_setting("pcSectionConfig");
            if (cfg && cfg.length > 0)
                pcView.sectionConfig = pcView.normalizeConfig(JSON.parse(cfg));
        } catch (e) {}
    }
    Flickable {
        id: pcFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: pcCol.implicitHeight + 48
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: pcCol
            width: pcFlick.width
            spacing: 24
            // Hero: the device in a large expressive shape, a short storage
            // summary and a few decorative shapes.
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 4
                spacing: 20

                Item {
                    id: heroIcon
                    Layout.preferredWidth: 104
                    Layout.preferredHeight: 104
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Change the icon of this computer")
                    Accessible.onPressAction: pcView.requestPcIcon()
                    Keys.onReturnPressed: pcView.requestPcIcon()
                    Keys.onEnterPressed: pcView.requestPcIcon()
                    Keys.onSpacePressed: pcView.requestPcIcon()

                    MaterialShape {
                        anchors.fill: parent
                        shape: heroMouse.containsMouse ? MaterialShape.Cookie9Sided : MaterialShape.Cookie12Sided
                        color: theme.primaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: heroMouse.containsMouse ? 30 : 0
                        Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    }
                    Rectangle {
                        anchors.fill: parent
                        radius: width / 2
                        color: "transparent"
                        border.width: 2
                        border.color: theme.primary
                        visible: nativeBridge.keyboardNav && heroIcon.activeFocus
                    }
                    Item {
                        id: heroGlyph
                        anchors.fill: parent
                        readonly property string iconKey: pcView.pcIcon + (core.pc_icon_spec || "")
                        onIconKeyChanged: if (theme.animate) iconSwap.restart()

                        ParallelAnimation {
                            id: iconSwap
                            NumberAnimation { target: heroGlyph; property: "scale"; from: 0.3; to: 1; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                            NumberAnimation { target: heroGlyph; property: "rotation"; from: -60; to: 0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                            NumberAnimation { target: heroGlyph; property: "opacity"; from: 0; to: 1; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                        }

                        LoafIcon {
                            visible: !themeIcon.visible
                            anchors.centerIn: parent
                            name: pcView.pcIcon
                            keepGlyph: !!pcView.pcIconSpec && pcView.pcIconSpec.kind === "glyph"
                            weight: pcView.pcIconSpec && pcView.pcIconSpec.kind === "glyph" ? (pcView.pcIconSpec.weight || "") : ""
                            size: 52
                            color: (pcView.pcIconSpec && pcView.pcIconSpec.color) || theme.primaryContainerFg
                        }
                        Image {
                            id: themeIcon
                            visible: !theme.glyphIcons && pcView.pcIconSpec !== null && pcView.pcIconSpec.kind === "theme"
                            anchors.centerIn: parent
                            width: 56
                            height: 56
                            sourceSize.width: 112
                            sourceSize.height: 112
                            fillMode: Image.PreserveAspectFit
                            source: visible ? window.systemIcon(pcView.pcIconSpec.name) : ""
                        }
                    }
                    MouseArea {
                        id: heroMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onDoubleClicked: pcView.requestPcIcon()
                    }
                    LoafButton {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        visible: scale > 0.01
                        enabled: pcView.customizing
                        opacity: Math.min(1, scale)
                        scale: Math.max(0, pcView.editHero)
                        icon: "pencil-simple"
                        variant: "filled"
                        accessibleName: qsTr("Change the icon of this computer")
                        onClicked: pcView.requestPcIcon()
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    Text {
                        id: pcNameText
                        visible: !pcView.renamingPc
                        text: core.pc_name || core.hostname || qsTr("This PC")
                        color: theme.textMain
                        font.pixelSize: theme.fs(32)
                        font.bold: true
                        Layout.fillWidth: true
                        Layout.maximumWidth: Math.ceil(implicitWidth)
                        elide: Text.ElideRight
                        transform: Translate { id: nameShift }
                        onTextChanged: if (theme.animate) nameSwap.restart()

                        ParallelAnimation {
                            id: nameSwap
                            NumberAnimation { target: nameShift; property: "y"; from: 10; to: 0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                            NumberAnimation { target: pcNameText; property: "opacity"; from: 0; to: 1; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                        }

                        // Only the name itself opens the page context menu.
                        MouseArea {
                            width: Math.min(parent.width, pcNameText.contentWidth)
                            height: parent.height
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            onDoubleClicked: function (mouse) {
                                if (mouse.button === Qt.LeftButton)
                                    pcView.requestPcRename();
                            }
                            onClicked: function (mouse) {
                                if (mouse.button !== Qt.RightButton)
                                    return;
                                var p = mapToItem(window.contentItem, mouse.x, mouse.y);
                                pcView.openPcMenu(p.x, p.y);
                            }
                        }
                    }
                    Loader {
                        active: pcView.renamingPc
                        visible: active
                        Layout.fillWidth: true
                        Layout.maximumWidth: 360
                        sourceComponent: InlineRename {
                            originalName: pcNameText.text
                            isDir: true
                            horizontal: true
                            font.pixelSize: theme.fs(24)
                            placeholderText: core.hostname || qsTr("This PC")
                            // Empty goes back to the hostname.
                            onCommit: function (text) {
                                var name = String(text).trim();
                                if (name !== originalName)
                                    core.set_pc_custom_name(name);
                                pcView.renamingPc = false;
                            }
                            onCancel: pcView.renamingPc = false
                        }
                    }
                    LoafButton {
                        visible: scale > 0.01 && !pcView.renamingPc
                        enabled: pcView.customizing
                        opacity: Math.min(1, scale)
                        scale: Math.max(0, pcView.editHero)
                        icon: "pencil-simple"
                        variant: "tonal"
                        accessibleName: qsTr("Rename This PC")
                        tooltipText: accessibleName
                        onClicked: pcView.requestPcRename()
                    }
                    Item { Layout.fillWidth: true }
                }

                PageDecoration {
                    visible: pcFlick.width > 720
                }

                LoafButton {
                    id: customizeBtn
                    Layout.alignment: Qt.AlignTop
                    icon: pcView.customizing ? "check" : "paint-brush"
                    accessibleName: pcView.customizing ? qsTr("Done") : qsTr("Customize")
                    tooltipText: accessibleName
                    variant: pcView.customizing ? "tonal" : "outlined"
                    onClicked: pcView.isCustomizing = !pcView.isCustomizing

                    ParallelAnimation {
                        id: customizeSwap
                        NumberAnimation { target: customizeBtn; property: "rotation"; from: -90; to: 0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                        NumberAnimation { target: customizeBtn; property: "scale"; from: 0.7; to: 1; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                    }
                    Connections {
                        target: pcView
                        function onCustomizingChanged() { if (theme.animate) customizeSwap.restart(); }
                    }
                }
            }
            // In customize mode every section carries its own layout, order
            // and visibility controls.
            Column {
                id: sectionColumn
                Layout.fillWidth: true
                // Each section carries its own gap, so it can fold away with it.
                spacing: 0

                // Only a reorder slides; content arriving or a window resize
                // must not make sections drift.
                property bool reordering: false
                move: Transition {
                    enabled: theme.animate && sectionColumn.reordering
                    NumberAnimation { property: "y"; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                }
                Timer {
                    id: reorderDone
                    interval: theme.durationNormal + 100
                    onTriggered: sectionColumn.reordering = false
                }

                Repeater {
                    model: sectionModel

                    delegate: Item {
                        id: sectionDelegate

                        required property string key
                        readonly property string secKey: key
                        readonly property bool shown: pcView.sectionVisible(key)
                        readonly property string secView: pcView.sectionView(key)

                        // Customize mode: 0 is at rest, 1 is editable.
                        property real edit: 0
                        // A hidden section unfolds for editing and folds after.
                        readonly property real presence: shown ? 1 : Math.max(0, Math.min(1, edit))
                        readonly property real inset: 12 * Math.max(0, edit)
                        property real flash: 0

                        // Controls pop in one after another.
                        function part(i) {
                            return Math.max(0, Math.min(1, sectionDelegate.edit * 1.8 - i * 0.25));
                        }

                        function syncEdit() {
                            editAnim.stop();
                            var to = pcView.customizing ? 1 : 0;
                            if (!theme.animate) {
                                sectionDelegate.edit = to;
                                return;
                            }
                            editPause.duration = pcView.sectionRank(sectionDelegate.key) * 45;
                            editTween.to = to;
                            editTween.duration = theme.durationNormal + (to ? 130 : 0);
                            editTween.easing.type = to ? Easing.OutBack : Easing.OutCubic;
                            editAnim.start();
                        }

                        SequentialAnimation {
                            id: editAnim
                            PauseAnimation { id: editPause }
                            NumberAnimation { id: editTween; target: sectionDelegate; property: "edit"; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
                        }
                        NumberAnimation {
                            id: flashAnim
                            target: sectionDelegate
                            property: "flash"
                            from: 1
                            to: 0
                            duration: theme.motionSpatial
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: theme.curveSize
                        }
                        Connections {
                            target: pcView
                            function onCustomizingChanged() { sectionDelegate.syncEdit(); }
                            function onSectionMoved(key) {
                                if (theme.animate && key === sectionDelegate.key)
                                    flashAnim.restart();
                            }
                        }

                        width: sectionColumn.width
                        height: (sectionBody.implicitHeight + 2 * inset + 24) * presence
                        visible: pcView.sectionExists(key) && presence > 0
                        clip: presence < 1
                        z: flash > 0 ? 1 : 0

                        property real appear: 0
                        opacity: appear * presence
                        Component.onCompleted: {
                            edit = pcView.customizing ? 1 : 0;
                            appear = visible ? 1 : 0;
                        }
                        onVisibleChanged: appear = visible ? 1 : 0
                        Behavior on appear { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

                        Rectangle {
                            width: parent.width
                            height: sectionBody.implicitHeight + 2 * sectionDelegate.inset
                            radius: theme.radiusXl
                            color: theme.surfaceContainerLow
                            border.width: 1
                            border.color: theme.outlineAlpha(theme.borderSubtle)
                            opacity: Math.max(0, Math.min(1, sectionDelegate.edit))
                            visible: opacity > 0

                            Rectangle {
                                anchors.fill: parent
                                radius: parent.radius
                                color: theme.primary
                                opacity: 0.16 * sectionDelegate.flash
                            }
                        }

                        ColumnLayout {
                            id: sectionBody
                            x: sectionDelegate.inset
                            y: sectionDelegate.inset
                            width: parent.width - 2 * sectionDelegate.inset
                            spacing: 12

                            SectionHeader {
                                Layout.fillWidth: true
                                dimmed: !sectionDelegate.shown
                                icon: pcView.sectionIcon(sectionDelegate.secKey)
                                title: pcView.sectionTitle(sectionDelegate.secKey)

                                Item {
                                    implicitWidth: Math.max(plainControls.visible ? plainControls.implicitWidth : 0,
                                                            editControls.visible ? editControls.implicitWidth : 0)
                                    implicitHeight: 36

                                    RowLayout {
                                        id: plainControls
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 8
                                        opacity: Math.max(0, Math.min(1, 1 - 2 * sectionDelegate.edit))
                                        visible: opacity > 0
                                        enabled: !pcView.customizing

                                        LoafButton {
                                            visible: sectionDelegate.secKey === "network"
                                            text: qsTr("Scan")
                                            icon: "arrows-clockwise"
                                            variant: "tonal"
                                            enabled: core.smb_discovery_scanning !== true
                                            onClicked: core.refresh_smb_discovery()
                                        }
                                        LoafButton {
                                            visible: sectionDelegate.secKey === "remotes"
                                            text: qsTr("Add")
                                            icon: "plus"
                                            variant: "tonal"
                                            onClicked: window.openSmbEditor({})
                                        }
                                    }

                                    RowLayout {
                                        id: editControls
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 8
                                        visible: sectionDelegate.edit > 0
                                        enabled: pcView.customizing

                                        LoafSegmented {
                                            visible: sectionDelegate.secKey === "games" && core.sgdb_status === "ok"
                                            enabled: sectionDelegate.shown
                                            opacity: sectionDelegate.part(0)
                                            scale: 0.6 + 0.4 * sectionDelegate.part(0)
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 96
                                            iconOnly: true
                                            value: pcView.gameArt
                                            options: [
                                                { value: "cover", icon: "image", label: qsTr("Covers") },
                                                { value: "icon", icon: "shapes", label: qsTr("Icons") }
                                            ]
                                            onSelected: function(v) { pcView.setGameArt(v); }
                                            Accessible.name: qsTr("Game art")
                                        }
                                        LoafSegmented {
                                            visible: sectionDelegate.secKey !== "games" && pcView.sectionHasViews(sectionDelegate.secKey)
                                            enabled: sectionDelegate.shown
                                            opacity: sectionDelegate.part(0)
                                            scale: 0.6 + 0.4 * sectionDelegate.part(0)
                                            Layout.fillWidth: false
                                            Layout.preferredWidth: 96
                                            iconOnly: true
                                            value: sectionDelegate.secView
                                            options: [
                                                { value: "grid", icon: "squares-four", label: qsTr("Grid") },
                                                { value: "carousel", icon: "rows", label: qsTr("Carousel") }
                                            ]
                                            onSelected: function(v) { pcView.setSectionView(sectionDelegate.secKey, v); }
                                            Accessible.name: qsTr("Layout")
                                        }
                                        LoafButton {
                                            opacity: (enabled ? 1 : 0.65) * sectionDelegate.part(1)
                                            scale: 0.6 + 0.4 * sectionDelegate.part(1)
                                            icon: "caret-up"
                                            variant: "tonal"
                                            enabled: pcView.neighbourSection(sectionDelegate.secKey, -1) !== -1
                                            accessibleName: qsTr("Move up")
                                            tooltipText: accessibleName
                                            onClicked: pcView.moveSection(sectionDelegate.secKey, -1)
                                        }
                                        LoafButton {
                                            opacity: (enabled ? 1 : 0.65) * sectionDelegate.part(2)
                                            scale: 0.6 + 0.4 * sectionDelegate.part(2)
                                            icon: "caret-down"
                                            variant: "tonal"
                                            enabled: pcView.neighbourSection(sectionDelegate.secKey, 1) !== -1
                                            accessibleName: qsTr("Move down")
                                            tooltipText: accessibleName
                                            onClicked: pcView.moveSection(sectionDelegate.secKey, 1)
                                        }
                                        LoafSwitch {
                                            opacity: sectionDelegate.part(3)
                                            scale: 0.6 + 0.4 * sectionDelegate.part(3)
                                            checked: sectionDelegate.shown
                                            Accessible.name: qsTr("Show section")
                                            onToggled: function(c) { if (c !== sectionDelegate.shown) pcView.toggleSectionVisibility(sectionDelegate.secKey); }
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 12
                                // The cards only preview the section while it is
                                // being arranged.
                                enabled: !pcView.customizing
                                opacity: sectionDelegate.shown ? 1 : 0.4
                                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                                Item {
                                    id: gamesBlock
                                    Layout.fillWidth: true
                                    visible: sectionDelegate.secKey === "games"
                                    // Smaller than the bookshelf covers: this is a glance, not the shelf.
                                    readonly property int discWidth: 112
                                    readonly property int discHeight: Math.round(discWidth * 1.5) + 46
                                    Layout.preferredHeight: !visible ? 0
                                        : (sectionDelegate.secView === "carousel" ? discHeight + 16 : gamesFlow.implicitHeight + 8)

                                    Component {
                                        id: recentDisc
                                        DiscCard {
                                            property var game: ({})
                                            coverWidth: gamesBlock.discWidth
                                            itemName: game.name || ""
                                            itemPath: game.path || ""
                                            itemIsDir: true
                                            itemIcon: game.icon || "folder"
                                            itemCover: game.cover || ""
                                            itemDisplayName: game.display_name || game.name || ""
                                            itemSubtitle: game.last_played ? theme.relativeTime(game.last_played) : ""
                                            itemSource: game.source || ""
                                            itemLaunch: game.launch || null
                                            artMode: core.sgdb_status === "ok" ? pcView.gameArt : "icon"
                                            onClicked: function(mouse) {
                                                if (mouse.button === Qt.RightButton) {
                                                    var pt = mapToItem(window.contentItem, mouse.x, mouse.y);
                                                    window.openBookshelfMenu(window.activePane || null, game, pt.x, pt.y);
                                                } else {
                                                    window.showFiles();
                                                    engine.set_path(game.path);
                                                }
                                            }
                                            onPlayClicked: {
                                                if (game.launch && game.launch.kind && game.launch.target) {
                                                    core.launch_action(game.launch.kind, game.launch.target);
                                                    Qt.callLater(pcView.reloadRecentGames);
                                                }
                                            }
                                        }
                                    }

                                    ListView {
                                        id: gamesStrip
                                        visible: sectionDelegate.secView === "carousel"
                                        anchors.fill: parent
                                        orientation: ListView.Horizontal
                                        spacing: 16
                                        clip: true
                                        interactive: false
                                        model: pcView.recentGames
                                        delegate: Item {
                                            required property var modelData
                                            width: gamesBlock.discWidth
                                            height: gamesStrip.height
                                            Loader {
                                                y: 8
                                                sourceComponent: recentDisc
                                                onLoaded: item.game = Qt.binding(function() { return modelData; })
                                            }
                                        }

                                        WheelHandler {
                                            target: null
                                            onWheel: function(event) {
                                                var sideways = (event.modifiers & Qt.ShiftModifier) || Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y);
                                                if (!sideways || gamesStrip.contentWidth <= gamesStrip.width) {
                                                    event.accepted = false;
                                                    return;
                                                }
                                                var raw = Math.abs(event.angleDelta.x) > 0 ? event.angleDelta.x : event.angleDelta.y;
                                                var d = event.pixelDelta.x !== 0 ? event.pixelDelta.x : raw * theme.scrollStrength / 33;
                                                var maxX = Math.max(0, gamesStrip.contentWidth - gamesStrip.width);
                                                gamesStrip.contentX = Math.max(0, Math.min(maxX, gamesStrip.contentX - d));
                                            }
                                        }

                                        ScrollBar.horizontal: ScrollBar {
                                            id: gamesScrollBar
                                            policy: gamesStrip.contentWidth > gamesStrip.width ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                                            height: 10
                                            padding: 3
                                            background: Item {}
                                            contentItem: Rectangle {
                                                implicitHeight: 4
                                                radius: height / 2
                                                color: gamesScrollBar.pressed ? theme.primary : (gamesScrollBar.hovered ? theme.outline : theme.outlineVariant)
                                                opacity: gamesScrollBar.active || gamesScrollBar.hovered ? 1.0 : 0.0
                                                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                                            }
                                        }
                                    }

                                    Flow {
                                        id: gamesFlow
                                        visible: sectionDelegate.secView !== "carousel"
                                        width: parent.width
                                        y: 8
                                        spacing: 16
                                        Repeater {
                                            model: sectionDelegate.secView !== "carousel" ? pcView.recentGames : []
                                            delegate: Loader {
                                                required property var modelData
                                                sourceComponent: recentDisc
                                                onLoaded: item.game = Qt.binding(function() { return modelData; })
                                            }
                                        }
                                    }
                                }

                                Item {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: sectionDelegate.secView === "carousel" ? 60 : placesGrid.implicitHeight
                                    visible: sectionDelegate.secKey === "places"

                                    GridLayout {
                                        id: placesGrid
                                        visible: sectionDelegate.secView !== "carousel"
                                        anchors.fill: parent
                                        columns: pcView.columnCount(150)
                                        columnSpacing: 2
                                        rowSpacing: 2

                                        Repeater {
                                            model: pcView.quickPlaces

                                            delegate: LoafCornerRect {
                                                atTop: index < placesGrid.columns
                                                atBottom: index >= pcView.quickPlaces.length - (pcView.quickPlaces.length % placesGrid.columns || placesGrid.columns)
                                                atLeft: index % placesGrid.columns === 0
                                                atRight: index % placesGrid.columns === placesGrid.columns - 1 || index === pcView.quickPlaces.length - 1
                                                outerRadius: theme.radiusXl
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 116
                                                color: placeMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
                                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                                                ColumnLayout {
                                                    anchors.centerIn: parent
                                                    width: parent.width - 24
                                                    spacing: 10

                                                    Item {
                                                        Layout.alignment: Qt.AlignHCenter
                                                        Layout.preferredWidth: 56
                                                        Layout.preferredHeight: 56

                                                        MaterialShape {
                                                            anchors.fill: parent
                                                            shape: placeMouse.containsMouse ? pcView.placeHoverShape(index) : pcView.placeShape(index)
                                                            color: pcView.placeContainer(index)
                                                            animationDuration: theme.animate ? 350 : 0
                                                            rotation: placeMouse.containsMouse ? 45 : 0
                                                            Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                                                        }
                                                        LoafIcon {
                                                            anchors.centerIn: parent
                                                            name: modelData.icon
                                                            size: 30
                                                            color: pcView.placeOnContainer(index)
                                                        }
                                                    }
                                                    Text {
                                                        text: theme.resolveRustMessage(modelData.name)
                                                        color: theme.textMain
                                                        font.pixelSize: theme.fs(13)
                                                        font.bold: true
                                                        horizontalAlignment: Text.AlignHCenter
                                                        Layout.fillWidth: true
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                MouseArea {
                                                    id: placeMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        window.showFiles();
                                                        engine.set_path(modelData.path);
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    ListView {
                                        visible: sectionDelegate.secView === "carousel"
                                        anchors.fill: parent
                                        orientation: ListView.Horizontal
                                        spacing: 10
                                        clip: true

                                        model: pcView.quickPlaces

                                        delegate: Rectangle {
                                            width: 156
                                            height: 60
                                            radius: theme.pillRadius(width, height)
                                            color: cPlaceMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
                                            scale: cPlaceMouse.pressed ? 0.95 : 1.0
                                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                                            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 10
                                                anchors.rightMargin: 16
                                                spacing: 10

                                                Item {
                                                    Layout.preferredWidth: 40
                                                    Layout.preferredHeight: 40

                                                    MaterialShape {
                                                        anchors.fill: parent
                                                        shape: cPlaceMouse.containsMouse ? pcView.placeHoverShape(index) : pcView.placeShape(index)
                                                        color: pcView.placeContainer(index)
                                                        animationDuration: theme.animate ? 350 : 0
                                                        rotation: cPlaceMouse.containsMouse ? 45 : 0
                                                        Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                                                    }
                                                    LoafIcon {
                                                        anchors.centerIn: parent
                                                        name: modelData.icon
                                                        size: 22
                                                        color: pcView.placeOnContainer(index)
                                                    }
                                                }
                                                Text {
                                                    text: theme.resolveRustMessage(modelData.name)
                                                    color: theme.textMain
                                                    font.pixelSize: theme.fs(12)
                                                    font.bold: true
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                }
                                            }

                                            MouseArea {
                                                id: cPlaceMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    window.showFiles();
                                                    engine.set_path(modelData.path);
                                                }
                                            }
                                        }
                                    }
                                }
                                Item {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: sectionDelegate.secView === "grid" ? freqGrid.implicitHeight : 48
                                    visible: sectionDelegate.secKey === "frequent"

                                    ListView {
                                        visible: sectionDelegate.secView !== "grid"
                                        anchors.fill: parent
                                        orientation: ListView.Horizontal
                                        spacing: 10
                                        clip: true

                                        model: pcView.frequentDirs

                                        delegate: Rectangle {
                                            width: freqCardRow.implicitWidth + 24
                                            height: 46
                                            radius: theme.pillRadius(width, height)
                                            color: theme.surfaceContainer
                                            scale: freqCMouse.pressed ? 0.95 : 1.0
                                            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                                            RowLayout {
                                                id: freqCardRow
                                                anchors.centerIn: parent
                                                spacing: 8
                                                LoafIcon { name: modelData.icon || "folder"; size: 16; color: theme.primary }
                                                Text { text: theme.resolveRustMessage(modelData.name); color: theme.textMain; font.pixelSize: theme.fs(12); font.bold: true }
                                            }

                                            MouseArea {
                                                id: freqCMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    window.showFiles();
                                                    engine.set_path(modelData.path);
                                                }
                                            }
                                        }
                                    }

                                    GridLayout {
                                        id: freqGrid
                                        visible: sectionDelegate.secView === "grid"
                                        anchors.fill: parent
                                        columns: pcView.columnCount(200)
                                        columnSpacing: 10
                                        rowSpacing: 10

                                        Repeater {
                                            model: pcView.frequentDirs

                                            delegate: Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: 46
                                                radius: theme.pillRadius(width, height)
                                                color: theme.surfaceContainer
                                                scale: freqGMouse.pressed ? 0.95 : 1.0
                                                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                                                RowLayout {
                                                    anchors.centerIn: parent
                                                    spacing: 8
                                                    LoafIcon { name: modelData.icon || "folder"; size: 16; color: theme.primary }
                                                    Text { text: theme.resolveRustMessage(modelData.name); color: theme.textMain; font.pixelSize: theme.fs(12); font.bold: true; elide: Text.ElideRight }
                                                }

                                                MouseArea {
                                                    id: freqGMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        window.showFiles();
                                                        engine.set_path(modelData.path);
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 12
                                    visible: sectionDelegate.secKey === "internal"
                                             && pcView.internalDrives.length > 0
                                    LoafListGroup {
                                        Repeater {
                                            model: pcView.internalDrives
                                            delegate: driveDelegate
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 12
                                    visible: sectionDelegate.secKey === "external"
                                             && pcView.externalDrives.length > 0

                                    LoafListGroup {
                                        Repeater {
                                            model: pcView.externalDrives
                                            delegate: driveDelegate
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 12
                                    visible: sectionDelegate.secKey === "remotes"
                                             && pcView.remoteItems.length > 0

                                    LoafListGroup {
                                        Repeater {
                                            model: pcView.remoteItems
                                            delegate: remoteDelegate
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 10
                                    visible: sectionDelegate.secKey === "network"
                                             && pcView.discoveredServers.length > 0

                                    LoafListGroup {
                                        Repeater {
                                            model: pcView.discoveredServers

                                            delegate: LoafListRow {
                                                required property var modelData
                                                readonly property var entry: modelData

                                                icon: "network"
                                                title: entry.name || entry.server || ""
                                                subtitle: pcView.serverSubtitle(entry)
                                                restingShape: MaterialShape.Cookie6Sided
                                                hoveredShape: MaterialShape.Cookie9Sided
                                                shapeColor: theme.secondaryContainer
                                                iconColor: theme.secondaryContainerFg
                                                onActivated: window.openSmbEditor({ server: entry.server, name: entry.name, share: "" })

                                                Repeater {
                                                    model: entry.shares || []

                                                    delegate: LoafButton {
                                                        required property string modelData
                                                        text: modelData
                                                        icon: "plus"
                                                        variant: "tonal"
                                                        onClicked: pcView.addDiscoveredShare(entry.server, modelData)
                                                    }
                                                }

                                                LoafButton {
                                                    visible: (entry.shares || []).length === 0
                                                    text: qsTr("Add Share…")
                                                    icon: "plus"
                                                    variant: "tonal"
                                                    onClicked: window.openSmbEditor({ server: entry.server, name: entry.name, share: "" })
                                                }

                                                LoafButton {
                                                    icon: "eye-slash"
                                                    variant: "ghost"
                                                    accessibleName: qsTr("Hide this server")
                                                    onClicked: core.ignore_smb_server(entry.server)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    Component {
        id: driveDelegate

        DriveCard {
            id: driveCard
            drive: modelData

            ParallelAnimation {
                id: renamedPop
                NumberAnimation { target: driveCard; property: "scale"; from: 0.94; to: 1; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                NumberAnimation { target: driveCard; property: "opacity"; from: 0; to: 1; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            }
            Component.onCompleted: {
                var r = pcView.renamedDrive;
                if (!r || !drive || drive.device !== r.device || theme.resolveRustMessage(drive.name || "") !== r.name)
                    return;
                pcView.renamedDrive = null;
                if (theme.animate)
                    renamedPop.start();
            }

            onActivated: pcView.openDrive(driveCard.drive)
            onMountRequested: pcView.mountDrive(driveCard.drive)
            onContextRequested: function (mx, my) {
                var p = driveCard.mapToItem(null, mx - driveCard.x, my - driveCard.y);
                pcView.openDriveMenu(driveCard.drive, p.x, p.y);
            }
        }
    }
    Component {
        id: remoteDelegate

        RemoteCard {
            id: remoteCard
            remote: modelData

            onActivated: pcView.openRemote(remoteCard.remote)
            onActionRequested: pcView.openRemote(remoteCard.remote)
            onContextRequested: function (mx, my) {
                var p = remoteCard.mapToItem(null, mx - remoteCard.x, my - remoteCard.y);
                pcView.openRemoteMenu(remoteCard.remote, p.x, p.y);
            }
        }
    }
    Loader {
        id: pcPopupMenuLoader
        active: false
        sourceComponent: Component {
            LoafMenu {
                parent: Overlay.overlay
                model: []
                menuMinWidth: 208
            }
        }
        Connections { target: pcPopupMenuLoader.item; ignoreUnknownSignals: true; function onClosed() { pcPopupMenuUnload.restart(); } }
        Timer { id: pcPopupMenuUnload; interval: 1500; onTriggered: if (pcPopupMenuLoader.item && !pcPopupMenuLoader.item.visible) pcPopupMenuLoader.active = false }
    }
    Loader {
        id: renamePromptLoader
        active: false
        sourceComponent: Component {
            LoafTextPrompt {
                id: renamePrompt
                title: qsTr("Rename Drive")
                confirmText: qsTr("Rename")
                placeholder: qsTr("Drive name")
                onAccepted: function (text) {
                    var name = String(text).trim();
                    if (name.length > 0 && pcView.renameDevice.length > 0) {
                        pcView.renamedDrive = { device: pcView.renameDevice, name: name };
                        core.rename_drive(pcView.renameDevice, name);
                    }
                }
            }
        }
        Connections { target: renamePromptLoader.item; ignoreUnknownSignals: true; function onClosed() { renamePromptUnload.restart(); } }
        Timer { id: renamePromptUnload; interval: 1500; onTriggered: if (renamePromptLoader.item && !renamePromptLoader.item.visible) renamePromptLoader.active = false }
    }
    Loader {
        id: formatDriveDialogLoader
        active: false
        sourceComponent: Component {
            FormatDriveDialog {}
        }
        Connections { target: formatDriveDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { formatDriveUnload.restart(); } }
        Timer { id: formatDriveUnload; interval: 1500; onTriggered: if (formatDriveDialogLoader.item && !formatDriveDialogLoader.item.visible) formatDriveDialogLoader.active = false }
    }
    Loader {
        id: btrfsDialogLoader
        active: false
        sourceComponent: Component {
            BtrfsDialog {}
        }
        Connections { target: btrfsDialogLoader.item; ignoreUnknownSignals: true; function onClosed() { btrfsUnload.restart(); } }
        Timer { id: btrfsUnload; interval: 1500; onTriggered: if (btrfsDialogLoader.item && !btrfsDialogLoader.item.visible) btrfsDialogLoader.active = false }
    }
    Loader {
        id: pcIconPickerLoader
        active: false
        sourceComponent: Component {
            IconPickerDialog {}
        }
        Connections { target: pcIconPickerLoader.item; ignoreUnknownSignals: true; function onClosed() { pcIconPickerUnload.restart(); } }
        Timer { id: pcIconPickerUnload; interval: 1500; onTriggered: if (pcIconPickerLoader.item && !pcIconPickerLoader.item.visible) pcIconPickerLoader.active = false }
    }
}
