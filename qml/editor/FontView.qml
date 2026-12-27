import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Font viewer for a Loaf tab: the face at several sizes, the alphabet and
// figures, and an editable sample line.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""

    function load(f) { file = f; }
    function focusEditor() { sampleField.forceActiveFocus(); }
    function save() { return true; }
    function reload() { loader.source = ""; loader.source = fileUrl(); }
    function fileUrl() { return root.path ? "file://" + root.path.split("/").map(encodeURIComponent).join("/") : ""; }

    FontLoader { id: loader; source: root.fileUrl() }
    readonly property string family: loader.status === FontLoader.Ready ? loader.font.family : ""

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "text-aa"
            title: root.family || root.file.name || ""
            subtitle: root.file.name || ""
            LoafButton {
                icon: "download-simple"
                variant: "tonal"
                property bool done: false
                text: done ? qsTr("Installed") : qsTr("Install")
                enabled: !done
                visible: root.path.indexOf("/.local/share/fonts/") < 0 && root.path.indexOf("/usr/share/fonts/") < 0
                onClicked: {
                    var err = core.install_font(root.path);
                    if (err.length === 0) done = true;
                    else window.toast("error", err);
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainerLow
            clip: true

            Flickable {
                anchors.fill: parent
                contentHeight: col.implicitHeight + 64
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}

                ColumnLayout {
                    id: col
                    x: 32
                    y: 32
                    width: parent.width - 64
                    spacing: 18
                    visible: root.family.length > 0

                    LoafTextField {
                        id: sampleField
                        Layout.fillWidth: true
                        text: qsTr("The quick brown fox jumps over the lazy dog")
                        placeholderText: qsTr("Type a sample")
                    }
                    Text {
                        Layout.fillWidth: true
                        text: "Aa"
                        font.family: root.family
                        font.pixelSize: 120
                        color: theme.primary
                    }
                    Text {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        text: "ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789 !?&@#%(){}[]"
                        font.family: root.family
                        font.pixelSize: 28
                        color: theme.textMain
                        lineHeight: 1.2
                    }
                    Repeater {
                        model: [72, 48, 36, 24, 18, 14, 12]
                        delegate: RowLayout {
                            required property int modelData
                            Layout.fillWidth: true
                            spacing: 16
                            Text {
                                Layout.preferredWidth: 36
                                text: modelData
                                color: theme.textMuted
                                font.pixelSize: theme.fs(11)
                                horizontalAlignment: Text.AlignRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: sampleField.text
                                elide: Text.ElideRight
                                font.family: root.family
                                font.pixelSize: modelData
                                color: theme.textMain
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                anchors.centerIn: parent
                visible: loader.status === FontLoader.Error
                spacing: 8
                LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "text-aa"; size: 36; color: theme.textMuted }
                Text { Layout.alignment: Qt.AlignHCenter; text: qsTr("Can't load this font"); color: theme.textMain; font.pixelSize: theme.fs(16); font.weight: Font.DemiBold }
            }
        }
    }
}
