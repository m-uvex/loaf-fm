import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf

// The page of a phone or other device: what it is and how it's connected,
// battery and storage, its folders and newest files. One page for every
// source (NectarLink, KDE Connect, MTP, USB debugging); src/device_page.rs
// says what each can tell, and anything missing is left out here.
Item {
    id: deviceView

    // The device's sidebar entry, or the last one seen after it went away.
    property var drive: ({})

    property var status: null
    property var content: null
    property bool contentLoading: false
    property bool mounting: false
    property bool clipboardHasFiles: false

    readonly property string deviceKey: (deviceView.drive && deviceView.drive.device) || ""
    // Changes when the entry may have different things to show.
    readonly property string freshness: JSON.stringify([deviceView.drive.routes || [],
        deviceView.drive.online === true, deviceView.drive.mount_point || ""])
    readonly property string deviceName: theme.resolveRustMessage(deviceView.drive.name || "") || qsTr("Device")
    readonly property string deviceState: deviceView.status ? deviceView.status.state : ""
    readonly property bool online: deviceView.deviceState === "online"
    readonly property string filesState: deviceView.content ? deviceView.content.files : ""
    readonly property var battery: deviceView.online && deviceView.status.battery ? deviceView.status.battery : null
    readonly property var storages: deviceView.content ? deviceView.content.storages : []
    readonly property var places: deviceView.content ? deviceView.content.places : []
    readonly property var recent: deviceView.content ? deviceView.content.recent : []
    readonly property bool canSend: deviceView.online && (deviceView.drive.routes || []).length > 0

    readonly property string kindName: {
        switch (deviceView.drive.icon) {
        case "device-tablet": return qsTr("Tablet");
        case "laptop": return qsTr("Computer");
        case "television": return qsTr("TV");
        default: return qsTr("Phone");
        }
    }

    function reload(withContent) {
        if (deviceView.deviceKey.length === 0)
            return;
        if (withContent)
            deviceView.contentLoading = true;
        core.load_device_page(JSON.stringify({
            device: deviceView.deviceKey,
            routes: deviceView.drive.routes || []
        }), withContent);
    }

    // The Refresh button and "Try again": also asks which devices are around.
    function refresh() {
        core.load_drives();
        deviceView.reload(true);
    }

    onDeviceKeyChanged: {
        deviceView.status = null;
        deviceView.content = null;
        deviceView.mounting = false;
        deviceFlick.contentY = 0;
    }
    onFreshnessChanged: if (deviceView.visible) reloadLater.restart()
    onVisibleChanged: {
        if (!deviceView.visible)
            return;
        deviceView.clipboardHasFiles = nativeBridge.clipboardHasFiles();
        reloadLater.restart();
    }
    Component.onCompleted: {
        deviceView.clipboardHasFiles = nativeBridge.clipboardHasFiles();
        reloadLater.restart();
    }

    // Opening the page changes several of the above at once; ask once.
    Timer {
        id: reloadLater
        interval: 0
        onTriggered: deviceView.reload(true)
    }

    // Battery and connection move on their own. Folders don't need polling.
    Timer {
        interval: 15000
        repeat: true
        running: deviceView.visible
        onTriggered: deviceView.reload(false)
    }

    Connections {
        target: core
        function onDevice_status_ready(device, json) {
            if (device !== deviceView.deviceKey)
                return;
            var wasOnline = deviceView.online;
            var hadStatus = deviceView.status !== null;
            try { deviceView.status = JSON.parse(json); } catch (e) { return; }
            if (!deviceView.online)
                deviceView.content = null;
            else if (hadStatus && !wasOnline && !deviceView.contentLoading)
                deviceView.reload(true);
        }
        function onDevice_content_ready(device, json) {
            if (device !== deviceView.deviceKey)
                return;
            deviceView.contentLoading = false;
            if (!deviceView.online)
                return;
            try { deviceView.content = JSON.parse(json); } catch (e) {}
        }
        function onOperation_finished(kind) {
            if (kind !== "drive" || !deviceView.mounting)
                return;
            deviceView.mounting = false;
            deviceView.reload(true);
        }
    }
    Connections {
        target: nativeBridge
        function onClipboardChanged() {
            if (deviceView.visible)
                deviceView.clipboardHasFiles = nativeBridge.clipboardHasFiles();
        }
    }

    function sourceName(source) {
        switch (source) {
        case "nectarlink": return "NectarLink";
        case "kdeconnect": return "KDE Connect";
        case "adb": return qsTr("USB debugging");
        default: return qsTr("USB file transfer");
        }
    }

    function linkName(link) {
        switch (link) {
        case "usb": return qsTr("USB cable");
        case "lan": return qsTr("Local network");
        case "relay": return qsTr("Internet");
        default: return "";
        }
    }

    function stateName(state) {
        switch (state) {
        case "online": return qsTr("Connected");
        case "connecting": return qsTr("Connecting…");
        case "unauthorized": return qsTr("Waiting for permission");
        case "offline": return qsTr("Offline");
        case "closed": return qsTr("App not running");
        case "unplugged": return qsTr("Unplugged");
        case "unpaired": return qsTr("Not paired");
        default: return qsTr("Checking…");
        }
    }

    function connectionLabel(c) {
        var name = deviceView.sourceName(c.source);
        // Both USB sources already say how they connect.
        var detail = c.state !== "online" ? deviceView.stateName(c.state)
            : (c.source === "adb" || c.source === "mtp" ? "" : deviceView.linkName(c.link));
        return detail.length > 0 ? name + "  ·  " + detail : name;
    }

    function connectionIcon(c) {
        if (c.state !== "online")
            return "link-break";
        if (c.link === "usb")
            return "usb";
        return c.link === "relay" ? "globe" : "wifi-high";
    }

    function batteryIcon(b) {
        if (b.charging)
            return "battery-charging";
        if (b.level > 80)
            return "battery-full";
        if (b.level > 50)
            return "battery-high";
        return b.level > 20 ? "battery-medium" : "battery-low";
    }

    function placeName(place) {
        switch (place.id) {
        case "camera": return qsTr("Camera");
        case "screenshots": return qsTr("Screenshots");
        case "downloads": return qsTr("Downloads");
        case "documents": return qsTr("Documents");
        case "pictures": return qsTr("Pictures");
        case "videos": return qsTr("Videos");
        case "music": return qsTr("Music");
        case "recordings": return qsTr("Recordings");
        case "desktop": return qsTr("Desktop");
        default: return deviceView.storageName(place.name);
        }
    }

    // Android names a memory card without a label after its volume ID.
    function storageName(name) {
        if (name === "Internal storage")
            return qsTr("Internal storage");
        return /^[0-9A-F]{4}-[0-9A-F]{4}$/i.test(name) ? qsTr("Memory card") : name;
    }

    function placeIcon(id) {
        return ({
            camera: "camera", screenshots: "frame-corners", downloads: "download-simple",
            documents: "file-text", pictures: "image", videos: "film-strip",
            music: "music-notes", recordings: "microphone", desktop: "desktop"
        })[id] || "hard-drives";
    }

    // Why there are no folders to show, with the button that helps. Null when
    // there are some, or while it isn't known yet.
    readonly property var notice: {
        var name = deviceView.deviceName;
        var source = deviceView.status ? deviceView.status.source : "";
        var retry = { text: qsTr("Try Again"), icon: "arrows-clockwise", run: deviceView.refresh };
        switch (deviceView.deviceState) {
        case "":
            return null;
        case "connecting":
            return { busy: true, title: qsTr("Connecting to %1").arg(name),
                body: qsTr("Its folders show up here as soon as it answers.") };
        case "unauthorized":
            return { icon: "shield-warning", title: qsTr("Allow USB debugging"), button: retry,
                body: qsTr("Unlock %1 and tap Allow on the question it shows.").arg(name) };
        case "offline":
            return { icon: "wifi-slash", title: qsTr("%1 is offline").arg(name), button: retry,
                body: source === "adb"
                    ? qsTr("It stopped answering. Unplug the cable and plug it back in.")
                    : source === "kdeconnect"
                    ? qsTr("Open KDE Connect on it and check that both devices are on the same network.")
                    : qsTr("Open NectarLink on it and check that it has a connection.") };
        case "closed":
            return { icon: "plugs", title: qsTr("%1 isn't running").arg(deviceView.sourceName(source)), button: retry,
                body: source === "kdeconnect"
                    ? qsTr("Start KDE Connect on this computer to reach %1.").arg(name)
                    : qsTr("Open NectarLink on this computer and keep its Local automation API turned on to reach %1.").arg(name) };
        case "unplugged":
            return { icon: "usb", title: qsTr("%1 is unplugged").arg(name), button: retry,
                body: qsTr("Connect it with a USB cable and unlock it.") };
        case "unpaired":
            return { icon: "link-break", title: qsTr("%1 isn't paired").arg(name), button: retry,
                body: qsTr("Pair it again in %1 to see it here.").arg(deviceView.sourceName(source)) };
        }
        switch (deviceView.filesState) {
        case "mount":
            return { busy: deviceView.mounting, icon: "folder-open", title: qsTr("Files aren't connected yet"),
                body: qsTr("KDE Connect can open the folders on %1 right here.").arg(name),
                button: { text: qsTr("Connect Files"), icon: "plugs-connected", run: deviceView.mountFiles } };
        case "off":
            return { icon: "folder-dashed", title: qsTr("File access is off"), button: retry,
                body: qsTr("Turn on file access for %1 in the NectarLink app to browse it here.").arg(name) };
        case "locked":
            return { icon: "lock-simple", title: qsTr("Unlock %1").arg(name), button: retry,
                body: qsTr("Then choose File transfer in the USB options on its screen.") };
        case "unavailable":
            return { icon: "warning", title: qsTr("Can't read its files"), button: retry,
                body: qsTr("%1 is connected but didn't list any folders.").arg(name) };
        case "ready":
            if (deviceView.places.length === 0 && deviceView.recent.length === 0)
                return { icon: "folder-dashed", title: qsTr("None of the usual folders"),
                    body: qsTr("There is no Camera, Downloads or similar folder on %1. You can still browse everything on it.").arg(name),
                    button: { text: qsTr("Browse Files"), icon: "folder-open", run: deviceView.browse } };
        }
        return null;
    }

    function mountFiles() {
        var routes = deviceView.drive.routes || [];
        for (var i = 0; i < routes.length; ++i) {
            if (routes[i][0] === "kdeconnect") {
                if (core.busy)
                    return;
                deviceView.mounting = true;
                core.mount_drive("kdeconnect://" + routes[i][1]);
                return;
            }
        }
    }

    function browse() {
        window.openDrive(deviceView.drive, false);
    }

    function openPlace(path) {
        window.showFiles();
        engine.set_path(path);
    }

    function send(paths) {
        if (paths.length > 0)
            core.share_to_device("auto", deviceView.deviceKey, JSON.stringify(paths));
    }

    function openRecentMenu(file, x, y) {
        window.openContextMenu([
            { text: qsTr("Open"), icon: "folder-open", action: function() { core.open_item(file.path); } },
            { text: qsTr("Quick Look"), icon: "eye", action: function() { window.previewItem(file.path); } },
            { text: qsTr("Open Its Folder"), icon: "folder", separatorBefore: true,
              action: function() { deviceView.openPlace(file.path.substring(0, file.path.lastIndexOf("/"))); } }
        ], x, y);
    }

    readonly property var tileShapes: [MaterialShape.Cookie9Sided, MaterialShape.Clover4Leaf,
        MaterialShape.Sunny, MaterialShape.Cookie6Sided, MaterialShape.Flower, MaterialShape.Burst,
        MaterialShape.Clover8Leaf, MaterialShape.Cookie4Sided, MaterialShape.Cookie12Sided]
    readonly property var tileHoverShapes: [MaterialShape.Cookie12Sided, MaterialShape.Clover8Leaf,
        MaterialShape.VerySunny, MaterialShape.Cookie9Sided, MaterialShape.SoftBurst, MaterialShape.Sunny,
        MaterialShape.Cookie12Sided, MaterialShape.Clover4Leaf, MaterialShape.Flower]
    function tileContainer(i) {
        return [theme.primaryContainer, theme.secondaryContainer, theme.tertiaryContainer][i % 3];
    }
    function tileOnContainer(i) {
        return [theme.primaryContainerFg, theme.secondaryContainerFg, theme.textMain][i % 3];
    }

    // A clickable card with the page's hover, press and focus look.
    component Tile: Rectangle {
        id: tile
        readonly property alias hovered: tileMouse.containsMouse
        signal activated()
        signal contextRequested(real x, real y)

        // This PC's two kinds of tile: tall in a grid, or a low pill.
        property bool pill: false
        radius: tile.pill ? theme.pillRadius(width, height) : (tileMouse.pressed ? theme.radiusL : theme.radiusXl)
        color: tileMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
        scale: tile.pill ? (tileMouse.pressed ? 0.95 : 1.0)
            : (tileMouse.containsMouse && !tileMouse.pressed ? 1.02 : 1.0)
        border.width: nativeBridge.keyboardNav && tile.activeFocus ? 2 : 0
        border.color: theme.primary
        activeFocusOnTab: true
        Accessible.role: Accessible.Button
        Accessible.onPressAction: tile.activated()
        Keys.onReturnPressed: tile.activated()
        Keys.onEnterPressed: tile.activated()
        Keys.onSpacePressed: tile.activated()

        Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

        MouseArea {
            id: tileMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            onClicked: function(mouse) {
                if (mouse.button === Qt.RightButton) {
                    var p = mapToItem(window.contentItem, mouse.x, mouse.y);
                    tile.contextRequested(p.x, p.y);
                } else {
                    tile.activated();
                }
            }
        }
    }

    // Battery, storage and Send as one-row cards on the surface This PC lists
    // drives on, with the measures of its rows. LoafListRow itself hides
    // everything but the title at this width.
    component InfoCard: LoafListGroup {
        id: infoCard
        property string icon: ""
        property string title: ""
        property string subtitle: ""
        property bool danger: false
        property bool clickable: false
        property int restingShape: MaterialShape.Cookie9Sided
        property int hoveredShape: MaterialShape.Cookie12Sided
        property color shapeColor: theme.primaryContainer
        property color iconColor: theme.primaryContainerFg
        // What follows the text: a bar takes the rest of the row, a button
        // sits at its end.
        default property alias extra: infoExtra.data
        property bool extraStretches: true
        property real extraWidth: 56
        // Room for the whole text next to the extra, whatever the language.
        // Kept while dragging, so the card doesn't move away from the pointer.
        property bool holdWidth: false
        property real neededWidth: 0
        signal activated()

        Binding on neededWidth {
            when: !infoCard.holdWidth
            value: Math.ceil(2 * infoCard.inset + 24 + 40 + 2 * 14 + infoText.implicitWidth + infoCard.extraWidth)
            restoreMode: Binding.RestoreNone
        }

        content: Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(40, infoText.implicitHeight) + 16

            Rectangle {
                anchors.fill: parent
                radius: theme.radiusM
                color: infoMouse.containsMouse ? theme.menuItemHover : "transparent"
                border.width: nativeBridge.keyboardNav && infoMouse.activeFocus ? 2 : 0
                border.color: theme.primary
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
            }

            // Under the content, so buttons in it take their own clicks.
            MouseArea {
                id: infoMouse
                anchors.fill: parent
                enabled: infoCard.clickable
                hoverEnabled: true
                cursorShape: infoCard.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
                activeFocusOnTab: infoCard.clickable
                Accessible.role: infoCard.clickable ? Accessible.Button : Accessible.Grouping
                Accessible.name: infoCard.title + ", " + infoCard.subtitle
                Accessible.onPressAction: if (infoCard.clickable) infoCard.activated()
                Keys.onReturnPressed: infoCard.activated()
                Keys.onEnterPressed: infoCard.activated()
                Keys.onSpacePressed: infoCard.activated()
                onClicked: infoCard.activated()
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 14

                Item {
                    Layout.preferredWidth: 40
                    Layout.preferredHeight: 40
                    MaterialShape {
                        anchors.fill: parent
                        shape: infoMouse.containsMouse ? infoCard.hoveredShape : infoCard.restingShape
                        color: infoCard.danger ? theme.dangerContainer : infoCard.shapeColor
                        animationDuration: theme.animate ? 350 : 0
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: infoCard.icon
                        size: 20
                        color: infoCard.danger ? theme.danger : infoCard.iconColor
                    }
                }
                ColumnLayout {
                    id: infoText
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.maximumWidth: infoCard.extraStretches ? Math.ceil(infoText.implicitWidth) : Number.POSITIVE_INFINITY
                    spacing: 2
                    Text {
                        text: infoCard.title
                        color: theme.textMain
                        font.pixelSize: theme.fs(14)
                        font.weight: theme.fw(true)
                        font.family: theme.fontFamily
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Text {
                        text: infoCard.subtitle
                        color: infoCard.danger ? theme.danger : theme.textMuted
                        font.pixelSize: theme.fs(12)
                        font.weight: theme.fontWeight
                        font.family: theme.fontFamily
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }
                RowLayout {
                    id: infoExtra
                    Layout.fillWidth: infoCard.extraStretches
                    Layout.minimumWidth: infoCard.extraStretches ? infoCard.extraWidth : infoExtra.implicitWidth
                    Layout.preferredWidth: Layout.minimumWidth
                }
            }
        }
    }

    Flickable {
        id: deviceFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: deviceCol.implicitHeight + 48
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        // Cell width for `count` cards that are at least `minWidth` wide.
        function cellWidth(minWidth, gap, maxColumns) {
            var columns = Math.max(1, Math.min(maxColumns, Math.floor((width + gap) / (minWidth + gap))));
            return Math.floor((width - gap * (columns - 1)) / columns);
        }

        ColumnLayout {
            id: deviceCol
            width: deviceFlick.width
            spacing: 24

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 4
                spacing: 20

                Item {
                    Layout.preferredWidth: 104
                    Layout.preferredHeight: 104
                    Layout.alignment: Qt.AlignTop

                    MaterialShape {
                        anchors.fill: parent
                        shape: heroMouse.containsMouse ? MaterialShape.Cookie9Sided : MaterialShape.Cookie12Sided
                        color: deviceView.online ? theme.primaryContainer : theme.surfaceContainerHighest
                        animationDuration: theme.animate ? 350 : 0
                        rotation: heroMouse.containsMouse ? 30 : 0
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }
                        Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springDefault; damping: theme.springDefaultDamping } }
                    }
                    MaterialShape {
                        width: 30; height: 30
                        x: parent.width - 22; y: -4
                        shape: heroMouse.containsMouse ? MaterialShape.VerySunny : MaterialShape.Sunny
                        color: theme.tertiaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: heroMouse.containsMouse ? -45 : 0
                        Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springDefault; damping: theme.springDefaultDamping } }
                    }
                    Rectangle {
                        width: 14; height: 14; radius: theme.scaledRadius(7)
                        x: 2; y: parent.height - 16
                        color: theme.secondaryContainer
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: deviceView.drive.icon || "device-mobile"
                        size: 52
                        color: deviceView.online ? theme.primaryContainerFg : theme.textMuted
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
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 4

                    Text {
                        text: deviceView.deviceName
                        color: theme.textMain
                        font.pixelSize: theme.fs(32)
                        font.bold: true
                        font.letterSpacing: -0.8
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                    Text {
                        text: {
                            var parts = [deviceView.kindName, deviceView.stateName(deviceView.deviceState)];
                            var total = 0, used = 0;
                            deviceView.storages.forEach(function(s) { total += s.total; used += s.used; });
                            if (total > 0 && deviceFlick.width >= 640)
                                parts.push(qsTr("%1 free of %2").arg(theme.formatBytes(total - used)).arg(theme.formatBytes(total)));
                            return parts.join("  ·  ");
                        }
                        color: theme.textMuted
                        font.pixelSize: theme.fs(14)
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }

                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: 6
                        spacing: 8
                        Repeater {
                            model: deviceView.status ? deviceView.status.connections : []
                            delegate: Rectangle {
                                id: pill
                                required property var modelData
                                readonly property bool live: pill.modelData.state === "online"
                                width: pillRow.implicitWidth + 22
                                height: 28
                                radius: theme.pillRadius(width, height)
                                color: pill.live ? theme.secondaryContainer : theme.surfaceContainerHighest
                                Row {
                                    id: pillRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    LoafIcon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        name: deviceView.connectionIcon(pill.modelData)
                                        size: 14
                                        color: pill.live ? theme.secondaryContainerFg : theme.textMuted
                                    }
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: deviceView.connectionLabel(pill.modelData)
                                        color: pill.live ? theme.secondaryContainerFg : theme.textMuted
                                        font.pixelSize: theme.fs(12)
                                        font.family: theme.fontFamily
                                    }
                                }
                            }
                        }
                    }
                }

                // The same decoration as on This PC; hidden on narrow windows.
                Item {
                    visible: deviceFlick.width > 720
                    Layout.preferredWidth: 132
                    Layout.preferredHeight: 96

                    MaterialShape {
                        width: 72; height: 72
                        x: 0; y: 14
                        shape: MaterialShape.Flower
                        color: theme.tertiaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: 12
                    }
                    MaterialShape {
                        width: 48; height: 48
                        x: 64; y: 0
                        shape: MaterialShape.Clover4Leaf
                        color: theme.primaryContainer
                        animationDuration: theme.animate ? 350 : 0
                        rotation: 45
                    }
                    Rectangle {
                        width: 18; height: 18; radius: theme.scaledRadius(9)
                        x: 100; y: 66
                        color: theme.primary
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignTop
                    spacing: 8
                    LoafButton {
                        visible: deviceView.online && deviceView.filesState === "ready"
                        // In a narrow window the name needs the room more.
                        text: deviceFlick.width >= 640 ? qsTr("Browse Files") : ""
                        accessibleName: qsTr("Browse Files")
                        icon: "folder-open"
                        variant: "tonal"
                        onClicked: deviceView.browse()
                    }
                    LoafButton {
                        id: moreButton
                        icon: "dots-three"
                        variant: "outlined"
                        accessibleName: qsTr("More options")
                        onClicked: {
                            var p = moreButton.mapToItem(window.contentItem, 0, moreButton.height + 6);
                            window.openDriveContextMenu(deviceView.drive, p.x, p.y);
                        }
                    }
                }
            }

            Flow {
                id: overview
                readonly property int cards: (deviceView.battery ? 1 : 0) + deviceView.storages.length + (deviceView.canSend ? 1 : 0)
                visible: overview.cards > 0
                opacity: visible ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationNormal; easing.type: Easing.OutCubic } }
                Layout.fillWidth: true
                spacing: 12

                // Goes up when a storage card comes or goes; itemAt() alone
                // would not update the widths.
                property int storageRevision: 0
                readonly property var widths: {
                    overview.storageRevision;
                    var needed = [];
                    if (deviceView.battery)
                        needed.push(batteryCard.neededWidth);
                    for (var i = 0; i < storageCards.count; ++i)
                        needed.push(storageCards.itemAt(i) ? storageCards.itemAt(i).neededWidth : 0);
                    if (deviceView.canSend)
                        needed.push(sendCard.neededWidth);
                    return overview.cardWidths(needed, deviceFlick.width);
                }

                // As many cards in a row as fit without cutting their text.
                // They're equally wide if that leaves room for the longest,
                // and the last one fills up its row.
                function cardWidths(needed, room) {
                    var count = needed.length;
                    for (var columns = Math.min(4, count); columns > 1; --columns) {
                        // Three in a row would leave the fourth on its own.
                        if (count === 4 && columns === 3)
                            continue;
                        var free = room - overview.spacing * (columns - 1);
                        var column = [];
                        for (var i = 0; i < count; ++i)
                            column[i % columns] = Math.max(column[i % columns] || 0, needed[i]);
                        var sum = column.reduce(function(a, b) { return a + b; }, 0);
                        if (sum > free)
                            continue;
                        var even = Math.max.apply(null, column) <= free / columns;
                        var widths = needed.map(function(n, i) {
                            var c = i % columns;
                            return Math.floor(even ? free / columns : column[c] + (free - sum) / columns);
                        });
                        var used = 0;
                        for (var j = count - 1 - (count - 1) % columns; j < count - 1; ++j)
                            used += widths[j] + overview.spacing;
                        widths[count - 1] = Math.floor(room - used);
                        return widths;
                    }
                    return needed.map(function() { return Math.floor(room); });
                }

                InfoCard {
                    id: batteryCard
                    width: overview.widths[0] || 0
                    visible: deviceView.battery !== null
                    readonly property int level: deviceView.battery ? deviceView.battery.level : 0
                    readonly property bool charging: !!deviceView.battery && deviceView.battery.charging
                    icon: deviceView.battery ? deviceView.batteryIcon(deviceView.battery) : "battery-full"
                    title: qsTr("Battery")
                    subtitle: level + "%" + (!charging ? "" : "  ·  " + (level >= 100 ? qsTr("Fully charged") : qsTr("Charging")))
                    danger: level <= 15 && !charging
                    restingShape: MaterialShape.Sunny
                    UsageBar {
                        value: batteryCard.level / 100
                        thickness: 6
                        barColor: batteryCard.danger ? theme.danger : theme.primary
                    }
                }

                Repeater {
                    id: storageCards
                    model: deviceView.storages
                    onItemAdded: ++overview.storageRevision
                    onItemRemoved: ++overview.storageRevision
                    delegate: InfoCard {
                        id: storageCard
                        required property var modelData
                        required property int index
                        width: overview.widths[storageCard.index + (deviceView.battery ? 1 : 0)] || 0
                        readonly property real used: storageCard.modelData.used / storageCard.modelData.total
                        icon: "hard-drives"
                        title: deviceView.storageName(storageCard.modelData.name) || qsTr("Internal storage")
                        subtitle: qsTr("%1 free of %2")
                            .arg(theme.formatBytes(storageCard.modelData.total - storageCard.modelData.used))
                            .arg(theme.formatBytes(storageCard.modelData.total))
                        danger: storageCard.used >= 0.9
                        restingShape: MaterialShape.Clover4Leaf
                        hoveredShape: MaterialShape.Clover8Leaf
                        clickable: deviceView.filesState === "ready"
                        onActivated: deviceView.browse()
                        UsageBar {
                            value: storageCard.used
                            thickness: 6
                            barColor: storageCard.danger ? theme.danger : theme.primary
                        }
                    }
                }

                InfoCard {
                    id: sendCard
                    visible: deviceView.canSend
                    width: overview.widths[overview.widths.length - 1] || 0
                    holdWidth: sendDrop.containsDrag
                    extraStretches: false
                    // The button's own measures around its label.
                    extraWidth: Math.ceil(sendLabel.advanceWidth) + 16 + 8 + 28
                    icon: "paper-plane-tilt"
                    title: sendDrop.containsDrag ? qsTr("Drop to send") : qsTr("Send files")
                    subtitle: sendDrop.containsDrag ? qsTr("They go to %1").arg(deviceView.deviceName)
                        : qsTr("Drop files on this card")
                    restingShape: sendDrop.containsDrag ? MaterialShape.SoftBurst : MaterialShape.Flower
                    shapeColor: theme.secondaryContainer
                    iconColor: theme.secondaryContainerFg
                    color: sendDrop.containsDrag ? theme.surfaceContainerHighest : theme.surfaceContainer
                    border.width: sendDrop.containsDrag ? 2 : 1
                    border.color: sendDrop.containsDrag ? theme.primary : theme.outlineAlpha(theme.borderSubtle)
                    TextMetrics {
                        id: sendLabel
                        text: qsTr("Send Copied Files")
                        font.pixelSize: theme.fs(13)
                        font.weight: theme.fw(true)
                        font.family: theme.fontFamily
                    }
                    LoafButton {
                        text: sendCard.width >= sendCard.neededWidth ? sendLabel.text : ""
                        accessibleName: sendLabel.text
                        tooltipText: text.length > 0 ? "" : sendLabel.text
                        icon: "clipboard-text"
                        variant: "tonal"
                        enabled: deviceView.clipboardHasFiles
                        onClicked: deviceView.send(nativeBridge.clipboardFiles().paths || [])
                    }

                    DropArea {
                        id: sendDrop
                        parent: sendCard
                        anchors.fill: parent
                        keys: ["text/uri-list"]
                        onDropped: function(drop) {
                            drop.accept(Qt.CopyAction);
                            deviceView.send(window.urlsToPaths(drop.urls));
                        }
                    }
                }
            }

            // Still asking the device, or a reason there's nothing below.
            LoafListGroup {
                id: noticeCard
                readonly property var info: deviceView.notice
                readonly property bool waiting: noticeCard.info === null && deviceView.content === null
                readonly property bool busy: noticeCard.waiting || (!!noticeCard.info && noticeCard.info.busy === true)
                visible: noticeCard.waiting || noticeCard.info !== null
                opacity: visible ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationNormal; easing.type: Easing.OutCubic } }
                Layout.fillWidth: true
                Layout.preferredHeight: noticeCol.implicitHeight + 64

                ColumnLayout {
                    id: noticeCol
                    Layout.alignment: Qt.AlignCenter
                    Layout.maximumWidth: 440
                    Layout.margins: 18
                    spacing: 6

                    LoafShapeLoader {
                        visible: noticeCard.busy
                        running: visible
                        Layout.alignment: Qt.AlignHCenter
                        Layout.bottomMargin: 8
                    }
                    Item {
                        visible: !noticeCard.busy
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 72
                        Layout.preferredHeight: 72
                        Layout.bottomMargin: 8
                        MaterialShape {
                            anchors.fill: parent
                            shape: MaterialShape.Cookie9Sided
                            color: theme.secondaryContainer
                        }
                        LoafIcon {
                            anchors.centerIn: parent
                            name: (noticeCard.info && noticeCard.info.icon) || "device-mobile"
                            size: 36
                            color: theme.secondaryContainerFg
                        }
                    }
                    Text {
                        text: noticeCard.info ? noticeCard.info.title : qsTr("Looking at %1").arg(deviceView.deviceName)
                        color: theme.textMain
                        font.pixelSize: theme.hfs(20)
                        font.family: theme.headerFontFamily
                        font.weight: theme.hfw()
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                    Text {
                        visible: text.length > 0
                        text: noticeCard.info ? noticeCard.info.body : ""
                        color: theme.textMuted
                        font.pixelSize: theme.fs(14)
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                    LoafButton {
                        readonly property var button: noticeCard.info && noticeCard.info.button ? noticeCard.info.button : null
                        visible: button !== null && !noticeCard.busy
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: 10
                        text: button ? button.text : ""
                        icon: button ? button.icon : ""
                        variant: "tonal"
                        onClicked: button.run()
                    }
                }
            }

            ColumnLayout {
                visible: deviceView.places.length > 0
                opacity: visible ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationNormal; easing.type: Easing.OutCubic } }
                Layout.fillWidth: true
                spacing: 12

                SectionHeader {
                    icon: "folder"
                    title: qsTr("Places")
                }
                GridLayout {
                    id: placesGrid
                    // As many columns as This PC has at this width. A nearly
                    // full row fills up like there; two folders stay tiles.
                    columns: {
                        var most = Math.max(1, Math.floor(deviceFlick.width / 150));
                        var count = deviceView.places.length;
                        return count >= 4 ? Math.min(most, count) : most;
                    }
                    readonly property real cell: Math.floor((deviceFlick.width - 12 * (placesGrid.columns - 1)) / placesGrid.columns)
                    columnSpacing: 12
                    rowSpacing: 12

                    Repeater {
                        model: deviceView.places
                        delegate: Tile {
                            id: placeTile
                            required property var modelData
                            required property int index
                            Layout.preferredWidth: placesGrid.cell
                            // Takes up the pixels lost to rounding.
                            Layout.fillWidth: deviceView.places.length >= placesGrid.columns
                            Layout.preferredHeight: 116
                            Accessible.name: deviceView.placeName(placeTile.modelData)
                            onActivated: deviceView.openPlace(placeTile.modelData.path)
                            onContextRequested: function(x, y) {
                                window.openContextMenu([
                                    { text: qsTr("Open"), icon: "folder-open", action: function() { deviceView.openPlace(placeTile.modelData.path); } },
                                    { text: qsTr("Open in New Tab"), icon: "tabs", action: function() { window.newTab(placeTile.modelData.path); } }
                                ], x, y);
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
                                        shape: (placeTile.hovered ? deviceView.tileHoverShapes : deviceView.tileShapes)[placeTile.index % deviceView.tileShapes.length]
                                        color: deviceView.tileContainer(placeTile.index)
                                        animationDuration: theme.animate ? 350 : 0
                                        rotation: placeTile.hovered ? 45 : 0
                                        Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springDefault; damping: theme.springDefaultDamping } }
                                    }
                                    LoafIcon {
                                        anchors.centerIn: parent
                                        name: deviceView.placeIcon(placeTile.modelData.id)
                                        size: 30
                                        color: deviceView.tileOnContainer(placeTile.index)
                                    }
                                }
                                Text {
                                    text: deviceView.placeName(placeTile.modelData)
                                    color: theme.textMain
                                    font.pixelSize: theme.fs(13)
                                    font.bold: true
                                    horizontalAlignment: Text.AlignHCenter
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                visible: deviceView.recent.length > 0
                opacity: visible ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationNormal; easing.type: Easing.OutCubic } }
                Layout.fillWidth: true
                spacing: 12

                SectionHeader {
                    icon: "clock"
                    title: qsTr("Recent Files")
                }
                GridLayout {
                    id: recentGrid
                    readonly property real cell: deviceFlick.cellWidth(230, 12, 4)
                    columns: Math.max(1, Math.round((deviceFlick.width + 12) / (recentGrid.cell + 12)))
                    columnSpacing: 12
                    rowSpacing: 12

                    Repeater {
                        model: deviceView.recent
                        delegate: Tile {
                            id: recentTile
                            required property var modelData
                            required property int index
                            readonly property bool wantsThumb: theme.showThumbnails && recentTile.modelData.thumb_id.length > 0
                            pill: true
                            Layout.preferredWidth: recentGrid.cell
                            Layout.preferredHeight: 60
                            Accessible.name: recentTile.modelData.name
                            onActivated: core.open_item(recentTile.modelData.path)
                            onContextRequested: function(x, y) { deviceView.openRecentMenu(recentTile.modelData, x, y); }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 18
                                spacing: 10

                                Item {
                                    Layout.preferredWidth: 40
                                    Layout.preferredHeight: 40
                                    MaterialShape {
                                        visible: thumb.status !== Image.Ready
                                        anchors.fill: parent
                                        shape: (recentTile.hovered ? deviceView.tileHoverShapes : deviceView.tileShapes)[recentTile.index % deviceView.tileShapes.length]
                                        color: deviceView.tileContainer(recentTile.index)
                                        animationDuration: theme.animate ? 350 : 0
                                        rotation: recentTile.hovered ? 45 : 0
                                        Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springDefault; damping: theme.springDefaultDamping } }
                                    }
                                    LoafIcon {
                                        visible: thumb.status !== Image.Ready
                                        anchors.centerIn: parent
                                        name: recentTile.modelData.icon
                                        size: 22
                                        color: deviceView.tileOnContainer(recentTile.index)
                                    }
                                    // Same curve as the end of the card, one inset further in.
                                    Rectangle {
                                        id: thumbMask
                                        anchors.fill: parent
                                        radius: Math.max(0, recentTile.radius - 10)
                                        visible: false
                                        layer.enabled: true
                                    }
                                    Image {
                                        id: thumb
                                        anchors.fill: parent
                                        layer.enabled: thumb.status === Image.Ready
                                        layer.effect: OpacityMask { maskSource: thumbMask }
                                        source: recentTile.wantsThumb ? "image://thumb/" + recentTile.modelData.thumb_id + "/cover" : ""
                                        sourceSize.width: 80
                                        sourceSize.height: 80
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: recentTile.modelData.name
                                        color: theme.textMain
                                        font.pixelSize: theme.fs(12)
                                        font.bold: true
                                        elide: Text.ElideMiddle
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        text: theme.relativeTime(recentTile.modelData.modified) + "  ·  " + theme.formatBytes(recentTile.modelData.size)
                                        color: theme.textMuted
                                        font.pixelSize: theme.fs(11)
                                        font.family: theme.fontFamily
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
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
