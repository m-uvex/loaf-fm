import QtQuick
import QtQuick.Layouts
import app.loaf

// A .loaf file in a tab. A palette is edited in place; a keybinding file is
// listed and edited as text.
Item {
    id: root

    // Set by FileTabView from core.editor_open().
    property var file: ({})
    property bool active: false
    property var loaf: ({})
    property bool dirty: false
    property string error: ""

    readonly property string path: file.path || ""
    readonly property bool ok: loaf.ok === true
    readonly property bool isPalette: loaf.kind === "palette"

    signal editAsText()

    function load(f) {
        file = f;
        reload();
    }

    function reload() {
        var parsed = {};
        try {
            parsed = JSON.parse(core.loaf_file(path) || "{}");
        } catch (e) {
            parsed = { ok: false, error: e.toString() };
        }
        loaf = parsed;
        studio.dark = parsed.dark || null;
        studio.light = parsed.light || null;
        dirty = false;
        error = "";
    }

    function focusEditor() {}

    function save(force) {
        if (!dirty)
            return true;
        var reply = JSON.parse(core.loaf_save_to(path, JSON.stringify({
            name: loaf.name, author: loaf.author, description: loaf.description, base: loaf.base,
            dark: studio.dark, light: studio.light
        })));
        error = reply.error || "";
        if (reply.error !== undefined)
            return false;
        dirty = false;
        return true;
    }

    function setColor(key, hex) {
        var next = Object.assign({}, studio.colors);
        next[key] = hex;
        if (studio.showDark ? studio.dark || !studio.light : !studio.light && studio.dark)
            studio.dark = next;
        else
            studio.light = next;
        dirty = true;
    }

    Shortcut { enabled: root.active && root.dirty; sequences: [StandardKey.Save]; onActivated: root.save(false) }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            Layout.fillWidth: true
            path: root.path
            icon: root.isPalette ? "palette" : "keyboard"
            title: root.file.name || root.path.split("/").pop()
            subtitle: root.isPalette ? qsTr("Click a colour to change it") : root.path
            dirty: root.dirty

            LoafButton {
                visible: root.dirty
                text: qsTr("Reset")
                icon: "arrow-counter-clockwise"
                onClicked: root.reload()
            }
            LoafButton {
                visible: root.isPalette && root.ok
                enabled: root.dirty
                text: qsTr("Save")
                icon: "floppy-disk"
                variant: "filled"
                onClicked: root.save(false)
            }
            LoafButton {
                visible: !root.isPalette || !root.ok
                text: qsTr("Edit as text")
                icon: "pencil-simple"
                variant: "tonal"
                onClicked: root.editAsText()
            }
        }

        Text {
            visible: text.length > 0
            Layout.fillWidth: true
            text: root.ok ? root.error : (root.loaf.error || "")
            color: theme.danger
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }

        PaletteStudio {
            id: studio
            visible: root.ok && root.isPalette
            Layout.fillWidth: true
            Layout.fillHeight: true
            palette: root.loaf
            editable: true
            onPicked: function(key, current) {
                picker.key = key;
                picker.openWith(current || "#808080", false);
            }
        }

        KeyList {
            visible: root.ok && !root.isPalette
            Layout.fillWidth: true
            Layout.fillHeight: true
            keys: root.loaf.keys || []
        }

        Item {
            visible: !root.ok
            Layout.fillHeight: true
        }
    }

    LoafColorPicker {
        id: picker
        property string key: ""
        onAccepted: function(hex) {
            if (hex.length > 0)
                root.setColor(key, hex);
        }
    }
}
