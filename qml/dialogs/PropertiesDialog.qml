import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Properties: a hero card with the icon (click to change it), the editable
// name and quick facts, then tabs for General, Details (media and document
// metadata), Permissions, Open With and Checksums. Content sits on grouped
// cards like the Settings pages.
LoafDialog {
    id: dlg
    dialogWidth: Math.min(window.width - 64, 640)
    // Clicking outside closes it too, like a dismissible sheet.
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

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
        if (info.readable && info.writable)
            return qsTr("Read and write");
        if (info.readable)
            return qsTr("Read only");
        if (info.writable)
            return qsTr("Write only");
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
            NativeBridge.computeChecksums(paths[0]);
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
        target: NativeBridge
        function onChecksumsReady(path, md5, sha256, error) {
            if (dlg.paths.length === 1 && path === dlg.paths[0]) {
                dlg.checksumLoading = false;
                dlg.md5Text = md5;
                dlg.sha256Text = sha256;
                dlg.checksumError = error;
            }
        }
    }

    Loader {
        id: iconPickerLoader
        active: false
        sourceComponent: IconPickerDialog {
            onChanged: dlg.reloadInfo()
        }
        Connections {
            target: iconPickerLoader.item
            ignoreUnknownSignals: true
            function onClosed() {
                iconPickerUnload.restart();
            }
        }
        Timer {
            id: iconPickerUnload
            interval: 1500
            onTriggered: if (iconPickerLoader.item && !iconPickerLoader.item.visible)
                iconPickerLoader.active = false
        }
    }

    readonly property bool hasCustomIcon: (info.custom_icon || "").length > 0
    readonly property var iconSpec: (info.custom_icon_spec || "").length > 0 ? JSON.parse(info.custom_icon_spec) : null
    readonly property bool canEdit: !multiple && info.writable === true
    readonly property var tabs: {
        var t = [
            {
                value: 0,
                label: qsTr("Overview"),
                icon: "info"
            }
        ];
        if (!multiple)
            t.push({
                value: 5,
                label: qsTr("Storage"),
                icon: "hard-drives"
            });
        if (isFile)
            t.push({
                value: 1,
                label: qsTr("Details"),
                icon: "list-bullets"
            });
        if (!multiple)
            t.push({
                value: 2,
                label: qsTr("Permissions"),
                icon: "lock"
            });
        if (isFile) {
            t.push({
                value: 3,
                label: qsTr("Open With"),
                icon: "app-window"
            });
            t.push({
                value: 4,
                label: qsTr("Checksums"),
                icon: "fingerprint"
            });
        }
        return t;
    }

    component SectionTitle: Text {
        color: theme.primary
        font.pixelSize: theme.fs(12)
        font.bold: true
        Layout.leftMargin: 4
        Layout.topMargin: 6
    }

    // One key/value line inside a card. The value is selectable.
    component InfoRow: Item {
        id: infoRow
        property string label: ""
        property string value: ""
        property string note: ""
        property bool mono: false
        Layout.fillWidth: true
        implicitHeight: Math.max(36, valueCol.implicitHeight + 12)

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 16

            Text {
                text: infoRow.label
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                Layout.preferredWidth: 128
                Layout.alignment: Qt.AlignVCenter
                elide: Text.ElideRight
            }
            ColumnLayout {
                id: valueCol
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 1
                TextEdit {
                    Layout.fillWidth: true
                    text: infoRow.value.length > 0 ? infoRow.value : "–"
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                    font.family: infoRow.mono ? theme.monoFont : Qt.application.font.family
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                    readOnly: true
                    selectByMouse: true
                    selectionColor: theme.primary
                    selectedTextColor: theme.primaryFg
                }
                Text {
                    visible: infoRow.note.length > 0
                    text: infoRow.note
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                }
            }
        }
    }

    // Small summary tile under the hero.
    component StatTile: Rectangle {
        id: tile
        property string icon: ""
        property string label: ""
        property string value: ""
        property int shape: MaterialShape.Cookie9Sided
        property color tone: theme.primaryContainer
        property color toneFg: theme.primaryContainerFg
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        implicitHeight: 76
        radius: theme.radiusL
        color: theme.surfaceContainer
        border.width: 1
        border.color: theme.outlineAlpha(theme.borderSubtle)

        RowLayout {
            anchors.fill: parent
            anchors.margins: 14
            spacing: 12
            Item {
                Layout.preferredWidth: 36
                Layout.preferredHeight: 36
                MaterialShape {
                    anchors.fill: parent
                    shape: tile.shape
                    color: tile.tone
                }
                LoafIcon {
                    anchors.centerIn: parent
                    name: tile.icon
                    size: 18
                    color: tile.toneFg
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Text {
                    Layout.fillWidth: true
                    text: tile.value
                    color: theme.textMain
                    font.pixelSize: theme.fs(15)
                    font.bold: true
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    text: tile.label
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideRight
                }
            }
        }
    }

    // Read / Write / Run toggle for one permission bit. Round when off,
    // squarer and filled when on (M3 Expressive toggle shape).
    component PermChip: Rectangle {
        id: chip
        property string label: ""
        property string icon: ""
        property bool checked: false
        signal toggled
        implicitHeight: 36
        implicitWidth: chipRow.implicitWidth + 28
        radius: chipMouse.pressed ? theme.scaledRadius(8) : (checked ? theme.scaledRadius(12) : height / 2)
        color: checked ? theme.primary : (chipMouse.containsMouse ? theme.hoverOverlay : theme.surfaceContainerHighest)
        opacity: enabled ? 1 : 0.5
        Behavior on radius {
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

        RowLayout {
            id: chipRow
            anchors.centerIn: parent
            spacing: 6
            LoafIcon {
                name: chip.checked ? "check" : chip.icon
                size: 16
                color: chip.checked ? theme.primaryFg : theme.textMain
            }
            Text {
                text: chip.label
                color: chip.checked ? theme.primaryFg : theme.textMain
                font.pixelSize: theme.fs(12)
                font.bold: chip.checked
            }
        }
        MouseArea {
            id: chipMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: chip.toggled()
        }
        Accessible.role: Accessible.CheckBox
        Accessible.name: chip.label
        Accessible.checked: chip.checked
    }

    // Hero: icon, name, quick facts and icon actions.
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: heroRow.implicitHeight + 32
        radius: theme.radiusXl
        color: theme.surfaceContainer
        border.width: 1
        border.color: theme.outlineAlpha(theme.borderSubtle)

        RowLayout {
            id: heroRow
            anchors.fill: parent
            anchors.margins: 16
            spacing: 20

            Item {
                id: iconTile
                Layout.preferredWidth: 112
                Layout.preferredHeight: 112
                Layout.alignment: Qt.AlignVCenter
                readonly property bool hasImage: !dlg.multiple && thumb.status === Image.Ready && (thumb.implicitWidth > 1 || thumb.implicitHeight > 1)
                readonly property bool hot: dlg.canEdit && iconMouse.containsMouse

                MaterialShape {
                    anchors.fill: parent
                    visible: !iconTile.hasImage
                    shape: iconTile.hot ? MaterialShape.Sunny : MaterialShape.Cookie12Sided
                    color: dlg.info.is_dir ? theme.primaryContainer : theme.tertiaryContainer
                    animationDuration: theme.animate ? 450 : 0
                    rotation: iconTile.hot ? 20 : 0
                    Behavior on rotation {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springDefault
                            damping: theme.springDefaultDamping
                        }
                    }
                }
                LoafIcon {
                    visible: !iconTile.hasImage && !(dlg.iconSpec && dlg.iconSpec.kind === "theme")
                    anchors.centerIn: parent
                    name: dlg.multiple ? "files" : (dlg.iconSpec && dlg.iconSpec.kind === "glyph" ? dlg.iconSpec.name : (dlg.info.icon || "file"))
                    weight: dlg.iconSpec && dlg.iconSpec.kind === "glyph" ? (dlg.iconSpec.weight || "") : ""
                    size: 48
                    color: dlg.iconSpec && dlg.iconSpec.color ? dlg.iconSpec.color : (dlg.info.is_dir ? theme.primaryContainerFg : theme.textMain)
                }
                Image {
                    visible: !iconTile.hasImage && !!dlg.iconSpec && dlg.iconSpec.kind === "theme"
                    anchors.centerIn: parent
                    width: 56
                    height: 56
                    source: dlg.iconSpec && dlg.iconSpec.kind === "theme" ? window.systemIcon(dlg.iconSpec.name) : ""
                    sourceSize.width: 112
                    sourceSize.height: 112
                    fillMode: Image.PreserveAspectFit
                }
                Rectangle {
                    anchors.fill: parent
                    visible: iconTile.hasImage
                    radius: iconTile.hot ? theme.scaledRadius(40) : theme.radiusXl
                    color: theme.surfaceContainerHighest
                    clip: true
                    Behavior on radius {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springFast
                            damping: theme.springFastDamping
                        }
                    }
                    Image {
                        id: thumb
                        anchors.fill: parent
                        source: !dlg.multiple && (dlg.info.thumb_id || "").length > 0 ? "image://thumb/" + dlg.info.thumb_id + "/cover/round" : ""
                        sourceSize.width: 224
                        sourceSize.height: 224
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                    }
                }
                // Edit badge.
                Rectangle {
                    visible: dlg.canEdit
                    width: 36
                    height: 36
                    radius: iconTile.hot ? theme.scaledRadius(12) : 18
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.rightMargin: -2
                    anchors.bottomMargin: -2
                    color: theme.primary
                    border.width: 3
                    border.color: theme.surfaceContainer
                    scale: iconTile.hot ? 1.08 : 1.0
                    Behavior on radius {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springFast
                            damping: theme.springFastDamping
                        }
                    }
                    Behavior on scale {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springFast
                            damping: theme.springFastDamping
                        }
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: "pencil-simple"
                        size: 16
                        color: theme.primaryFg
                    }
                }
                MouseArea {
                    id: iconMouse
                    anchors.fill: parent
                    enabled: dlg.canEdit
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        iconPickerUnload.stop();
                        iconPickerLoader.active = true;
                        if (iconPickerLoader.item)
                            iconPickerLoader.item.showFor(dlg.paths[0], dlg.info);
                    }
                    Accessible.name: qsTr("Change icon")
                    Accessible.role: Accessible.Button
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 10

                // Name: reads like a title, edits in place.
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 44
                    visible: !dlg.multiple
                    radius: theme.radiusM
                    color: nameField.activeFocus ? theme.surfaceContainerHighest : (nameHover.hovered && dlg.canEdit ? theme.hoverOverlay : "transparent")
                    border.width: nameField.activeFocus ? 2 : 0
                    border.color: theme.primary
                    Behavior on color {
                        enabled: theme.animate
                        ColorAnimation {
                            duration: theme.durationFast
                        }
                    }
                    HoverHandler {
                        id: nameHover
                    }

                    TextInput {
                        id: nameField
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 36
                        verticalAlignment: TextInput.AlignVCenter
                        readOnly: !dlg.canEdit
                        color: theme.textMain
                        font.pixelSize: theme.fs(20)
                        font.bold: true
                        clip: true
                        selectByMouse: true
                        selectionColor: theme.primary
                        selectedTextColor: theme.primaryFg
                        onAccepted: {
                            dlg.rename();
                            focus = false;
                        }
                        onActiveFocusChanged: if (!activeFocus)
                            dlg.rename()
                        Keys.onEscapePressed: {
                            text = dlg.info.name || "";
                            focus = false;
                        }
                    }
                    LoafIcon {
                        visible: dlg.canEdit && !nameField.activeFocus
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        name: "pencil-simple"
                        size: 16
                        color: theme.textMuted
                        opacity: nameHover.hovered ? 1 : 0.5
                    }
                }
                Text {
                    visible: dlg.multiple
                    text: qsTr("%n item(s)", "", dlg.paths.length)
                    color: theme.textMain
                    font.pixelSize: theme.fs(20)
                    font.bold: true
                    Layout.leftMargin: 10
                }

                // Quick facts as pills.
                Flow {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    spacing: 6
                    Repeater {
                        model: {
                            if (dlg.multiple)
                                return [dlg.sizeText];
                            var f = [dlg.info.is_dir ? theme.categoryName("folder") : (dlg.info.type || "")];
                            if (dlg.info.is_dir && dlg.dirSize)
                                f.push(qsTr("%n item(s)", "", dlg.dirSize.items));
                            else if (!dlg.info.is_dir)
                                f.push((dlg.info.size_str || "").split(" (")[0]);
                            if (dlg.info.is_symlink)
                                f.push(qsTr("Link"));
                            if (dlg.info.is_hidden)
                                f.push(qsTr("Hidden"));
                            return f.filter(function (x) {
                                return x.length > 0;
                            });
                        }
                        delegate: Rectangle {
                            required property string modelData
                            required property int index
                            implicitHeight: 26
                            implicitWidth: pillText.implicitWidth + 20
                            radius: 13
                            color: index === 0 ? theme.secondaryContainer : theme.surfaceContainerHighest
                            Text {
                                id: pillText
                                anchors.centerIn: parent
                                text: parent.modelData
                                color: parent.index === 0 ? theme.secondaryContainerFg : theme.textMain
                                font.pixelSize: theme.fs(11)
                                font.bold: parent.index === 0
                            }
                        }
                    }
                }
            }
        }
    }

    LoafSegmented {
        visible: dlg.tabs.length > 1
        Layout.fillWidth: true
        options: dlg.tabs
        value: dlg.tab
        onSelected: function (v) {
            dlg.openTab(v);
        }
    }

    // Tab content scrolls inside a fixed-height area so switching tabs
    // doesn't make the dialog jump around.
    ScrollView {
        id: body
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(window.height * 0.52, 460)
        contentWidth: availableWidth
        clip: true

        Loader {
            id: tabBodyLoader
            width: body.availableWidth
            active: dlg.opened
            sourceComponent: {
                switch (dlg.tab) {
                case 0:
                    return overviewTabComp;
                case 1:
                    return detailsTabComp;
                case 2:
                    return permissionsTabComp;
                case 3:
                    return openWithTabComp;
                case 4:
                    return checksumsTabComp;
                case 5:
                    return storageTabComp;
                default:
                    return overviewTabComp;
                }
            }
        }
    }

    Component {
        id: overviewTabComp
        // Overview
        ColumnLayout {
            width: body.availableWidth
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                StatTile {
                    icon: "hard-drives"
                    label: dlg.isFile ? qsTr("Size") : qsTr("Total size")
                    value: dlg.isFile ? (dlg.info.size_str || "").split(" (")[0] : (dlg.dirSize ? dlg.sizeText.split(" (")[0].split(",")[0] : qsTr("Calculating…"))
                }
                StatTile {
                    icon: dlg.isFile ? "database" : "files"
                    label: dlg.isFile ? qsTr("On disk") : qsTr("Items inside")
                    value: dlg.isFile ? (dlg.info.size_on_disk_str || "–") : (dlg.dirSize ? String(dlg.dirSize.items) : "…")
                    shape: MaterialShape.Clover4Leaf
                    tone: theme.secondaryContainer
                    toneFg: theme.secondaryContainerFg
                }
                StatTile {
                    visible: !dlg.multiple
                    icon: dlg.info.icon || "file"
                    label: (dlg.info.mime || "").length > 0 ? dlg.info.mime : qsTr("Type")
                    value: dlg.info.is_dir ? theme.categoryName("folder") : (dlg.info.type || "–")
                    shape: MaterialShape.SoftBurst
                    tone: theme.tertiaryContainer
                    toneFg: theme.textMain
                }
            }

            RowLayout {
                visible: !dlg.multiple
                Layout.fillWidth: true
                spacing: 8
                Repeater {
                    model: [
                        {
                            label: qsTr("Created"),
                            ts: dlg.info.created_ts || 0,
                            icon: "plus-circle",
                            shape: MaterialShape.Cookie6Sided
                        },
                        {
                            label: qsTr("Modified"),
                            ts: dlg.info.modified_ts || 0,
                            icon: "pencil-simple",
                            shape: MaterialShape.Cookie9Sided
                        },
                        {
                            label: qsTr("Opened"),
                            ts: dlg.info.accessed_ts || 0,
                            icon: "eye",
                            shape: MaterialShape.Flower
                        }
                    ]
                    delegate: StatTile {
                        required property var modelData
                        icon: modelData.icon
                        shape: modelData.shape
                        value: modelData.ts > 0 ? theme.relativeTime(modelData.ts) : qsTr("Unknown")
                        label: modelData.ts > 0 ? modelData.label + " · " + dlg.absoluteTime(modelData.ts) : modelData.label
                        tone: theme.surfaceContainerHighest
                        toneFg: theme.textMain
                    }
                }
            }

            // Where it lives, with a shortcut to show it in its folder.
            Rectangle {
                visible: !dlg.multiple
                Layout.fillWidth: true
                implicitHeight: 64
                radius: theme.radiusL
                color: theme.surfaceContainer
                border.width: 1
                border.color: theme.outlineAlpha(theme.borderSubtle)
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 10
                    spacing: 12
                    Item {
                        Layout.preferredWidth: 36
                        Layout.preferredHeight: 36
                        MaterialShape {
                            anchors.fill: parent
                            shape: MaterialShape.Cookie9Sided
                            color: theme.primaryContainer
                        }
                        LoafIcon {
                            anchors.centerIn: parent
                            name: dlg.info.is_symlink ? "link" : "folder-open"
                            size: 18
                            color: theme.primaryContainerFg
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        TextEdit {
                            Layout.fillWidth: true
                            text: dlg.info.parent || ""
                            color: theme.textMain
                            font.pixelSize: theme.fs(13)
                            wrapMode: Text.WrapAnywhere
                            readOnly: true
                            selectByMouse: true
                            selectionColor: theme.primary
                            selectedTextColor: theme.primaryFg
                        }
                        Text {
                            visible: dlg.info.is_symlink === true
                            Layout.fillWidth: true
                            text: "→ " + (dlg.info.link_target || "")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            elide: Text.ElideMiddle
                        }
                    }
                    LoafButton {
                        icon: "arrow-square-out"
                        accessibleName: qsTr("Show in folder")
                        tooltipText: qsTr("Show in folder")
                        onClicked: {
                            window.activePane.pendingSelect = [dlg.paths[0]];
                            window.engine.set_path(dlg.info.parent);
                            dlg.close();
                        }
                    }
                }
            }
            Item {
                Layout.preferredHeight: 4
            }
        }
    }

    Component {
        id: detailsTabComp
        // Details
        ColumnLayout {
            width: body.availableWidth
            spacing: 8
            Text {
                visible: dlg.detailsLoading
                text: qsTr("Reading metadata…")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                Layout.margins: 8
            }
            ColumnLayout {
                visible: !dlg.detailsLoading && dlg.detailsLoaded && dlg.details.length === 0
                Layout.fillWidth: true
                Layout.topMargin: 32
                spacing: 10
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 64
                    Layout.preferredHeight: 64
                    MaterialShape {
                        anchors.fill: parent
                        shape: MaterialShape.Flower
                        color: theme.surfaceContainerHighest
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: "list-bullets"
                        size: 26
                        color: theme.textMuted
                    }
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("No extra metadata for this file")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(13)
                }
            }
            Repeater {
                model: {
                    var groups = [];
                    var byName = {};
                    for (var i = 0; i < dlg.details.length; ++i) {
                        var d = dlg.details[i];
                        if (!byName[d.category]) {
                            byName[d.category] = {
                                name: d.category,
                                rows: []
                            };
                            groups.push(byName[d.category]);
                        }
                        byName[d.category].rows.push(d);
                    }
                    return groups;
                }
                delegate: ColumnLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8
                    SectionTitle {
                        text: parent.modelData.name
                    }
                    LoafListGroup {
                        Repeater {
                            model: parent.parent.modelData.rows
                            delegate: InfoRow {
                                required property var modelData
                                label: modelData.label
                                value: modelData.value
                            }
                        }
                    }
                }
            }
        }
    }

    Component {
        id: permissionsTabComp
        // Permissions
        ColumnLayout {
            width: body.availableWidth
            spacing: 8

            LoafListGroup {
                InfoRow {
                    label: qsTr("Owner")
                    value: dlg.info.owner || ""
                }
                InfoRow {
                    label: qsTr("Group")
                    value: dlg.info.group || ""
                }
            }

            Rectangle {
                visible: dlg.info.is_owner !== true
                Layout.fillWidth: true
                implicitHeight: lockNote.implicitHeight + 20
                radius: theme.radiusM
                color: theme.dangerContainer
                Text {
                    id: lockNote
                    anchors.fill: parent
                    anchors.margins: 10
                    text: qsTr("Only the owner can change these permissions.")
                    color: theme.danger
                    font.pixelSize: theme.fs(12)
                    wrapMode: Text.Wrap
                }
            }

            SectionTitle {
                text: qsTr("Who can do what")
            }
            LoafListGroup {
                enabled: dlg.info.is_owner === true
                Repeater {
                    model: [
                        {
                            label: qsTr("Owner"),
                            shift: 6,
                            icon: "user"
                        },
                        {
                            label: qsTr("Group"),
                            shift: 3,
                            icon: "users"
                        },
                        {
                            label: qsTr("Others"),
                            shift: 0,
                            icon: "globe"
                        }
                    ]
                    delegate: Item {
                        id: permRow
                        required property var modelData
                        Layout.fillWidth: true
                        implicitHeight: 56
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 12
                            Item {
                                Layout.preferredWidth: 32
                                Layout.preferredHeight: 32
                                MaterialShape {
                                    anchors.fill: parent
                                    shape: MaterialShape.Cookie9Sided
                                    color: theme.secondaryContainer
                                }
                                LoafIcon {
                                    anchors.centerIn: parent
                                    name: permRow.modelData.icon
                                    size: 16
                                    color: theme.secondaryContainerFg
                                }
                            }
                            Text {
                                text: permRow.modelData.label
                                color: theme.textMain
                                font.pixelSize: theme.fs(13)
                                Layout.fillWidth: true
                            }
                            Repeater {
                                model: [
                                    {
                                        bit: 4,
                                        label: qsTr("Read"),
                                        icon: "eye"
                                    },
                                    {
                                        bit: 2,
                                        label: qsTr("Write"),
                                        icon: "pencil-simple"
                                    },
                                    {
                                        bit: 1,
                                        label: dlg.info.is_dir ? qsTr("Open") : qsTr("Run"),
                                        icon: dlg.info.is_dir ? "folder-open" : "play"
                                    }
                                ]
                                delegate: PermChip {
                                    required property var modelData
                                    readonly property int mask: modelData.bit << permRow.modelData.shift
                                    label: modelData.label
                                    icon: modelData.icon
                                    checked: (dlg.mode & mask) !== 0
                                    onToggled: dlg.mode = checked ? (dlg.mode & ~mask) : (dlg.mode | mask)
                                }
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 4
                spacing: 10
                Rectangle {
                    implicitHeight: 28
                    implicitWidth: modeText.implicitWidth + 20
                    radius: 14
                    color: theme.surfaceContainerHighest
                    Text {
                        id: modeText
                        anchors.centerIn: parent
                        text: ("000" + dlg.mode.toString(8)).slice(-3)
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        font.family: theme.monoFont
                    }
                }
                LoafCheckBox {
                    visible: dlg.info.is_dir === true
                    enabled: dlg.info.is_owner === true
                    text: qsTr("Apply to everything inside")
                    checked: dlg.recursive
                    onToggled: dlg.recursive = checked
                }
                Item {
                    Layout.fillWidth: true
                }
                LoafButton {
                    text: qsTr("Apply")
                    icon: "check"
                    variant: "filled"
                    enabled: dlg.info.is_owner === true && (dlg.mode !== (dlg.info.mode_bits & 0o777) || dlg.recursive)
                    onClicked: {
                        core.start_set_permissions(dlg.paths[0], dlg.mode | (dlg.info.mode_bits & 0o7000), dlg.recursive);
                    }
                }
                Connections {
                    target: core
                    function onPermissions_changed(path, err) {
                        if (!dlg.opened || dlg.paths.length === 0 || path !== dlg.paths[0])
                            return;
                        if (err.length > 0) {
                            window.toast("error", err);
                        } else {
                            window.toast("info", qsTr("Permissions updated"));
                            dlg.reloadInfo();
                        }
                    }
                }
            }
        }
    }

    Component {
        id: openWithTabComp
        // Open With
        ColumnLayout {
            width: body.availableWidth
            spacing: 8
            SectionTitle {
                text: qsTr("Default app for %1").arg(dlg.info.type || qsTr("this type"))
            }
            LoafListGroup {
                visible: dlg.apps.length > 0
                Repeater {
                    model: dlg.apps
                    delegate: LoafListRow {
                        required property var modelData
                        required property int index
                        icon: "app-window"
                        title: modelData.name
                        subtitle: modelData.id === dlg.defaultApp ? qsTr("Default") : ""
                        restingShape: [MaterialShape.Cookie9Sided, MaterialShape.Clover4Leaf, MaterialShape.SoftBurst][index % 3]
                        shapeColor: modelData.id === dlg.defaultApp ? theme.primaryContainer : theme.surfaceContainerHighest
                        iconColor: modelData.id === dlg.defaultApp ? theme.primaryContainerFg : theme.textMuted
                        implicitHeight: 56
                        onActivated: {
                            core.set_default_app(dlg.paths[0], modelData.id);
                            dlg.defaultApp = modelData.id;
                        }
                        LoafRadio {
                            checked: modelData.id === dlg.defaultApp
                            onClicked: {
                                core.set_default_app(dlg.paths[0], modelData.id);
                                dlg.defaultApp = modelData.id;
                            }
                        }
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
                Layout.margins: 8
            }
        }
    }

    Component {
        id: checksumsTabComp
        // Checksums
        ColumnLayout {
            width: body.availableWidth
            spacing: 8
            Text {
                visible: dlg.checksumLoading
                text: qsTr("Calculating MD5 and SHA-256…")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                Layout.margins: 8
            }
            Text {
                visible: !dlg.checksumLoading && dlg.checksumError.length > 0
                text: dlg.checksumError
                color: theme.danger
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
                Layout.fillWidth: true
            }
            LoafListGroup {
                visible: !dlg.checksumLoading && dlg.md5Text.length > 0
                Repeater {
                    model: [
                        {
                            name: "MD5",
                            value: dlg.md5Text
                        },
                        {
                            name: "SHA-256",
                            value: dlg.sha256Text
                        }
                    ]
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.margins: 6
                        spacing: 8
                        InfoRow {
                            label: modelData.name
                            value: modelData.value
                            mono: true
                        }
                        LoafButton {
                            icon: "copy"
                            accessibleName: qsTr("Copy %1").arg(modelData.name)
                            tooltipText: qsTr("Copy")
                            onClicked: {
                                NativeBridge.setClipboardText(modelData.value);
                                window.toast("info", qsTr("%1 copied").arg(modelData.name));
                            }
                        }
                    }
                }
            }
            SectionTitle {
                text: qsTr("Verify")
                visible: !dlg.checksumLoading && dlg.md5Text.length > 0
            }
            RowLayout {
                visible: !dlg.checksumLoading && dlg.md5Text.length > 0
                Layout.fillWidth: true
                spacing: 8
                LoafTextField {
                    Layout.fillWidth: true
                    placeholderText: qsTr("Paste an expected MD5 or SHA-256")
                    text: dlg.compareHash
                    onTextChanged: dlg.compareHash = text
                }
                Rectangle {
                    readonly property string trimmed: dlg.compareHash.trim().toLowerCase()
                    readonly property bool isMatch: trimmed.length > 0 && (trimmed === dlg.md5Text || trimmed === dlg.sha256Text)
                    visible: trimmed.length > 0
                    implicitHeight: 32
                    implicitWidth: matchRow.implicitWidth + 24
                    radius: 16
                    color: isMatch ? theme.primaryContainer : theme.dangerContainer
                    RowLayout {
                        id: matchRow
                        anchors.centerIn: parent
                        spacing: 6
                        LoafIcon {
                            name: parent.parent.isMatch ? "check" : "x"
                            size: 14
                            color: parent.parent.isMatch ? theme.primaryContainerFg : theme.danger
                        }
                        Text {
                            text: parent.parent.isMatch ? qsTr("Match") : qsTr("Mismatch")
                            color: parent.parent.isMatch ? theme.primaryContainerFg : theme.danger
                            font.pixelSize: theme.fs(12)
                            font.bold: true
                        }
                    }
                }
            }
        }
    }

    Component {
        id: storageTabComp
        // Storage
        ColumnLayout {
            width: body.availableWidth
            spacing: 8

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 132
                radius: theme.radiusXl
                color: theme.surfaceContainer
                border.width: 1
                border.color: theme.outlineAlpha(theme.borderSubtle)
                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 18
                    spacing: 20
                    Item {
                        Layout.preferredWidth: 88
                        Layout.preferredHeight: 88
                        MaterialShape {
                            anchors.fill: parent
                            shape: MaterialShape.Cookie12Sided
                            color: theme.primaryContainer
                        }
                        LoafIcon {
                            anchors.centerIn: parent
                            name: dlg.info.is_dir ? "folder" : "file"
                            size: 38
                            color: theme.primaryContainerFg
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: dlg.info.is_dir ? (dlg.dirSize ? dlg.sizeText.split(" (")[0].split(",")[0] : qsTr("Calculating…")) : ((dlg.info.size_str || "").split(" (")[0] || "–")
                                color: theme.textMain
                                font.pixelSize: theme.fs(24)
                                font.bold: true
                            }
                            Text {
                                text: dlg.info.is_dir ? qsTr("total size") : qsTr("size")
                                color: theme.textMuted
                                font.pixelSize: theme.fs(13)
                                Layout.alignment: Qt.AlignBaseline
                            }
                            Item {
                                Layout.fillWidth: true
                            }
                            Text {
                                text: dlg.info.is_dir ? (dlg.dirSize ? qsTr("%n item(s)", "", dlg.dirSize.items) : "") : (dlg.info.size_on_disk_str || "")
                                color: theme.textMuted
                                font.pixelSize: theme.fs(12)
                            }
                        }
                        UsageBar {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 14
                            value: dlg.info.used_fraction || 0
                            thickness: 6
                            barColor: (dlg.info.used_fraction || 0) > 0.9 ? theme.danger : theme.primary
                        }
                        Text {
                            text: qsTr("%1 free of %2 on %3").arg(dlg.info.free_space || "–").arg(dlg.info.total_space || "–").arg(dlg.info.mount_point || "/")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(12)
                        }
                    }
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: 3
                rowSpacing: 8
                columnSpacing: 8
                StatTile {
                    icon: "hard-drive"
                    label: qsTr("File system")
                    value: dlg.info.fs_type || "–"
                }
                StatTile {
                    icon: "cpu"
                    label: qsTr("Device")
                    value: (dlg.info.device || "–").replace("/dev/", "")
                    shape: MaterialShape.Clover4Leaf
                    tone: theme.secondaryContainer
                    toneFg: theme.secondaryContainerFg
                }
                StatTile {
                    icon: dlg.info.writable ? "lock-open" : "lock"
                    label: qsTr("Your access")
                    value: dlg.accessText()
                    shape: MaterialShape.SoftBurst
                    tone: theme.tertiaryContainer
                    toneFg: theme.textMain
                }
                StatTile {
                    icon: "hash"
                    label: qsTr("Inode")
                    value: String(dlg.info.inode || "–")
                    tone: theme.surfaceContainerHighest
                    toneFg: theme.textMain
                }
                StatTile {
                    icon: "link-simple"
                    label: qsTr("Hard links")
                    value: String(dlg.info.hard_links || "–")
                    shape: MaterialShape.Clover4Leaf
                    tone: theme.surfaceContainerHighest
                    toneFg: theme.textMain
                }
                StatTile {
                    icon: dlg.info.is_hidden ? "eye-slash" : "eye"
                    label: qsTr("Visibility")
                    value: dlg.info.is_hidden ? qsTr("Hidden") : qsTr("Visible")
                    shape: MaterialShape.SoftBurst
                    tone: theme.surfaceContainerHighest
                    toneFg: theme.textMain
                }
            }
            Item {
                Layout.preferredHeight: 4
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Close")
            variant: "filled"
            onClicked: dlg.close()
        }
    }
}
