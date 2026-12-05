import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme

// LoafListGroup -- grouped list surface, the same card look as SettingCard.
// Rows inside (LoafListRow) use a radius concentric with this one, so their
// hover state fits the corners.
Rectangle {
    id: root

    readonly property real inset: 6

    default property alias content: inner.data

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    radius: theme.radiusL
    color: theme.surfaceContainer
    border.width: 1
    border.color: theme.outlineAlpha(theme.borderSubtle)
    implicitHeight: inner.implicitHeight + 2 * root.inset
    implicitWidth: 200

    Behavior on color {
        enabled: theme.animate
        ColorAnimation {
            duration: theme.durationNormal
        }
    }

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: root.inset
        spacing: 2
    }
}
