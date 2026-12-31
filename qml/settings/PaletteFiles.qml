import QtQuick
import QtQuick.Layouts
import app.loaf

// Palette picker cards with per-palette actions, and the files that could
// not be read.
ColumnLayout {
    id: root
    objectName: "paletteFiles"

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

    readonly property int columns: width >= 720 ? 4 : (width >= 500 ? 3 : 2)

    spacing: 12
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
                text: own ? qsTr("Edit") : qsTr("Customize"),
                icon: "pencil-simple",
                action: function() { editor.openFrom(entry, entry.id, label); }
            },
            {
                text: qsTr("Duplicate"),
                icon: "copy",
                action: function() { editor.openFrom(entry, "", qsTr("%1 copy").arg(label)); }
            },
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

    GridLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        columns: root.columns
        columnSpacing: 12
        rowSpacing: 16

        Repeater {
            model: root.cards

            delegate: Item {
                id: card
                required property var modelData
                readonly property var colors: theme.paletteTokens(modelData.id, theme.isDark)
                readonly property bool hasMenu: modelData.entry !== null
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredWidth: 140
                Layout.preferredHeight: previewColumn.implicitHeight

                PalettePreview {
                    id: previewColumn
                    width: card.width
                    colors: card.colors
                    name: card.modelData.label
                    selected: theme.accentName === card.modelData.id
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: theme.accentName = card.modelData.id
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: card.modelData.label
                    Accessible.checked: theme.accentName === card.modelData.id
                }

                Item {
                    id: cardMenuButton
                    z: 2
                    visible: card.hasMenu
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.topMargin: 7
                    anchors.rightMargin: 7
                    width: 24
                    height: 24

                    Rectangle {
                        anchors.fill: parent
                        radius: 12
                        color: card.colors.surface_container_high || theme.surfaceContainerHigh
                        border.width: 1
                        border.color: card.colors.outline_variant || theme.outlineVariant

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "dots-three"
                            size: 13
                            color: card.colors.on_surface || theme.textMain
                        }
                    }

                    MouseArea {
                        id: menuMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: if (typeof tooltip !== "undefined") tooltip.show(menuMouse, qsTr("Palette actions"))
                        onExited: if (typeof tooltip !== "undefined") tooltip.hide(menuMouse)
                        onClicked: {
                            if (typeof tooltip !== "undefined")
                                tooltip.hide(menuMouse);
                            root.openCardMenu(card.modelData.entry, card.modelData.label, menuMouse);
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Palette actions")
                        Accessible.onPressAction: root.openCardMenu(card.modelData.entry, card.modelData.label, menuMouse)
                    }
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 2
        spacing: 4

        LoafButton {
            text: qsTr("New palette")
            icon: "plus"
            variant: "text"
            onClicked: editor.openNew()
        }
        LoafButton {
            text: qsTr("Import")
            icon: "download-simple"
            variant: "text"
            onClicked: importPrompt.open()
        }
        LoafButton {
            text: qsTr("Show files")
            icon: "folder-open"
            variant: "text"
            onClicked: window.openInNewTab(core.palette_folder())
        }
        Item { Layout.fillWidth: true }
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
        title: qsTr("Import palette")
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
        title: qsTr("Export palette")
        label: qsTr("Save the file as")
        initialText: root.exportEntry ? "~/" + root.exportEntry.id + ".loaf" : "~/"
        selectBasename: true
        confirmText: qsTr("Export")
        onAccepted: function(text) {
            var path = root.exportEntry
                ? root.report(core.palette_export(root.exportEntry.id, text.trim())) : undefined;
            if (path !== undefined)
                window.toast("info", qsTr("Palette saved to %1").arg(path));
        }
    }

    LoafDialog {
        id: confirmDelete
        title: root.deleteEntry && root.deleteEntry.builtin ? qsTr("Reset to default?") : qsTr("Delete palette?")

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
