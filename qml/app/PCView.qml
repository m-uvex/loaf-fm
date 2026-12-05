import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme
import Loaf.Components
import Loaf.FilePane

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
    }

    function setGameArt(mode) {
        pcView.gameArt = mode;
        theme.writeSetting("bookshelfArt", mode);
    }

    onVisibleChanged: if (visible) {
        reloadRecentGames();
        gameArt = theme.readSetting("bookshelfArt") === "icon" ? "icon" : "cover";
    }
    property var sectionConfig: pcView.defaultConfig()
    property bool isCustomizing: false

    readonly property bool customizing: pcView.isCustomizing

    function defaultConfig() {
        return {
            "places": {
                visible: true,
                view: "grid"
            },
            "frequent": {
                visible: true,
                view: "carousel"
            },
            "games": {
                visible: true,
                view: "carousel"
            },
            "internal": {
                visible: true,
                view: "cards"
            },
            "external": {
                visible: true,
                view: "cards"
            },
            "remotes": {
                visible: true,
                view: "grid"
            },
            "network": {
                visible: true,
                view: "grid"
            }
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
        case "games":
            return "game-controller";
        case "places":
            return "folder";
        case "frequent":
            return "clock";
        case "internal":
            return "hard-drives";
        case "external":
            return "usb";
        case "remotes":
            return "plugs-connected";
        default:
            return "network";
        }
    }

    function sectionTitle(key) {
        switch (key) {
        case "games":
            return qsTr("Recently Played");
        case "places":
            return qsTr("Places");
        case "frequent":
            return qsTr("Frequent");
        case "internal":
            return qsTr("Internal Storage");
        case "external":
            return qsTr("External Storage");
        case "remotes":
            return qsTr("Remotes");
        default:
            return qsTr("Network Shares");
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

    function moveSection(secId, direction) {
        var idx = pcView.sectionOrder.indexOf(secId);
        if (idx === -1)
            return;
        var newIdx = idx + direction;
        if (newIdx < 0 || newIdx >= pcView.sectionOrder.length)
            return;
        var copy = pcView.sectionOrder.slice();
        var temp = copy[idx];
        copy[idx] = copy[newIdx];
        copy[newIdx] = temp;
        pcView.sectionOrder = copy;
        pcView.saveCustomization();
    }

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
    readonly property int connectedRemotes: pcView.remoteItems.filter(function (r) {
        return r.connected === true;
    }).length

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

    // Places cycle through expressive shapes and the three tonal containers.
    readonly property var placeShapes: [MaterialShape.Cookie9Sided, MaterialShape.Clover4Leaf, MaterialShape.Sunny, MaterialShape.Cookie6Sided, MaterialShape.Flower, MaterialShape.Burst, MaterialShape.Clover8Leaf, MaterialShape.Cookie4Sided, MaterialShape.Cookie12Sided]
    readonly property var placeHoverShapes: [MaterialShape.Cookie12Sided, MaterialShape.Clover8Leaf, MaterialShape.VerySunny, MaterialShape.Cookie9Sided, MaterialShape.SoftBurst, MaterialShape.Sunny, MaterialShape.Cookie12Sided, MaterialShape.Clover4Leaf, MaterialShape.Flower]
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
            return JSON.parse(core.places_json || "[]").filter(function (p) {
                return p.kind === "place";
            });
        } catch (e) {
            return [];
        }
    }

    property string renameDevice: ""
    property var menuDrive: ({})

    function openPopupMenu(items, sceneX, sceneY) {
        pcPopupMenuLoader.active = true;
        var m = pcPopupMenuLoader.item;
        if (!m)
            return;
        m.model = items;
        m.openAt(sceneX, sceneY);
    }

    function requestRename(d) {
        if (!d)
            return;
        pcView.renameDevice = d.device;
        renamePromptLoader.active = true;
        var p = renamePromptLoader.item;
        if (!p)
            return;
        p.initialText = theme.resolveRustMessage(d.name || "");
        p.label = theme.resolveRustMessage(d.name || "");
        p.open();
    }

    function requestPcRename() {
        pcNamePromptLoader.active = true;
        var p = pcNamePromptLoader.item;
        if (!p)
            return;
        p.initialText = core.pc_name || core.hostname || qsTr("This PC");
        p.open();
    }

    function openPcMenu(px, py) {
        openPopupMenu([
            {
                "text": qsTr("Rename This PC…"),
                "icon": "pencil-simple",
                "action": function () {
                    pcView.requestPcRename();
                }
            },
            {
                "text": qsTr("Reset to Hostname"),
                "icon": "arrow-counter-clockwise",
                "separatorBefore": true,
                "enabled": core.pc_name.length > 0,
                "action": function () {
                    core.set_pc_custom_name("");
                }
            }
        ], px, py);
    }

    function driveMenuModel(d) {
        var mounted = pcView.isMounted(d);
        var external = d && d.is_external === true;
        var isMtp = d && d.provider === "mtp";
        var isKdeConnect = d && d.provider === "kdeconnect";
        var isVirtual = isMtp || isKdeConnect;
        var items = [];

        items.push({
            "text": qsTr("Open"),
            "icon": "folder-open",
            "enabled": mounted || isVirtual,
            "action": function () {
                pcView.openDrive(d);
            }
        });
        if (!mounted) {
            items.push({
                "text": isMtp ? qsTr("Browse") : qsTr("Mount"),
                "icon": isMtp ? "plugs-connected" : "download",
                "separatorBefore": true,
                "action": function () {
                    pcView.mountDrive(d);
                }
            });
        }
        if (mounted && !isMtp) {
            items.push({
                "text": qsTr("Unmount"),
                "icon": "eject",
                "separatorBefore": true,
                "action": function () {
                    pcView.unmountDrive(d);
                }
            });
        }
        if (external && d.disk && !isVirtual) {
            items.push({
                "text": qsTr("Eject (Safely Remove)"),
                "icon": "eject",
                "separatorBefore": !mounted,
                "action": function () {
                    core.eject_drive(d.disk);
                }
            });
        }
        if (d.is_encrypted && d.crypt_device && !isVirtual) {
            items.push({
                "text": qsTr("Lock Encrypted Drive"),
                "icon": "lock",
                "enabled": !mounted,
                "action": function () {
                    core.lock_drive(d.crypt_device);
                }
            });
        }
        if (!isVirtual) {
            items.push({
                "text": qsTr("Rename"),
                "icon": "pencil-simple",
                "separatorBefore": true,
                "action": function () {
                    pcView.requestRename(d);
                }
            });
        }
        var driveId = (d && (d.device || d.name)) || "";
        if (driveId.length > 0) {
            var isHiddenInSidebar = theme.isDriveHiddenInSidebar(driveId);
            items.push({
                "text": isHiddenInSidebar ? qsTr("Show in Sidebar") : qsTr("Hide from Sidebar"),
                "icon": isHiddenInSidebar ? "eye" : "eye-slash",
                "separatorBefore": true,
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
                "text": qsTr("Open"),
                "icon": "folder-open",
                "action": function () {
                    pcView.openRemote(r);
                }
            });
            return items;
        }
        items.push({
            "text": qsTr("Open"),
            "icon": "folder-open",
            "enabled": r.connected === true,
            "action": function () {
                pcView.openRemote(r);
            }
        });
        if (!r.connected) {
            items.push({
                "text": qsTr("Connect"),
                "icon": "plug",
                "separatorBefore": true,
                "action": function () {
                    core.connect_network(r.id, "", false);
                }
            });
        } else {
            items.push({
                "text": qsTr("Disconnect"),
                "icon": "plug-slash",
                "separatorBefore": true,
                "action": function () {
                    core.disconnect_network(r.id);
                }
            });
        }
        items.push({
            "text": qsTr("Edit Remote…"),
            "icon": "pencil-simple",
            "separatorBefore": true,
            "action": function () {
                window.openSmbEditor(r);
            }
        });
        items.push({
            "text": qsTr("Remove Remote"),
            "icon": "x",
            "danger": true,
            "action": function () {
                window.removeNetworkDrive(r.id, r.name);
            }
        });
        return items;
    }

    function openRemoteMenu(r, sceneX, sceneY) {
        openPopupMenu(pcView.remoteMenuModel(r), sceneX, sceneY);
    }

    Component.onCompleted: {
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
                    Layout.preferredWidth: 104
                    Layout.preferredHeight: 104

                    MaterialShape {
                        anchors.fill: parent
                        shape: heroMouse.containsMouse ? MaterialShape.Cookie9Sided : MaterialShape.Cookie12Sided
                        color: theme.primaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: heroMouse.containsMouse ? 30 : 0
                        Behavior on rotation {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springDefault
                                damping: theme.springDefaultDamping
                            }
                        }
                    }
                    MaterialShape {
                        width: 30
                        height: 30
                        x: parent.width - 22
                        y: -4
                        shape: heroMouse.containsMouse ? MaterialShape.VerySunny : MaterialShape.Sunny
                        color: theme.tertiaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: heroMouse.containsMouse ? -45 : 0
                        Behavior on rotation {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springDefault
                                damping: theme.springDefaultDamping
                            }
                        }
                    }
                    Rectangle {
                        width: 14
                        height: 14
                        radius: theme.scaledRadius(7)
                        x: 2
                        y: parent.height - 16
                        color: theme.secondaryContainer
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: core.device_type === "laptop" ? "laptop" : "desktop"
                        size: 52
                        color: theme.primaryContainerFg
                    }
                    MouseArea {
                        id: heroMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4

                    Text {
                        id: pcNameText
                        text: core.pc_name || core.hostname || qsTr("This PC")
                        color: theme.textMain
                        font.pixelSize: theme.fs(32)
                        font.bold: true
                        font.letterSpacing: -0.8
                        Layout.fillWidth: true
                        elide: Text.ElideRight

                        // Only the name itself opens the page context menu.
                        MouseArea {
                            width: Math.min(parent.width, pcNameText.contentWidth)
                            height: parent.height
                            acceptedButtons: Qt.RightButton
                            onClicked: function (mouse) {
                                var p = mapToItem(window.contentItem, mouse.x, mouse.y);
                                pcView.openPcMenu(p.x, p.y);
                            }
                        }
                    }
                    Text {
                        text: {
                            var kind = core.device_type === "laptop" ? qsTr("Laptop") : qsTr("Desktop");
                            if (pcView.totalInternalBytes <= 0)
                                return kind;
                            var freeStr = qsTr("%1 free of %2").arg(LoafFormat.formatBytes(pcView.freeInternalBytes)).arg(LoafFormat.formatBytes(pcView.totalInternalBytes));
                            return [kind, freeStr].join("  ·  ");
                        }
                        color: theme.textMuted
                        font.pixelSize: theme.fs(14)
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                }

                // Decorative cluster; hidden on narrow windows.
                Item {
                    visible: pcFlick.width > 720
                    Layout.preferredWidth: 132
                    Layout.preferredHeight: 96

                    MaterialShape {
                        width: 72
                        height: 72
                        x: 0
                        y: 14
                        shape: MaterialShape.Flower
                        color: theme.tertiaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: 12
                    }
                    MaterialShape {
                        width: 48
                        height: 48
                        x: 64
                        y: 0
                        shape: MaterialShape.Clover4Leaf
                        color: theme.primaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: 45
                    }
                    Rectangle {
                        width: 18
                        height: 18
                        radius: theme.scaledRadius(9)
                        x: 100
                        y: 66
                        color: theme.primary
                    }
                }

                LoafButton {
                    id: customizeBtn
                    Layout.alignment: Qt.AlignTop
                    text: pcView.customizing ? qsTr("Done") : qsTr("Customize")
                    icon: pcView.customizing ? "check" : "sliders-horizontal"
                    variant: pcView.customizing ? "tonal" : "outlined"
                    onClicked: pcView.isCustomizing = !pcView.isCustomizing
                }
            }
            // Customize panel: one row per section with its layout and
            // visibility; rows slide when reordered and the panel folds open.
            Item {
                id: customizePanel
                Layout.fillWidth: true
                Layout.preferredHeight: pcView.customizing ? customizeGroup.implicitHeight : 0
                opacity: pcView.customizing ? 1 : 0
                visible: Layout.preferredHeight > 0.5
                clip: true

                Behavior on Layout.preferredHeight {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springDefault
                        damping: theme.springDefaultDamping * 2.5
                    }
                }
                Behavior on opacity {
                    enabled: theme.animate
                    NumberAnimation {
                        duration: theme.durationNormal
                        easing.type: Easing.OutCubic
                    }
                }

                ListModel {
                    id: customizeModel
                }

                function sync() {
                    customizeModel.clear();
                    for (var i = 0; i < pcView.sectionOrder.length; i++)
                        customizeModel.append({
                            key: pcView.sectionOrder[i]
                        });
                }

                function move(index, direction) {
                    var to = index + direction;
                    if (to < 0 || to >= customizeModel.count)
                        return;
                    customizeModel.move(index, to, 1);
                    var order = [];
                    for (var i = 0; i < customizeModel.count; i++)
                        order.push(customizeModel.get(i).key);
                    pcView.sectionOrder = order;
                    pcView.saveCustomization();
                }

                Connections {
                    target: pcView
                    function onCustomizingChanged() {
                        if (pcView.customizing)
                            customizePanel.sync();
                    }
                }

                LoafListGroup {
                    id: customizeGroup
                    width: parent.width
                    height: implicitHeight

                    ListView {
                        id: customizeList
                        Layout.fillWidth: true
                        Layout.preferredHeight: contentHeight
                        interactive: false
                        spacing: 2
                        model: customizeModel

                        move: Transition {
                            enabled: theme.animate
                            NumberAnimation {
                                property: "y"
                                duration: theme.durationNormal
                                easing.type: Easing.OutBack
                                easing.overshoot: 1.1
                            }
                        }
                        displaced: Transition {
                            enabled: theme.animate
                            NumberAnimation {
                                property: "y"
                                duration: theme.durationNormal
                                easing.type: Easing.OutBack
                                easing.overshoot: 1.1
                            }
                        }

                        delegate: LoafListRow {
                            id: customizeRow
                            required property string key
                            required property int index
                            readonly property bool shown: pcView.sectionVisible(key)

                            width: customizeList.width
                            icon: pcView.sectionIcon(key)
                            title: pcView.sectionTitle(key)
                            subtitle: pcView.sectionExists(key) ? "" : qsTr("Nothing to show right now")
                            active: shown
                            onActivated: pcView.toggleSectionVisibility(key)

                            LoafSegmented {
                                visible: pcView.sectionHasViews(customizeRow.key)
                                enabled: customizeRow.shown
                                Layout.fillWidth: false
                                Layout.preferredWidth: 96
                                iconOnly: true
                                value: pcView.sectionView(customizeRow.key)
                                options: [
                                    {
                                        value: "grid",
                                        icon: "squares-four",
                                        label: qsTr("Grid")
                                    },
                                    {
                                        value: "carousel",
                                        icon: "rows",
                                        label: qsTr("Carousel")
                                    }
                                ]
                                onSelected: function (v) {
                                    pcView.setSectionView(customizeRow.key, v);
                                }
                                Accessible.name: qsTr("Layout")
                            }

                            LoafButton {
                                icon: "caret-up"
                                variant: "ghost"
                                enabled: customizeRow.index > 0
                                Accessible.name: qsTr("Move up")
                                onClicked: customizePanel.move(customizeRow.index, -1)
                            }

                            LoafButton {
                                icon: "caret-down"
                                variant: "ghost"
                                enabled: customizeRow.index < customizeModel.count - 1
                                Accessible.name: qsTr("Move down")
                                onClicked: customizePanel.move(customizeRow.index, 1)
                            }

                            LoafSwitch {
                                checked: customizeRow.shown
                                Accessible.name: qsTr("Show section")
                                onToggled: function (c) {
                                    if (c !== customizeRow.shown)
                                        pcView.toggleSectionVisibility(customizeRow.key);
                                }
                            }
                        }
                    }
                }
            }

            Repeater {
                model: pcView.sectionOrder

                delegate: ColumnLayout {
                    id: sectionDelegate

                    Layout.fillWidth: true
                    spacing: 12
                    visible: pcView.sectionExists(modelData) && pcView.sectionVisible(modelData)

                    property string secKey: modelData

                    opacity: 0
                    Component.onCompleted: opacity = 1
                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: theme.durationNormal
                            easing.type: Easing.OutCubic
                        }
                    }
                    property bool secVisible: pcView.sectionVisible(modelData)
                    property string secView: pcView.sectionView(modelData)
                    SectionHeader {
                        Layout.fillWidth: true
                        icon: pcView.sectionIcon(sectionDelegate.secKey)
                        title: pcView.sectionTitle(sectionDelegate.secKey)
                        subtitle: sectionDelegate.secKey === "games" ? theme.plural(pcView.recentGames.length, qsTr("1 game"), qsTr("%1 games")) : sectionDelegate.secKey === "external" ? theme.plural(pcView.externalDrives.length, qsTr("1 drive connected"), qsTr("%1 drives connected")) : (sectionDelegate.secKey === "remotes" ? (pcView.connectedRemotes > 0 ? qsTr("%1 connected · %2 total").arg(pcView.connectedRemotes).arg(pcView.remoteItems.length) : theme.plural(pcView.remoteItems.length, qsTr("1 remote saved"), qsTr("%1 remotes saved"))) : (sectionDelegate.secKey === "network" ? theme.plural(pcView.discoveredServers.length, qsTr("1 server found"), qsTr("%1 servers found")) : (sectionDelegate.secKey === "internal" && pcView.totalInternalBytes > 0 ? qsTr("%1 free").arg(LoafFormat.formatBytes(pcView.freeInternalBytes)) : "")))
                        LoafButton {
                            visible: sectionDelegate.secKey === "network" && !pcView.customizing
                            text: qsTr("Scan")
                            icon: "arrows-clockwise"
                            variant: "tonal"
                            enabled: core.smb_discovery_scanning !== true
                            onClicked: core.refresh_smb_discovery()
                        }
                        LoafButton {
                            visible: sectionDelegate.secKey === "remotes" && !pcView.customizing
                            text: qsTr("Add")
                            icon: "plus"
                            variant: "tonal"
                            onClicked: window.openSmbEditor({})
                        }
                        LoafSegmented {
                            visible: sectionDelegate.secKey === "games" && !pcView.customizing
                            Layout.fillWidth: false
                            Layout.preferredWidth: 96
                            iconOnly: true
                            value: pcView.gameArt
                            options: [
                                {
                                    value: "cover",
                                    icon: "image",
                                    label: qsTr("Covers")
                                },
                                {
                                    value: "icon",
                                    icon: "shapes",
                                    label: qsTr("Icons")
                                }
                            ]
                            onSelected: function (v) {
                                pcView.setGameArt(v);
                            }
                            Accessible.name: qsTr("Game art")
                        }
                    }
                    Item {
                        id: gamesBlock
                        Layout.fillWidth: true
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "games"
                        // Smaller than the bookshelf covers: this is a glance, not the shelf.
                        readonly property int discWidth: 112
                        readonly property int discHeight: Math.round(discWidth * 1.5) + 46
                        Layout.preferredHeight: !visible ? 0 : (sectionDelegate.secView === "carousel" ? discHeight + 16 : gamesFlow.implicitHeight + 8)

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
                                artMode: pcView.gameArt
                                onClicked: function (mouse) {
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
                                    onLoaded: item.game = Qt.binding(function () {
                                        return modelData;
                                    })
                                }
                            }

                            WheelHandler {
                                target: null
                                onWheel: function (event) {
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
                                    Behavior on opacity {
                                        enabled: theme.animate
                                        NumberAnimation {
                                            duration: 200
                                        }
                                    }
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
                                    onLoaded: item.game = Qt.binding(function () {
                                        return modelData;
                                    })
                                }
                            }
                        }
                    }

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: sectionDelegate.secView === "carousel" ? 60 : placesGrid.implicitHeight
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "places"

                        GridLayout {
                            id: placesGrid
                            visible: sectionDelegate.secView !== "carousel"
                            anchors.fill: parent
                            columns: pcView.columnCount(150)
                            columnSpacing: 12
                            rowSpacing: 12

                            Repeater {
                                model: pcView.quickPlaces

                                delegate: Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 116
                                    radius: placeMouse.pressed ? theme.radiusL : theme.radiusXl
                                    Behavior on radius {
                                        enabled: theme.animate
                                        SpringAnimation {
                                            spring: theme.springFast
                                            damping: theme.springFastDamping
                                        }
                                    }
                                    color: placeMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
                                    scale: placeMouse.containsMouse && !placeMouse.pressed ? 1.02 : 1.0
                                    Behavior on color {
                                        enabled: theme.animate
                                        ColorAnimation {
                                            duration: theme.durationFast
                                        }
                                    }
                                    Behavior on scale {
                                        enabled: theme.animate
                                        SpringAnimation {
                                            spring: theme.springFast
                                            damping: theme.springFastDamping
                                        }
                                    }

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
                                                Behavior on rotation {
                                                    enabled: theme.animate
                                                    SpringAnimation {
                                                        spring: theme.springDefault
                                                        damping: theme.springDefaultDamping
                                                    }
                                                }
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
                                Behavior on color {
                                    enabled: theme.animate
                                    ColorAnimation {
                                        duration: theme.durationFast
                                    }
                                }
                                Behavior on scale {
                                    enabled: theme.animate
                                    SpringAnimation {
                                        spring: theme.springFast
                                        damping: theme.springFastDamping
                                    }
                                }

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
                                            Behavior on rotation {
                                                enabled: theme.animate
                                                SpringAnimation {
                                                    spring: theme.springDefault
                                                    damping: theme.springDefaultDamping
                                                }
                                            }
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
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "frequent"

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
                                opacity: freqCMouse.containsMouse ? 1.0 : 0.85
                                scale: freqCMouse.pressed ? 0.95 : 1.0
                                Behavior on scale {
                                    enabled: theme.animate
                                    SpringAnimation {
                                        spring: theme.springFast
                                        damping: theme.springFastDamping
                                    }
                                }

                                RowLayout {
                                    id: freqCardRow
                                    anchors.centerIn: parent
                                    spacing: 8
                                    LoafIcon {
                                        name: modelData.icon || "folder"
                                        size: 16
                                        color: theme.primary
                                    }
                                    Text {
                                        text: theme.resolveRustMessage(modelData.name)
                                        color: theme.textMain
                                        font.pixelSize: theme.fs(12)
                                        font.bold: true
                                    }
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
                                    opacity: freqGMouse.containsMouse ? 1.0 : 0.85
                                    scale: freqGMouse.pressed ? 0.95 : 1.0
                                    Behavior on scale {
                                        enabled: theme.animate
                                        SpringAnimation {
                                            spring: theme.springFast
                                            damping: theme.springFastDamping
                                        }
                                    }

                                    RowLayout {
                                        anchors.centerIn: parent
                                        spacing: 8
                                        LoafIcon {
                                            name: modelData.icon || "folder"
                                            size: 16
                                            color: theme.primary
                                        }
                                        Text {
                                            text: theme.resolveRustMessage(modelData.name)
                                            color: theme.textMain
                                            font.pixelSize: theme.fs(12)
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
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
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "internal" && pcView.internalDrives.length > 0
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
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "external" && pcView.externalDrives.length > 0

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
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "remotes" && pcView.remoteItems.length > 0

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
                        visible: sectionDelegate.secVisible && sectionDelegate.secKey === "network" && pcView.discoveredServers.length > 0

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
                                    onActivated: window.openSmbEditor({
                                        server: entry.server,
                                        name: entry.name,
                                        share: ""
                                    })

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
                                        onClicked: window.openSmbEditor({
                                            server: entry.server,
                                            name: entry.name,
                                            share: ""
                                        })
                                    }

                                    LoafButton {
                                        icon: "eye-slash"
                                        variant: "ghost"
                                        Accessible.name: qsTr("Hide this server")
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
    Component {
        id: driveDelegate

        DriveCard {
            id: driveCard
            drive: modelData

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
        Connections {
            target: pcPopupMenuLoader.item
            ignoreUnknownSignals: true
            function onClosed() {
                pcPopupMenuUnload.restart();
            }
        }
        Timer {
            id: pcPopupMenuUnload
            interval: 1500
            onTriggered: if (pcPopupMenuLoader.item && !pcPopupMenuLoader.item.visible)
                pcPopupMenuLoader.active = false
        }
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
                        core.rename_drive(pcView.renameDevice, name);
                    }
                }
            }
        }
        Connections {
            target: renamePromptLoader.item
            ignoreUnknownSignals: true
            function onClosed() {
                renamePromptUnload.restart();
            }
        }
        Timer {
            id: renamePromptUnload
            interval: 1500
            onTriggered: if (renamePromptLoader.item && !renamePromptLoader.item.visible)
                renamePromptLoader.active = false
        }
    }
    Loader {
        id: pcNamePromptLoader
        active: false
        sourceComponent: Component {
            LoafTextPrompt {
                id: pcNamePrompt
                title: qsTr("Rename This PC")
                label: qsTr("Leave empty to use the hostname (%1)").arg(core.hostname || qsTr("This PC"))
                placeholder: core.hostname || qsTr("This PC")
                confirmText: qsTr("Save")
                onAccepted: function (text) {
                    core.set_pc_custom_name(String(text).trim());
                }
            }
        }
        Connections {
            target: pcNamePromptLoader.item
            ignoreUnknownSignals: true
            function onClosed() {
                pcNamePromptUnload.restart();
            }
        }
        Timer {
            id: pcNamePromptUnload
            interval: 1500
            onTriggered: if (pcNamePromptLoader.item && !pcNamePromptLoader.item.visible)
                pcNamePromptLoader.active = false
        }
    }
}
