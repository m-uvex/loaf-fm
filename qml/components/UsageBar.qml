import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import app.loaf

// UsageBar -- storage usage bar (value clamped to 0..1). By default the used
// part is drawn as a Material 3 Expressive wavy line, followed by a gap, the
// flat track and a stop dot; wavy: false gives the plain rounded bar.
// indeterminate runs a wavy piece along the track; calm flattens the wave.
Item {
    id: root

    property real value: 0
    property color barColor: theme.primary
    property color trackColor: theme.track
    property bool wavy: true
    property real thickness: 4
    property real amplitude: 3
    property bool indeterminate: false
    property bool calm: false
    property real wavelength: 40
    // Phase of the wavy line (animated).
    property real phase: 0

    Layout.fillWidth: true
    Layout.preferredHeight: implicitHeight
    implicitHeight: root.wavy ? root.thickness + root.amplitude * 2 + 2 : 6
    implicitWidth: 120

    readonly property real clampedValue: Math.max(0, Math.min(1, isNaN(root.value) ? 0 : root.value))
    property real shown: root.clampedValue
    Behavior on shown { enabled: theme.animate; NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }

    // Animates the wave phase.
    // Stops in low-power mode and with reduced motion.
    NumberAnimation on phase {
        running: theme.animate && root.visible && root.wavy && !root.calm && (root.indeterminate || root.shown > 0.001)
        from: 0; to: 2 * Math.PI; duration: 2400; loops: Animation.Infinite
        easing.type: Easing.Linear
    }

    Connections {
        target: theme
        function onAnimateChanged() {
            if (!theme.animate)
                root.phase = 0;
        }
    }

    Rectangle {
        visible: !root.wavy
        anchors.fill: parent
        radius: theme.pillRadius(width, height)
        color: root.trackColor

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }
    }

    Rectangle {
        visible: !root.wavy
        height: parent.height
        radius: theme.pillRadius(width, height)
        color: root.barColor
        width: parent.width * root.shown

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }
    }

    // How much of the wave is left, 0 is a straight line.
    property real swell: root.calm ? 0 : 1
    Behavior on swell { enabled: theme.animate; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

    // Place of the running piece. Its end trails its start, so it stretches
    // while it speeds up and closes at the far side.
    property real sweep: 0.55
    NumberAnimation on sweep {
        running: theme.animate && root.visible && root.indeterminate && !root.calm
        from: 0; to: 1; duration: 1900; loops: Animation.Infinite
    }
    function eased(t) { t = Math.max(0, Math.min(1, t)); return t * t * (3 - 2 * t); }
    readonly property real tail: root.indeterminate ? root.eased(root.sweep * 1.5 - 0.5) : 0
    readonly property real head: root.indeterminate ? root.eased(root.sweep * 1.5) : root.shown

    readonly property real cap: root.thickness / 2
    readonly property real activeStart: root.cap + (root.width - root.thickness) * root.tail
    readonly property real gap: root.thickness + 2
    readonly property real activeEnd: root.cap + (root.width - root.thickness) * root.head
    readonly property real trackStart: Math.min(root.width - root.cap, root.activeEnd + root.gap + root.thickness)

    function wave() {
        var mid = root.height / 2, pts = [];
        var len = root.activeEnd - root.activeStart;
        // Flatten the wave while the bar is shorter than one wavelength.
        var amp = root.amplitude * root.swell * Math.min(1, len / root.wavelength);
        // More steps = smoother curve, especially when animated.
        var steps = Math.max(8, Math.ceil(len / 4));
        for (var i = 0; i <= steps; i++) {
            var x = root.activeStart + len * i / steps;
            pts.push(Qt.point(x, mid + Math.sin((x - root.cap) / root.wavelength * Math.PI * 2 + root.phase) * amp));
        }
        return pts;
    }

    Shape {
        visible: root.wavy
        anchors.fill: parent

        ShapePath {
            strokeColor: root.trackStart < root.width - root.cap ? root.trackColor : "transparent"
            strokeWidth: root.thickness
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            startX: root.trackStart
            startY: root.height / 2

            PathLine { x: root.width - root.cap; y: root.height / 2 }
        }

        // Track behind the running piece.
        ShapePath {
            readonly property real end: root.activeStart - root.gap - root.thickness
            strokeColor: root.indeterminate && end > root.cap ? root.trackColor : "transparent"
            strokeWidth: root.thickness
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            startX: root.cap
            startY: root.height / 2

            PathLine { x: Math.max(root.cap, root.activeStart - root.gap - root.thickness); y: root.height / 2 }
        }

        ShapePath {
            strokeColor: root.head - root.tail > 0.001 ? root.barColor : "transparent"
            strokeWidth: root.thickness
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            fillColor: "transparent"

            PathPolyline { path: root.wave() }
        }
    }

    // Stop indicator at the end of the track.
    Rectangle {
        visible: root.wavy && !root.indeterminate && root.shown < 0.98
        width: root.thickness
        height: root.thickness
        radius: theme.pillRadius(width, height)
        x: root.width - width
        y: (root.height - height) / 2
        color: root.barColor
    }
}
