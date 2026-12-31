import QtQuick
import QtQuick.Layouts
import app.loaf

// Creates or edits a .loaf palette. Simple mode derives every role from a few
// colours; advanced mode sets each one for both modes by hand.
LoafDialog {
    id: editor

    dialogWidth: 560
    title: editId.length > 0 || editPath.length > 0 ? qsTr("Edit palette") : qsTr("New palette")

    // Empty for a new file.
    property string editId: ""
    // Set when editing a .loaf file in place, which keeps its path.
    property string editPath: ""
    property string author: ""
    property string description: ""
    property string base: ""
    // { token: "#rrggbb" } per mode, null for a mode the palette leaves out.
    property var dark: null
    property var light: null
    property string accent: "#8b5cf6"
    property string tone: ""
    property string secondary: ""
    property string style: "material"
    property string tab: "simple"
    property bool previewDark: true
    property string error: ""

    signal saved(string id)

    readonly property var shown: (previewDark ? dark : light) || (previewDark ? light : dark) || ({})

    readonly property var roles: [
        { key: "background", label: qsTr("Background") },
        { key: "surface_container_lowest", label: qsTr("Surface, lowest") },
        { key: "surface_container_low", label: qsTr("Surface, low") },
        { key: "surface_container", label: qsTr("Surface") },
        { key: "surface_container_high", label: qsTr("Surface, high") },
        { key: "surface_container_highest", label: qsTr("Surface, highest") },
        { key: "primary", label: qsTr("Accent") },
        { key: "on_primary", label: qsTr("Text on accent") },
        { key: "primary_container", label: qsTr("Accent container") },
        { key: "on_primary_container", label: qsTr("Text on accent container") },
        { key: "secondary_container", label: qsTr("Secondary container") },
        { key: "on_secondary_container", label: qsTr("Text on secondary container") },
        { key: "tertiary_container", label: qsTr("Tertiary container") },
        { key: "on_surface", label: qsTr("Text") },
        { key: "on_surface_variant", label: qsTr("Muted text") },
        { key: "outline", label: qsTr("Outline") },
        { key: "outline_variant", label: qsTr("Faint outline") },
        { key: "error", label: qsTr("Error") },
        { key: "on_error", label: qsTr("Text on error") },
        { key: "error_container", label: qsTr("Error container") },
        { key: "on_error_container", label: qsTr("Text on error container") }
    ]

    function generate() {
        var result = JSON.parse(core.palette_generate(JSON.stringify({
            accent: accent, surface: tone, secondary: secondary, style: style
        })));
        dark = result.dark;
        light = result.light;
    }

    function openNew() {
        editId = "";
        editPath = "";
        nameField.text = "";
        author = "";
        description = "";
        base = "";
        accent = theme.primary.toString().slice(0, 7);
        tone = "";
        secondary = "";
        style = "material";
        tab = "simple";
        previewDark = theme.isDark;
        error = "";
        generate();
        open();
    }

    // Starts from an existing palette. `id` empty saves a new copy.
    function openFrom(entry, id, name) {
        editId = id;
        editPath = "";
        nameField.text = name;
        author = entry.author || "";
        description = entry.description || "";
        base = entry.base || "";
        dark = entry.dark ? Object.assign({}, entry.dark) : null;
        light = entry.light ? Object.assign({}, entry.light) : null;
        previewDark = theme.isDark ? !!dark : !light;
        var colors = (previewDark ? dark : light) || ({});
        accent = colors.primary || "#8b5cf6";
        tone = "";
        secondary = "";
        style = "material";
        tab = "advanced";
        error = "";
        open();
    }

    // Edits a .loaf file where it sits, even outside the palette folder.
    function openFromPath(path, view) {
        editId = "";
        editPath = path;
        nameField.text = view.name || "";
        author = view.author || "";
        description = view.description || "";
        base = view.base || "";
        dark = view.dark ? Object.assign({}, view.dark) : null;
        light = view.light ? Object.assign({}, view.light) : null;
        previewDark = theme.isDark ? !!dark : !light;
        var colors = (previewDark ? dark : light) || ({});
        accent = colors.primary || "#8b5cf6";
        tone = "";
        secondary = "";
        style = "material";
        tab = "advanced";
        error = view.error || "";
        open();
    }

    function setRole(key, hex) {
        var next = Object.assign({}, shown);
        next[key] = hex;
        if (previewDark)
            dark = next;
        else
            light = next;
    }

    function save() {
        var draft = JSON.stringify({
            name: nameField.text.trim(), author: author, description: description,
            base: base, dark: dark, light: light
        });
        var reply = JSON.parse(editPath.length > 0
            ? core.loaf_save_to(editPath, draft)
            : core.palette_save(editId, draft));
        if (reply.error !== undefined) {
            error = reply.error;
            return;
        }
        close();
        saved(editPath.length > 0 ? "" : reply.value);
    }

    // A colour with its name; clicking picks a new one.
    component Swatch: Item {
        id: swatch
        property string label: ""
        property string value: ""
        // What an unset optional colour is called.
        property string unsetText: qsTr("Automatic")
        signal picked()
        Layout.fillWidth: true
        implicitHeight: 40
        activeFocusOnTab: true
        Keys.onReturnPressed: picked()
        Keys.onSpacePressed: picked()
        Accessible.role: Accessible.Button
        Accessible.name: label
        Accessible.onPressAction: picked()

        Rectangle {
            anchors.fill: parent
            radius: theme.radiusS
            color: swatchMouse.containsMouse || swatch.activeFocus ? theme.hoverOverlay : "transparent"
        }
        Rectangle {
            id: dot
            anchors.left: parent.left
            anchors.leftMargin: 6
            anchors.verticalCenter: parent.verticalCenter
            width: 26
            height: 26
            radius: 13
            color: swatch.value.length > 0 ? swatch.value : "transparent"
            border.width: 1
            border.color: theme.outline
        }
        Column {
            anchors.left: dot.right
            anchors.leftMargin: 10
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            Text {
                width: parent.width
                text: swatch.label
                color: theme.textMain
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                elide: Text.ElideRight
            }
            Text {
                width: parent.width
                text: swatch.value.length > 0 ? swatch.value : swatch.unsetText
                color: theme.textMuted
                font.family: theme.monoFont
                font.pixelSize: theme.fs(11)
                elide: Text.ElideRight
            }
        }
        MouseArea {
            id: swatchMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: swatch.picked()
        }
    }

    function pick(current, allowUnset, apply) {
        picker.apply = apply;
        picker.openWith(current, allowUnset);
    }

    LoafColorPicker {
        id: picker
        property var apply: null
        onAccepted: function(hex) {
            if (apply)
                apply(hex);
        }
    }

    LoafTextField {
        id: nameField
        Layout.fillWidth: true
        placeholderText: qsTr("Palette name")
    }

    // Preview in the draft's own colours.
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 148
        radius: theme.radiusM
        color: editor.shown.background || "transparent"
        border.width: 1
        border.color: theme.outlineVariant

        Rectangle {
            id: previewSide
            x: 8
            y: 8
            width: 132
            height: parent.height - 16
            radius: theme.radiusS
            color: editor.shown.surface_container_low || "transparent"
            Column {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 4
                Rectangle {
                    width: parent.width
                    height: 24
                    radius: 12
                    color: editor.shown.secondary_container || "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        x: 10
                        text: qsTr("Home")
                        color: editor.shown.on_secondary_container || "transparent"
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                    }
                }
                Text {
                    x: 10
                    text: qsTr("Documents")
                    color: editor.shown.on_surface || "transparent"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                }
                Text {
                    x: 10
                    text: qsTr("Muted text")
                    color: editor.shown.on_surface_variant || "transparent"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                }
            }
        }
        Column {
            anchors.left: previewSide.right
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 12
            spacing: 8
            Text {
                text: nameField.text.length > 0 ? nameField.text : qsTr("Palette name")
                color: editor.shown.on_surface || "transparent"
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(15)
                font.bold: true
            }
            Row {
                spacing: 8
                Repeater {
                    model: [
                        { bg: "primary", fg: "on_primary", text: qsTr("Accent") },
                        { bg: "primary_container", fg: "on_primary_container", text: qsTr("Selected") },
                        { bg: "error_container", fg: "on_error_container", text: qsTr("Error") }
                    ]
                    delegate: Rectangle {
                        required property var modelData
                        width: chipText.implicitWidth + 24
                        height: 30
                        radius: 15
                        color: editor.shown[modelData.bg] || "transparent"
                        Text {
                            id: chipText
                            anchors.centerIn: parent
                            text: parent.modelData.text
                            color: editor.shown[parent.modelData.fg] || "transparent"
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(12)
                        }
                    }
                }
            }
            Rectangle {
                width: parent.width
                height: 34
                radius: theme.radiusS
                color: editor.shown.surface_container_high || "transparent"
                border.width: 1
                border.color: editor.shown.outline_variant || "transparent"
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    x: 10
                    text: qsTr("Search")
                    color: editor.shown.on_surface_variant || "transparent"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8
        LoafSegmented {
            options: [
                { value: "simple", label: qsTr("Simple") },
                { value: "advanced", label: qsTr("Advanced") }
            ]
            value: editor.tab
            onSelected: function(value) { editor.tab = value; }
        }
        LoafSegmented {
            options: [
                { value: true, label: qsTr("Dark") },
                { value: false, label: qsTr("Light") }
            ]
            value: editor.previewDark
            onSelected: function(value) { editor.previewDark = value; }
        }
    }

    GridLayout {
        visible: editor.tab === "simple"
        Layout.fillWidth: true
        columns: 3

        Swatch {
            label: qsTr("Accent")
            value: editor.accent
            onPicked: editor.pick(editor.accent, false, function(hex) {
                if (hex.length > 0) { editor.accent = hex; editor.generate(); }
            })
        }
        Swatch {
            label: qsTr("Background tone")
            value: editor.tone
            onPicked: editor.pick(editor.tone, true, function(hex) { editor.tone = hex; editor.generate(); })
        }
        Swatch {
            label: qsTr("Second accent")
            value: editor.secondary
            onPicked: editor.pick(editor.secondary, true, function(hex) { editor.secondary = hex; editor.generate(); })
        }
    }

    LoafSegmented {
        visible: editor.tab === "simple"
        Layout.fillWidth: true
        options: [
            { value: "material", label: qsTr("Material") },
            { value: "tinted", label: qsTr("Tinted") },
            { value: "muted", label: qsTr("Muted") },
            { value: "neutral", label: qsTr("Neutral") }
        ]
        value: editor.style
        onSelected: function(value) { editor.style = value; editor.generate(); }
    }

    Text {
        visible: editor.tab === "advanced" && !(editor.previewDark ? editor.dark : editor.light)
        Layout.fillWidth: true
        text: qsTr("This palette has no colours for this mode. Picking one adds it.")
        color: theme.textMuted
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    GridLayout {
        visible: editor.tab === "advanced"
        Layout.fillWidth: true
        columns: editor.width < 480 ? 2 : 3
        rowSpacing: 2

        Repeater {
            model: editor.roles
            delegate: Swatch {
                required property var modelData
                label: modelData.label
                value: editor.shown[modelData.key] || ""
                onPicked: editor.pick(value, false, function(hex) {
                    if (hex.length > 0)
                        editor.setRole(modelData.key, hex);
                })
            }
        }
    }

    Text {
        visible: editor.error.length > 0
        Layout.fillWidth: true
        text: editor.error
        color: theme.danger
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Cancel")
            onClicked: editor.close()
        }
        LoafButton {
            text: qsTr("Save")
            variant: "filled"
            enabled: nameField.text.trim().length > 0
            onClicked: editor.save()
        }
    }
}
