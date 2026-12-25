import QtQuick

// Drags a CropFrame. Covers the whole view, so a corner can be caught from
// outside the picture too: whichever edges are near the pointer move.
MouseArea {
    id: root

    property Item box: null
    // Quarter turns and mirroring of the picture, for the cursor's shape.
    property int turn: 0
    property bool mirrored: false
    // Width / height to keep, both as fractions of the picture. 0 is free.
    property real ratio: 0
    signal moved(var crop)

    hoverEnabled: true
    preventStealing: true
    property var side: ({ h: -1, v: -1 })
    property bool inside: false
    property var start: null
    property point from
    cursorShape: side.h >= 0 && side.v >= 0 ? (((side.h === side.v) !== (turn % 2 === 1)) !== mirrored ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
        : side.h >= 0 || side.v >= 0 ? ((side.h >= 0) === (turn % 2 === 0) ? Qt.SizeHorCursor : Qt.SizeVerCursor)
        : inside ? Qt.SizeAllCursor : Qt.ArrowCursor
    function look(m) {
        var p = mapToItem(box, m.x, m.y);
        var l = p.x - box.cx, r = l - box.cw, t = p.y - box.cy, b = t - box.ch;
        // Small crops keep some room in the middle for moving.
        var rx = Math.max(12, Math.min(32, box.cw / 3)), ry = Math.max(12, Math.min(32, box.ch / 3));
        var near = l > -32 && r < 32 && t > -32 && b < 32;
        var h = !near ? -1 : (Math.abs(l) < Math.abs(r) ? (l < rx ? 0 : -1) : (r > -rx ? 1 : -1));
        var v = !near ? -1 : (Math.abs(t) < Math.abs(b) ? (t < ry ? 0 : -1) : (b > -ry ? 1 : -1));
        side = { h: h, v: v };
        box.side = side;
        inside = near;
        return p;
    }
    // The crop with its shape kept, growing away from the edge that stays.
    function shaped(c) {
        var right = start[0] + start[2], bottom = start[1] + start[3];
        var midX = start[0] + start[2] / 2, midY = start[1] + start[3] / 2;
        var roomW = side.h === 0 ? right : (side.h === 1 ? 1 - start[0] : 2 * Math.min(midX, 1 - midX));
        var roomH = side.v === 0 ? bottom : (side.v === 1 ? 1 - start[1] : 2 * Math.min(midY, 1 - midY));
        var w = Math.min(side.h >= 0 ? c[2] : c[3] * ratio, roomW, roomH * ratio), h = w / ratio;
        return [side.h === 0 ? right - w : (side.h === 1 ? start[0] : midX - w / 2),
                side.v === 0 ? bottom - h : (side.v === 1 ? start[1] : midY - h / 2), w, h];
    }
    onPressed: function(m) { from = look(m); start = inside ? box.c.slice() : null; }
    onReleased: start = null
    onCanceled: start = null
    onPositionChanged: function(m) {
        if (!pressed) { look(m); return; }
        if (!start) return;
        var p = mapToItem(box, m.x, m.y);
        var dx = (p.x - from.x) / box.width, dy = (p.y - from.y) / box.height;
        var c = start.slice(), min = 0.02;
        function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }
        if (side.h < 0 && side.v < 0) {
            c[0] = clamp(start[0] + dx, 0, 1 - start[2]);
            c[1] = clamp(start[1] + dy, 0, 1 - start[3]);
        }
        var right = start[0] + start[2], bottom = start[1] + start[3];
        if (side.h === 0) { c[0] = clamp(start[0] + dx, 0, right - min); c[2] = right - c[0]; }
        if (side.h === 1) c[2] = clamp(right + dx, start[0] + min, 1) - start[0];
        if (side.v === 0) { c[1] = clamp(start[1] + dy, 0, bottom - min); c[3] = bottom - c[1]; }
        if (side.v === 1) c[3] = clamp(bottom + dy, start[1] + min, 1) - start[1];
        root.moved(ratio > 0 && (side.h >= 0 || side.v >= 0) ? shaped(c) : c);
    }
}
