import QtQuick
import QtQuick.Layouts
import app.loaf

// LoafButton -- Material 3 Expressive button.
// variant: "text" | "filled" | "tonal" | "outlined" | "elevated" | "danger"
Item {
    id: root

    property string text: ""
    property string icon: ""
    property string variant: "text"
    property bool checked: false
    // Label and icon colour on surfaces the variants don't cover.
    property color tint: "transparent"
    property string accessibleName: ""
    // Small status dot after the label; transparent draws none.
    property color dotColor: "transparent"
    // Hover label shown after the shared tooltip delay; empty keeps it silent
    // unless the button is icon-only, where accessibleName doubles as the label.
    property string tooltipText: ""
    readonly property string effectiveTooltipText: tooltipText.length > 0
        ? tooltipText : (iconOnly ? accessibleName : "")
    Accessible.name: accessibleName.length > 0 ? accessibleName : (text.length > 0 ? text : icon)
    Accessible.role: Accessible.Button
    Accessible.onPressAction: root.clicked()

    // Handled here so every LoafButton is reachable and activatable without a
    // mouse, including the icon-only ones inside dialogs and toolbars.
    activeFocusOnTab: root.enabled
    Keys.onReturnPressed: function(event) {
        if (!root.enabled) return;
        event.accepted = true;
        root.clicked();
    }
    Keys.onEnterPressed: function(event) {
        if (!root.enabled) return;
        event.accepted = true;
        root.clicked();
    }
    Keys.onSpacePressed: function(event) {
        if (!root.enabled) return;
        event.accepted = true;
        root.clicked();
    }
    Accessible.ignored: !root.enabled

    // Hover signals for callers that want their own hover handling (e.g.
    // tooltip wiring from outside this file).
    signal hoverEntered()
    signal hoverExited()

    signal clicked()

    readonly property bool iconOnly: text.length === 0
    readonly property alias containsMouse: mouse.containsMouse
    readonly property alias hovered: mouse.containsMouse

    implicitHeight: 34
    implicitWidth: iconOnly ? 34 : (contentRow.implicitWidth + 28)
    Layout.preferredHeight: 34
    Layout.preferredWidth: implicitWidth

    opacity: enabled ? 1.0 : 0.38

    // M3 Expressive shape morph: round at rest, square when toggled on,
    // and corners tighten while pressed (small button: 8dp pressed, 12dp
    // selected), on the fast spatial spring.
    readonly property real cornerRadius: mouse.pressed ? theme.scaledRadius(8) : (checked ? theme.scaledRadius(12) : theme.pillRadius(width, height))

    readonly property color bgColor: {
        switch (variant) {
        case "filled": return theme.primary;
        case "tonal": return theme.secondaryContainer;
        case "elevated": return theme.surfaceContainerLow;
        case "danger": return theme.dangerContainer;
        case "outlined": return "transparent";
        default: return "transparent";
        }
    }

    readonly property color fgColor: {
        if (tint.a > 0)
            return tint;
        switch (variant) {
        case "filled": return theme.primaryFg;
        case "tonal": return theme.secondaryContainerFg;
        case "danger": return theme.dangerContainerFg;
        case "outlined": return theme.textMuted;
        case "text": return theme.accentText;
        default: return theme.textMain;
        }
    }

    readonly property color hoverBg: {
        switch (variant) {
        case "filled": return theme.hoverOn(theme.primary, theme.primaryFg);
        case "tonal": return theme.hoverOn(theme.secondaryContainer, theme.secondaryContainerFg);
        case "danger": return theme.hoverOn(theme.dangerContainer, theme.textMain);
        case "elevated": return theme.hoverOverlay;
        default: return theme.hoverOverlay;
        }
    }

    // Soft layered elevation underlay (elevated variant).
    Rectangle {
        visible: root.variant === "elevated"
        anchors.fill: parent
        anchors.topMargin: 3
        anchors.leftMargin: 1
        anchors.rightMargin: 1
        radius: root.cornerRadius
        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        color: theme.outlineVariant
        opacity: 0.55
    }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: root.cornerRadius
        color: mouse.containsMouse ? root.hoverBg : root.bgColor
        border.width: root.variant === "outlined" ? 1 : 0
        border.color: theme.outlineVariant

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
    }

    Rectangle {
        anchors.fill: parent
        radius: root.cornerRadius
        color: "transparent"
        border.width: 2
        border.color: theme.secondary
        visible: nativeBridge.keyboardNav && root.activeFocus
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: 8

        LoafIcon {
            visible: root.icon.length > 0
            name: root.icon
            size: 16
            color: root.fgColor
        }

        Text {
            visible: root.text.length > 0
            text: root.text
            color: root.fgColor
            font.pixelSize: theme.fs(13)
            font.weight: Font.Medium
            font.family: theme.fontFamily
        }

        Rectangle {
            visible: root.dotColor.a > 0
            Layout.preferredWidth: 6
            Layout.preferredHeight: 6
            radius: 3
            color: root.dotColor
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        enabled: root.enabled
        cursorShape: Qt.PointingHandCursor
        onEntered: {
            root.hoverEntered();
            if (root.effectiveTooltipText.length > 0 && typeof tooltip !== "undefined")
                tooltip.show(root, root.effectiveTooltipText)
        }
        onExited: {
            root.hoverExited();
            if (typeof tooltip !== "undefined")
                tooltip.hide(root)
        }
        onClicked: root.clicked()
    }
}
