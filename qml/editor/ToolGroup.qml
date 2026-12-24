import QtQuick
import QtQuick.Layouts
import app.loaf

// A pill that holds a few icon buttons, like the toolbar chips up top.
Rectangle {
    id: root
    default property alias buttons: row.data
    implicitWidth: row.implicitWidth + 8
    implicitHeight: 44
    radius: height / 2
    color: theme.surfaceContainer
    border.width: 1
    border.color: theme.outlineAlpha(theme.outlineVariant)
    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 2
    }
}
