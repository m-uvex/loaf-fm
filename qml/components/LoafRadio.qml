import QtQuick
import QtQuick.Controls
import app.loaf

RadioButton {
    id: control
    spacing: 8
    hoverEnabled: true
    Accessible.name: text

    indicator: Item {
        implicitWidth: 18
        implicitHeight: 18
        x: control.leftPadding
        y: (control.height - height) / 2
        opacity: control.enabled ? 1.0 : 0.38

        Rectangle {
            anchors.fill: parent
            anchors.margins: -4
            radius: theme.pillRadius(width, height)
            color: "transparent"
            border.width: 2
            border.color: theme.secondary
            visible: control.visualFocus
        }

        // Hover halo, mirroring the switch and palette cards.
        Rectangle {
            anchors.centerIn: parent
            width: 32
            height: 32
            radius: theme.pillRadius(width, height)
            color: theme.primary
            opacity: control.pressed ? 0.10 : (control.hovered ? 0.08 : 0.0)
            visible: opacity > 0.01
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        }

        Rectangle {
            id: ring
            anchors.centerIn: parent
            width: 18
            height: 18
            radius: theme.pillRadius(width, height)
            color: "transparent"
            border.color: control.checked ? theme.primary
                : (control.hovered ? theme.textMain : theme.textMuted)
            border.width: 2

            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

            Rectangle {
                anchors.centerIn: parent
                width: 8
                height: 8
                radius: theme.scaledRadius(4)
                color: theme.primary
                visible: control.checked

            }
        }
    }

    contentItem: Text {
        text: control.text
        color: theme.textMain
        opacity: control.enabled ? 1.0 : 0.38
        font.pixelSize: theme.fs(12)
        leftPadding: control.indicator.width + control.spacing
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
