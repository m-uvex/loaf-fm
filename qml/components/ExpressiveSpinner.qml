import QtQuick
import M3Shapes
import Loaf.Core
import Loaf.Theme

// M3 Expressive 7-shape morphing loading spinner.
MaterialShape {
    id: spinner

    property bool running: visible
    property int stepMs: 650
    property int rotationMs: 4550

    readonly property list<int> sequence: [MaterialShape.SoftBurst, MaterialShape.Cookie9Sided, MaterialShape.Pentagon, MaterialShape.Pill, MaterialShape.Sunny, MaterialShape.Cookie4Sided, MaterialShape.Oval]
    property int step: 0

    shape: sequence[step]
    color: theme.primary
    animationDuration: theme.animate ? stepMs : 0

    Timer {
        interval: spinner.stepMs
        repeat: true
        running: spinner.running && spinner.visible && theme.animate
        onTriggered: spinner.step = (spinner.step + 1) % spinner.sequence.length
    }

    RotationAnimator on rotation {
        running: spinner.running && spinner.visible && theme.animate
        from: 0
        to: 360
        duration: spinner.rotationMs
        loops: Animation.Infinite
    }
}
