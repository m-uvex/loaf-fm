import QtQuick

// Turns a two-finger touchpad scroll into a swipe or a circle. Deltas follow
// the fingers: positive x is rightwards, positive y is downwards.
QtObject {
    id: root

    signal swiped(int direction) // 1: fingers moved right, -1: left
    signal circled(bool clockwise)
    signal shaken()

    readonly property real swipeDistance: 120
    readonly property real circleTurn: 5.8 // radians, a little short of a full turn
    readonly property real circleLength: 200
    readonly property real segment: 12
    readonly property real shakeRun: 30

    property bool active: false
    property bool consumed: false
    property real sumX: 0
    property real sumY: 0
    property real partX: 0
    property real partY: 0
    property real length: 0
    property real turn: 0
    property real heading: 0
    property bool hasHeading: false
    property int shakeSide: 0
    property real run: 0
    property int reversals: 0

    function begin() {
        active = true;
        consumed = false;
        hasHeading = false;
        sumX = 0;
        sumY = 0;
        partX = 0;
        partY = 0;
        length = 0;
        turn = 0;
        shakeSide = 0;
        run = 0;
        reversals = 0;
    }

    function feed(dx, dy) {
        if (!active)
            begin();
        sumX += dx;
        sumY += dy;
        shake(dx, dy);
        partX += dx;
        partY += dy;
        var step = Math.sqrt(partX * partX + partY * partY);
        if (step < segment)
            return;
        var next = Math.atan2(partY, partX);
        if (hasHeading) {
            var bend = next - heading;
            while (bend > Math.PI)
                bend -= 2 * Math.PI;
            while (bend <= -Math.PI)
                bend += 2 * Math.PI;
            // A reversal is scrubbing back and forth, not drawing a circle.
            if (Math.abs(bend) > 2.2) {
                turn = 0;
                length = 0;
            } else {
                turn += bend;
            }
        }
        heading = next;
        hasHeading = true;
        length += step;
        partX = 0;
        partY = 0;
        if (!consumed && Math.abs(turn) >= circleTurn && length >= circleLength) {
            consumed = true;
            circled(turn > 0);
        }
    }

    // Three quick turnarounds, mostly sideways.
    function shake(dx, dy) {
        if (dx === 0 || Math.abs(dy) > Math.abs(dx))
            return;
        var side = dx > 0 ? 1 : -1;
        if (side !== shakeSide) {
            reversals = shakeSide !== 0 && run >= shakeRun ? reversals + 1 : 0;
            shakeSide = side;
            run = 0;
        }
        run += Math.abs(dx);
        if (!consumed && reversals >= 3 && run >= shakeRun) {
            consumed = true;
            shaken();
        }
    }

    function end() {
        if (!active)
            return;
        active = false;
        console.debug("touchpad gesture", Math.round(sumX), Math.round(sumY), turn.toFixed(1), Math.round(length));
        if (consumed)
            return;
        if (Math.abs(sumX) >= swipeDistance && Math.abs(sumX) > 2.5 * Math.abs(sumY) && Math.abs(turn) < 1.5)
            swiped(sumX > 0 ? 1 : -1);
    }
}
