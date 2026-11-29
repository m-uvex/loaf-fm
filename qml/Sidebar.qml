import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf
import "components"

// Navigation rail: This PC, Recent, Starred, the user's (localized) folders,
// GTK bookmarks and Trash, from core.places_json. Scrolls when the window is
// short, accepts drops, and every entry has a context menu.
Rectangle {
    id: rail

    property bool expanded: false
    // Portal picker: Settings, This PC, Recent, Starred and Trash have no
    // meaning there and are hidden.
    property bool pickerMode: false
    // Which pane fills the rail: "places", "tree" or "info".
    property string paneMode: "places"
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

    function rebuildEntries() {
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

        var availableDrives = drives.filter(function(d) {
            if (rail.pickerMode && (d.provider === "mtp" || d.provider === "kdeconnect"))
                return false;
            return true;
        }).map(function(d) {
            var iconName = d.icon || (d.provider === "mtp" || d.provider === "kdeconnect" ? "device-mobile" : (d.is_external ? "usb" : "hard-drive"));
            var sysIcon = d.provider === "mtp" ? "phone-symbolic"
                : (d.provider === "kdeconnect" ? "phone-symbolic" : (d.is_external ? "drive-removable-media" : "drive-harddisk"));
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

        var newEntries = standardPlaces.concat(availableDrives).concat(networkPlaces);
        var fp = newEntries.map(function(e) {
            return (e.id || "") + "|" + (e.name || "") + "|" + (e.path || "") + "|" + (e.drive ? (e.drive.is_mounted ? "1" : "0") : "") + "|" + (e.missing || false) + "|" + (e.connected || false);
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

    onPlacesChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    onDrivesChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    onPickerModeChanged: { rebuildEntries(); Qt.callLater(updateHighlight); }
    Component.onCompleted: {
        rebuildEntries();
        var saved = core.get_setting("sidebarPane");
        if (saved === "tree" || saved === "info")
            rail.paneMode = saved;
    }

    function selectPane(mode) {
        rail.paneMode = mode;
        core.set_setting("sidebarPane", mode);
        Qt.callLater(rail.updateHighlight);
    }

    readonly property var trashPlace: {
        for (var i = 0; i < places.length; ++i) {
            if (places[i].id === "trash") return places[i];
        }
        return { id: "trash", kind: "trash", name: qsTr("Trash"), path: "trash:///", icon: "trash", system_icon: "user-trash-symbolic" };
    }

    readonly property bool showTrash: !pickerMode
        && (!theme.hideTrashWhenEmpty || (typeof core !== "undefined" && core && !core.trash_empty) || (typeof dragManager !== "undefined" && dragManager && dragManager.active))

    radius: theme.radiusXl
    color: theme.backdropSurface(theme.surfaceContainer)
    border.width: 1
    border.color: theme.outlineAlpha(theme.outlineVariant)
    clip: true
    implicitWidth: expanded ? 200 : 68
    Behavior on implicitWidth { enabled: theme.animate; NumberAnimation { duration: 230; easing.type: Easing.OutCubic } }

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

    // Traveling selection highlight that smoothly glides between places, trash, and settings
    Rectangle {
        id: selectionHighlight
        z: 1
        x: 12
        width: rail.expanded ? (rail.width - 24) : 44
        height: 44
        radius: theme.radiusFull
        color: theme.primaryContainer
        visible: opacity > 0.01
        opacity: targetY >= 0 ? 1.0 : 0.0
        property real targetY: -100
        y: targetY

        Behavior on y {
            enabled: theme.animate && !placeList.moving && !placeList.flicking
            SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping }
        }
        Behavior on width {
            enabled: theme.animate
            SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping }
        }
        Behavior on opacity {
            enabled: theme.animate
            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
        }
    }

    function updateHighlight() {
        if (!rail.activeId || rail.activeId.length === 0) {
            selectionHighlight.targetY = -100;
            return;
        }
        if (rail.activeId === "settings") {
            var pt = settingsBtn.mapToItem(rail, 0, 0);
            selectionHighlight.targetY = pt.y;
            return;
        }
        if (rail.activeId === "trash" && rail.showTrash) {
            var ptTrash = trashContainer.mapToItem(rail, 0, 0);
            selectionHighlight.targetY = ptTrash.y;
            return;
        }
        var filtered = placeList.model || [];
        for (var i = 0; i < filtered.length; ++i) {
            if (filtered[i].id === rail.activeId) {
                var it = placeList.itemAtIndex(i);
                if (it) {
                    var btnItem = it.button ? it.button : it;
                    var p = btnItem.mapToItem(rail, 0, 0);
                    var listTop = placeList.mapToItem(rail, 0, 0).y;
                    var listBottom = listTop + placeList.height;
                    if (p.y < listTop || p.y + it.height > listBottom) {
                        selectionHighlight.targetY = -100;
                    } else {
                        selectionHighlight.targetY = p.y;
                    }
                    return;
                }
            }
        }
        selectionHighlight.targetY = -100;
    }

    onActiveIdChanged: Qt.callLater(updateHighlight)
    onShowTrashChanged: Qt.callLater(updateHighlight)
    onExpandedChanged: Qt.callLater(updateHighlight)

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
                radius: theme.radiusFull
                color: headerToggleItem.isHovered ? theme.hoverOverlay : "transparent"
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                Behavior on width { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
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
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
                        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    }

                    LoafIcon {
                        anchors.centerIn: parent
                        name: headerToggleItem.isHovered ? "sidebar" : "bread"
                        size: 20
                        color: theme.primary
                        opacity: rail.expanded ? 1.0 : 0.0
                        scale: rail.expanded ? (headerToggleItem.isHovered ? 1.10 : 1.0) : 0.65
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
                        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    }
                }

                Text {
                    visible: opacity > 0.01
                    opacity: rail.expanded ? 1.0 : 0.0
                    scale: rail.expanded ? 1.0 : 0.7
                    transformOrigin: Item.Left
                    transform: Translate {
                        x: rail.expanded ? 0 : -10
                        Behavior on x { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    }
                    text: headerToggleItem.isHovered ? qsTr("Collapse") : "Loaf"
                    color: headerToggleItem.isHovered ? theme.primary : theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.bold: !headerToggleItem.isHovered
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180 } }
                    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                }
            }

            MouseArea {
                id: toggleMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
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

        // Divider between header and the pane switcher
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            Layout.leftMargin: 12
            Layout.rightMargin: 12
            color: theme.outlineAlpha(theme.separator)
            opacity: 0.45
        }

        // Pane switcher: Places / folder tree / information. Icon-only so it
        // fits the collapsed rail; labels remain for accessibility.
        LoafSegmented {
            Layout.fillWidth: true
            Layout.leftMargin: 8
            Layout.rightMargin: 8
            Layout.maximumHeight: 32
            iconOnly: true
            options: [
                { value: "places", label: qsTr("Places"), icon: "list" },
                { value: "tree", label: qsTr("Folder tree"), icon: "tree" },
                { value: "info", label: qsTr("Information"), icon: "info" }
            ]
            value: rail.paneMode
            onSelected: function(mode) { rail.selectPane(mode); }
        }

        ListView {
            id: placeList
            visible: rail.paneMode === "places"
            Layout.fillWidth: true
            Layout.fillHeight: rail.paneMode === "places"
            Layout.preferredHeight: 0
            clip: true
            spacing: 6
            boundsBehavior: Flickable.StopAtBounds
            model: rail.entries
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 6 }

            onContentYChanged: Qt.callLater(rail.updateHighlight)
            onCountChanged: Qt.callLater(rail.updateHighlight)
            Component.onCompleted: Qt.callLater(rail.updateHighlight)

            delegate: Item {
                id: entry
                width: placeList.width
                required property var modelData
                required property int index
                readonly property bool isDevice: modelData.kind === "device"
                readonly property bool isStorage: isDevice || (modelData.kind === "network" || modelData.kind === "smb" || modelData.kind === "smb-discovery")
                readonly property bool prevIsStorage: index > 0 && (placeList.model[index - 1].kind === "device" || placeList.model[index - 1].kind === "network" || placeList.model[index - 1].kind === "smb" || placeList.model[index - 1].kind === "smb-discovery")
                readonly property real headerHeight: isStorage && !prevIsStorage && index > 0
                    ? 12 : 0
                property alias button: entryButton
                height: 44 + headerHeight
                Rectangle {
                    visible: entry.headerHeight > 0
                    x: 12; width: parent.width - 24; height: 1
                    color: theme.outlineAlpha(theme.separator); opacity: 0.35
                }
                RailButton {
                    id: entryButton
                    entryData: entry.modelData
                    anchors.bottom: parent.bottom
                    width: parent.width
                    iconName: entry.modelData.icon
                    systemIcon: entry.modelData.system_icon
                    label: theme.resolveRustMessage(entry.modelData.name)
                    showLabel: rail.expanded
                    selected: rail.activeId === entry.modelData.id
                    dimmed: entry.isDevice ? (entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && !entry.modelData.drive.is_mounted)
                        : entry.modelData.missing === true || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected !== true)
                    dropPath: entry.isDevice ? (entry.modelData.drive.is_mounted ? entry.modelData.path : "")
                        : ((entry.modelData.kind === "place" || entry.modelData.kind === "bookmark" || ((entry.modelData.kind === "smb" || entry.modelData.kind === "network") && entry.modelData.connected === true)) ? entry.modelData.path : "")
                    accessibleName: label + (entry.isDevice && entry.modelData.drive.provider !== "mtp" && entry.modelData.drive.provider !== "kdeconnect" && !entry.modelData.drive.is_mounted ? " (" + qsTr("unmounted") + ")" : "")
                    onActiveFocusChanged: if (activeFocus) placeList.positionViewAtIndex(entry.index, ListView.Contain)
                    onClicked: entry.isDevice ? rail.driveClicked(entry.modelData.drive, false) : rail.placeClicked(entry.modelData, false)
                    onMiddleClicked: entry.isDevice ? rail.driveClicked(entry.modelData.drive, true) : rail.placeClicked(entry.modelData, true)
                    onMenuRequested: function(x, y) {
                        if (entry.isDevice) rail.driveMenuRequested(entry.modelData.drive, x, y);
                        else rail.placeMenuRequested(entry.modelData, x, y);
                    }
                    onFilesDropped: function(paths, asCopy, d) {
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

        // Folder tree and information panes share the rail with Places.
        Loader {
            id: treePaneLoader
            visible: rail.paneMode === "tree"
            Layout.fillWidth: true
            Layout.fillHeight: rail.paneMode === "tree"
            Layout.preferredHeight: 0
            sourceComponent: rail.paneMode === "tree" ? folderTreeComponent : null
        }

        Loader {
            id: infoPaneLoader
            visible: rail.paneMode === "info"
            Layout.fillWidth: true
            Layout.fillHeight: rail.paneMode === "info"
            Layout.preferredHeight: 0
            sourceComponent: rail.paneMode === "info" ? infoPaneComponent : null
        }

        // Animated Pinned Trash right above Settings
        Item {
            id: trashContainer
            Layout.fillWidth: true
            Layout.preferredHeight: rail.showTrash ? 44 : 0
            visible: Layout.preferredHeight > 0.01
            clip: true
            opacity: rail.showTrash ? 1.0 : 0.0

            Behavior on Layout.preferredHeight { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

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
        // Trash tab only: while the pointer is over the row, the icon turns
        // into a broom button that empties the trash instead of opening it.
        property bool emptyTrashAction: false
        property string accessibleName: label
        property var entryData: null
        readonly property bool containsMouse: mouse.containsMouse
        readonly property bool showBroom: btn.emptyTrashAction && mouse.containsMouse
            && typeof core !== "undefined" && core && !core.trash_empty
        readonly property bool overBroom: mouse.mouseX >= iconBox.x && mouse.mouseX <= iconBox.x + iconBox.width

        signal clicked()
        signal middleClicked()
        signal menuRequested(real x, real y)
        signal filesDropped(var paths, bool asCopy, var dropEvent)
        // Raised when the broom button is clicked while hovering the trash tab.
        signal emptyTrashRequested()

        implicitHeight: 44
        height: 44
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
            radius: mouse.pressed ? 14 : 22
            Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
            color: btn.dropHover ? theme.primaryContainer
                : (mouse.pressed ? theme.secondaryContainer
                : (mouse.containsMouse && !btn.selected ? theme.hoverOverlay : "transparent"))
            border.width: btn.dropHover || btn.activeFocus ? 2 : 0
            border.color: theme.primary
            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
            Behavior on width { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        }

        Item {
            id: iconBox
            x: 12
            width: 44
            height: 44
            opacity: btn.dimmed ? 0.65 : 1.0
            scale: mouse.pressed ? 0.88 : (mouse.containsMouse ? 1.10 : 1.0)
            Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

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
                Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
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
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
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
            opacity: btn.showLabel ? (btn.dimmed ? 0.7 : 1.0) : 0.0
            scale: btn.showLabel ? 1.0 : 0.4
            transformOrigin: Item.Left
            transform: Translate {
                x: btn.showLabel ? 0 : -14
                Behavior on x { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
            }
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 160 } }
            Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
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
            onClicked: function(m) {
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

    // Folder tree: rows are built lazily from core.listing (the shared
    // listing scanner). Only expanded folders are scanned, one level at a
    // time, so a large home directory never blocks startup.
    Component {
        id: folderTreeComponent
        Rectangle {
            color: "transparent"
            clip: true

            property var childCache: ({})
            property var expandedPaths: ({})
            property var rows: []
            readonly property string rootPath: core.user_dir("HOME")

            function childrenOf(path) {
                if (!Object.prototype.hasOwnProperty.call(childCache, path)) {
                    var list = [];
                    try { list = JSON.parse(core.listing(path) || "[]"); } catch (e) { list = []; }
                    childCache[path] = list;
                }
                return childCache[path];
            }

            function rebuild() {
                var out = [];
                function add(path, name, depth) {
                    var isOpen = !!expandedPaths[path];
                    out.push({ path: path, name: name, depth: depth, expanded: isOpen });
                    if (isOpen) {
                        var kids = childrenOf(path);
                        for (var i = 0; i < kids.length; ++i)
                            add(kids[i].path, kids[i].name, depth + 1);
                    }
                }
                var roots = childrenOf(rootPath);
                for (var r = 0; r < roots.length; ++r)
                    add(roots[r].path, roots[r].name, 0);
                rows = out;
            }

            function toggle(path) {
                if (expandedPaths[path]) delete expandedPaths[path];
                else expandedPaths[path] = true;
                childrenOf(path);
                rebuild();
            }

            Component.onCompleted: rebuild()

            ListView {
                id: treeList
                anchors.fill: parent
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: parent.rows
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 6 }

                delegate: Item {
                    id: treeRow
                    width: treeList.width
                    height: 32
                    required property var modelData
                    readonly property bool current: modelData.path === window.engine.current_path

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 2
                        radius: 8
                        color: treeRow.current ? theme.primaryContainer
                            : (rowMouse.containsMouse ? theme.hoverOverlay : "transparent")
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: function(m) {
                            if (m.x < chevron.x + chevron.width) {
                                toggle(modelData.path);
                            } else {
                                rail.placeClicked({ path: modelData.path, kind: "place", name: modelData.name }, false);
                                if (!expandedPaths[modelData.path]) toggle(modelData.path);
                            }
                        }
                    }

                    Item {
                        id: chevron
                        x: 6 + modelData.depth * 12
                        width: 16
                        height: 32
                        LoafIcon {
                            anchors.centerIn: parent
                            name: modelData.expanded ? "caret-down" : "caret-right"
                            size: 12
                            color: theme.textMuted
                        }
                    }

                    Text {
                        anchors.left: chevron.right
                        anchors.leftMargin: 4
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.name
                        color: treeRow.current ? theme.primaryContainerFg : theme.textMain
                        font.pixelSize: theme.fs(12)
                        elide: Text.ElideRight
                    }

                    Accessible.role: Accessible.TreeItem
                    Accessible.name: modelData.name
                }
            }
        }
    }

    // Optional information panel: one selected item, or the current folder.
    Component {
        id: infoPaneComponent
        ColumnLayout {
            id: infoPane
            spacing: 8
            property var info: ({})

            function refresh() {
                var paths = window.selectedPaths();
                var p = paths.length === 1 ? paths[0] : window.engine.current_path;
                var data = {};
                if (p && p.indexOf("mtp://") !== 0) {
                    try { data = JSON.parse(core.get_item_info(p) || "{}"); } catch (e) { data = {}; }
                }
                info = data;
            }

            readonly property var rows: {
                var i = info || {};
                var all = [
                    { label: qsTr("Name"), value: i.exists ? (i.name || "") : "" },
                    { label: qsTr("Type"), value: i.type || "" },
                    { label: qsTr("Size"), value: i.is_dir ? "" : (i.size_str || "") },
                    { label: qsTr("Items"), value: i.is_dir ? String(i.items || 0) : "" },
                    { label: qsTr("Owner"), value: i.owner || "" },
                    { label: qsTr("Permissions"), value: i.mode_str || "" },
                    { label: qsTr("Free space"), value: i.is_dir ? (i.free_space || "") : "" }
                ];
                return all.filter(function(r) { return r.value.length > 0; });
            }

            Component.onCompleted: refresh()
            Connections {
                target: window.engine
                function onCurrent_pathChanged() { infoPane.refresh() }
            }
            Connections {
                target: window
                function onActiveViewChanged() { infoPane.refresh() }
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Information")
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                font.bold: true
                elide: Text.ElideRight
            }

            Repeater {
                model: infoPane.rows
                delegate: ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        Layout.fillWidth: true
                        text: modelData.label
                        color: theme.textMuted
                        font.pixelSize: theme.fs(10)
                    }
                    Text {
                        Layout.fillWidth: true
                        text: modelData.value
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        wrapMode: Text.Wrap
                    }
                }
            }
        }
    }
}
