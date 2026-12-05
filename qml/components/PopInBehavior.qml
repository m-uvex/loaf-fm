import QtQuick

// Non-visual helper encapsulating staggered menu item pop-in/reset animations.
QtObject {
    id: behavior

    property Item target: null
    property Translate translateTransform: null

    readonly property ParallelAnimation anim: ParallelAnimation {
        property int delayMs: 0
        SequentialAnimation {
            PauseAnimation {
                duration: anim.delayMs
            }
            ParallelAnimation {
                NumberAnimation {
                    target: behavior.translateTransform
                    property: "y"
                    from: -10
                    to: 0
                    duration: 200
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: behavior.target
                    property: "scale"
                    from: 0.90
                    to: 1.0
                    duration: 220
                    easing.type: Easing.OutBack
                    easing.overshoot: 1.2
                }
                NumberAnimation {
                    target: behavior.target
                    property: "opacity"
                    from: 0.0
                    to: 1.0
                    duration: 160
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    function popIn(delayMs) {
        if (!target)
            return;
        anim.stop();
        if (translateTransform)
            translateTransform.y = -10;
        target.scale = 0.90;
        target.opacity = 0.0;
        anim.delayMs = delayMs || 0;
        anim.start();
    }

    function reset() {
        anim.stop();
        if (translateTransform)
            translateTransform.y = 0;
        if (target) {
            target.scale = 1.0;
            target.opacity = 1.0;
        }
    }
}
