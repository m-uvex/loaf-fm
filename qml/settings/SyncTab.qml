import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Syncthing at a glance: the folders it keeps in sync, the devices it syncs
// with, and anything waiting to be accepted. Everything goes through
// Syncthing's own API, so its web page shows the same thing.
ColumnLayout {
    id: root

    property string searchQuery: ""

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var parts = searchQuery.toLowerCase().trim().split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1) return false;
        }
        return true;
    }

    readonly property bool matchFolders: matches("syncthing sync synced folders add share backup")
    readonly property bool matchDevices: matches("syncthing sync devices phone computer device id pair connect")
    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchFolders ? 1 : 0) + (matchDevices ? 1 : 0)) : 0

    property var info: ({})
    property bool loading: true
    readonly property bool running: info.running === true
    readonly property var folders: info.folders || []
    readonly property var devices: info.devices || []
    readonly property var pendingDevices: info.pendingDevices || []
    readonly property var pendingFolders: info.pendingFolders || []

    // Folder form: shown when adding, or prefilled from "Sync with Syncthing…".
    property bool addingFolder: false
    property string newFolderId: ""
    property var newFolderDevices: []
    property bool addingDevice: false
    property bool showingMyId: false
    property string editingSharesFor: ""

    Layout.fillWidth: true
    spacing: 16

    function refresh() { if (typeof core !== "undefined" && core) core.syncthing_overview(); }
    function act(action, args) {
        loading = true;
        core.syncthing_manage(action, JSON.stringify(args || {}));
    }
    function deviceName(id) {
        for (var i = 0; i < devices.length; ++i) if (devices[i].id === id) return devices[i].name;
        return id.substring(0, 7);
    }
    function folderState(f) {
        if (f.paused) return qsTr("Paused");
        if (f.errors > 0) return qsTr("%n error(s)", "", f.errors);
        if (f.state === "syncing" || f.state === "sync-preparing") return qsTr("Syncing %1%").arg(f.percent);
        if (f.state === "scanning") return qsTr("Checking for changes");
        if (f.state === "error") return qsTr("Stopped");
        return qsTr("Up to date");
    }
    function sharedWith(f) {
        if (!f.devices || f.devices.length === 0) return qsTr("Only on this computer");
        var names = f.devices.map(function (d) { return root.deviceName(d); });
        return qsTr("Shared with %1").arg(names.join(", "));
    }
    function toggle(list, id) {
        var out = list.slice();
        var i = out.indexOf(id);
        if (i >= 0) out.splice(i, 1); else out.push(id);
        return out;
    }
    function startAdding(path, label, id, devicesList) {
        addingFolder = true;
        folderPathField.text = path || "";
        folderNameField.text = label || "";
        newFolderId = id || "";
        newFolderDevices = devicesList || [];
        folderPathField.forceActiveFocus();
    }

    Connections {
        target: typeof core !== "undefined" ? core : null
        ignoreUnknownSignals: true
        function onSyncthing_overview_ready(json) {
            try { root.info = JSON.parse(json || "{}"); } catch (e) { root.info = {}; }
            root.loading = false;
        }
    }

    // A folder picked from "Sync with Syncthing…" in the file view.
    Connections {
        target: typeof window !== "undefined" ? window : null
        ignoreUnknownSignals: true
        function onSyncFolderRequestChanged() { root.takeRequest(); }
    }
    function takeRequest() {
        if (typeof window === "undefined" || !window.syncFolderRequest) return;
        var p = window.syncFolderRequest;
        window.syncFolderRequest = "";
        startAdding(p, p.split("/").filter(function (s) { return s.length > 0; }).pop() || "", "", []);
    }

    Component.onCompleted: { refresh(); takeRequest(); }
    Timer {
        interval: 4000
        running: root.visible && root.running
        repeat: true
        onTriggered: root.refresh()
    }

    // Not set up / not running.
    SettingCard {
        visible: !root.running && !root.loading && (root.matchFolders || root.matchDevices)
        title: qsTr("Syncthing")
        subtitle: root.info.installed
            ? qsTr("Syncthing isn't running right now.")
            : qsTr("Syncthing keeps folders the same on all your devices. Install it to use it here.")
        icon: "arrows-clockwise"

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Text {
                Layout.fillWidth: true
                text: root.info.error || ""
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
            }
            LoafButton {
                visible: root.info.installed === true
                text: qsTr("Start Syncthing")
                icon: "play"
                variant: "filled"
                onClicked: root.act("start", {})
            }
            LoafButton {
                text: qsTr("Check Again")
                icon: "arrow-clockwise"
                variant: "tonal"
                onClicked: { root.loading = true; root.refresh(); }
            }
        }
    }

    // Offers from other devices.
    SettingCard {
        visible: root.running && root.matchFolders && (root.pendingDevices.length + root.pendingFolders.length) > 0
        title: qsTr("Waiting for You")
        subtitle: qsTr("Other devices asking to sync with this computer")
        icon: "bell-ringing"

        Repeater {
            model: root.pendingDevices
            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                LoafListRow {
                    icon: "devices"
                    title: modelData.name || modelData.id.substring(0, 7)
                    subtitle: qsTr("Wants to connect to this computer")
                    LoafButton {
                        text: qsTr("Ignore")
                        variant: "text"
                        onClicked: root.act("dismiss_device", { id: modelData.id })
                    }
                    LoafButton {
                        text: qsTr("Add Device")
                        icon: "plus"
                        variant: "filled"
                        onClicked: root.act("add_device", { id: modelData.id, name: modelData.name })
                    }
                }
            }
        }
        Repeater {
            model: root.pendingFolders
            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                LoafListRow {
                    icon: "folder-simple-plus"
                    title: modelData.label
                    subtitle: qsTr("%1 wants to share this folder").arg(modelData.deviceName)
                    LoafButton {
                        text: qsTr("Ignore")
                        variant: "text"
                        onClicked: root.act("dismiss_folder", { id: modelData.id, device: modelData.device })
                    }
                    LoafButton {
                        text: qsTr("Accept…")
                        icon: "check"
                        variant: "filled"
                        onClicked: root.startAdding("~/Sync/" + modelData.label, modelData.label, modelData.id, [modelData.device])
                    }
                }
            }
        }
    }

    // Synced folders.
    SettingCard {
        visible: root.running && root.matchFolders
        title: qsTr("Synced Folders")
        subtitle: qsTr("Folders Syncthing keeps the same on your devices")
        icon: "folders"
        headerActions: LoafButton {
            text: qsTr("Add Folder")
            icon: "plus"
            variant: "tonal"
            visible: !root.addingFolder
            onClicked: root.startAdding("", "", "", [])
        }

        // The add form.
        ColumnLayout {
            visible: root.addingFolder
            Layout.fillWidth: true
            spacing: 10

            Text {
                text: root.newFolderId ? qsTr("Where should this folder go on this computer?") : qsTr("Pick a folder to keep in sync")
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                font.bold: true
            }
            LoafTextField {
                id: folderPathField
                Layout.fillWidth: true
                placeholderText: qsTr("Folder, like ~/Documents/Notes")
            }
            LoafTextField {
                id: folderNameField
                Layout.fillWidth: true
                placeholderText: qsTr("Name (optional)")
            }
            Text {
                visible: root.devices.length > 0
                text: qsTr("Share with")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
            }
            Flow {
                Layout.fillWidth: true
                spacing: 6
                Repeater {
                    model: root.devices
                    delegate: LoafCheckBox {
                        required property var modelData
                        text: modelData.name
                        checked: root.newFolderDevices.indexOf(modelData.id) >= 0
                        onClicked: root.newFolderDevices = root.toggle(root.newFolderDevices, modelData.id)
                    }
                }
            }
            Text {
                visible: root.devices.length === 0
                Layout.fillWidth: true
                text: qsTr("Add a device below to share this folder with it. It will still be watched on this computer.")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
            }
            RowLayout {
                Layout.fillWidth: true
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Cancel")
                    variant: "text"
                    onClicked: root.addingFolder = false
                }
                LoafButton {
                    text: root.newFolderId ? qsTr("Accept") : qsTr("Start Syncing")
                    icon: "check"
                    variant: "filled"
                    enabled: folderPathField.text.trim().length > 0
                    onClicked: {
                        root.act("add_folder", {
                            path: folderPathField.text,
                            label: folderNameField.text,
                            id: root.newFolderId,
                            devices: root.newFolderDevices
                        });
                        root.addingFolder = false;
                    }
                }
            }
        }

        Text {
            visible: root.folders.length === 0 && !root.addingFolder
            text: qsTr("Nothing is synced yet.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            font.italic: true
        }

        Repeater {
            model: root.folders
            delegate: Rectangle {
                id: folderCard
                required property var modelData
                readonly property var f: modelData
                readonly property bool editing: root.editingSharesFor === f.id
                readonly property bool busy: !f.paused && (f.state === "syncing" || f.state === "sync-preparing" || f.state === "scanning")
                readonly property bool bad: f.errors > 0 || f.state === "error"
                readonly property bool narrow: width < 620
                Layout.fillWidth: true
                Layout.topMargin: 6
                implicitHeight: cardCol.implicitHeight + 24
                radius: theme.radiusL
                color: cardHover.hovered ? theme.surfaceContainerHighest : theme.surfaceContainerHigh
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                HoverHandler { id: cardHover }

                ColumnLayout {
                    id: cardCol
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10

                    GridLayout {
                        Layout.fillWidth: true
                        columns: folderCard.narrow ? 1 : 4
                        columnSpacing: 14
                        rowSpacing: 10

                        // This computer.
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            spacing: 12
                            Item {
                                Layout.preferredWidth: 44
                                Layout.preferredHeight: 44
                                MaterialShape {
                                    id: localShape
                                    anchors.fill: parent
                                    shape: folderCard.bad ? MaterialShape.Pentagon
                                        : folderCard.f.paused ? MaterialShape.Square
                                        : cardHover.hovered ? MaterialShape.Cookie12Sided : MaterialShape.Cookie9Sided
                                    color: folderCard.bad ? theme.dangerContainer
                                        : folderCard.f.paused ? theme.surfaceContainerHighest : theme.primaryContainer
                                    animationDuration: theme.animate ? 400 : 0
                                    RotationAnimator on rotation {
                                        running: folderCard.busy && theme.animate && folderCard.visible
                                        from: 0; to: 360; duration: 6000; loops: Animation.Infinite
                                    }
                                }
                                LoafIcon {
                                    anchors.centerIn: parent
                                    size: 20
                                    name: folderCard.bad ? "warning" : folderCard.f.paused ? "pause" : "folder-simple"
                                    color: folderCard.bad ? theme.danger
                                        : folderCard.f.paused ? theme.textMuted : theme.primaryContainerFg
                                }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                Text {
                                    Layout.fillWidth: true
                                    text: folderCard.f.label
                                    color: theme.textMain
                                    font.pixelSize: theme.fs(14)
                                    font.weight: theme.fw(true)
                                    elide: Text.ElideRight
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: folderCard.f.path
                                    color: theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    text: qsTr("This computer · %1").arg(root.folderState(folderCard.f))
                                    color: folderCard.bad ? theme.danger : theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    font.weight: theme.fw(true)
                                }
                                UsageBar {
                                    visible: folderCard.busy && folderCard.f.percent < 100
                                    Layout.fillWidth: true
                                    Layout.topMargin: 2
                                    value: folderCard.f.percent / 100
                                    thickness: 4
                                }
                            }
                        }

                        // The link between the two sides.
                        Item {
                            visible: !folderCard.narrow
                            Layout.preferredWidth: 32
                            Layout.preferredHeight: 32
                            Layout.alignment: Qt.AlignVCenter
                            Rectangle {
                                anchors.fill: parent
                                radius: width / 2
                                color: theme.surfaceContainer
                            }
                            LoafIcon {
                                id: linkIcon
                                anchors.centerIn: parent
                                size: 16
                                name: "arrows-left-right"
                                color: folderCard.busy ? theme.primary : theme.textMuted
                                SequentialAnimation on x {
                                    running: folderCard.busy && theme.animate && folderCard.visible
                                    loops: Animation.Infinite
                                    NumberAnimation { from: linkIcon.x - 2; to: linkIcon.x + 2; duration: 600; easing.type: Easing.InOutSine }
                                    NumberAnimation { from: linkIcon.x + 2; to: linkIcon.x - 2; duration: 600; easing.type: Easing.InOutSine }
                                }
                            }
                        }

                        // The other devices.
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            spacing: 6
                            Text {
                                visible: (folderCard.f.remotes || []).length === 0
                                text: qsTr("Only on this computer")
                                color: theme.textMuted
                                font.pixelSize: theme.fs(12)
                            }
                            Repeater {
                                model: folderCard.f.remotes || []
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 10
                                    Rectangle {
                                        Layout.preferredWidth: 32
                                        Layout.preferredHeight: 32
                                        radius: modelData.connected ? theme.radiusM : width / 2
                                        color: modelData.connected ? theme.secondaryContainer : theme.surfaceContainer
                                        Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                                        LoafIcon {
                                            anchors.centerIn: parent
                                            size: 16
                                            name: "device-mobile"
                                            color: modelData.connected ? theme.secondaryContainerFg : theme.textMuted
                                        }
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.name
                                            color: theme.textMain
                                            font.pixelSize: theme.fs(13)
                                            font.weight: theme.fw(true)
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: !modelData.connected ? qsTr("Not connected")
                                                : modelData.completion >= 100 ? qsTr("Up to date")
                                                : qsTr("%1% there").arg(modelData.completion)
                                            color: theme.textMuted
                                            font.pixelSize: theme.fs(11)
                                        }
                                    }
                                }
                            }
                        }

                        // Options.
                        RowLayout {
                            Layout.alignment: folderCard.narrow ? Qt.AlignRight : (Qt.AlignRight | Qt.AlignVCenter)
                            spacing: 2
                            LoafButton {
                                icon: "folder-open"
                                variant: "ghost"
                                tooltipText: qsTr("Open")
                                Accessible.name: qsTr("Open folder")
                                onClicked: window.openInNewTab(folderCard.f.path)
                            }
                            LoafButton {
                                icon: "users-three"
                                variant: folderCard.editing ? "tonal" : "ghost"
                                visible: root.devices.length > 0
                                tooltipText: qsTr("Choose Devices")
                                Accessible.name: qsTr("Choose devices")
                                onClicked: root.editingSharesFor = folderCard.editing ? "" : folderCard.f.id
                            }
                            LoafButton {
                                icon: "arrows-clockwise"
                                variant: "ghost"
                                tooltipText: qsTr("Rescan Now")
                                Accessible.name: tooltipText
                                onClicked: root.act("rescan", { id: folderCard.f.id })
                            }
                            LoafButton {
                                icon: folderCard.f.paused ? "play" : "pause"
                                variant: "ghost"
                                tooltipText: folderCard.f.paused ? qsTr("Resume") : qsTr("Pause")
                                Accessible.name: tooltipText
                                onClicked: root.act(folderCard.f.paused ? "resume_folder" : "pause_folder", { id: folderCard.f.id })
                            }
                            LoafButton {
                                icon: "trash"
                                variant: "ghost"
                                tooltipText: qsTr("Stop Syncing")
                                Accessible.name: qsTr("Stop syncing")
                                onClicked: window.askConfirm(
                                    qsTr("Stop syncing “%1”?").arg(folderCard.f.label),
                                    qsTr("The files stay in %1. Other devices keep their copy too.").arg(folderCard.f.path),
                                    qsTr("Stop Syncing"),
                                    function () { root.act("remove_folder", { id: folderCard.f.id }); })
                            }
                        }
                    }

                    // Which devices get this folder.
                    Flow {
                        visible: folderCard.editing
                        Layout.fillWidth: true
                        spacing: 8
                        Repeater {
                            model: root.devices
                            delegate: Rectangle {
                                id: devChip
                                required property var modelData
                                readonly property bool on: (folderCard.f.devices || []).indexOf(modelData.id) >= 0
                                implicitWidth: devChipRow.implicitWidth + 28
                                implicitHeight: 34
                                radius: on ? theme.radiusM : height / 2
                                color: on ? theme.secondaryContainer : "transparent"
                                border.width: on ? 0 : 1
                                border.color: theme.outlineAlpha(theme.outline)
                                scale: devChipMouse.pressed ? 0.95 : 1.0
                                Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                                Accessible.role: Accessible.CheckBox
                                Accessible.name: modelData.name
                                Accessible.checked: on
                                Row {
                                    id: devChipRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    LoafIcon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        size: 16
                                        name: devChip.on ? "check" : "plus"
                                        color: devChip.on ? theme.secondaryContainerFg : theme.textMuted
                                    }
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: devChip.modelData.name
                                        color: devChip.on ? theme.secondaryContainerFg : theme.textMain
                                        font.pixelSize: theme.fs(13)
                                    }
                                }
                                MouseArea {
                                    id: devChipMouse
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.act("folder_devices", {
                                        id: folderCard.f.id,
                                        devices: root.toggle(folderCard.f.devices || [], devChip.modelData.id)
                                    })
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Devices.
    SettingCard {
        visible: root.running && root.matchDevices
        title: qsTr("Devices")
        subtitle: qsTr("Phones and computers this one syncs with")
        icon: "devices"
        headerActions: LoafButton {
            text: qsTr("Add Device")
            icon: "plus"
            variant: "tonal"
            visible: !root.addingDevice
            onClicked: { root.addingDevice = true; deviceIdField.forceActiveFocus(); }
        }

        LoafListRow {
            icon: "desktop"
            title: qsTr("This computer: %1").arg(root.info.myName || "")
            subtitle: qsTr("Give this ID to another device to connect them")
            LoafButton {
                text: root.showingMyId ? qsTr("Hide ID") : qsTr("Show ID")
                icon: "qr-code"
                variant: "tonal"
                onClicked: root.showingMyId = !root.showingMyId
            }
            LoafButton {
                icon: "copy"
                variant: "ghost"
                tooltipText: qsTr("Copy ID")
                Accessible.name: qsTr("Copy device ID")
                onClicked: {
                    nativeBridge.setClipboardText(root.info.myId || "");
                    window.toast("info", qsTr("Device ID copied"));
                }
            }
        }
        ColumnLayout {
            visible: root.showingMyId
            Layout.fillWidth: true
            spacing: 8
            LoafQrCode {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 200
                Layout.preferredHeight: 200
                matrix: root.showingMyId ? JSON.parse(core.qr_matrix_json(root.info.myId || "")) : ({ size: 0, bits: "" })
            }
            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: root.info.myId || ""
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
                font.family: theme.monoFont
                wrapMode: Text.WrapAnywhere
            }
        }

        ColumnLayout {
            visible: root.addingDevice
            Layout.fillWidth: true
            spacing: 10
            SettingDivider {}
            LoafTextField {
                id: deviceIdField
                Layout.fillWidth: true
                placeholderText: qsTr("The other device's ID")
            }
            LoafTextField {
                id: deviceNameField
                Layout.fillWidth: true
                placeholderText: qsTr("Name, like My Phone (optional)")
            }
            RowLayout {
                Layout.fillWidth: true
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Cancel")
                    variant: "text"
                    onClicked: root.addingDevice = false
                }
                LoafButton {
                    text: qsTr("Add Device")
                    icon: "check"
                    variant: "filled"
                    enabled: deviceIdField.text.trim().length > 0
                    onClicked: {
                        root.act("add_device", { id: deviceIdField.text, name: deviceNameField.text });
                        deviceIdField.text = "";
                        deviceNameField.text = "";
                        root.addingDevice = false;
                    }
                }
            }
        }

        Repeater {
            model: root.devices
            delegate: ColumnLayout {
                id: devRow
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                LoafListRow {
                    icon: "device-mobile"
                    title: modelData.name
                    subtitle: modelData.paused ? qsTr("Paused") : (modelData.connected ? qsTr("Connected") : qsTr("Not connected"))
                    LoafButton {
                        icon: "trash"
                        variant: "ghost"
                        tooltipText: qsTr("Remove")
                        Accessible.name: qsTr("Remove device")
                        onClicked: window.askConfirm(
                            qsTr("Remove “%1”?").arg(devRow.modelData.name),
                            qsTr("It stops syncing with this computer. No files are deleted."),
                            qsTr("Remove"),
                            function () { root.act("remove_device", { id: devRow.modelData.id }); })
                    }
                }
            }
        }
    }

    RowLayout {
        visible: root.running && root.info.url !== undefined
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Open Syncthing's Web Page")
            icon: "arrow-square-out"
            variant: "text"
            onClicked: core.open_uri(root.info.url)
        }
    }
}
