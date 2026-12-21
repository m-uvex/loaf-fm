import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

ColumnLayout {
    id: root

    property string searchQuery: ""
    signal openNetworkEditorRequested(var profile)
    signal removeNetworkDriveRequested(string id, string label)

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var parts = q.split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1) {
                return false;
            }
        }
        return true;
    }

    readonly property bool matchSaved: matches("saved drives network shares storage connect mount remote host server edit rename remove")
    readonly property bool matchDiscovery: matches("auto discovery scan network servers find detect lan avahi mdns bonjour netbios ws-discovery")
    readonly property bool matchCloud: matches("cloud accounts rclone gnome google drive dropbox onedrive nextcloud box pcloud yandex remote")
    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchSaved ? 1 : 0) + (matchDiscovery ? 1 : 0) + (matchCloud ? 1 : 0))
        : 0

    readonly property var profiles: {
        if (typeof core !== "undefined" && core && (core.network_profiles_json || core.smb_profiles_json)) {
            try {
                return JSON.parse(core.network_profiles_json || core.smb_profiles_json || "[]");
            } catch (e) {
                return [];
            }
        }
        return [];
    }

    readonly property var discovered: {
        if (typeof core !== "undefined" && core && core.smb_discovered_json) {
            try {
                return JSON.parse(core.smb_discovered_json || "[]");
            } catch (e) {
                return [];
            }
        }
        return [];
    }

    readonly property bool scanning: typeof core !== "undefined" && core && core.smb_discovery_scanning === true
    readonly property bool discoveryEnabled: theme.smbAutoDiscovery

    function serverSubtitle(entry) {
        var parts = [];
        if (entry.server && entry.server !== entry.name)
            parts.push(entry.server);
        if (entry.address && entry.address !== entry.server)
            parts.push(entry.address);
        return parts.join("  ·  ");
    }

    function addShare(server, share) {
        if (typeof core !== "undefined" && core && share)
            core.add_smb_discovered(server, share);
    }

    function connectDiscovered(entry) {
        if (!entry) return;
        if (entry.shares && entry.shares.length > 0) {
            addShare(entry.server, entry.shares[0]);
        } else {
            root.openNetworkEditorRequested({
                server: entry.server || "",
                name: entry.name || entry.server || ""
            });
        }
    }

    function openRename(drive) {
        renamePrompt.targetDrive = drive;
        renamePrompt.initialText = drive.label || drive.name || "";
        renamePrompt.open();
    }

    Layout.fillWidth: true
    spacing: 16

    function driveUri(d) {
        var srv = d.server || "";
        if (d.port && d.port > 0)
            srv += ":" + d.port;
        var sh = d.share || "";
        if (sh && sh.indexOf("/") !== 0)
            sh = "/" + sh;
        var user = d.username ? (d.username + "@") : "";
        return "//" + user + srv + sh;
    }

    function driveSubtitle(d) {
        var parts = [driveUri(d)];
        if (d.connected && d.protocol === "smb" && Number(d.total_bytes) > 0)
            parts.push(qsTr("%1 free of %2").arg(d.free_str || "").arg(d.total_str || ""));
        else if (!d.connected)
            parts.push(qsTr("Offline"));
        return parts.join("  ·  ");
    }

    // Saved drives
    // Cloud accounts: rclone remotes and GNOME Online Accounts, managed
    // here; the dialog only adds them.
    property var cloudAccounts: []
    property bool rcloneInstalled: true
    property bool gnomeAvailable: true
    property string cloudConfirmId: ""
    function refreshCloud() { core.cloud_accounts(); }
    Component.onCompleted: refreshCloud()
    Connections {
        target: core
        function onCloud_accounts_ready(json) {
            try {
                var data = JSON.parse(json);
                root.cloudAccounts = data.accounts || [];
                root.rcloneInstalled = !!data.rclone;
                root.gnomeAvailable = !!data.gnome;
            } catch (e) {}
        }
        // Connecting or disconnecting changes the drive list.
        function onDrives_jsonChanged() { root.refreshCloud(); }
    }
    Timer { id: cloudConfirmReset; interval: 3000; onTriggered: root.cloudConfirmId = "" }
    function removeCloud(a) {
        if (root.cloudConfirmId !== a.source + a.id) {
            root.cloudConfirmId = a.source + a.id;
            cloudConfirmReset.restart();
            return;
        }
        root.cloudConfirmId = "";
        core.cloud_remove(a.source, a.id);
    }
    function cloudSubtitle(a) {
        if (a.source === "gnome") {
            if (a.attention) return qsTr("%1 · sign in again in GNOME Settings").arg(a.service);
            if (!a.files) return qsTr("%1 · files are off in GNOME Settings").arg(a.service);
            return qsTr("%1 · through GNOME").arg(a.service);
        }
        return a.mounted ? qsTr("%1 · connected").arg(a.service) : a.service;
    }

    SettingCard {
        visible: root.matchCloud
        title: qsTr("Cloud Accounts")
        subtitle: qsTr("Google Drive, OneDrive, Dropbox, GNOME accounts and more")
        icon: "cloud"
        headerActions: LoafButton {
            text: qsTr("Add Account")
            icon: "plus"
            variant: "tonal"
            onClicked: window.openLazy(cloudAccountsLoader, "openFor", [])
        }

        Text {
            visible: root.cloudAccounts.length === 0
            Layout.fillWidth: true
            text: !root.rcloneInstalled && !root.gnomeAvailable
                ? qsTr("No accounts yet. Adding one needs rclone or GNOME Settings, and neither is installed.")
                : !root.rcloneInstalled
                    ? qsTr("No accounts yet. rclone isn't installed, so only GNOME accounts can be added until it is.")
                    : qsTr("No accounts yet. Add one to sign in through your browser; it shows up here and in the sidebar.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }

        Repeater {
            model: root.cloudAccounts
            delegate: ColumnLayout {
                id: cloudRow
                required property var modelData
                readonly property bool confirming: root.cloudConfirmId === modelData.source + modelData.id
                Layout.fillWidth: true
                spacing: 0
                SettingDivider {}
                SettingRow {
                    title: cloudRow.modelData.name
                    subtitle: cloudRow.confirming
                        ? (cloudRow.modelData.source === "gnome"
                            ? qsTr("Click Remove again to remove it from GNOME too")
                            : qsTr("Click Remove again to remove it"))
                        : root.cloudSubtitle(cloudRow.modelData)
                    LoafButton {
                        visible: cloudRow.modelData.source === "rclone" ? cloudRow.modelData.mounted : !!cloudRow.modelData.files
                        icon: "folder-open"
                        variant: "ghost"
                        tooltipText: qsTr("Open")
                        Accessible.name: qsTr("Open %1").arg(cloudRow.modelData.name)
                        onClicked: cloudRow.modelData.source === "rclone"
                            ? window.openInNewTab(cloudRow.modelData.path)
                            : core.cloud_open_gnome(cloudRow.modelData.files)
                    }
                    LoafButton {
                        visible: cloudRow.modelData.source === "rclone"
                        text: cloudRow.modelData.mounted ? qsTr("Disconnect") : qsTr("Connect")
                        icon: cloudRow.modelData.mounted ? "eject" : "plug"
                        variant: cloudRow.modelData.mounted ? "text" : "tonal"
                        onClicked: cloudRow.modelData.mounted
                            ? core.unmount_drive(cloudRow.modelData.device)
                            : core.mount_drive(cloudRow.modelData.device)
                    }
                    LoafButton {
                        text: qsTr("Remove")
                        icon: "trash"
                        variant: cloudRow.confirming ? "tonal" : "text"
                        onClicked: root.removeCloud(cloudRow.modelData)
                    }
                }
            }
        }
    }

    SettingCard {
        visible: root.matchSaved
        title: qsTr("Saved Drives")
        subtitle: qsTr("Network shares and remote storage you have added")
        icon: "hard-drives"

        SettingRow {
            icon: "plus-circle"
            title: root.profiles.length === 0 ? qsTr("No saved drives yet") : qsTr("Add a drive")
            subtitle: qsTr("SMB, SFTP, WebDAV or cloud storage")

            LoafButton {
                text: qsTr("Add Drive")
                icon: "plus"
                variant: "filled"
                onClicked: root.openNetworkEditorRequested({})
            }
        }

        Repeater {
            model: root.profiles

            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 0

                SettingDivider {}

                SettingRow {
                    icon: modelData.icon || "hard-drives"
                    title: modelData.label || qsTr("Network Drive")
                    subtitle: root.driveSubtitle(modelData)

                    LoafButton {
                        icon: "tag"
                        variant: "text"
                        Accessible.name: qsTr("Rename drive")
                        tooltipText: qsTr("Rename")
                        onClicked: root.openRename(modelData)
                    }

                    LoafButton {
                        icon: "pencil-simple"
                        variant: "text"
                        Accessible.name: qsTr("Edit drive")
                        tooltipText: qsTr("Edit")
                        onClicked: root.openNetworkEditorRequested(modelData)
                    }

                    LoafButton {
                        icon: "trash"
                        variant: "text"
                        Accessible.name: qsTr("Remove drive")
                        tooltipText: qsTr("Remove")
                        onClicked: root.removeNetworkDriveRequested(modelData.id, modelData.label)
                    }

                    LoafButton {
                        text: modelData.connected ? qsTr("Disconnect") : qsTr("Connect")
                        icon: modelData.connected ? "plug-slash" : "plug"
                        variant: modelData.connected ? "tonal" : "filled"
                        onClicked: {
                            if (typeof core === "undefined" || !core) return;
                            if (modelData.connected)
                                core.disconnect_network(modelData.id);
                            else
                                core.connect_network(modelData.id, "", false);
                        }
                    }
                }
            }
        }
    }

    // Discovery
    SettingCard {
        visible: root.matchDiscovery
        title: qsTr("Auto Discovery")
        subtitle: qsTr("Find shared drives on your local network")
        icon: "broadcast"

        SettingRow {
            icon: "broadcast"
            title: qsTr("Scan the local network")
            subtitle: !root.discoveryEnabled
                ? qsTr("Off. Turn on to look for NAS and shared folders on your LAN")
                : (root.scanning ? qsTr("Scanning…")
                : (root.discovered.length === 0
                    ? qsTr("Nothing found. Check that file sharing is on, then scan again")
                    : qsTr("%n device(s) found", "", root.discovered.length)))

            LoafButton {
                id: refreshDiscoveryBtn
                visible: root.discoveryEnabled
                icon: "arrows-clockwise"
                variant: "text"
                enabled: !root.scanning
                Accessible.name: qsTr("Scan network now")
                tooltipText: qsTr("Scan again")
                onClicked: if (typeof core !== "undefined" && core) core.refresh_smb_discovery()

                RotationAnimation {
                    target: refreshDiscoveryBtn
                    property: "rotation"
                    from: 0
                    to: 360
                    duration: 800
                    loops: Animation.Infinite
                    running: root.scanning
                    onRunningChanged: if (!running) refreshDiscoveryBtn.rotation = 0
                }
            }

            LoafSwitch {
                checked: theme.smbAutoDiscovery
                Accessible.name: qsTr("Auto discovery")
                onToggled: function(c) { theme.smbAutoDiscovery = c; }
            }
        }

        Repeater {
            model: root.discoveryEnabled ? root.discovered : []

            delegate: ColumnLayout {
                required property var modelData
                readonly property var entry: modelData
                Layout.fillWidth: true
                spacing: 0
                opacity: entry.ignored ? 0.55 : 1.0

                SettingDivider {}

                SettingRow {
                    icon: entry.ignored ? "eye-slash" : "network"
                    title: entry.name || entry.server || qsTr("Network Device")
                    subtitle: root.serverSubtitle(entry)

                    // Each share gets a one-click add; servers without a
                    // share list go through the editor instead.
                    Repeater {
                        model: !entry.ignored && entry.shares ? entry.shares : []
                        delegate: LoafButton {
                            required property string modelData
                            text: modelData
                            icon: "plus"
                            variant: "tonal"
                            onClicked: root.addShare(entry.server, modelData)
                        }
                    }

                    LoafButton {
                        icon: entry.ignored ? "eye" : "eye-slash"
                        variant: "text"
                        Accessible.name: entry.ignored ? qsTr("Show drive") : qsTr("Ignore drive")
                        tooltipText: entry.ignored ? qsTr("Restore") : qsTr("Ignore")
                        onClicked: {
                            if (typeof core === "undefined" || !core) return;
                            if (entry.ignored)
                                core.unignore_smb_server(entry.server);
                            else
                                core.ignore_smb_server(entry.server);
                        }
                    }

                    LoafButton {
                        visible: !entry.ignored && (!entry.shares || entry.shares.length === 0)
                        text: qsTr("Connect")
                        icon: "plug"
                        variant: "filled"
                        onClicked: root.connectDiscovered(entry)
                    }
                }
            }
        }
    }

    // Single dialog for quick rename
    LoafTextPrompt {
        id: renamePrompt
        title: qsTr("Rename Drive")
        label: qsTr("Display name:")
        confirmText: qsTr("Save")
        property var targetDrive: null

        onAccepted: function(newName) {
            if (!targetDrive || !newName.trim()) return;
            var d = targetDrive;
            if (typeof core !== "undefined" && core) {
                core.save_network_profile(
                    d.id,
                    d.protocol || "smb",
                    newName.trim(),
                    d.server || "",
                    d.share || "",
                    d.username || "",
                    d.domain || "",
                    d.port || 0,
                    d.ssl !== undefined ? d.ssl : true
                );
            }
            if (typeof window !== "undefined" && window.toast)
                window.toast("info", qsTr("Drive renamed"));
        }
    }
}
