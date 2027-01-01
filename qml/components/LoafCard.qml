import QtQuick
import QtQuick.Layouts
import app.loaf

// LoafCard -- Material 3 surface card with an optional outline and hover state.
Rectangle {
    id: root

    property color cardColor: theme.surfaceContainerLow
    property bool outline: true
    property bool interactive: false
    property real padding: 14

    default property alias content: inner.data

    radius: cardMouse.pressed ? theme.radiusM : theme.radiusL
    Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
    color: cardColor
    border.width: outline ? 1 : 0
    border.color: theme.outlineAlpha(theme.borderSubtle)

    implicitHeight: inner.implicitHeight + 2 * padding
    implicitWidth: inner.implicitWidth + 2 * padding

    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

    Rectangle {
        id: hoverLayer
        anchors.fill: parent
        radius: root.radius
        color: cardMouse.containsMouse ? theme.menuItemHover : "transparent"
        visible: root.interactive

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    }

    ColumnLayout {
        id: inner
        anchors.fill: parent
        anchors.margins: root.padding
        spacing: 8
    }

    MouseArea {
        id: cardMouse
        anchors.fill: parent
        visible: root.interactive
        enabled: root.interactive
        hoverEnabled: root.interactive
        cursorShape: Qt.PointingHandCursor
    }
}
