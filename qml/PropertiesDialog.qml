import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Properties: General (name, sizes, dates, trash origin, disk usage),
// Permissions (owner, group, rwx bits and presets), Open With, Checksums,
// Metadata (EXIF, dimensions, duration), Sharing and Emblems. The tab bar is
// always visible: tabs that do not apply stay present but disabled, with the
// reason spelled out underneath.
LoafDialog {
    id: dlg
    dialogWidth: Math.min(window.width - 80, 480)

    property var paths: []
    property var info: ({})
    property string sizeText: ""
    property int tab: 0
    property var apps: []
    property string defaultApp: ""
    property string nameText: ""
    property string nameError: ""
    property var shareDevices: []
    property var shareRemotes: []
    property var activeShares: []
    property bool starredValue: false
    // Editable permission bits (owner, group, others) x (r, w, x).
    property int mode: 0
    property bool recursive: false
    property bool checksumLoading: false
    property string md5Text: ""
    property string sha256Text: ""
    property string checksumError: ""
    property string compareHash: ""
    property var metadata: ({})
    property bool metadataLoading: false
    property bool starred: false
    readonly property bool multiple: paths.length > 1
    readonly property string sizeKey: "props:" + paths.join("\n")

    title: multiple ? qsTr("%n item(s)", "", paths.length) : (info.name || qsTr("Properties"))

    function isTabDisabled(v) {
        if (v === 1 || v === 2 || v === 3 || v === 4)
            return dlg.multiple;
        if ((v === 2 || v === 3 || v === 4) && dlg.info.is_dir === true)
            return true;
        return false;
    }

    function tabOptions() {
        return [
            { value: 0, label: qsTr("General"), shortLabel: qsTr("Info") },
            { value: 1, label: qsTr("Permissions"), shortLabel: qsTr("Perms"), disabled: isTabDisabled(1) },
            { value: 2, label: qsTr("Open With"), shortLabel: qsTr("Open"), disabled: isTabDisabled(2) },
            { value: 3, label: qsTr("Checksums"), shortLabel: qsTr("Hash"), disabled: isTabDisabled(3) },
            { value: 4, label: qsTr("Metadata"), shortLabel: qsTr("Meta"), disabled: isTabDisabled(4) },
            { value: 5, label: qsTr("Sharing"), shortLabel: qsTr("Share") },
            { value: 6, label: qsTr("Emblems"), shortLabel: qsTr("Stars") }
        ];
    }

    // LoafSegmented has no tooltip on disabled segments, so spell the reason
    // out directly under the bar instead of hiding the tabs.
    readonly property string disabledReasonText: {
        if (dlg.multiple)
            return qsTr("Permissions, Open With, Checksums and Metadata need a single item.");
        if (dlg.info.is_dir === true)
            return qsTr("Open With, Checksums and Metadata need a single file.");
        return "";
    }

    function refreshInfo() {
        if (dlg.multiple)
            return;
        dlg.info = JSON.parse(core.get_item_info(dlg.paths[0]) || "{}");
        dlg.mode = (dlg.info.mode_bits || 0) & 0o777;
        dlg.nameText = dlg.info.name || "";
        dlg.starredValue = dlg.info.starred === true;
    }

    function refreshShares() {
        dlg.activeShares = JSON.parse(core.list_shares_json() || "[]");
    }

    titleButton: Component {
        LoafButton {
            icon: "star"
            variant: dlg.starred ? "tonal" : "text"
            checked: dlg.starred
            enabled: !dlg.multiple
            accessibleName: dlg.starred ? qsTr("Unstar item") : qsTr("Star item")
            tooltipText: accessibleName
            onClicked: core.set_starred(JSON.stringify(dlg.paths), !dlg.starred)
        }
    }

    function showFor(list) {
        paths = list;
        tab = 0;
        recursive = false;
        sizeText = "";
        checksumLoading = false;
        md5Text = "";
        sha256Text = "";
        checksumError = "";
        compareHash = "";
        nameError = "";
        metadata = ({});
        metadataLoading = false;
        starred = !multiple && core.is_starred(list[0]);
        info = multiple ? ({}) : JSON.parse(core.get_item_info(list[0]) || "{}");
        mode = (info.mode_bits || 0) & 0o777;
        nameText = info.name || "";
        starredValue = info.starred === true;
        apps = [];
        defaultApp = "";
        if (!multiple && !info.is_dir) {
            apps = JSON.parse(core.open_with_apps(list[0]) || "[]");
            defaultApp = core.default_app_for(list[0]);
        }
        shareDevices = JSON.parse(core.share_devices_json() || "[]");
        shareRemotes = JSON.parse(core.share_remotes_json() || "[]");
        refreshShares();
        var needsMeasure = multiple || info.is_dir;
        if (needsMeasure) {
            sizeText = qsTr("Calculating…");
            core.start_dir_size(sizeKey, JSON.stringify(list));
        }
        open();
    }

    function applyName() {
        var next = dlg.nameText.trim();
        if (dlg.multiple || next.length === 0 || next === dlg.info.name)
            return;
        var err = core.rename_item(dlg.paths[0], next);
        if (err.length > 0) {
            dlg.nameError = err;
            window.toast("error", err);
        } else {
            dlg.nameError = "";
            refreshInfo();
            window.toast("info", qsTr("Name updated"));
        }
    }

    function applyPreset(preset) {
        var base = dlg.info.is_dir ? 0o755 : 0o644;
        if (preset === "private")
            base = dlg.info.is_dir ? 0o700 : 0o600;
        else if (preset === "readonly")
            base = dlg.info.is_dir ? 0o555 : 0o444;
        var err = core.set_permissions(dlg.paths[0], base | (dlg.info.mode_bits & 0o7000), dlg.recursive);
        if (err.length > 0) {
            window.toast("error", err);
        } else {
            refreshInfo();
            window.toast("info", qsTr("Permissions updated"));
        }
    }

    function applyMode() {
        var err = core.set_permissions(dlg.paths[0], dlg.mode | (dlg.info.mode_bits & 0o7000), dlg.recursive);
        if (err.length > 0) {
            window.toast("error", err);
        } else {
            refreshInfo();
            window.toast("info", qsTr("Permissions updated"));
        }
    }

    function applyStar(on) {
        core.set_starred(JSON.stringify(dlg.paths), on);
        dlg.starredValue = on;
        if (!dlg.multiple)
            refreshInfo();
    }

    Connections {
        target: core
        function onDir_size_ready(key, json) {
            if (key === dlg.sizeKey)
                dlg.sizeText = JSON.parse(json).text;
        }
        function onShare_link_ready() { dlg.refreshShares(); }
        function onShare_link_error(message) { dlg.nameError = message; }
        function onStarred_changed() {
            if (!dlg.multiple && dlg.paths.length === 1)
                dlg.starred = core.is_starred(dlg.paths[0]);
        }
    }

    Connections {
        target: nativeBridge
        function onChecksumsReady(path, md5, sha256, error) {
            if (dlg.paths.length === 1 && path === dlg.paths[0]) {
                dlg.checksumLoading = false;
                dlg.md5Text = md5;
                dlg.sha256Text = sha256;
                dlg.checksumError = error;
            }
        }
    }

    Connections {
        target: core
        function onMetadata_ready(key, json) {
            if (key === dlg.sizeKey) {
                dlg.metadata = JSON.parse(json || "{}");
                dlg.metadataLoading = false;
            }
        }
    }

    LoafSegmented {
        Layout.fillWidth: true
        options: dlg.tabOptions()
        value: dlg.tab
        onSelected: function(v) {
            if (dlg.isTabDisabled(v))
                return;
            dlg.tab = v;
            if (v === 3 && !dlg.multiple && !dlg.info.is_dir && !dlg.checksumLoading && dlg.md5Text.length === 0 && dlg.checksumError.length === 0) {
                dlg.checksumLoading = true;
                nativeBridge.computeChecksums(dlg.paths[0]);
            }
            if (v === 4 && !dlg.multiple && !dlg.info.is_dir && !dlg.metadata.rows && !dlg.metadataLoading) {
                dlg.metadataLoading = true;
                core.start_metadata(dlg.sizeKey, dlg.paths[0]);
            }
            if (v === 5)
                dlg.refreshShares();
        }
    }

    Text {
        visible: dlg.disabledReasonText.length > 0
        text: dlg.disabledReasonText
        color: theme.textMuted
        font.pixelSize: theme.fs(11)
        wrapMode: Text.Wrap
        Layout.fillWidth: true
        Accessible.role: Accessible.StaticText
    }

    GridLayout {
        visible: dlg.tab === 0
        Layout.fillWidth: true
        columns: 2
        columnSpacing: 14
        rowSpacing: 8

        component Key: Text {
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            Layout.alignment: Qt.AlignTop | Qt.AlignRight
        }
        component Val: Text {
            color: theme.textMain
            font.pixelSize: theme.fs(12)
            Layout.fillWidth: true
            wrapMode: Text.WrapAnywhere
            textFormat: Text.PlainText
        }

        Key { text: qsTr("Name"); visible: !dlg.multiple }
        RowLayout {
            visible: !dlg.multiple
            Layout.fillWidth: true
            spacing: 6
            LoafTextField {
                Layout.fillWidth: true
                text: dlg.nameText
                onTextChanged: dlg.nameText = text
                onAccepted: dlg.applyName()
                Accessible.name: qsTr("Name")
            }
            LoafButton {
                text: qsTr("Rename")
                variant: "tonal"
                enabled: dlg.nameText.trim().length > 0 && dlg.nameText !== dlg.info.name
                onClicked: dlg.applyName()
            }
        }
        Text {
            visible: dlg.nameError.length > 0
            text: dlg.nameError
            color: theme.danger
            font.pixelSize: theme.fs(11)
            wrapMode: Text.Wrap
            Layout.columnSpan: 2
            Layout.fillWidth: true
        }

        Key { text: qsTr("Type"); visible: !dlg.multiple }
        Val { text: ((dlg.info.is_dir ? theme.categoryName("folder") : (dlg.info.type || "-")) + (dlg.info.mime && !dlg.info.is_dir ? "  (" + dlg.info.mime + ")" : "")); visible: !dlg.multiple }

        Key { text: qsTr("Size") }
        Val { text: dlg.sizeText.length > 0 ? dlg.sizeText : (dlg.info.size_str || "-") }

        Key { text: qsTr("Size on disk"); visible: !dlg.multiple && !dlg.info.is_dir }
        Val { text: dlg.info.size_on_disk_str || "-"; visible: !dlg.multiple && !dlg.info.is_dir }

        ColumnLayout {
            visible: !dlg.multiple && Number(dlg.info.disk_total_bytes) > 0
            Layout.columnSpan: 2
            Layout.fillWidth: true
            spacing: 4
            Text {
                text: qsTr("Disk usage  ·  %1 free").arg(dlg.info.free_space || "-")
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
            }
            UsageBar {
                value: Number(dlg.info.disk_used_ratio) || 0
                wavy: false
                Layout.preferredHeight: 6
            }
        }

        Key { text: qsTr("Contents"); visible: !dlg.multiple && dlg.info.is_dir === true }
        Val { text: qsTr("%n item(s)", "", dlg.info.items || 0); visible: !dlg.multiple && dlg.info.is_dir === true }

        Key { text: qsTr("Location"); visible: !dlg.multiple }
        Val { text: dlg.info.parent || "-"; visible: !dlg.multiple }

        Key { text: qsTr("Original Folder"); visible: (dlg.info.trash_original || "").length > 0 }
        Val { text: dlg.info.trash_original || ""; visible: (dlg.info.trash_original || "").length > 0 }

        Key { text: qsTr("Trashed On"); visible: (dlg.info.trashed_on || "").length > 0 }
        Val { text: dlg.info.trashed_on || ""; visible: (dlg.info.trashed_on || "").length > 0 }

        Key { text: qsTr("Link to"); visible: dlg.info.is_symlink === true }
        Val { text: dlg.info.link_target || ""; visible: dlg.info.is_symlink === true }

        Key { text: qsTr("Modified"); visible: !dlg.multiple }
        Val { text: theme.relativeTime(dlg.info.modified_ts || 0); visible: !dlg.multiple }

        Key { text: qsTr("Accessed"); visible: !dlg.multiple }
        Val { text: theme.relativeTime(dlg.info.accessed_ts || 0); visible: !dlg.multiple }

        Key { text: qsTr("Created"); visible: !dlg.multiple }
        Val { text: theme.relativeTime(dlg.info.created_ts || 0); visible: !dlg.multiple }

        Text {
            visible: dlg.info.is_executable === true
            text: qsTr("This file is executable. Only run files you trust.")
            color: theme.danger
            font.pixelSize: theme.fs(11)
            wrapMode: Text.Wrap
            Layout.columnSpan: 2
            Layout.fillWidth: true
        }
    }

    ColumnLayout {
        visible: dlg.tab === 1 && !dlg.multiple
        Layout.fillWidth: true
        spacing: 10

        Text {
            text: qsTr("Owner: %1    Group: %2").arg(dlg.info.owner || "-").arg(dlg.info.group || "-")
            color: theme.textMain
            font.pixelSize: theme.fs(12)
        }
        Text {
            visible: dlg.info.is_owner !== true
            text: qsTr("Only the owner can change these permissions.")
            color: theme.danger
            font.pixelSize: theme.fs(11)
        }

        ColumnLayout {
            spacing: 2
            enabled: dlg.info.is_owner === true

            RowLayout {
                spacing: 0
                Item { Layout.preferredWidth: 70; height: 1 }
                Repeater {
                    model: [qsTr("Read"), qsTr("Write"), dlg.info.is_dir ? qsTr("Open") : qsTr("Run")]
                    delegate: Text {
                        required property string modelData
                        Layout.preferredWidth: 64
                        horizontalAlignment: Text.AlignHCenter
                        text: modelData
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                    }
                }
            }

            Repeater {
                model: [
                    { label: qsTr("Owner"), shift: 6 },
                    { label: qsTr("Group"), shift: 3 },
                    { label: qsTr("Others"), shift: 0 }
                ]
                delegate: RowLayout {
                    id: permRow
                    required property var modelData
                    spacing: 0
                    Text {
                        text: permRow.modelData.label
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        Layout.preferredWidth: 70
                    }
                    Repeater {
                        model: [4, 2, 1]
                        delegate: Item {
                            required property int modelData
                            readonly property int bit: modelData << permRow.modelData.shift
                            Layout.preferredWidth: 64
                            implicitHeight: 30
                            LoafCheckBox {
                                anchors.centerIn: parent
                                checked: (dlg.mode & parent.bit) !== 0
                                onToggled: dlg.mode = checked ? (dlg.mode | parent.bit) : (dlg.mode & ~parent.bit)
                                Accessible.name: permRow.modelData.label
                            }
                        }
                    }
                }
            }
        }

        Text {
            text: qsTr("Mode: %1").arg(("000" + dlg.mode.toString(8)).slice(-3))
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.monoFont
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            enabled: dlg.info.is_owner === true
            Repeater {
                model: [
                    { id: "default", label: qsTr("Default") },
                    { id: "private", label: qsTr("Private") },
                    { id: "readonly", label: qsTr("Read-only") }
                ]
                delegate: LoafButton {
                    required property var modelData
                    text: modelData.label
                    variant: "tonal"
                    onClicked: dlg.applyPreset(modelData.id)
                }
            }
        }

        LoafCheckBox {
            visible: dlg.info.is_dir === true
            enabled: dlg.info.is_owner === true
            text: qsTr("Apply to everything inside")
            checked: dlg.recursive
            onToggled: dlg.recursive = checked
        }

        LoafButton {
            text: qsTr("Apply Permissions")
            variant: "filled"
            enabled: dlg.info.is_owner === true && (dlg.mode !== (dlg.info.mode_bits & 0o777) || dlg.recursive)
            onClicked: dlg.applyMode()
        }
    }

    ColumnLayout {
        visible: dlg.tab === 2 && !dlg.multiple
        Layout.fillWidth: true
        spacing: 6

        Text {
            text: qsTr("Default application for %1").arg(dlg.info.type || qsTr("this type"))
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(260, contentHeight)
            clip: true
            model: dlg.apps
            ScrollBar.vertical: ScrollBar {}
            delegate: LoafRadio {
                required property var modelData
                width: ListView.view.width
                text: modelData.name
                checked: modelData.id === dlg.defaultApp
                onClicked: {
                    core.set_default_app(dlg.paths[0], modelData.id);
                    dlg.defaultApp = modelData.id;
                }
            }
        }
        Text {
            visible: dlg.apps.length === 0
            text: qsTr("No installed application declares support for this file type.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
    }

    ColumnLayout {
        visible: dlg.tab === 3 && !dlg.multiple && !dlg.info.is_dir
        Layout.fillWidth: true
        spacing: 10

        Text {
            visible: dlg.checksumLoading
            text: qsTr("Calculating MD5 and SHA-256…")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }

        Text {
            visible: !dlg.checksumLoading && dlg.checksumError.length > 0
            text: dlg.checksumError
            color: theme.danger
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        ColumnLayout {
            visible: !dlg.checksumLoading && dlg.md5Text.length > 0
            Layout.fillWidth: true
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "MD5"; color: theme.textMuted; font.pixelSize: theme.fs(12); Layout.preferredWidth: 56 }
                Text {
                    text: dlg.md5Text
                    color: theme.textMain
                    font.pixelSize: theme.fs(11)
                    font.family: theme.monoFont
                    wrapMode: Text.WrapAnywhere
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                }
                LoafButton {
                    text: qsTr("Copy")
                    variant: "tonal"
                    onClicked: { nativeBridge.setClipboardText(dlg.md5Text); window.toast("info", qsTr("MD5 copied")); }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "SHA-256"; color: theme.textMuted; font.pixelSize: theme.fs(12); Layout.preferredWidth: 56 }
                Text {
                    text: dlg.sha256Text
                    color: theme.textMain
                    font.pixelSize: theme.fs(11)
                    font.family: theme.monoFont
                    wrapMode: Text.WrapAnywhere
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                }
                LoafButton {
                    text: qsTr("Copy")
                    variant: "tonal"
                    onClicked: { nativeBridge.setClipboardText(dlg.sha256Text); window.toast("info", qsTr("SHA-256 copied")); }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                LoafTextField {
                    Layout.fillWidth: true
                    placeholderText: qsTr("Paste expected MD5 or SHA-256 to verify…")
                    text: dlg.compareHash
                    onTextChanged: dlg.compareHash = text
                }
                Text {
                    readonly property string trimmed: dlg.compareHash.trim().toLowerCase()
                    readonly property bool isMatch: trimmed.length > 0 && (trimmed === dlg.md5Text || trimmed === dlg.sha256Text)
                    visible: trimmed.length > 0
                    text: isMatch ? qsTr("Match") : qsTr("Mismatch")
                    color: isMatch ? theme.primary : theme.danger
                    font.pixelSize: theme.fs(12)
                    font.bold: true
                }
            }
        }
    }

    ColumnLayout {
        visible: dlg.tab === 4 && !dlg.multiple
        Layout.fillWidth: true
        spacing: 10

        Text {
            visible: dlg.metadataLoading
            text: qsTr("Reading metadata…")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }

        Text {
            visible: !dlg.metadataLoading && (!dlg.metadata.rows || dlg.metadata.rows.length === 0)
            text: qsTr("No metadata was found for this file.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        Text {
            visible: !dlg.metadataLoading && dlg.metadata.source === "built-in"
            text: qsTr("Install exiftool for full camera and media details.")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        Repeater {
            model: dlg.metadata.rows || []
            delegate: RowLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 12
                Text {
                    text: modelData.label
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                    Layout.preferredWidth: 100
                    elide: Text.ElideRight
                }
                Text {
                    text: modelData.value
                    color: theme.textMain
                    font.pixelSize: theme.fs(12)
                    Layout.fillWidth: true
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                }
            }
        }
    }

    ColumnLayout {
        visible: dlg.tab === 5
        Layout.fillWidth: true
        spacing: 8

        Text {
            text: qsTr("Share these items with nearby devices, or create a link.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }

        LoafButton {
            text: qsTr("Share files…")
            variant: "filled"
            onClicked: {
                core.start_share(JSON.stringify(dlg.paths));
                window.toast("info", qsTr("Preparing share link…"));
            }
        }

        Text {
            visible: dlg.activeShares.length > 0
            text: qsTr("Active links")
            color: theme.textMain
            font.bold: true
            font.pixelSize: theme.fs(12)
        }
        ListView {
            visible: dlg.activeShares.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: 110
            clip: true
            model: dlg.activeShares
            ScrollBar.vertical: ScrollBar {}
            delegate: RowLayout {
                required property var modelData
                width: ListView.view.width
                spacing: 6
                Text {
                    Layout.fillWidth: true
                    text: modelData.url || ""
                    color: theme.primary
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideRight
                    wrapMode: Text.NoWrap
                    MouseArea {
                        anchors.fill: parent
                        onClicked: nativeBridge.setClipboardText(modelData.url || "")
                    }
                }
                LoafButton {
                    text: qsTr("Stop")
                    variant: "text"
                    onClicked: {
                        core.stop_share(modelData.id || "");
                        dlg.refreshShares();
                    }
                }
            }
        }

        Text {
            text: qsTr("Nearby devices")
            color: theme.textMain
            font.bold: true
            font.pixelSize: theme.fs(12)
        }
        Repeater {
            model: dlg.shareDevices
            delegate: LoafButton {
                required property var modelData
                Layout.fillWidth: true
                text: qsTr("Send to %1").arg(modelData.name || modelData.id || "")
                variant: "tonal"
                onClicked: core.share_to_kdeconnect(modelData.id || "", JSON.stringify(dlg.paths))
            }
        }
        Text {
            visible: dlg.shareDevices.length === 0
            text: qsTr("No nearby devices found.")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
        }

        Text {
            visible: dlg.shareRemotes.length > 0 && !dlg.multiple
            text: qsTr("Cloud remotes")
            color: theme.textMain
            font.bold: true
            font.pixelSize: theme.fs(12)
        }
        Repeater {
            model: dlg.multiple ? [] : dlg.shareRemotes
            delegate: LoafButton {
                required property var modelData
                Layout.fillWidth: true
                text: qsTr("Upload to %1").arg(modelData)
                variant: "tonal"
                onClicked: core.rclone_action("copy_to_remote", dlg.paths[0], modelData)
            }
        }
    }

    ColumnLayout {
        visible: dlg.tab === 6
        Layout.fillWidth: true
        spacing: 8

        Text {
            text: qsTr("Emblems mark items for quick filtering in the Starred view.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
        LoafCheckBox {
            text: qsTr("Starred")
            checked: dlg.starredValue
            onToggled: dlg.applyStar(checked)
            Accessible.name: qsTr("Starred")
        }
        Text {
            visible: dlg.multiple
            text: qsTr("The star applies to all %n selected items.", "", dlg.paths.length)
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Close")
            variant: "filled"
            onClicked: dlg.close()
        }
    }
}
