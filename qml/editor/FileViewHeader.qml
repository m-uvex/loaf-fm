import QtQuick
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Header shared by every file tab: back to the folder, the file's icon in
// an expressive shape, its name with a line of details, then the view's own
// controls (default property) and trailing actions.
RowLayout {
    id: root

    property string icon: "file"
    // Shows the file's own icon when set.
    property string path: ""
    property string title: ""
    property string subtitle: ""
    property bool dirty: false
    property string badge: ""
    default property alias tools: toolRow.data

    spacing: 12

    ToolGroup {
        TopIconButton {
            iconName: "arrow-left"
            accessibleName: qsTr("Back to Folder")
            onClicked: window.showFiles()
        }
    }

    // Icon and name sit on their own solid card: the panel behind them can be
    // see-through, and plain text over a wallpaper is unreadable.
    Rectangle {
        Layout.fillWidth: true
        Layout.maximumWidth: nameRow.implicitWidth + 28
        Layout.minimumWidth: 120
        implicitHeight: 52
        radius: Math.min(theme.radiusXl, height / 2)
        color: theme.surfaceContainerHigh

    RowLayout {
        id: nameRow
        anchors.fill: parent
        anchors.leftMargin: 6
        anchors.rightMargin: 20
        spacing: 12

    Item {
        implicitWidth: 40
        implicitHeight: 40
        MaterialShape {
            anchors.fill: parent
            shape: root.dirty ? MaterialShape.Cookie9Sided : MaterialShape.Cookie4Sided
            color: root.dirty ? theme.tertiaryContainer : theme.secondaryContainer
            animationDuration: theme.animate ? 450 : 0
            rotation: root.dirty ? 20 : 0
            Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        }
        LoafIcon {
            anchors.centerIn: parent
            visible: root.path.length === 0
            name: root.icon
            size: 20
            color: root.dirty ? theme.textMain : theme.secondaryContainerFg
        }
        FileIcon {
            anchors.centerIn: parent
            visible: root.path.length > 0
            path: root.path
            size: 20
            color: root.dirty ? theme.textMain : theme.secondaryContainerFg
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 80
        spacing: 0
        RowLayout {
            spacing: 8
            Layout.fillWidth: true
            Text {
                Layout.fillWidth: true
                Layout.maximumWidth: implicitWidth + 1
                text: root.title
                color: theme.textMain
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(16)
                font.weight: Font.DemiBold
                elide: Text.ElideMiddle
            }
            Rectangle {
                visible: root.dirty || root.badge.length > 0
                implicitWidth: badgeText.implicitWidth + 16
                implicitHeight: 22
                radius: height / 2
                color: root.dirty ? theme.tertiaryContainer : theme.secondaryContainer
                Text {
                    id: badgeText
                    anchors.centerIn: parent
                    text: root.dirty ? qsTr("Unsaved") : root.badge
                    color: root.dirty ? theme.textMain : theme.secondaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11)
                    font.weight: Font.Medium
                }
            }
        }
        Text {
            visible: text.length > 0
            Layout.fillWidth: true
            text: root.subtitle
            color: theme.textMuted
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
            elide: Text.ElideMiddle
        }
    }
    }
    }

    Item { Layout.fillWidth: true; Layout.preferredWidth: 0 }

    RowLayout {
        id: toolRow
        spacing: 8
    }
}
