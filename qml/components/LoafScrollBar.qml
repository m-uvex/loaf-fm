import QtQuick
import QtQuick.Controls
import Loaf.Core
import Loaf.Theme

// Shared pill ScrollBar for file views and horizontal strips.
// Root IS ScrollBar directly (0 extra wrapper Items).
ScrollBar {
    id: bar

    readonly property bool activeVisual: bar.active || bar.hovered || bar.pressed

    background: Item {}
    padding: 2

    contentItem: Rectangle {
        implicitWidth: bar.orientation === Qt.Horizontal ? 32 : 6
        implicitHeight: bar.orientation === Qt.Horizontal ? 4 : 32
        radius: bar.orientation === Qt.Horizontal ? height / 2 : theme.scaledRadius(3)
        color: bar.pressed ? theme.primary : (bar.hovered ? theme.outline : theme.outlineVariant)
        opacity: bar.activeVisual ? 1.0 : 0.0
        Behavior on opacity {
            enabled: theme.animate
            NumberAnimation {
                duration: 200
            }
        }
    }
}
