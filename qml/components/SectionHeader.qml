import QtQuick
import QtQuick.Layouts
import app.loaf

// SectionHeader -- title / subtitle block with an optional icon and a
// right-aligned controls slot (declared children are laid out there).
Item {
    id: root

    property string title: ""
    property string subtitle: ""
    property string icon: ""
    // Fades the heading only; the controls stay at full strength.
    property bool dimmed: false
    readonly property real headingOpacity: dimmed ? 0.45 : 1

    default property alias controls: rightRow.data

    Layout.fillWidth: true
    Layout.preferredHeight: 42
    implicitHeight: 42
    implicitWidth: 200

    RowLayout {
        anchors.fill: parent
        spacing: 10

        LoafIcon {
            visible: root.icon.length > 0
            name: root.icon
            size: 20
            color: theme.primary
            opacity: root.headingOpacity
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0
            opacity: root.headingOpacity

            Text {
                text: root.title
                color: theme.textMain
                font.pixelSize: theme.hfs(22)
                font.family: theme.headerFontFamily
                font.weight: theme.hfw()
                elide: Text.ElideRight
                Layout.fillWidth: true
            }

            Text {
                visible: root.subtitle.length > 0
                text: root.subtitle
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
        }

        RowLayout {
            id: rightRow
            Layout.fillWidth: false
            spacing: 8
            Layout.alignment: Qt.AlignVCenter
        }
    }
}
