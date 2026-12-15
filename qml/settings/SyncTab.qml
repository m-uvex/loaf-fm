import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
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
                SettingDivider {}
                SettingRow {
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
                SettingDivider {}
                SettingRow {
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
            delegate: ColumnLayout {
                id: folderRow
                required property var modelData
                readonly property bool editing: root.editingSharesFor === modelData.id
                Layout.fillWidth: true
                spacing: 0
                SettingDivider {}
                SettingRow {
                    icon: modelData.paused ? "pause-circle" : (modelData.errors > 0 ? "warning-circle" : "folder-simple")
                    title: modelData.label + "  ·  " + root.folderState(modelData)
                    subtitle: modelData.path + "\n" + root.sharedWith(modelData)

                    LoafButton {
                        icon: "folder-open"
                        variant: "ghost"
                        tooltipText: qsTr("Open")
                        Accessible.name: qsTr("Open folder")
                        onClicked: window.openInNewTab(folderRow.modelData.path)
                    }
                    LoafButton {
                        icon: "share-network"
                        variant: "ghost"
                        visible: root.devices.length > 0
                        tooltipText: qsTr("Choose Devices")
                        Accessible.name: qsTr("Choose devices")
                        onClicked: root.editingSharesFor = folderRow.editing ? "" : folderRow.modelData.id
                    }
                    LoafButton {
                        icon: folderRow.modelData.paused ? "play" : "pause"
                        variant: "ghost"
                        tooltipText: folderRow.modelData.paused ? qsTr("Resume") : qsTr("Pause")
                        Accessible.name: tooltipText
                        onClicked: root.act(folderRow.modelData.paused ? "resume_folder" : "pause_folder", { id: folderRow.modelData.id })
                    }
                    LoafButton {
                        icon: "trash"
                        variant: "ghost"
                        tooltipText: qsTr("Stop Syncing")
                        Accessible.name: qsTr("Stop syncing")
                        onClicked: window.askConfirm(
                            qsTr("Stop syncing “%1”?").arg(folderRow.modelData.label),
                            qsTr("The files stay in %1. Other devices keep their copy too.").arg(folderRow.modelData.path),
                            qsTr("Stop Syncing"),
                            function () { root.act("remove_folder", { id: folderRow.modelData.id }); })
                    }
                }
                Flow {
                    visible: folderRow.editing
                    Layout.fillWidth: true
                    Layout.leftMargin: 40
                    Layout.bottomMargin: 10
                    spacing: 6
                    Repeater {
                        model: root.devices
                        delegate: LoafCheckBox {
                            required property var modelData
                            text: modelData.name
                            checked: (folderRow.modelData.devices || []).indexOf(modelData.id) >= 0
                            onClicked: root.act("folder_devices", {
                                id: folderRow.modelData.id,
                                devices: root.toggle(folderRow.modelData.devices || [], modelData.id)
                            })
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

        SettingRow {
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
                SettingDivider {}
                SettingRow {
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
