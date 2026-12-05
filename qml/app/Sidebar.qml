import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Navigation rail: This PC, Recent, Starred, the user's (localized) folders,
// GTK bookmarks and Trash, from core.places_json. Scrolls when the window is
// short, accepts drops, and every entry has a context menu.
Rectangle {
    id: rail

    property bool expanded: false
    property real expandedWidth: {
        var v = Number(theme.readSetting("sidebarWidth"));
        return (isFinite(v) && v >= 160 && v <= 420) ? v : 200;
    }
    property bool resizing: false
    // Portal picker: Settings, This PC, Recent, Starred and Trash have no
    // meaning there and are hidden.
    property bool pickerMode: false
    // Id of the highlighted entry ("pc", "settings", "home", "bookmark:/x", ...).
    property string activeId: ""
    property var focusedButton: null
    readonly property bool keyboardHasFocus: focusedButton !== null && focusedButton.activeFocus

    signal placeClicked(var place, bool newTab)
    signal driveClicked(var drive, bool newTab)
    signal settingsClicked
    signal placeMenuRequested(var place, real x, real y)
    signal driveMenuRequested(var drive, real x, real y)
    signal sidebarMenuRequested(real x, real y)

    readonly property var places: {
        try {
            return JSON.parse(core.places_json || "[]");
        } catch (e) {
            return [];
        }
    }

    readonly property var drives: {
        try {
            return JSON.parse(core.drives_json || "[]");
        } catch (e) {
            return [];
        }
    }

    property var cachedEntries: []
    property string entriesFingerprint: ""

    function rebuildEntries() {
        var list = [];
        var standardPlaces = [];
        var networkPlaces = [];

        for (var i = 0; i < places.length; ++i) {
            var p = places[i];
            if (p.id === "trash")
                continue;
            // The picker can only return real files and folders.
            if (rail.pickerMode && (p.kind === "pc" || p.kind === "recent" || p.kind === "starred" || p.kind === "smb-discovery"))
                continue;
            if (p.kind === "network" || p.kind === "smb" || p.kind === "smb-discovery") {
                networkPlaces.push(p);
            } else {
                standardPlaces.push(p);
            }
        }

        // Places
        if (!rail.pickerMode) {
            list.push({
                id: "section:places",
                kind: "section",
                sectionKey: "places",
                name: qsTr("Places"),
                title: qsTr("Places"),
                icon: "folder"
            });
        }
        if (rail.pickerMode || !theme.isSectionCollapsed("places")) {
            list = list.concat(standardPlaces);
        }

        // Custom sections
        if (!rail.pickerMode && theme.sidebarCustomTabs && theme.sidebarCustomTabs.length > 0) {
            for (var c = 0; c < theme.sidebarCustomTabs.length; ++c) {
                var tab = theme.sidebarCustomTabs[c];
                if (!tab)
                    continue;
                list.push({
                    id: "section:custom:" + tab.id,
                    kind: "section",
                    sectionKey: tab.id,
                    name: tab.name,
                    title: tab.name,
                    icon: tab.icon || "tag",
                    isCustom: true,
                    tabData: tab
                });
                if (!theme.isSectionCollapsed(tab.id)) {
                    var tabItems = tab.items || [];
                    for (var ti = 0; ti < tabItems.length; ++ti) {
                        var itm = tabItems[ti];
                        list.push({
                            id: "custom_item:" + tab.id + ":" + itm.id,
                            kind: "custom_place",
                            name: itm.name,
                            icon: itm.icon || "folder",
                            system_icon: "folder-symbolic",
                            path: itm.path,
                            customTabId: tab.id,
                            customItemId: itm.id
                        });
                    }
                }
            }
        }

        // Drives
        var availableDrives = drives.filter(function (d) {
            if (rail.pickerMode && (d.provider === "mtp" || d.provider === "kdeconnect"))
                return false;
            if (!theme.sidebarShowInternalDrives && !d.is_external && d.provider !== "mtp")
                return false;
            var driveId = (d && (d.device || d.name)) || "";
            if (theme.isDriveHiddenInSidebar(driveId))
                return false;
            return true;
        }).map(function (d) {
            var iconName = d.icon || (d.provider === "mtp" || d.provider === "kdeconnect" ? "device-mobile" : (d.is_external ? "usb" : "hard-drive"));
            var sysIcon = d.provider === "mtp" ? "phone-symbolic" : (d.provider === "kdeconnect" ? "phone-symbolic" : (d.is_external ? "drive-removable-media" : "drive-harddisk"));
            return {
                id: "device:" + d.device,
                kind: "device",
                name: d.name,
                icon: iconName,
                system_icon: sysIcon,
                path: d.mount_point,
                drive: d
            };
        });

        if (availableDrives.length > 0) {
            if (!rail.pickerMode) {
                list.push({
                    id: "section:drives",
                    kind: "section",
                    sectionKey: "drives",
                    name: qsTr("Drives"),
                    title: qsTr("Drives"),
                    icon: "hard-drives"
                });
            }
            if (rail.pickerMode || !theme.isSectionCollapsed("drives"))
                list = list.concat(availableDrives);
        }

        var filteredNetwork = networkPlaces.filter(function (np) {
            var netId = np.id || np.path || np.name;
            return !theme.isDriveHiddenInSidebar(netId);
        });
        if (filteredNetwork.length > 0) {
            if (!rail.pickerMode) {
                list.push({
                    id: "section:network",
                    kind: "section",
                    sectionKey: "network",
                    name: qsTr("Network"),
                    title: qsTr("Network"),
                    icon: "network"
                });
            }
            if (rail.pickerMode || !theme.isSectionCollapsed("network"))
                list = list.concat(filteredNetwork);
        }

        // Drop section dividers with nothing under them (an open section
        // with no items); collapsed sections keep theirs so they can reopen.
        var newEntries = list.filter(function (e, i) {
            if (e.kind !== "section" || theme.isSectionCollapsed(e.sectionKey))
                return true;
            var next = list[i + 1];
            return !!next && next.kind !== "section";
        });
        var fp = newEntries.map(function (e) {
            return (e.id || "") + "|" + (e.name || "") + "|" + (e.icon || "") + "|" + (e.path || "") + "|" + (e.drive ? (e.drive.is_mounted ? "1" : "0") : "") + "|" + (e.missing || false) + "|" + (e.connected || false);
        }).join(";;;");

        if (fp === entriesFingerprint && cachedEntries.length === newEntries.length) {
            for (var j = 0; j < cachedEntries.length; ++j) {
                if (cachedEntries[j].drive && newEntries[j] && newEntries[j].drive) {
                    cachedEntries[j].drive = newEntries[j].drive;
                }
            }
            return;
        }

        var savedY = placeList ? placeList.contentY : 0;
        var focusedId = (focusedButton && focusedButton.entryData) ? focusedButton.entryData.id : "";
        var wasFocused = (focusedButton && focusedButton.activeFocus);

        entriesFingerprint = fp;
        cachedEntries = newEntries;

        if (placeList) {
            Qt.callLater(function () {
                if (placeList) {
                    placeList.contentY = Math.max(0, Math.min(placeList.contentHeight - placeList.height, savedY));
                    if (wasFocused && focusedId.length > 0) {
                        for (var k = 0; k < placeList.count; ++k) {
                            var item = placeList.itemAtIndex(k);
                            if (item && item.modelData && item.modelData.id === focusedId && item.button) {
                                item.button.forceActiveFocus();
                                break;
                            }
                        }
                    }
                }
            });
        }
    }

    readonly property var entries: cachedEntries

    onPlacesChanged: {
        rebuildEntries();
        Qt.callLater(updateHighlight);
    }
    onDrivesChanged: {
        rebuildEntries();
        Qt.callLater(updateHighlight);
    }
    onPickerModeChanged: {
        rebuildEntries();
        Qt.callLater(updateHighlight);
    }
    Component.onCompleted: rebuildEntries()

    readonly property var trashPlace: {
        for (var i = 0; i < places.length; ++i) {
            if (places[i].id === "trash")
                return places[i];
        }
        return {
            id: "trash",
            kind: "trash",
            name: qsTr("Trash"),
            path: "trash:///",
            icon: "trash",
            system_icon: "user-trash-symbolic"
        };
    }

    readonly property bool showTrash: !pickerMode && (!theme.hideTrashWhenEmpty || (typeof core !== "undefined" && core && !core.trash_empty) || (typeof dragManager !== "undefined" && dragManager && dragManager.active))

    radius: theme.radiusXl
    color: theme.backdropSurface(theme.surfaceContainer)
    border.width: 1
    border.color: theme.outlineAlpha(theme.outlineVariant)
    clip: true
    implicitWidth: expanded ? expandedWidth : 68
    Behavior on implicitWidth {
        enabled: theme.animate && !rail.resizing
        NumberAnimation {
            duration: 160
            easing.type: Easing.OutCubic
        }
    }

    // Right-edge resize handle when sidebar is expanded.
    Item {
        id: resizeHandle
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        width: 8
        z: 50
        visible: rail.expanded

        Rectangle {
            anchors.centerIn: parent
            width: 3
            height: 36
            radius: 2
            color: theme.primary
            opacity: resizeMouse.pressed ? 0.85 : (resizeMouse.containsMouse ? 0.5 : 0.0)
            Behavior on opacity {
                enabled: theme.animate
                NumberAnimation {
                    duration: 120
                }
            }
        }

        MouseArea {
            id: resizeMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.SizeHorCursor
            preventStealing: true
            property real startX: 0
            property real startWidth: 200

            onPressed: function (mouse) {
                var pt = mapToItem(rail.parent, mouse.x, 0);
                startX = pt.x;
                startWidth = rail.expandedWidth;
                rail.resizing = true;
            }
            onPositionChanged: function (mouse) {
                if (!pressed)
                    return;
                var pt = mapToItem(rail.parent, mouse.x, 0);
                var dir = Qt.application.layoutDirection === Qt.RightToLeft ? -1 : 1;
                rail.expandedWidth = Math.max(160, Math.min(420, Math.round(startWidth + (pt.x - startX) * dir)));
            }
            onReleased: {
                rail.resizing = false;
                theme.writeSetting("sidebarWidth", String(Math.round(rail.expandedWidth)));
            }
            onCanceled: {
                rail.resizing = false;
            }
        }
    }

    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("Sidebar")

    // Right-click empty area of the sidebar to expand/collapse or customize
    MouseArea {
        anchors.fill: parent
        z: 0
        acceptedButtons: Qt.RightButton
        onClicked: function (mouse) {
            var p = mapToItem(window.contentItem, mouse.x, mouse.y);
            rail.sidebarMenuRequested(p.x, p.y);
        }
    }

    // Selection highlight that slides between places, Trash and Settings.
    Rectangle {
        id: selectionHighlight
        z: 1
        x: 12
        width: rail.expanded ? (rail.width - 24) : 44
        // Height follows the highlighted item.
        property real targetHeight: 44
        height: targetHeight
        radius: theme.scaledRadius(22)
        color: theme.primaryContainer
        visible: opacity > 0.01
        opacity: targetY >= 0 ? 1.0 : 0.0
        property real targetY: -100
        y: targetY

        Behavior on y {
            enabled: theme.animate && !placeList.moving && !placeList.flicking
            // OutBack NumberAnimation paces with the display refresh while keeping the overshoot bounce.
            NumberAnimation {
                duration: theme.durationNormal
                easing.type: Easing.OutBack
                easing.overshoot: 1.4
            }
        }
        Behavior on height {
            enabled: theme.animate && !placeList.moving && !placeList.flicking
            // Track height at display refresh without overflowing viewport clip during scroll.
            NumberAnimation {
                duration: theme.durationFast
                easing.type: Easing.OutCubic
            }
        }
        Behavior on width {
            enabled: theme.animate
            // Match the sidebar width transition so expand and collapse move together.
            NumberAnimation {
                duration: 160
                easing.type: Easing.OutCubic
            }
        }
        Behavior on opacity {
            enabled: theme.animate
            NumberAnimation {
                duration: 100
                easing.type: Easing.OutCubic
            }
        }
    }

    function updateHighlight() {
        if (!rail.activeId || rail.activeId.length === 0) {
            selectionHighlight.targetY = -100;
            selectionHighlight.targetHeight = 44;
            return;
        }
        if (rail.activeId === "settings") {
            var pt = settingsBtn.mapToItem(rail, 0, 0);
            selectionHighlight.targetY = pt.y;
            selectionHighlight.targetHeight = settingsBtn.height;
            return;
        }
        if (rail.activeId === "trash" && rail.showTrash) {
            var ptTrash = trashContainer.mapToItem(rail, 0, 0);
            selectionHighlight.targetY = ptTrash.y;
            selectionHighlight.targetHeight = trashContainer.height;
            return;
        }
        var filtered = placeList.model || [];
        for (var i = 0; i < filtered.length; ++i) {
            if (filtered[i].id === rail.activeId) {
                var it = placeList.itemAtIndex(i);
                if (it) {
                    // Measure the unscaled delegate and clamp to the viewport so pressed scaling or edge scroll keeps the highlight.
                    var p = it.mapToItem(rail, 0, 0);
                    var listTop = placeList.mapToItem(rail, 0, 0).y;
                    var listBottom = listTop + placeList.height;
                    var visibleTop = Math.max(p.y, listTop);
                    var visibleBottom = Math.min(p.y + it.height, listBottom);
                    if (visibleBottom <= visibleTop) {
                        selectionHighlight.targetY = -100;
                        selectionHighlight.targetHeight = 44;
                    } else {
                        selectionHighlight.targetY = visibleTop;
                        selectionHighlight.targetHeight = visibleBottom - visibleTop;
                    }
                    return;
                }
            }
        }
        selectionHighlight.targetY = -100;
        selectionHighlight.targetHeight = 44;
    }

    onActiveIdChanged: Qt.callLater(updateHighlight)
    onShowTrashChanged: Qt.callLater(updateHighlight)
    onExpandedChanged: {
        // Layout needs time to reflow after expand/collapse before mapToItem is accurate
        Qt.callLater(updateHighlight);
        expandSettleTimer.restart();
    }
    // Re-run on every frame of the width animation so the highlight keeps up.
    onWidthChanged: Qt.callLater(updateHighlight)

    // After the sidebar width animation settles, re-sync the highlight position.
    // The animation is 160 ms (OutCubic); firing at ~170 ms catches the final layout.
    Timer {
        id: expandSettleTimer
        interval: 170
        repeat: false
        onTriggered: rail.updateHighlight()
    }

    Connections {
        target: theme
        function onSidebarShowInternalDrivesChanged() {
            rail.rebuildEntries();
            Qt.callLater(rail.updateHighlight);
        }
        function onSidebarHiddenDrivesChanged() {
            rail.rebuildEntries();
            Qt.callLater(rail.updateHighlight);
        }
        function onSidebarCollapsedSectionsChanged() {
            rail.rebuildEntries();
            Qt.callLater(rail.updateHighlight);
        }
        function onSidebarCustomTabsChanged() {
            rail.rebuildEntries();
            Qt.callLater(rail.updateHighlight);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: 14
        anchors.bottomMargin: 14
        spacing: 8
        z: 2

        // Expand / collapse header button with animated icon + text
        Item {
            id: headerToggleItem
            Layout.fillWidth: true
            Layout.preferredHeight: 44
            height: 44

            readonly property bool isHovered: toggleMouse.containsMouse

            Rectangle {
                x: 12
                width: rail.expanded ? (parent.width - 24) : 44
                height: 44
                radius: theme.scaledRadius(22)
                color: headerToggleItem.isHovered ? theme.hoverOverlay : "transparent"
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationFast
                    }
                }
                Behavior on width {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: rail.expanded ? 16 : 12
                spacing: 8

                Item {
                    width: 44
                    height: 44

                    // Two marks that hand over to each other: no spinning, the
                    // sidebar glyph fades out while the Loaf mark fades in.
                    LoafIcon {
                        anchors.centerIn: parent
                        name: "sidebar-simple"
                        size: 20
                        color: theme.textMain
                        opacity: rail.expanded ? 0.0 : 1.0
                        scale: rail.expanded ? 0.65 : 1.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 170
                                easing.type: Easing.OutCubic
                            }
                        }
                        Behavior on scale {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springFast
                                damping: theme.springFastDamping
                            }
                        }
                    }

                    LoafIcon {
                        anchors.centerIn: parent
                        name: headerToggleItem.isHovered ? "sidebar" : "bread"
                        size: 20
                        color: theme.primary
                        opacity: rail.expanded ? 1.0 : 0.0
                        scale: rail.expanded ? (headerToggleItem.isHovered ? 1.10 : 1.0) : 0.65
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 170
                                easing.type: Easing.OutCubic
                            }
                        }
                        Behavior on scale {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springFast
                                damping: theme.springFastDamping
                            }
                        }
                    }
                }

                Text {
                    visible: opacity > 0.01
                    opacity: rail.expanded ? 1.0 : 0.0
                    scale: rail.expanded ? 1.0 : 0.7
                    transformOrigin: Item.Left
                    transform: Translate {
                        x: rail.expanded ? 0 : -10
                        Behavior on x {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springFast
                                damping: theme.springFastDamping
                            }
                        }
                    }
                    text: headerToggleItem.isHovered ? qsTr("Collapse") : "Loaf"
                    color: headerToggleItem.isHovered ? theme.primary : theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.bold: !headerToggleItem.isHovered
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: 180
                        }
                    }
                    Behavior on scale {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springFast
                            damping: theme.springFastDamping
                        }
                    }
                    Behavior on color {
                        enabled: theme.animate
                        ColorAnimation {
                            duration: theme.durationFast
                        }
                    }
                }
            }

            MouseArea {
                id: toggleMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function (mouse) {
                    if (mouse.button === Qt.RightButton) {
                        var p = mapToItem(window.contentItem, mouse.x, mouse.y);
                        rail.sidebarMenuRequested(p.x, p.y);
                    } else {
                        rail.expanded = !rail.expanded;
                    }
                }
            }
        }

        // No rule here: the first section's divider separates the header.

        ListView {
            id: placeList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            boundsBehavior: Flickable.StopAtBounds
            model: rail.entries
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
                width: 6
            }

            onContentYChanged: Qt.callLater(rail.updateHighlight)
            onCountChanged: Qt.callLater(rail.updateHighlight)
            Component.onCompleted: Qt.callLater(rail.updateHighlight)

            delegate: Item {
                id: entry
                width: placeList.width
                required property var modelData
                required property int index
                readonly property bool isSection: modelData.kind === "section"
                readonly property bool isDevice: modelData.kind === "device"
                readonly property bool isCustomPlace: modelData.kind === "custom_place"
                property alias button: entryButton
                height: isSection ? 18 : 44

                Item {
                    id: sectionHeader
                    visible: entry.isSection
                    anchors.fill: parent

                    readonly property bool isCollapsed: theme.isSectionCollapsed(entry.modelData.sectionKey)

                    // Section header: a subtle divider in both rail modes. The
                    // caret shows on hover, and stays while the section is
                    // collapsed so hidden content is still discoverable.
                    Item {
                        anchors.fill: parent

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            x: 20
                            width: parent.width - 40
                            height: 1
                            color: theme.separator
                            opacity: secMouse.containsMouse ? 0.6 : 0.3
                            Behavior on opacity {
                                enabled: theme.animate
                                NumberAnimation {
                                    duration: theme.durationFast
                                }
                            }
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: 18
                            height: 14
                            radius: 7
                            color: theme.surfaceContainer
                            opacity: (secMouse.containsMouse || sectionHeader.isCollapsed) ? 1 : 0
                            Behavior on opacity {
                                enabled: theme.animate
                                NumberAnimation {
                                    duration: theme.durationFast
                                }
                            }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: "caret-down"
                                size: 10
                                color: secMouse.containsMouse ? theme.primary : theme.outline
                                rotation: sectionHeader.isCollapsed ? -90 : 0
                                Behavior on rotation {
                                    enabled: theme.animate
                                    NumberAnimation {
                                        duration: 120
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }
                        }
                    }

                    DropArea {
                        anchors.fill: parent
                        enabled: entry.modelData.isCustom === true
                        keys: ["text/uri-list"]
                        onDropped: function (drop) {
                            var paths = window.urlsToPaths(drop.urls);
                            for (var i = 0; i < paths.length; ++i) {
                                theme.addCustomTabItem(entry.modelData.sectionKey, {
                                    path: paths[i]
                                });
                            }
                            drop.accept(Qt.LinkAction);
                        }
                    }

                    MouseArea {
                        id: secMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: theme.toggleSectionCollapsed(entry.modelData.sectionKey)
                        onEntered: if (entry.modelData.title && typeof tooltip !== "undefined")
                            tooltip.show(secMouse, entry.modelData.title + (sectionHeader.isCollapsed ? " (" + qsTr("collapsed") + ")" : ""))
                        onExited: if (typeof tooltip !== "undefined")
                            tooltip.hide(secMouse)
                    }
                }

                RailButton {
                    id: entryButton
                    visible: !entry.isSection
                    entryData: entry.modelData
                    anchors.bottom: parent.bottom
                    width: parent.width
                    iconName: entry.modelData.icon || "folder"
                    systemIcon: entry.modelData.system_icon || ""
                    label: theme.resolveRustMessage(entry.modelData.name)
                    showLabel: rail.expanded
                    selected: rail.activeId === entry.modelData.id
                    dimmed: entry.isDevice ? (entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && !entry.modelData.drive.is_mounted) : entry.modelData.missing === true || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected !== true)
                    dropPath: entry.isDevice ? (entry.modelData.drive.is_mounted ? entry.modelData.path : "") : ((entry.modelData.kind === "place" || entry.modelData.kind === "bookmark" || entry.isCustomPlace || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected === true)) ? entry.modelData.path : "")
                    accessibleName: label + (entry.isDevice && entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && !entry.modelData.drive.is_mounted ? " (" + qsTr("unmounted") + ")" : "")
                    onActiveFocusChanged: if (activeFocus)
                        placeList.positionViewAtIndex(entry.index, ListView.Contain)
                    onClicked: {
                        if (entry.isDevice)
                            rail.driveClicked(entry.modelData.drive, false);
                        else
                            rail.placeClicked(entry.modelData, false);
                    }
                    onMiddleClicked: {
                        if (entry.isDevice)
                            rail.driveClicked(entry.modelData.drive, true);
                        else
                            rail.placeClicked(entry.modelData, true);
                    }
                    onMenuRequested: function (x, y) {
                        if (entry.isDevice)
                            rail.driveMenuRequested(entry.modelData.drive, x, y);
                        else
                            rail.placeMenuRequested(entry.modelData, x, y);
                    }
                    onFilesDropped: function (paths, asCopy, d) {
                        if (dropPath.length > 0) {
                            if (dragManager.isRmb) {
                                var pt = mapToItem(window.contentItem, d.x, d.y);
                                window.showRmbDropMenu(pt.x, pt.y, paths, dropPath);
                            } else {
                                window.handleDrop(paths, dropPath, asCopy);
                            }
                        }
                    }
                }
            }

            // Drop a folder on the empty part of the rail to bookmark it.
            footer: Item {
                width: placeList.width
                height: 48
                DropArea {
                    anchors.fill: parent
                    keys: ["text/uri-list"]
                    onDropped: function (drop) {
                        var paths = window.urlsToPaths(drop.urls);
                        for (var i = 0; i < paths.length; ++i)
                            core.add_bookmark(paths[i]);
                        drop.accept(Qt.LinkAction);
                    }
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 8
                        radius: theme.radiusL
                        color: "transparent"
                        border.width: parent.containsDrag ? 2 : 0
                        border.color: theme.primary
                        Text {
                            visible: parent.parent.containsDrag && rail.expanded
                            anchors.centerIn: parent
                            text: qsTr("Add to sidebar")
                            color: theme.primary
                            font.pixelSize: theme.fs(11)
                        }
                    }
                }
            }
        }

        // Trash, pinned above Settings.
        Item {
            id: trashContainer
            Layout.fillWidth: true
            Layout.preferredHeight: rail.showTrash ? 44 : 0
            visible: Layout.preferredHeight > 0.01
            clip: true
            opacity: rail.showTrash ? 1.0 : 0.0

            Behavior on Layout.preferredHeight {
                enabled: theme.animate
                SpringAnimation {
                    spring: theme.springFast
                    damping: theme.springFastDamping
                }
            }
            Behavior on opacity {
                enabled: theme.animate
                NumberAnimation {
                    duration: 180
                    easing.type: Easing.OutCubic
                }
            }

            RailButton {
                id: trashButton
                anchors.fill: parent
                iconName: "trash"
                systemIcon: "user-trash-symbolic"
                label: qsTr("Trash")
                showLabel: rail.expanded
                selected: rail.activeId === "trash"
                accessibleName: qsTr("Trash")
                acceptsTrashDrop: true
                emptyTrashAction: true
                onClicked: rail.placeClicked(rail.trashPlace, false)
                onMiddleClicked: rail.placeClicked(rail.trashPlace, true)
                onEmptyTrashRequested: window.confirmEmptyTrash()
                onMenuRequested: function (x, y) {
                    rail.placeMenuRequested(rail.trashPlace, x, y);
                }
                onFilesDropped: function (paths, asCopy, d) {
                    if (dragManager.isRmb) {
                        var pt = mapToItem(window.contentItem, d.x, d.y);
                        window.showRmbDropMenu(pt.x, pt.y, paths, "trash");
                    } else {
                        core.trash_items(JSON.stringify(paths));
                    }
                }
            }
        }

        RailButton {
            id: settingsBtn
            visible: !rail.pickerMode
            Layout.fillWidth: true
            iconName: "gear"
            systemIcon: "preferences-system-symbolic"
            label: qsTr("Settings")
            showLabel: rail.expanded
            selected: rail.activeId === "settings"
            accessibleName: qsTr("Settings")
            onClicked: rail.settingsClicked()
        }
    }

    // One row of the rail (icon + optional label).
    component RailButton: Item {
        id: btn
        property string iconName: "folder"
        property string systemIcon: ""
        property string label: ""
        property bool showLabel: false
        property bool selected: false
        property bool dimmed: false
        property string dropPath: ""
        property bool acceptsTrashDrop: false
        // Trash tab only: while the pointer is over the row, the icon turns
        // into a broom button that empties the trash instead of opening it.
        // Only when expanded: collapsed, the icon is the whole row.
        property bool emptyTrashAction: false
        property string accessibleName: label
        property var entryData: null
        readonly property bool containsMouse: mouse.containsMouse
        readonly property bool showBroom: btn.emptyTrashAction && rail.expanded && mouse.containsMouse && typeof core !== "undefined" && core && !core.trash_empty
        readonly property bool overBroom: mouse.mouseX >= iconBox.x && mouse.mouseX <= iconBox.x + iconBox.width

        signal clicked
        signal middleClicked
        signal menuRequested(real x, real y)
        signal filesDropped(var paths, bool asCopy, var dropEvent)
        // Raised when the broom button is clicked while hovering the trash tab.
        signal emptyTrashRequested

        implicitHeight: 44
        height: 44
        scale: mouse.pressed ? 0.94 : (mouse.containsMouse ? 1.015 : 1.0)
        Behavior on scale {
            enabled: theme.animate
            SpringAnimation {
                spring: 7.0
                damping: 0.55
                epsilon: 0.001
            }
        }
        activeFocusOnTab: true
        onActiveFocusChanged: {
            if (activeFocus)
                rail.focusedButton = btn;
            else if (rail.focusedButton === btn)
                rail.focusedButton = null;
        }
        Keys.onReturnPressed: btn.clicked()
        Keys.onEnterPressed: btn.clicked()
        Keys.onSpacePressed: btn.clicked()
        Accessible.role: Accessible.Button
        Accessible.name: accessibleName
        Accessible.onPressAction: btn.clicked()

        readonly property bool dropHover: drop.containsDrag

        Rectangle {
            x: 12
            width: btn.showLabel ? btn.width - 24 : 44
            height: 44
            // Expressive: pill morphs toward a rounded square while pressed.
            radius: theme.scaledRadius(mouse.pressed ? 14 : 22)
            Behavior on radius {
                enabled: theme.animate
                SpringAnimation {
                    spring: theme.springFast
                    damping: theme.springFastDamping
                }
            }
            color: btn.dropHover ? theme.primaryContainer : (mouse.pressed ? theme.secondaryContainer : (mouse.containsMouse && !btn.selected ? theme.hoverOverlay : "transparent"))
            border.width: btn.dropHover || btn.activeFocus ? 2 : 0
            border.color: theme.primary
            Behavior on color {
                enabled: theme.animate
                ColorAnimation {
                    duration: theme.durationFast
                }
            }
            Behavior on width {
                enabled: theme.animate
                NumberAnimation {
                    duration: 160
                    easing.type: Easing.OutCubic
                }
            }
        }

        Item {
            id: iconBox
            x: 12
            width: 44
            height: 44
            opacity: btn.dimmed ? 0.45 : 1.0
            scale: mouse.pressed ? 0.88 : (mouse.containsMouse ? 1.08 : 1.0)
            Behavior on scale {
                enabled: theme.animate
                SpringAnimation {
                    spring: theme.springFast
                    damping: theme.springFastDamping
                }
            }

            // Trash empty-on-hover: the row's own icon becomes a button on
            // hover, wrapped in a rotating M3 cookie shape. Only the icon
            // empties the trash, the rest of the row keeps opening it.
            MaterialShape {
                anchors.centerIn: parent
                width: 38
                height: 38
                shape: btn.overBroom ? MaterialShape.Sunny : MaterialShape.Cookie6Sided
                animationDuration: theme.animate ? 350 : 0
                visible: btn.showBroom
                opacity: btn.showBroom ? 1.0 : 0.0
                rotation: btn.showBroom ? 135 : 0
                color: theme.backdropSurface(theme.surfaceContainer)
                Behavior on rotation {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
                Behavior on opacity {
                    enabled: theme.animate
                    NumberAnimation {
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }
            }

            LoafIcon {
                visible: (theme.iconSource === "phosphor" || btn.systemIcon.length === 0) && !btn.showBroom
                anchors.centerIn: parent
                name: btn.iconName
                size: 20
                color: btn.selected ? theme.primaryContainerFg : (mouse.containsMouse ? theme.textMain : theme.textMuted)
            }

            LoafIcon {
                visible: btn.showBroom
                anchors.centerIn: parent
                name: "broom"
                size: 18
                color: btn.overBroom ? theme.danger : theme.textMuted
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationFast
                    }
                }
            }
            Image {
                visible: theme.iconSource !== "phosphor" && btn.systemIcon.length > 0 && !btn.showBroom
                anchors.centerIn: parent
                source: visible ? window.systemIcon(btn.systemIcon) : ""
                width: 20
                height: 20
                sourceSize.width: 40
                sourceSize.height: 40
                fillMode: Image.PreserveAspectFit
            }
        }

        Text {
            anchors.left: iconBox.right
            anchors.leftMargin: 6
            anchors.right: parent.right
            anchors.rightMargin: btn.showLabel ? 52 : 16
            anchors.verticalCenter: parent.verticalCenter
            visible: opacity > 0.01
            opacity: btn.showLabel ? (btn.dimmed ? 0.5 : 1.0) : 0.0
            scale: btn.showLabel ? 1.0 : 0.4
            transformOrigin: Item.Left
            transform: Translate {
                x: btn.showLabel ? 0 : -14
                Behavior on x {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
            }
            Behavior on opacity {
                enabled: theme.animate
                NumberAnimation {
                    duration: 160
                }
            }
            Behavior on scale {
                enabled: theme.animate
                SpringAnimation {
                    spring: theme.springFast
                    damping: theme.springFastDamping
                }
            }
            text: btn.label
            color: btn.selected ? theme.primaryContainerFg : (mouse.containsMouse ? theme.textMain : theme.textMuted)
            font.pixelSize: theme.fs(13)
            font.bold: btn.selected
            font.weight: theme.fw(btn.selected)
            font.family: theme.fontFamily
            elide: Text.ElideRight
        }

        DropArea {
            id: drop
            anchors.fill: parent
            enabled: btn.dropPath.length > 0 || btn.acceptsTrashDrop
            keys: ["text/uri-list"]
            onDropped: function (d) {
                var paths = window.urlsToPaths(d.urls);
                if (paths.length === 0)
                    return;
                var asCopy = (d.source === dragProxy) ? dragManager.asCopy : (d.proposedAction === Qt.CopyAction);
                d.accept(asCopy ? Qt.CopyAction : Qt.MoveAction);
                btn.filesDropped(paths, asCopy, d);
            }
        }

        MouseArea {
            id: mouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
            onEntered: {
                if (btn.showLabel)
                    return;
                var label = (btn.showBroom && btn.overBroom) ? qsTr("Empty Trash") : btn.label;
                if (label.length > 0)
                    tooltip.show(btn, label);
            }
            onExited: tooltip.hide(btn)
            onPositionChanged: {
                if (!btn.showBroom)
                    return;
                var label = btn.overBroom ? qsTr("Empty Trash") : btn.label;
                if (tooltip.target === btn && tooltip.tipText !== label)
                    tooltip.show(btn, label);
            }
            onClicked: function (m) {
                if (m.button === Qt.RightButton) {
                    var p = mapToItem(window.contentItem, m.x, m.y);
                    btn.menuRequested(p.x, p.y);
                } else if (m.button === Qt.MiddleButton) {
                    btn.middleClicked();
                } else if (btn.showBroom && m.x >= iconBox.x && m.x <= iconBox.x + iconBox.width) {
                    btn.emptyTrashRequested();
                } else {
                    btn.clicked();
                }
            }
        }
    }
}
