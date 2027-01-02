import QtQuick
import QtQuick.Layouts
import M3Shapes
import app.loaf

// The chosen palette shown large with its actions, a shape swatch for each
// palette, and the files that could not be read.
ColumnLayout {
    id: root
    objectName: "paletteFiles"
    // Draws its own surfaces, so the settings group gives it no tile.
    readonly property bool bare: true

    function newPalette() {
        editor.openNew();
    }
    readonly property alias paletteEditor: editor

    // The label the pickers use for the chosen palette.
    property string selectedName: ""
    // Translated names of the built-ins, keyed by palette id.
    property var builtinNames: ({})
    readonly property var entry: theme.paletteEntry(theme.accentName)
    property string error: ""

    readonly property var cards: {
        var out = [
            { id: "wallpaper", label: qsTr("Wallpaper"), entry: null },
            { id: "custom", label: qsTr("Custom"), entry: null }
        ];
        var files = theme.paletteCatalog.palettes;
        for (var i = 0; i < files.length; ++i) {
            var file = files[i];
            out.push({
                id: file.id,
                label: file.builtin && !file.shadows && builtinNames[file.id]
                    ? builtinNames[file.id] : file.name,
                entry: file
            });
        }
        return out;
    }

    readonly property var current: {
        for (var i = 0; i < cards.length; ++i)
            if (cards[i].id === theme.accentName)
                return cards[i];
        return cards[0];
    }

    spacing: 2
    Layout.fillWidth: true

    function report(json) {
        var reply = JSON.parse(json);
        error = reply.error !== undefined ? reply.error : "";
        return reply.value;
    }

    function openCardMenu(entry, label, anchor) {
        var own = entry.path.length > 0;
        var items = [
            {
                text: qsTr("Export"),
                icon: "export",
                action: function() {
                    exportEntry = entry;
                    exportPrompt.open();
                }
            }
        ];
        if (own) {
            items.push({
                text: entry.builtin ? qsTr("Reset to default") : qsTr("Delete"),
                icon: entry.builtin ? "arrow-counter-clockwise" : "trash",
                danger: true,
                separatorBefore: true,
                action: function() {
                    deleteEntry = entry;
                    deleteLabel = label;
                    confirmDelete.open();
                }
            });
        }
        cardMenu.model = items;
        var p = anchor.mapToItem(null, anchor.width, anchor.height);
        cardMenu.openAt(p.x, p.y);
    }

    Rectangle {
        id: hero
        Layout.fillWidth: true
        implicitHeight: heroRow.implicitHeight + 40
        radius: theme.scaledRadius(20)
        color: theme.surfaceContainer
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

        ColumnLayout {
            id: heroRow
            anchors.fill: parent
            anchors.margins: 20
            spacing: 14

            LoafSegmented {
                Layout.fillWidth: true
                segmentWidth: hero.width >= 520 ? 130 : 0
                options: [
                    { value: "auto", label: qsTr("Auto"), icon: "circle-half" },
                    { value: "light", label: qsTr("Light"), icon: "sun" },
                    { value: "dark", label: qsTr("Dark"), icon: "moon" }
                ]
                value: theme.themeMode
                onSelected: function(v) { theme.themeMode = v; }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 20

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.alignment: Qt.AlignVCenter
                spacing: 6

                Text {
                    Layout.fillWidth: true
                    text: root.current.label
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(30)
                    font.weight: Font.Bold
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: theme.shownPalette !== theme.accentName
                        ? qsTr("%1 has no colours for this mode, showing the wallpaper theme").arg(root.current.label)
                        : (root.current.entry ? root.current.entry.description : "")
                    color: theme.textMain
                    opacity: 0.8
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                    wrapMode: Text.Wrap
                }
 Flow {
                    Layout.fillWidth: true
                    Layout.topMargin: 8
                    spacing: 4

                    Repeater {
                        model: [
                            { value: "", label: qsTr("Original") },
                            { value: "tonal", label: qsTr("Tonal") },
                            { value: "vibrant", label: qsTr("Vibrant") },
                            { value: "expressive", label: qsTr("Expressive") },
                            { value: "fidelity", label: qsTr("Fidelity") },
                            { value: "neutral", label: qsTr("Neutral") },
                            { value: "monochrome", label: qsTr("Monochrome") }
                        ]
                        delegate: LoafButton {
                            required property var modelData
                            readonly property bool chosen: theme.paletteStyle(theme.shownPalette) === modelData.value
                            text: modelData.label
                            variant: chosen ? "filled" : "tonal"
                            checked: chosen
                            onClicked: theme.setPaletteStyle(theme.shownPalette, modelData.value)
                        }
                    }
                }
                LoafSelect {
                    visible: theme.accentName === "wallpaper" && theme.availableWallpaperPaletteSources.length > 0
                    Layout.preferredWidth: 260
                    Layout.maximumWidth: parent.width
                    Layout.topMargin: 6
                    accessibleName: qsTr("Wallpaper theme source")
                    options: [
                        { value: "auto", label: qsTr("Automatic source") }
                    ].concat(theme.availableWallpaperPaletteSources.map(function (s) {
                        return { value: s.id, label: s.label };
                    }))
                    value: theme.wallpaperPaletteSource
                    onSelected: function (v) { theme.wallpaperPaletteSource = v; }
                }
                Flow {
                    Layout.fillWidth: true
                    Layout.topMargin: 10
                    visible: root.current.entry !== null
                    spacing: 8

                    LoafButton {
                        text: root.current.entry && root.current.entry.path.length > 0 ? qsTr("Edit") : qsTr("Customize")
                        icon: "pencil-simple"
                        variant: "filled"
                        onClicked: editor.openFrom(root.current.entry, root.current.id, root.current.label)
                    }
                    LoafButton {
                        text: qsTr("Duplicate")
                        icon: "copy"
                        variant: "tonal"
                        onClicked: editor.openFrom(root.current.entry, "", qsTr("%1 copy").arg(root.current.label))
                    }
                    LoafButton {
                        id: more
                        icon: "dots-three"
                        variant: "tonal"
                        accessibleName: qsTr("Theme actions")
                        onClicked: root.openCardMenu(root.current.entry, root.current.label, more)
                    }
                }
            }

            PalettePreview {
                visible: hero.width >= 520
                Layout.fillWidth: false
                Layout.preferredWidth: 220
                Layout.alignment: Qt.AlignVCenter
                showName: false
                colors: theme.paletteTokens(root.current.id, theme.isDark)
            }
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: swatches.implicitHeight + 32
        radius: theme.scaledRadius(20)
        color: theme.surfaceContainer

        Flow {
            id: swatches
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 16
            Layout.fillWidth: true
            spacing: 4

            Repeater {
                model: root.cards.concat([
                    { id: "", label: qsTr("New"), icon: "plus", entry: null },
                    { id: "", label: qsTr("Import"), icon: "download-simple", entry: null },
                    { id: "", label: qsTr("Files"), icon: "folder-open", entry: null }
                ])

                delegate: Item {
                    id: chip
                    required property var modelData
                    readonly property bool isNew: modelData.id.length === 0
                    readonly property bool selected: theme.accentName === modelData.id
                    readonly property var colors: isNew ? ({}) : theme.paletteTokens(modelData.id, theme.isDark)
                    width: 84
                    height: 100
                    activeFocusOnTab: true
                    Accessible.role: isNew ? Accessible.Button : Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: selected
                    Accessible.onPressAction: pick()
                    Keys.onReturnPressed: pick()
                    Keys.onSpacePressed: pick()

                    function pick() {
                        if (modelData.icon === "plus")
                            editor.openNew();
                        else if (modelData.icon === "download-simple")
                            importPrompt.open();
                        else if (modelData.icon === "folder-open")
                            window.openInNewTab(core.palette_folder());
                        else
                            theme.accentName = modelData.id;
                    }

                    MaterialShape {
                        id: outer
                        width: 64
                        height: 64
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 4
                        shape: chip.selected ? MaterialShape.Cookie9Sided
                            : (chipMouse.containsMouse || chip.activeFocus ? MaterialShape.Cookie4Sided : MaterialShape.Circle)
                        color: chip.isNew ? theme.secondaryContainer
                            : (chip.colors.surface_container_highest || theme.surfaceContainerHighest)
                        animationDuration: theme.animate ? 450 : 0
                        rotation: chip.selected ? 40 : 0
                        scale: chipMouse.pressed ? 0.9 : (chip.selected ? 1.08 : 1.0)
                        Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    }
                    MaterialShape {
                        width: 30
                        height: 30
                        anchors.centerIn: outer
                        visible: !chip.isNew
                        shape: chip.selected ? MaterialShape.Sunny : MaterialShape.Circle
                        color: chip.colors.primary || theme.primary
                        animationDuration: theme.animate ? 450 : 0
                    }
                    LoafIcon {
                        anchors.centerIn: outer
                        visible: chip.isNew
                        name: chip.modelData.icon || ""
                        size: 22
                        color: theme.secondaryContainerFg
                    }
                    Text {
                        anchors.top: outer.bottom
                        anchors.topMargin: 8
                        width: parent.width
                        text: chip.modelData.label
                        horizontalAlignment: Text.AlignHCenter
                        color: chip.selected ? theme.primary : theme.textMain
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(11)
                        font.weight: chip.selected ? Font.Bold : Font.Normal
                        elide: Text.ElideRight
                    }
                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: chip.pick()
                    }
                }
            }
        }
    }

    Text {
        visible: root.error.length > 0
        Layout.fillWidth: true
        text: root.error
        color: theme.danger
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    Repeater {
        model: theme.paletteCatalog.errors
        delegate: Text {
            required property var modelData
            Layout.fillWidth: true
            text: modelData.line > 0
                ? qsTr("%1, line %2: %3").arg(modelData.file.split("/").pop()).arg(modelData.line).arg(modelData.message)
                : qsTr("%1: %2").arg(modelData.file.split("/").pop()).arg(modelData.message)
            color: theme.danger
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }
    }

    property var exportEntry: null
    property var deleteEntry: null
    property string deleteLabel: ""

    LoafMenu {
        id: cardMenu
        model: []
    }

    PaletteEditorDialog {
        id: editor
        onSaved: function(id) {
            root.error = "";
            if (id.length > 0)
                theme.accentName = id;
        }
    }

    LoafTextPrompt {
        id: importPrompt
        title: qsTr("Import theme")
        label: qsTr("Path of a .loaf file")
        initialText: "~/"
        selectBasename: true
        confirmText: qsTr("Import")
        onAccepted: function(text) {
            var id = root.report(core.palette_import(text.trim()));
            if (id !== undefined)
                theme.accentName = id;
        }
    }

    LoafTextPrompt {
        id: exportPrompt
        title: qsTr("Export theme")
        label: qsTr("Save the file as")
        initialText: root.exportEntry ? "~/" + root.exportEntry.id + ".loaf" : "~/"
        selectBasename: true
        confirmText: qsTr("Export")
        onAccepted: function(text) {
            var path = root.exportEntry
                ? root.report(core.palette_export(root.exportEntry.id, text.trim())) : undefined;
            if (path !== undefined)
                window.toast("info", qsTr("Theme saved to %1").arg(path));
        }
    }

    LoafDialog {
        id: confirmDelete
        title: root.deleteEntry && root.deleteEntry.builtin ? qsTr("Reset to default?") : qsTr("Delete theme?")

        Text {
            Layout.fillWidth: true
            text: qsTr("The file for “%1” will be removed.").arg(root.deleteLabel)
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(13)
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Cancel")
                onClicked: confirmDelete.close()
            }
            LoafButton {
                text: qsTr("Remove")
                variant: "danger"
                onClicked: {
                    confirmDelete.close();
                    if (root.deleteEntry)
                        root.report(core.palette_delete(root.deleteEntry.id));
                }
            }
        }
    }
}
