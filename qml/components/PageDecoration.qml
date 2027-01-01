import QtQuick
import M3Shapes
import app.loaf

// The shapes beside the heading of This PC and a device's page. They settle
// in when the page opens and react to the pointer; nothing loops, so an idle
// page draws nothing.
Item {
    id: root

    // An absent device: tonal surfaces instead of color.
    property bool muted: false

    implicitWidth: 168
    implicitHeight: 104

    readonly property bool hovered: hover.hovered
    HoverHandler { id: hover }

    component Piece: MaterialShape {
        id: piece
        property int restShape: MaterialShape.Circle
        property int hoverShape: restShape
        property real restAngle: 0
        property real turn: 0
        property int order: 0
        property real pop: 1

        shape: root.hovered ? hoverShape : restShape
        animationDuration: theme.animate ? 450 : 0
        rotation: restAngle + (root.hovered ? turn : 0) - (1 - pop) * 90
        scale: pop
        opacity: pop
        Behavior on rotation { enabled: theme.animate && !entrance.running; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

        SequentialAnimation {
            id: entrance
            PauseAnimation { duration: piece.order * 60 }
            NumberAnimation { target: piece; property: "pop"; from: 0; to: 1; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
        }

        function enter() {
            if (!theme.animate) {
                entrance.stop();
                piece.pop = 1;
                return;
            }
            piece.pop = 0;
            entrance.restart();
        }
        Connections {
            target: root
            function onVisibleChanged() { if (root.visible) piece.enter(); }
        }
    }

    Piece {
        x: 8; y: 14
        width: 84; height: 84
        restShape: MaterialShape.Cookie9Sided
        hoverShape: MaterialShape.Flower
        turn: 40
        color: root.muted ? theme.surfaceContainerHigh : theme.tertiaryContainer
    }
    Piece {
        x: 70; y: 2
        width: 62; height: 62
        order: 1
        restShape: MaterialShape.Pill
        hoverShape: MaterialShape.Clover4Leaf
        turn: -45
        color: root.muted ? theme.surfaceContainerHighest : theme.primaryContainer
    }
    Piece {
        x: 112; y: 54
        width: 44; height: 44
        order: 2
        restShape: MaterialShape.Sunny
        hoverShape: MaterialShape.VerySunny
        turn: 60
        color: root.muted ? theme.outlineVariant : theme.secondaryContainer
    }
    Piece {
        x: 92; y: 70
        width: 16; height: 16
        order: 3
        color: root.muted ? theme.outline : theme.primary
    }
    Piece {
        x: 148; y: 18
        width: 12; height: 12
        order: 4
        restShape: MaterialShape.Diamond
        turn: 90
        color: root.muted ? theme.outline : theme.tertiaryContainer
    }
}
