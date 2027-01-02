import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Navigation rail: This PC, Recent, Starred, the user's (localized) folders,
// GTK bookmarks and Trash, from core.places_json. Scrolls when the window is
// short, accepts drops, and every entry has a context menu.
Rectangle {
    id: rail

    property bool expanded: false
    // Portal picker: Settings, This PC, Recent, Starred and Trash have no
    // meaning there and are hidden.
    property bool pickerMode: false
    // Id of the highlighted entry ("pc", "settings", "home", "bookmark:/x", ...).
    property string activeId: ""
    property var focusedButton: null
    readonly property bool keyboardHasFocus: focusedButton !== null && focusedButton.activeFocus

    signal placeClicked(var place, bool newTab)
    signal driveClicked(var drive, bool newTab)
    signal settingsClicked()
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

    function isDevice(d) {
        return d.provider === "mtp" || d.provider === "kdeconnect" || d.provider === "nectarlink";
    }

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

        var driveEntries = drives.filter(function(d) {
            if (rail.pickerMode && rail.isDevice(d))
                return false;
            if (!theme.sidebarShowInternalDrives && !d.is_external && d.provider !== "mtp")
                return false;
            var driveId = (d && (d.device || d.name)) || "";
            return !theme.isDriveHiddenInSidebar(driveId);
        }).map(function(d) {
            var device = rail.isDevice(d);
            return {
                id: "device:" + d.device,
                kind: "device",
                name: d.name,
                icon: d.icon || (device ? "device-mobile" : (d.is_external ? "usb" : "hard-drive")),
                system_icon: device ? "phone-symbolic" : (d.is_external ? "drive-removable-media" : "drive-harddisk"),
                path: d.mount_point,
                drive: d
            };
        });
        var availableDrives = driveEntries.filter(function(e) { return !rail.isDevice(e.drive); });

        // Phones and other devices have a page like This PC, so they sit
        // right below it.
        var pcIndex = standardPlaces.findIndex(function(p) { return p.kind === "pc"; });
        var devices = driveEntries.filter(function(e) { return rail.isDevice(e.drive); });
        if (devices.length > 0)
            devices.push({ id: "divider:devices", kind: "section", sectionKey: "", name: "", plain: true });
        standardPlaces.splice.apply(standardPlaces, [pcIndex + 1, 0].concat(devices));

        // Rows of a collapsed section stay in the model and fold to nothing,
        // so opening and closing can animate. `owner` says which section.
        function owned(rows, key) {
            return rows.map(function(row) { return Object.assign({}, row, { owner: key }); });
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
        list = list.concat(owned(standardPlaces, "places"));

        // Custom sections
        if (!rail.pickerMode && theme.sidebarCustomTabs && theme.sidebarCustomTabs.length > 0) {
            for (var c = 0; c < theme.sidebarCustomTabs.length; ++c) {
                var tab = theme.sidebarCustomTabs[c];
                if (!tab) continue;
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
                var tabItems = tab.items || [];
                for (var ti = 0; ti < tabItems.length; ++ti) {
                    var itm = tabItems[ti];
                    list.push({
                        id: "custom_item:" + tab.id + ":" + itm.id,
                        kind: "custom_place",
                        owner: tab.id,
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

        // Drives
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
            list = list.concat(owned(availableDrives, "drives"));
        }

        var filteredNetwork = networkPlaces.filter(function(np) {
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
            list = list.concat(owned(filteredNetwork, "network"));
        }

        // Drop section dividers with nothing under them (an open section
        // with no items); collapsed sections keep theirs so they can reopen.
        var newEntries = list.filter(function(e, i) {
            if (e.kind !== "section" || theme.isSectionCollapsed(e.sectionKey)) return true;
            var next = list[i + 1];
            return !!next && next.kind !== "section";
        });
        var fp = newEntries.map(function(e) {
            return (e.id || "") + "|" + (e.name || "") + "|" + (e.icon || "") + "|" + (e.path || "") + "|" + (e.drive ? (e.drive.is_mounted ? "1" : "0") : "") + "|" + (e.missing || false) + "|" + (e.connected || false) + "|" + (e.icon_color || "") + "|" + (e.icon_weight || "") + "|" + (e.system_icon || "");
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
            Qt.callLater(function() {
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

    // Picker mode has no section headers, so nothing there can be collapsed.
    function isFolded(row) {
        return !rail.pickerMode && !!row.owner && theme.isSectionCollapsed(row.owner);
    }

    // While sections fold, the highlight follows its row frame by frame
    // instead of chasing it with its own animation.
    property bool folding: false
    Timer {
        id: foldSettle
        interval: theme.durationNormal + 50
        onTriggered: {
            rail.folding = false;
            rail.updateHighlight();
        }
    }

    onPlacesChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    onDrivesChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    onPickerModeChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    Component.onCompleted: rebuildEntries()

    readonly property var trashPlace: {
        for (var i = 0; i < places.length; ++i) {
            if (places[i].id === "trash") return places[i];
        }
        return { id: "trash", kind: "trash", name: qsTr("Trash"), path: "trash:///", icon: "trash", system_icon: "user-trash-symbolic" };
    }

    readonly property bool showTrash: !pickerMode
        && (!theme.hideTrashWhenEmpty || (typeof core !== "undefined" && core && !core.trash_empty) || (typeof dragManager !== "undefined" && dragManager && dragManager.active))

    radius: theme.radiusXl
    color: "transparent"
    clip: true
    implicitWidth: expanded ? 200 : 68
    // Places are 56 tall with a label beside the icon, 44 in the icon-only rail.
    readonly property real itemHeight: 44
    Behavior on implicitWidth { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("Sidebar")

    // Right-click empty area of the sidebar to expand/collapse or customize
    MouseArea {
        anchors.fill: parent
        z: 0
        acceptedButtons: Qt.RightButton
        onClicked: function(mouse) {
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
        property real targetHeight: rail.itemHeight
        height: targetHeight
        radius: theme.scaledRadius(height / 2)
        color: theme.secondaryContainer
        visible: opacity > 0.01
        opacity: targetY >= 0 ? 1.0 : 0.0
        property real targetY: -100
        y: targetY

        Behavior on y {
            enabled: theme.animate && !placeList.moving && !placeList.flicking && !rail.folding
            // OutBack NumberAnimation paces with the display refresh while keeping the overshoot bounce.
            NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
        }
        Behavior on height {
            enabled: theme.animate && !placeList.moving && !placeList.flicking && !rail.folding
            // Track height at display refresh without overflowing viewport clip during scroll.
            NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
        }
        Behavior on width {
            enabled: theme.animate
            // Match the sidebar width transition so expand and collapse move together.
            NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
        }
        Behavior on opacity {
            enabled: theme.animate
            NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
    }

    property bool pendingScrollToActive: false

    function activeEntryIndex() {
        var filtered = placeList.model || [];
        for (var i = 0; i < filtered.length; ++i) {
            if (filtered[i].id === rail.activeId)
                return i;
        }
        return -1;
    }

    function isRowFullyVisible(rowIndex) {
        if (rowIndex < 0 || placeList.height <= 0)
            return false;
        var it = placeList.itemAtIndex(rowIndex);
        if (!it || it.height <= 0)
            return false;
        var rowHeight = Math.min(44, it.height);
        var p = it.mapToItem(placeList, 0, it.height - rowHeight);
        return p.y >= 0 && (p.y + rowHeight) <= placeList.height;
    }

    function ensureActiveVisible() {
        if (!pendingScrollToActive)
            return;
        if (!rail.activeId || rail.activeId === "settings" || rail.activeId === "trash") {
            pendingScrollToActive = false;
            return;
        }
        var idx = activeEntryIndex();
        if (idx < 0 || placeList.height <= 0)
            return;
        var filtered = placeList.model || [];
        if (rail.isFolded(filtered[idx])) {
            pendingScrollToActive = false;
            return;
        }
        if (!isRowFullyVisible(idx)) {
            placeList.cancelFlick();
            placeList.positionViewAtIndex(idx, ListView.Contain);
            placeList.forceLayout();
        }
        if (isRowFullyVisible(idx))
            pendingScrollToActive = false;
    }

    function syncActivePosition() {
        ensureActiveVisible();
        updateHighlight();
    }

    function updateHighlight() {
        if (!rail.activeId || rail.activeId.length === 0) {
            selectionHighlight.targetY = -100;
            selectionHighlight.targetHeight = rail.itemHeight;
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
                if (rail.isFolded(filtered[i]))
                    break;
                var it = placeList.itemAtIndex(i);
                if (it) {
                    // Measure the unscaled delegate and clamp to the viewport so pressed scaling or edge scroll keeps the highlight.
                    // The row's gap sits above the button.
                    var rowHeight = Math.min(rail.itemHeight, it.height);
                    var p = it.mapToItem(rail, 0, it.height - rowHeight);
                    var listTop = placeList.mapToItem(rail, 0, 0).y;
                    var listBottom = listTop + placeList.height;
                    var visibleTop = Math.max(p.y, listTop);
                    var visibleBottom = Math.min(p.y + rowHeight, listBottom);
                    if (visibleBottom <= visibleTop) {
                        selectionHighlight.targetY = -100;
                        selectionHighlight.targetHeight = rail.itemHeight;
                    } else {
                        selectionHighlight.targetY = visibleTop;
                        selectionHighlight.targetHeight = visibleBottom - visibleTop;
                    }
                    return;
                }
            }
        }
        selectionHighlight.targetY = -100;
        selectionHighlight.targetHeight = rail.itemHeight;
    }

    onActiveIdChanged: {
        pendingScrollToActive = true;
        Qt.callLater(syncActivePosition);
    }
    onShowTrashChanged: Qt.callLater(updateHighlight)
    onHeightChanged: Qt.callLater(syncActivePosition)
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
        function onSidebarShowInternalDrivesChanged() { rail.rebuildEntries(); Qt.callLater(rail.updateHighlight); }
        function onSidebarHiddenDrivesChanged() { rail.rebuildEntries(); Qt.callLater(rail.updateHighlight); }
        function onSidebarCollapsedSectionsChanged() {
            if (theme.animate) {
                rail.folding = true;
                foldSettle.restart();
            }
            rail.rebuildEntries();
            Qt.callLater(rail.updateHighlight);
        }
        function onSidebarCustomTabsChanged() { rail.rebuildEntries(); Qt.callLater(rail.updateHighlight); }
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
            readonly property string actionLabel: rail.expanded ? qsTr("Collapse sidebar") : qsTr("Expand sidebar")
            Accessible.role: Accessible.Button
            Accessible.name: actionLabel
            Accessible.onPressAction: rail.expanded = !rail.expanded

            Rectangle {
                x: 12
                width: rail.expanded ? (parent.width - 24) : 44
                height: 44
                radius: theme.scaledRadius(22)
                color: headerToggleItem.isHovered ? theme.hoverOverlay : "transparent"
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: rail.expanded ? 16 : 12
                spacing: 8

                Item {
                    width: 44
                    height: 44

                    // Three marks hand over to each other: the sidebar glyph
                    // while narrow, the Loaf mark while wide, and the panel
                    // glyph while the wide header is hovered.
                    HeaderMark {
                        name: "sidebar-simple"
                        color: theme.textMain
                        shown: !rail.expanded
                    }
                    HeaderMark {
                        name: "bread"
                        color: theme.primary
                        shown: rail.expanded && !headerToggleItem.isHovered
                        hiddenTurn: -60
                    }
                    HeaderMark {
                        name: "sidebar"
                        color: theme.primary
                        shown: rail.expanded && headerToggleItem.isHovered
                        hiddenTurn: 60
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    opacity: rail.expanded ? 1.0 : 0.0
                    visible: opacity > 0.01
                    scale: rail.expanded ? 1.0 : 0.7
                    transformOrigin: Item.Left
                    transform: Translate {
                        x: rail.expanded ? 0 : -10
                        Behavior on x { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    }
                    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    clip: true

                    // The name rolls up and away as the action rolls in.
                    HeaderWord {
                        text: "Loaf"
                        color: theme.textMain
                        font.bold: true
                        shown: !headerToggleItem.isHovered
                        hiddenOffset: -22
                    }
                    HeaderWord {
                        text: qsTr("Collapse")
                        color: theme.primary
                        shown: headerToggleItem.isHovered
                        hiddenOffset: 22
                    }
                }
            }

            MouseArea {
                id: toggleMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onEntered: if (typeof tooltip !== "undefined")
                    tooltip.show(headerToggleItem, headerToggleItem.actionLabel)
                onExited: if (typeof tooltip !== "undefined") tooltip.hide(headerToggleItem)
                onClicked: function(mouse) {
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
            // The rows carry their own gap above them.
            Layout.topMargin: -4
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: rail.entries
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 6 }

            onContentYChanged: Qt.callLater(rail.updateHighlight)
            onContentHeightChanged: Qt.callLater(rail.syncActivePosition)
            onCountChanged: Qt.callLater(rail.syncActivePosition)
            Component.onCompleted: {
                rail.pendingScrollToActive = true;
                Qt.callLater(rail.syncActivePosition);
            }

            // Every row has to exist for the highlight and for folding.
            cacheBuffer: 4000

            delegate: Item {
                id: entry
                width: placeList.width
                required property var modelData
                required property int index
                readonly property bool isSection: modelData.kind === "section"
                readonly property bool isDevice: modelData.kind === "device"
                readonly property bool isCustomPlace: modelData.kind === "custom_place"
                readonly property bool folded: rail.isFolded(modelData)
                property alias button: entryButton

                // 0 folded away, 1 open. The height includes the gap above the
                // row, so a folded one leaves no space behind.
                property real openness: folded ? 0 : 1
                Behavior on openness { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                height: (isSection ? 22 : rail.itemHeight + 4) * openness
                // Gone by half height, so no slivers of rows linger.
                opacity: Math.max(0, openness * 2 - 1)
                visible: openness > 0.001
                // Only while moving, so a hovered row can still grow.
                clip: openness < 0.999
                enabled: !folded

                Item {
                    id: sectionHeader
                    visible: entry.isSection
                    anchors.fill: parent
                    anchors.topMargin: 4

                    // Only a line: nothing to collapse.
                    readonly property bool plain: entry.modelData.plain === true
                    readonly property bool isCollapsed: !plain && theme.isSectionCollapsed(entry.modelData.sectionKey)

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
                            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: 18
                            height: 14
                            radius: 7
                            color: theme.surfaceContainer
                            opacity: (secMouse.containsMouse || sectionHeader.isCollapsed) ? 1 : 0
                            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: "caret-down"
                                size: 10
                                color: secMouse.containsMouse ? theme.primary : theme.outline
                                rotation: sectionHeader.isCollapsed ? -90 : 0
                                Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                            }
                        }
                    }

                    DropArea {
                        anchors.fill: parent
                        enabled: entry.modelData.isCustom === true
                        keys: ["text/uri-list"]
                        onDropped: function(drop) {
                            var paths = window.urlsToPaths(drop.urls);
                            for (var i = 0; i < paths.length; ++i) {
                                theme.addCustomTabItem(entry.modelData.sectionKey, { path: paths[i] });
                            }
                            drop.accept(Qt.LinkAction);
                        }
                    }

                    MouseArea {
                        id: secMouse
                        anchors.fill: parent
                        enabled: !sectionHeader.plain
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        readonly property string sectionLabel: entry.modelData.title ? entry.modelData.title + (sectionHeader.isCollapsed ? " (" + qsTr("collapsed") + ")" : "") : ""
                        Accessible.role: Accessible.Button
                        Accessible.name: sectionLabel
                        Accessible.onPressAction: theme.toggleSectionCollapsed(entry.modelData.sectionKey)
                        onClicked: theme.toggleSectionCollapsed(entry.modelData.sectionKey)
                        onEntered: if (entry.modelData.title && typeof tooltip !== "undefined")
                            tooltip.show(secMouse, secMouse.sectionLabel)
                        onExited: if (typeof tooltip !== "undefined") tooltip.hide(secMouse)
                    }

                }

                RailButton {
                    id: entryButton
                    visible: !entry.isSection
                    entryData: entry.modelData
                    anchors.bottom: parent.bottom
                    width: parent.width
                    iconName: entry.modelData.icon || "folder"
                    iconTint: entry.modelData.icon_color || ""
                    iconWeight: entry.modelData.icon_weight || ""
                    systemIcon: entry.modelData.system_icon || ""
                    label: theme.resolveRustMessage(entry.modelData.name)
                    showLabel: rail.expanded
                    selected: rail.activeId === entry.modelData.id
                    dimmed: entry.isDevice ? (entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && entry.modelData.drive.provider !== "nectarlink" && !entry.modelData.drive.is_mounted)
                        : entry.modelData.missing === true || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected !== true)
                    dropPath: entry.isDevice ? (entry.modelData.drive.is_mounted ? entry.modelData.path : "")
                        : ((entry.modelData.kind === "place" || entry.modelData.kind === "bookmark" || entry.isCustomPlace || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected === true)) ? entry.modelData.path : "")
                    accessibleName: label + (entry.isDevice && entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && entry.modelData.drive.provider !== "nectarlink" && !entry.modelData.drive.is_mounted ? " (" + qsTr("unmounted") + ")" : "")
                    onActiveFocusChanged: if (activeFocus) placeList.positionViewAtIndex(entry.index, ListView.Contain)
                    onClicked: {
                        if (entry.isDevice) rail.driveClicked(entry.modelData.drive, false);
                        else rail.placeClicked(entry.modelData, false);
                    }
                    onMiddleClicked: {
                        if (entry.isDevice) rail.driveClicked(entry.modelData.drive, true);
                        else rail.placeClicked(entry.modelData, true);
                    }
                    onMenuRequested: function(x, y) {
                        if (entry.isDevice) rail.driveMenuRequested(entry.modelData.drive, x, y);
                        else rail.placeMenuRequested(entry.modelData, x, y);
                    }
                    onFilesDropped: function(paths, asCopy, d) {
                        if (entry.isDevice && entry.modelData.drive.routes && entry.modelData.drive.routes.length > 0) {
                            core.share_to_device("auto", String(entry.modelData.drive.device), JSON.stringify(paths));
                            return;
                        }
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
                    onDropped: function(drop) {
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
            Layout.preferredHeight: rail.showTrash ? rail.itemHeight : 0
            visible: Layout.preferredHeight > 0.01
            clip: true
            opacity: rail.showTrash ? 1.0 : 0.0

            Behavior on Layout.preferredHeight { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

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
                onEmptyTrashConfirmed: core.empty_trash()
                onMenuRequested: function(x, y) { rail.placeMenuRequested(rail.trashPlace, x, y); }
                onFilesDropped: function(paths, asCopy, d) {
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
        // Empty keeps the row's own color.
        property string iconTint: ""
        property string iconWeight: ""
        // Trash only: a button at the row's end that empties it, in two steps.
        // Only when expanded: collapsed, the icon is the whole row.
        property bool emptyTrashAction: false
        property string accessibleName: label
        property var entryData: null
        readonly property bool containsMouse: mouse.containsMouse
        readonly property bool canEmpty: btn.emptyTrashAction && rail.expanded
            && typeof core !== "undefined" && core && !core.trash_empty
        // The icon turns into the broom while the pointer is over the row.
        readonly property bool showBroom: btn.canEmpty && (mouse.containsMouse || btn.armed || btn.activeFocus && nativeBridge.keyboardNav)
        readonly property bool overBroom: mouse.containsMouse && mouse.mouseX >= iconBox.x && mouse.mouseX <= iconBox.x + iconBox.width
        readonly property string broomTip: btn.armed ? qsTr("Press again to delete everything for good") : qsTr("Empty Trash")
        // The first press arms the button, the second one empties.
        property bool armed: false
        onCanEmptyChanged: btn.armed = false
        Timer {
            interval: 4000
            running: btn.armed
            onTriggered: btn.armed = false
        }
        function pressEmpty() {
            if (btn.armed) {
                btn.armed = false;
                btn.emptyTrashConfirmed();
            } else {
                btn.armed = true;
            }
        }

        signal clicked()
        signal middleClicked()
        signal menuRequested(real x, real y)
        signal filesDropped(var paths, bool asCopy, var dropEvent)
        signal emptyTrashConfirmed()

        implicitHeight: rail.itemHeight
        height: rail.itemHeight
        scale: mouse.pressed ? 0.94 : (mouse.containsMouse ? 1.015 : 1.0)
        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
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
        Keys.onDeletePressed: if (btn.canEmpty) btn.pressEmpty()
        Keys.onEscapePressed: function(event) {
            event.accepted = btn.armed;
            btn.armed = false;
        }
        Accessible.role: Accessible.Button
        Accessible.name: btn.armed ? qsTr("Confirm emptying the trash") : accessibleName
        Accessible.onPressAction: btn.clicked()

        readonly property bool dropHover: drop.containsDrag

        Rectangle {
            x: 12
            width: btn.showLabel ? btn.width - 24 : 44
            height: btn.height
            // Expressive: pill morphs toward a rounded square while pressed.
            radius: theme.scaledRadius(mouse.pressed ? 14 : height / 2)
            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            color: btn.dropHover ? theme.secondaryContainer
                : (btn.selected ? "transparent"
                : (mouse.containsMouse ? theme.hoverOverlay : "transparent"))
            border.width: btn.dropHover || (nativeBridge.keyboardNav && btn.activeFocus) ? 2 : 0
            border.color: theme.primary
            // The travelling highlight takes over a selected row, so its own fill drops at once.
            Behavior on color { enabled: theme.animate && !btn.selected; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
        }

        Item {
            id: iconBox
            x: 12
            width: 44
            height: btn.height
            opacity: btn.dimmed ? 0.38 : 1.0
            scale: mouse.pressed ? 0.88 : (mouse.containsMouse ? 1.08 : 1.0)
            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

            MaterialShape {
                anchors.centerIn: parent
                width: 38
                height: 38
                shape: btn.overBroom || btn.armed ? MaterialShape.Sunny : MaterialShape.Cookie6Sided
                animationDuration: theme.animate ? 350 : 0
                visible: opacity > 0
                opacity: btn.showBroom ? 1.0 : 0.0
                rotation: btn.showBroom ? 135 : 0
                color: btn.armed ? theme.danger : theme.backdropSurface(theme.surfaceContainer)
                Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            LoafIcon {
                visible: btn.showBroom
                anchors.centerIn: parent
                name: "broom"
                size: 18
                color: btn.armed ? theme.onColor(theme.danger) : btn.overBroom ? theme.danger : theme.textMuted
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            LoafIcon {
                visible: !btn.showBroom
                anchors.centerIn: parent
                name: btn.iconName
                systemName: btn.systemIcon
                weight: btn.iconWeight
                size: 20
                color: btn.iconTint.length > 0 ? btn.iconTint
                    : btn.selected ? theme.secondaryContainerFg : (mouse.containsMouse ? theme.textMain : theme.textMuted)
            }
        }

        Text {
            anchors.left: iconBox.right
            anchors.leftMargin: 6
            anchors.right: parent.right
            anchors.rightMargin: !btn.showLabel ? 16 : 24
            anchors.verticalCenter: parent.verticalCenter
            visible: opacity > 0.01
            opacity: btn.showLabel ? (btn.dimmed ? 0.38 : 1.0) : 0.0
            scale: btn.showLabel ? 1.0 : 0.4
            transformOrigin: Item.Left
            transform: Translate {
                x: btn.showLabel ? 0 : -14
                Behavior on x { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            }
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
            text: btn.armed ? qsTr("Empty?") : btn.label
            color: btn.armed ? theme.danger : btn.selected ? theme.secondaryContainerFg : (mouse.containsMouse ? theme.textMain : theme.textMuted)
            font.pixelSize: theme.fs(13)
            font.bold: btn.selected
            font.weight: theme.fw(btn.selected)
            font.family: theme.fontFamily
            elide: Text.ElideRight
        }

        DropArea {
            id: drop
            anchors.fill: parent
            enabled: btn.dropPath.length > 0 || btn.acceptsTrashDrop || (btn.entryData && btn.entryData.kind === "device" && (btn.entryData.drive.provider === "nectarlink" || btn.entryData.drive.provider === "kdeconnect"))
            keys: ["text/uri-list"]
            onDropped: function(d) {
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
                if (!btn.showLabel && btn.label.length > 0)
                    tooltip.show(btn, btn.label);
            }
            onExited: tooltip.hide(btn)
            onPositionChanged: {
                if (!btn.canEmpty)
                    return;
                if (btn.overBroom)
                    tooltip.show(btn, btn.broomTip);
                else
                    tooltip.hide(btn);
            }
            onClicked: function(m) {
                if (m.button === Qt.RightButton) {
                    var p = mapToItem(window.contentItem, m.x, m.y);
                    btn.menuRequested(p.x, p.y);
                } else if (m.button === Qt.MiddleButton) {
                    btn.middleClicked();
                } else if (btn.canEmpty && m.x >= iconBox.x && m.x <= iconBox.x + iconBox.width) {
                    btn.pressEmpty();
                    tooltip.show(btn, btn.broomTip);
                } else {
                    btn.clicked();
                }
            }
        }
    }

    // The header's stacked icons and words, cross-fading into each other.
    component HeaderMark: LoafIcon {
        property bool shown: false
        property real hiddenTurn: 0
        anchors.centerIn: parent
        size: 20
        opacity: shown ? 1 : 0
        scale: shown ? 1 : 0.6
        rotation: shown ? 0 : hiddenTurn
        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
    }

    component HeaderWord: Text {
        property bool shown: false
        property real hiddenOffset: 0
        width: parent.width
        y: (parent.height - height) / 2 + (shown ? 0 : hiddenOffset)
        opacity: shown ? 1 : 0
        font.pixelSize: theme.fs(14)
        elide: Text.ElideRight
        Behavior on y { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    }
}
