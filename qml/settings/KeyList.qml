import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// The shortcuts of a keybinding file, each key drawn as its own cap.
Flickable {
    id: root

    property var keys: []

    function actionLabel(id) {
        var text = String(id || "").replace(/[_-]+/g, " ").replace(/([a-z0-9])([A-Z])/g, "$1 $2").toLowerCase();
        return text.charAt(0).toUpperCase() + text.slice(1);
    }

    clip: true
    contentWidth: width
    contentHeight: grid.implicitHeight
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    GridLayout {
        id: grid
        width: root.width
        columns: root.width >= 620 ? 2 : 1
        columnSpacing: 6
        rowSpacing: 6

        Repeater {
            model: root.keys
            delegate: Rectangle {
                id: row
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                implicitHeight: 60
                radius: theme.scaledRadius(20)
                color: theme.surfaceContainerHigh

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 18
                    anchors.rightMargin: 12
                    spacing: 6

                    Text {
                        Layout.fillWidth: true
                        text: root.actionLabel(row.modelData.action)
                        color: theme.textMain
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(14)
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                    }
                    Repeater {
                        model: String(row.modelData.sequence).split("+")
                        delegate: Rectangle {
                            required property string modelData
                            implicitWidth: Math.max(36, cap.implicitWidth + 20)
                            implicitHeight: 36
                            radius: theme.scaledRadius(12)
                            color: theme.primaryContainer
                            Text {
                                id: cap
                                anchors.centerIn: parent
                                text: parent.modelData
                                color: theme.primaryContainerFg
                                font.family: theme.monoFont
                                font.pixelSize: theme.fs(13)
                                font.weight: Font.Bold
                            }
                        }
                    }
                }
            }
        }
    }
}
