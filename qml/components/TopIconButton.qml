import QtQuick
import QtQuick.Controls
import app.loaf

Item {
    id: button

    property string iconName: ""
    property string systemIcon: ""
    property string accessibleName: ""
    property bool small: false
    // Shows its tooltip even when tooltips are turned off.
    property bool alwaysTip: false

    // Sits on a tonal pill (ToolGroup) and takes its colors.
    property bool tonal: false
    // A switch that is on.
    property bool checked: false
    readonly property alias hovered: mouseArea.containsMouse
    readonly property color fg: checked ? theme.primaryFg : (tonal ? theme.secondaryContainerFg : theme.textMain)

    signal clicked()

    implicitWidth: small ? 24 : 36
    implicitHeight: small ? 24 : 36
    opacity: enabled ? 1.0 : (tonal ? 0.5 : 0.4)
    Accessible.role: Accessible.Button
    Accessible.name: accessibleName
    Accessible.onPressAction: button.clicked()

    // M3 Expressive icon button: round at rest, morphs toward a rounded
    // square while pressed, on the fast spatial spring.
    Rectangle {
        anchors.fill: parent
        radius: mouseArea.pressed || button.checked ? theme.scaledRadius(Math.min(width, height) * 0.3) : theme.pillRadius(width, height)
        color: button.checked ? (mouseArea.containsMouse ? Qt.lighter(theme.primary, 1.12) : theme.primary)
             : mouseArea.pressed ? (button.tonal ? theme.activeOverlay : theme.secondaryContainer)
             : (mouseArea.containsMouse ? theme.hoverOverlay : "transparent")
        border.width: nativeBridge.keyboardNav && button.activeFocus ? 2 : 0
        border.color: theme.primary

        Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
    }

    LoafIcon {
        visible: theme.iconSource === "phosphor" || button.systemIcon.length === 0
        anchors.centerIn: parent
        name: button.iconName
        size: button.small ? 12 : 18
        color: button.fg
    }

    Image {
        visible: theme.iconSource !== "phosphor" && button.systemIcon.length > 0
        anchors.centerIn: parent
        source: visible ? theme.systemIcon(button.systemIcon) : ""
        width: 18
        height: 18
        sourceSize.width: 36
        sourceSize.height: 36
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: if (button.accessibleName.length > 0 && typeof tooltip !== "undefined")
            tooltip.show(button, button.accessibleName, button.alwaysTip)
        onExited: if (typeof tooltip !== "undefined") tooltip.hide(button)
        onClicked: button.clicked()
    }
}
