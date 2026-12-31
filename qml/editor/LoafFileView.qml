import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// A .loaf file in a tab: palette colours or keyboard shortcuts, with an
// Edit button that opens the palette editor or the text editor.
Item {
    id: root

    // Set by FileTabView from core.editor_open().
    property var file: ({})
    property bool active: false
    property var loaf: ({})

    readonly property string path: file.path || ""
    readonly property bool ok: loaf.ok === true
    readonly property bool isPalette: loaf.kind === "palette"
    readonly property bool isKeybindings: loaf.kind === "keybindings"
    readonly property var keys: loaf.keys || []
    readonly property var modes: {
        var out = [];
        if (loaf.dark)
            out.push({ label: qsTr("Dark"), colors: loaf.dark });
        if (loaf.light)
            out.push({ label: qsTr("Light"), colors: loaf.light });
        return out;
    }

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
    }

    function focusEditor() {}

    function save(force) {
        return true;
    }

    function edit() {
        if (root.isPalette && root.ok) {
            paletteEditor.openFromPath(root.path, root.loaf);
            return;
        }
        root.editAsText();
    }

    function actionLabel(id) {
        var text = String(id || "").replace(/[_-]+/g, " ").replace(/([a-z0-9])([A-Z])/g, "$1 $2");
        return text.length > 0 ? text.charAt(0).toUpperCase() + text.slice(1) : "";
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            icon: root.isKeybindings ? "keyboard" : "palette"
            title: root.file.name || root.path.split("/").pop()
            subtitle: root.isKeybindings && root.ok
                ? qsTr("%1 shortcuts · %2").arg(root.keys.length).arg(root.path)
                : root.path

            LoafButton {
                text: qsTr("Edit")
                icon: "pencil-simple"
                variant: "filled"
                onClicked: root.edit()
            }
        }

        Flickable {
            id: loafFlick
            visible: root.ok && (root.isPalette || root.isKeybindings)
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: Math.max(height, loafCol.implicitHeight + 24)
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: loafCol
                x: 12
                y: 12
                width: loafFlick.width - 24
                spacing: 14

                ColumnLayout {
                    visible: root.isPalette
                        && ((root.loaf.description || "").length > 0 || (root.loaf.author || "").length > 0)
                    Layout.fillWidth: true
                    spacing: 4

                    Text {
                        visible: (root.loaf.description || "").length > 0
                        Layout.fillWidth: true
                        text: root.loaf.description || ""
                        color: theme.textMain
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(13)
                        wrapMode: Text.Wrap
                    }
                    Text {
                        visible: (root.loaf.author || "").length > 0
                        Layout.fillWidth: true
                        text: qsTr("By %1").arg(root.loaf.author || "")
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                        wrapMode: Text.Wrap
                    }
                }

                GridLayout {
                    visible: root.isPalette
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    columns: root.modes.length > 1 ? 2 : 1
                    columnSpacing: 18
                    rowSpacing: 16

                    Repeater {
                        model: root.modes
                        delegate: PalettePreview {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            Layout.preferredWidth: 1
                            colors: modelData.colors
                            name: modelData.label
                        }
                    }
                }

                Text {
                    visible: root.isPalette && root.modes.length === 0
                    Layout.fillWidth: true
                    text: qsTr("This palette has no colours yet.")
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                    wrapMode: Text.Wrap
                }

                ColumnLayout {
                    visible: root.isKeybindings
                    Layout.fillWidth: true
                    spacing: 8

                    Repeater {
                        model: root.keys
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: 12

                            Text {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: root.actionLabel(modelData.action)
                                color: theme.textMain
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fs(13)
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                implicitWidth: keyText.implicitWidth + 20
                                implicitHeight: 28
                                radius: theme.radiusS
                                color: theme.surfaceContainerHigh
                                border.width: 1
                                border.color: theme.outlineAlpha(theme.outlineVariant)

                                Text {
                                    id: keyText
                                    anchors.centerIn: parent
                                    text: modelData.sequence
                                    color: theme.textMain
                                    font.family: theme.monoFont
                                    font.pixelSize: theme.fs(12)
                                }
                            }
                        }
                    }

                    Text {
                        visible: root.keys.length === 0
                        Layout.fillWidth: true
                        text: qsTr("This keybinding file has no shortcuts.")
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                        wrapMode: Text.Wrap
                    }
                }
            }
        }

        Item {
            visible: !root.ok || (!root.isPalette && !root.isKeybindings)
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(parent.width, 420)
                spacing: 10

                LoafIcon {
                    Layout.alignment: Qt.AlignHCenter
                    name: "warning"
                    size: 36
                    color: theme.textMuted
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    text: qsTr("Can't preview this .loaf file")
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(15)
                    font.bold: true
                    horizontalAlignment: Text.AlignHCenter
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    text: root.loaf.error || qsTr("It is not a palette or keybinding file.")
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                }
            }
        }
    }

    PaletteEditorDialog {
        id: paletteEditor
        onSaved: function() {
            root.reload();
        }
    }
}
