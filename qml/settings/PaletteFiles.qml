import QtQuick
import QtQuick.Layouts
import app.loaf

// Actions on .loaf palette files, and the files that could not be read.
ColumnLayout {
    id: root
    objectName: "paletteFiles"

    function newPalette() {
        editor.openNew();
    }
    readonly property alias paletteEditor: editor

    // The label the pickers use for the chosen palette.
    property string selectedName: ""
    readonly property var entry: theme.paletteEntry(theme.accentName)
    readonly property bool own: entry !== null && entry.path.length > 0
    property string error: ""

    spacing: 8
    Layout.fillWidth: true

    function report(json) {
        var reply = JSON.parse(json);
        error = reply.error !== undefined ? reply.error : "";
        return reply.value;
    }

    Flow {
        Layout.fillWidth: true
        spacing: 8

        LoafButton {
            text: qsTr("New palette")
            icon: "plus"
            variant: "tonal"
            onClicked: editor.openNew()
        }
        LoafButton {
            text: qsTr("Import")
            icon: "download-simple"
            variant: "outlined"
            onClicked: importPrompt.open()
        }
        LoafButton {
            visible: root.entry !== null
            text: root.own ? qsTr("Edit") : qsTr("Customize")
            icon: "pencil-simple"
            variant: "outlined"
            onClicked: editor.openFrom(root.entry, root.entry.id, root.selectedName)
        }
        LoafButton {
            visible: root.entry !== null
            text: qsTr("Duplicate")
            icon: "copy"
            variant: "outlined"
            onClicked: editor.openFrom(root.entry, "", qsTr("%1 copy").arg(root.selectedName))
        }
        LoafButton {
            visible: root.entry !== null
            text: qsTr("Export")
            icon: "export"
            variant: "outlined"
            onClicked: exportPrompt.open()
        }
        LoafButton {
            text: qsTr("Show files")
            icon: "folder-open"
            variant: "outlined"
            onClicked: window.openInNewTab(core.palette_folder())
        }
        LoafButton {
            visible: root.own
            text: root.entry && root.entry.builtin ? qsTr("Reset to default") : qsTr("Delete")
            icon: root.entry && root.entry.builtin ? "arrow-counter-clockwise" : "trash"
            variant: "danger"
            onClicked: confirmDelete.open()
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

    PaletteEditorDialog {
        id: editor
        onSaved: function(id) {
            root.error = "";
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
        initialText: root.entry ? "~/" + root.entry.id + ".loaf" : "~/"
        selectBasename: true
        confirmText: qsTr("Export")
        onAccepted: function(text) {
            var path = root.report(core.palette_export(theme.accentName, text.trim()));
            if (path !== undefined)
                window.toast("info", qsTr("Palette saved to %1").arg(path));
        }
    }

    LoafDialog {
        id: confirmDelete
        title: root.entry && root.entry.builtin ? qsTr("Reset to default?") : qsTr("Delete palette?")

        Text {
            Layout.fillWidth: true
            text: qsTr("The file for “%1” will be removed.").arg(root.selectedName)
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
                    root.report(core.palette_delete(theme.accentName));
                }
            }
        }
    }
}
