import QtQuick
import QtQuick.Controls
import app.loaf

Item {
    id: button

    property string iconName: ""
    property string systemIcon: ""
    property string accessibleName: ""
    property bool small: false

    // Sits on a tonal pill (ToolGroup) and takes its colors.
    property bool tonal: false
    // A switch that is on.
    property bool checked: false
    readonly property alias hovered: mouseArea.containsMouse
    readonly property color fg: checked ? theme.primaryFg : (tonal ? theme.secondaryContainerFg : theme.textMain)

    signal clicked()

    implicitWidth: small ? 24 : 36
    implicitHeight: small ? 24 : 36
    opacity: enabled ? 1.0 : 0.38
    activeFocusOnTab: enabled
    Keys.onReturnPressed: button.clicked()
    Keys.onEnterPressed: button.clicked()
    Keys.onSpacePressed: button.clicked()
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.onPressAction: button.clicked()

    // M3 Expressive icon button: round at rest, morphs toward a rounded
    // square while pressed, on the fast spatial spring.
    Rectangle {
        anchors.fill: parent
        radius: mouseArea.pressed || button.checked ? theme.scaledRadius(Math.min(width, height) * 0.3) : theme.pillRadius(width, height)
        color: button.checked ? (mouseArea.containsMouse ? theme.hoverOn(theme.primary, theme.primaryFg) : theme.primary)
             : mouseArea.pressed ? (button.tonal ? theme.activeOverlay : theme.secondaryContainer)
             : (mouseArea.containsMouse ? theme.hoverOverlay : "transparent")
        border.width: nativeBridge.keyboardNav && button.activeFocus ? 2 : 0
        border.color: theme.secondary

        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    }

    LoafIcon {
        anchors.centerIn: parent
        name: button.iconName
        systemName: button.systemIcon
        size: button.small ? 12 : 18
        color: button.fg
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: if (button.accessibleName.length > 0 && typeof tooltip !== "undefined")
            tooltip.show(button, button.accessibleName)
        onExited: if (typeof tooltip !== "undefined") tooltip.hide(button)
        onClicked: button.clicked()
    }
}
