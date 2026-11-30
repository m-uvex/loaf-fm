import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import app.loaf

// Properties: a header with the icon (click to change it) and the name
// (editable), then General, Details (media and document metadata),
// Permissions, Open With and Checksums.
LoafDialog {
    id: dlg
    dialogWidth: Math.min(window.width - 80, 560)

    property var paths: []
    property var info: ({})
    property string sizeText: ""
    property var dirSize: null
    property int tab: 0
    property var apps: []
    property string defaultApp: ""
    property var details: []
    property bool detailsLoading: false
    property bool detailsLoaded: false
    // Editable permission bits (owner, group, others) x (r, w, x).
    property int mode: 0
    property bool recursive: false
    property bool checksumLoading: false
    property string md5Text: ""
    property string sha256Text: ""
    property string checksumError: ""
    property string compareHash: ""
    readonly property bool multiple: paths.length > 1
    readonly property bool isFile: !multiple && info.is_dir !== true
    readonly property string sizeKey: "props:" + paths.join("\n")

    function reloadInfo() {
        info = multiple ? ({}) : JSON.parse(core.get_item_info(paths[0]) || "{}");
        mode = (info.mode_bits || 0) & 0o777;
        nameField.text = info.name || "";
    }

    function showFor(list) {
        paths = list;
        tab = 0;
        recursive = false;
        sizeText = "";
        dirSize = null;
        details = [];
        detailsLoading = false;
        detailsLoaded = false;
        checksumLoading = false;
        md5Text = "";
        sha256Text = "";
        checksumError = "";
        compareHash = "";
        reloadInfo();
        apps = [];
        defaultApp = "";
        if (isFile) {
            apps = JSON.parse(core.open_with_apps(list[0]) || "[]");
            defaultApp = core.default_app_for(list[0]);
        }
        if (multiple || info.is_dir) {
            sizeText = qsTr("Calculating…");
            core.start_dir_size(sizeKey, JSON.stringify(list));
        }
        open();
    }

    function rename() {
        var name = nameField.text.trim();
        if (multiple || name.length === 0 || name === info.name)
            return;
        var err = core.rename_item(paths[0], name);
        if (err.length > 0) {
            window.toast("error", err);
            nameField.text = info.name || "";
            return;
        }
        paths = [info.parent.replace(/\/$/, "") + "/" + name];
        reloadInfo();
    }

    function absoluteTime(ts) {
        if (!ts || ts <= 0)
            return "-";
        var loc = Qt.locale();
        var d = new Date(ts * 1000);
        return loc.toString(d, loc.dateFormat(Locale.ShortFormat)) + "  " + loc.toString(d, loc.timeFormat(Locale.ShortFormat));
    }

    function accessText() {
        if (info.readable && info.writable) return qsTr("Read and write");
        if (info.readable) return qsTr("Read only");
        if (info.writable) return qsTr("Write only");
        return qsTr("No access");
    }

    function openTab(v) {
        tab = v;
        if (v === 1 && !detailsLoaded && !detailsLoading) {
            detailsLoading = true;
            core.start_item_details(paths[0]);
        }
        if (v === 4 && isFile && !checksumLoading && md5Text.length === 0 && checksumError.length === 0) {
            checksumLoading = true;
            nativeBridge.computeChecksums(paths[0]);
        }
    }

    Connections {
        target: core
        function onDir_size_ready(key, json) {
            if (key === dlg.sizeKey) {
                dlg.dirSize = JSON.parse(json);
                dlg.sizeText = dlg.dirSize.text;
            }
        }
        function onItem_details_ready(path, json) {
            if (dlg.paths.length === 1 && path === dlg.paths[0]) {
                dlg.details = JSON.parse(json);
                dlg.detailsLoading = false;
                dlg.detailsLoaded = true;
            }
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

    FileDialog {
        id: iconPicker
        title: qsTr("Choose an Icon")
        currentFolder: dlg.info.parent ? "file://" + encodeURI(dlg.info.parent) : ""
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.webp *.svg *.gif *.bmp *.ico)")]
        onAccepted: {
            var err = core.set_custom_icon(dlg.paths[0], selectedFile.toString());
            if (err.length > 0) {
                window.toast("error", err);
                return;
            }
            dlg.reloadInfo();
            window.refreshPanes();
        }
    }

    // Header: icon, name and a one-line summary.
    RowLayout {
        Layout.fillWidth: true
        spacing: 16

        Item {
            id: iconTile
            Layout.preferredWidth: 72
            Layout.preferredHeight: 72
            Layout.alignment: Qt.AlignTop
            readonly property bool editable: !dlg.multiple && dlg.info.writable === true
            readonly property bool hasImage: !dlg.multiple && thumb.status === Image.Ready && (thumb.implicitWidth > 1 || thumb.implicitHeight > 1)

            Rectangle {
                anchors.fill: parent
                radius: theme.radiusL
                color: theme.surfaceContainerHighest
                clip: true

                LoafIcon {
                    visible: !iconTile.hasImage
                    anchors.centerIn: parent
                    name: dlg.multiple ? "files" : (dlg.info.icon || "file")
                    size: 40
                    color: theme.tintIcon(dlg.info.is_dir === true) ? theme.iconColorValue : theme.textMain
                }
                Image {
                    id: thumb
                    anchors.fill: parent
                    visible: iconTile.hasImage
                    source: !dlg.multiple && (dlg.info.thumb_id || "").length > 0 ? "image://thumb/" + dlg.info.thumb_id + "/cover/round" : ""
                    sourceSize.width: 144
                    sourceSize.height: 144
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                }
                Rectangle {
                    anchors.fill: parent
                    visible: iconTile.editable && iconMouse.containsMouse
                    color: Qt.rgba(0, 0, 0, 0.45)
                    LoafIcon { anchors.centerIn: parent; name: "pencil-simple"; size: 24; color: "white" }
                }
            }
            MouseArea {
                id: iconMouse
                anchors.fill: parent
                enabled: iconTile.editable
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: iconPicker.open()
                Accessible.name: qsTr("Change icon")
                Accessible.role: Accessible.Button
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6

            LoafTextField {
                id: nameField
                visible: !dlg.multiple
                Layout.fillWidth: true
                readOnly: dlg.info.writable !== true && !dlg.multiple
                placeholderText: qsTr("Name")
                font.pixelSize: theme.fs(15)
                onAccepted: dlg.rename()
                onActiveFocusChanged: if (!activeFocus) dlg.rename()
            }
            Text {
                visible: dlg.multiple
                text: qsTr("%n item(s)", "", dlg.paths.length)
                color: theme.textMain
                font.pixelSize: theme.fs(18)
                font.bold: true
            }
            Text {
                Layout.fillWidth: true
                text: dlg.multiple ? dlg.sizeText
                    : [dlg.info.is_dir ? theme.categoryName("folder") : (dlg.info.type || ""),
                       dlg.info.is_dir ? (dlg.dirSize ? qsTr("%n item(s)", "", dlg.dirSize.items) : "") : (dlg.info.size_str || "").split(" (")[0]]
                        .filter(function (s) { return s.length > 0; }).join("  ·  ")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                elide: Text.ElideRight
            }
            RowLayout {
                visible: iconTile.editable
                spacing: 6
                LoafButton {
                    text: qsTr("Change Icon…")
                    variant: "tonal"
                    onClicked: iconPicker.open()
                }
                LoafButton {
                    visible: (dlg.info.custom_icon || "").length > 0
                    text: qsTr("Reset Icon")
                    variant: "text"
                    onClicked: {
                        core.clear_custom_icon(dlg.paths[0]);
                        dlg.reloadInfo();
                        window.refreshPanes();
                    }
                }
            }
        }
    }

    LoafSegmented {
        visible: !dlg.multiple
        Layout.fillWidth: true
        options: dlg.info.is_dir
            ? [{ value: 0, label: qsTr("General") }, { value: 2, label: qsTr("Permissions") }]
            : [{ value: 0, label: qsTr("General") }, { value: 1, label: qsTr("Details") }, { value: 2, label: qsTr("Permissions") }, { value: 3, label: qsTr("Open With"), shortLabel: qsTr("Apps") }, { value: 4, label: qsTr("Checksums"), shortLabel: qsTr("Hash") }]
        value: dlg.tab
        onSelected: function(v) { dlg.openTab(v); }
    }

    component Section: Text {
        color: theme.primary
        font.pixelSize: theme.fs(11)
        font.bold: true
        Layout.topMargin: 4
    }
    component Key: Text {
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        Layout.alignment: Qt.AlignTop
        Layout.preferredWidth: 110
    }
    component Val: TextEdit {
        color: theme.textMain
        font.pixelSize: theme.fs(12)
        Layout.fillWidth: true
        wrapMode: Text.WrapAnywhere
        textFormat: Text.PlainText
        readOnly: true
        selectByMouse: true
        selectionColor: theme.primary
        selectedTextColor: theme.primaryFg
    }

    // General
    ScrollView {
        visible: dlg.tab === 0
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(generalCol.implicitHeight, window.height * 0.55)
        contentWidth: availableWidth
        clip: true

        ColumnLayout {
            id: generalCol
            width: parent.width
            spacing: 6

            Section { text: qsTr("FILE") }
            GridLayout {
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 14
                rowSpacing: 6

                Key { text: qsTr("Type"); visible: !dlg.multiple }
                Val { text: dlg.info.is_dir ? theme.categoryName("folder") : (dlg.info.type || "-"); visible: !dlg.multiple }

                Key { text: qsTr("MIME type"); visible: !dlg.multiple }
                Val { text: dlg.info.mime || "-"; visible: !dlg.multiple; font.family: theme.monoFont }

                Key { text: qsTr("Size") }
                Val { text: dlg.sizeText.length > 0 ? dlg.sizeText : (dlg.info.size_str || "-") }

                Key { text: qsTr("Size on disk"); visible: dlg.isFile }
                Val { text: dlg.info.size_on_disk_str || "-"; visible: dlg.isFile }

                Key { text: qsTr("Location"); visible: !dlg.multiple }
                Val { text: dlg.info.parent || "-"; visible: !dlg.multiple }

                Key { text: qsTr("Link to"); visible: dlg.info.is_symlink === true }
                Val { text: dlg.info.link_target || ""; visible: dlg.info.is_symlink === true }
            }

            Section { text: qsTr("DATES"); visible: !dlg.multiple }
            GridLayout {
                visible: !dlg.multiple
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 14
                rowSpacing: 6
                Repeater {
                    model: [
                        { k: qsTr("Created"), ts: dlg.info.created_ts },
                        { k: qsTr("Modified"), ts: dlg.info.modified_ts },
                        { k: qsTr("Accessed"), ts: dlg.info.accessed_ts }
                    ]
                    delegate: Key { required property var modelData; text: modelData.k; Layout.row: index; Layout.column: 0; required property int index }
                }
                Repeater {
                    model: [dlg.info.created_ts, dlg.info.modified_ts, dlg.info.accessed_ts]
                    delegate: Val {
                        required property var modelData
                        required property int index
                        Layout.row: index
                        Layout.column: 1
                        text: (modelData || 0) > 0 ? dlg.absoluteTime(modelData) + "  (" + theme.relativeTime(modelData) + ")" : qsTr("Unknown")
                    }
                }
            }

            Section { text: qsTr("STORAGE"); visible: !dlg.multiple }
            GridLayout {
                visible: !dlg.multiple
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 14
                rowSpacing: 6

                Key { text: qsTr("Free space") }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    Val { text: (dlg.info.total_space || "").length > 0 ? qsTr("%1 free of %2").arg(dlg.info.free_space).arg(dlg.info.total_space) : (dlg.info.free_space || "-") }
                    UsageBar {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 10
                        value: dlg.info.used_fraction || 0
                        barColor: (dlg.info.used_fraction || 0) > 0.9 ? theme.danger : theme.primary
                    }
                }

                Key { text: qsTr("File system") }
                Val { text: dlg.info.fs_type || "-" }

                Key { text: qsTr("Mounted at") }
                Val { text: dlg.info.mount_point || "-" }

                Key { text: qsTr("Device") }
                Val { text: dlg.info.device || "-" }
            }

            Section { text: qsTr("ADVANCED"); visible: !dlg.multiple }
            GridLayout {
                visible: !dlg.multiple
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 14
                rowSpacing: 6

                Key { text: qsTr("Your access") }
                Val { text: dlg.accessText() }

                Key { text: qsTr("Hidden") }
                Val { text: dlg.info.is_hidden ? qsTr("Yes") : qsTr("No") }

                Key { text: qsTr("Inode") }
                Val { text: String(dlg.info.inode || "-"); font.family: theme.monoFont }

                Key { text: qsTr("Hard links"); visible: dlg.isFile }
                Val { text: String(dlg.info.hard_links || "-"); visible: dlg.isFile }
            }
        }
    }

    // Details: media, photo and document metadata.
    ColumnLayout {
        visible: dlg.tab === 1 && dlg.isFile
        Layout.fillWidth: true
        spacing: 6

        Text {
            visible: dlg.detailsLoading
            text: qsTr("Reading metadata…")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        Text {
            visible: dlg.detailsLoaded && dlg.details.length === 0
            text: qsTr("No extra metadata found for this file.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
        ScrollView {
            visible: dlg.details.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(detailsGrid.implicitHeight, window.height * 0.55)
            contentWidth: availableWidth
            clip: true
            GridLayout {
                id: detailsGrid
                width: parent.width
                columns: 2
                columnSpacing: 14
                rowSpacing: 6
                Repeater {
                    model: dlg.details
                    delegate: Key {
                        required property var modelData
                        required property int index
                        Layout.row: index
                        Layout.column: 0
                        text: modelData.label
                    }
                }
                Repeater {
                    model: dlg.details
                    delegate: Val {
                        required property var modelData
                        required property int index
                        Layout.row: index
                        Layout.column: 1
                        text: modelData.value
                    }
                }
            }
        }
    }

    ColumnLayout {
        visible: dlg.tab === 2 && !dlg.multiple
        Layout.fillWidth: true
        spacing: 10

        RowLayout {
            spacing: 18
            Repeater {
                model: [{ k: qsTr("Owner"), v: dlg.info.owner }, { k: qsTr("Group"), v: dlg.info.group }, { k: qsTr("Mode"), v: dlg.info.mode_str }]
                delegate: ColumnLayout {
                    required property var modelData
                    spacing: 1
                    Text { text: modelData.k; color: theme.textMuted; font.pixelSize: theme.fs(11) }
                    Text { text: modelData.v || "-"; color: theme.textMain; font.pixelSize: theme.fs(13); font.family: modelData.k === qsTr("Mode") ? theme.monoFont : theme.fontFamily }
                }
            }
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

        LoafCheckBox {
            visible: dlg.info.is_dir === true
            enabled: dlg.info.is_owner === true
            text: qsTr("Apply to everything inside")
            checked: dlg.recursive
            onToggled: dlg.recursive = checked
        }

        LoafButton {
            text: qsTr("Apply Permissions")
            variant: "tonal"
            enabled: dlg.info.is_owner === true && (dlg.mode !== (dlg.info.mode_bits & 0o777) || dlg.recursive)
            onClicked: {
                var err = core.set_permissions(dlg.paths[0], dlg.mode | (dlg.info.mode_bits & 0o7000), dlg.recursive);
                if (err.length > 0) {
                    window.toast("error", err);
                } else {
                    window.toast("info", qsTr("Permissions updated"));
                    dlg.info = JSON.parse(core.get_item_info(dlg.paths[0]) || "{}");
                    dlg.mode = (dlg.info.mode_bits || 0) & 0o777;
                }
            }
        }
    }

    ColumnLayout {
        visible: dlg.tab === 3 && !dlg.multiple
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
        visible: dlg.tab === 4 && !dlg.multiple && !dlg.info.is_dir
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
