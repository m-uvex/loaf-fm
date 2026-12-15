import QtQuick
import M3Shapes
import app.loaf

// Expressive loading indicator: a shape that morphs through the Material
// set while it turns, the same one Share via Link shows.
Item {
    id: root

    property bool running: true
    property real size: 56
    property color color: theme.primary

    implicitWidth: size + 16
    implicitHeight: size + 16

    MaterialShape {
        id: shape
        anchors.centerIn: parent
        width: root.size
        height: root.size
        readonly property var sequence: [MaterialShape.SoftBurst, MaterialShape.Cookie9Sided,
            MaterialShape.Pentagon, MaterialShape.Pill, MaterialShape.Sunny,
            MaterialShape.Cookie4Sided, MaterialShape.Oval]
        property int step: 0
        shape: sequence[step]
        color: root.color
        animationDuration: theme.animate ? 650 : 0
        Timer {
            interval: 650; repeat: true
            running: root.running && root.visible && theme.animate
            onTriggered: shape.step = (shape.step + 1) % shape.sequence.length
        }
        RotationAnimator on rotation {
            running: root.running && root.visible && theme.animate
            from: 0; to: 360; duration: 4550; loops: Animation.Infinite
        }
    }
}
