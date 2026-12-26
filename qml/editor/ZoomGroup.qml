import QtQuick
import QtQuick.Layouts
import app.loaf

// Zoom out / percentage (click to reset) / zoom in, in one pill.
ToolGroup {
    id: root
    property real zoom: 1
    signal zoomOut()
    signal zoomIn()
    signal reset()
    TopIconButton { iconName: "minus"; accessibleName: qsTr("Zoom Out"); onClicked: root.zoomOut() }
    Text {
        id: percent
        Layout.minimumWidth: 44
        horizontalAlignment: Text.AlignHCenter
        text: Math.round(root.zoom * 100) + "%"
        color: theme.secondaryContainerFg
        font.pixelSize: theme.fs(12)
        font.weight: Font.Medium
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: tooltip.show(percent, qsTr("Reset Zoom"), root.alwaysTips)
            onExited: tooltip.hide(percent)
            onClicked: root.reset()
        }
    }
    TopIconButton { iconName: "plus"; accessibleName: qsTr("Zoom In"); onClicked: root.zoomIn() }
}
