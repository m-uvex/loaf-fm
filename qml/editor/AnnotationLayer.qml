import QtQuick
import LoafEditor
import app.loaf

// Markup over one image or PDF page: shows the items and handles drawing,
// typing, moving and erasing. Points are fractions of the page, so markup
// stays put at any zoom. See cpp/loaf/annotations.h for the item format.
Item {
    id: root

    property var items: []
    // "", "select", "pen", "hl", "line", "arrow", "rect", "ellipse", "text", "eraser"
    property string tool: ""
    property color inkColor: "red"
    property real strokeWidth: 0.004
    property real fontSize: 0.03
    // How the page is turned and mirrored, so typed text reads upright.
    property int turn: 0
    property bool mirrorX: false
    property bool mirrorY: false
    // False when another page has the selection.
    property bool current: true
    signal edited(var items)
    signal touched()
    // The pointer in select mode while not over markup, or -1, -1.
    signal pointerAt(real x, real y)
    // Whether something below the markup can be grabbed there.
    property bool overOther: false

    property var live: null      // items while moving or erasing
    property var draft: null     // the stroke or shape being drawn
    property int selected: -1
    property int editing: -1     // text item open in the editor
    readonly property var shown: live !== null ? live : (items || [])

    onItemsChanged: { live = null; if (selected >= items.length) selected = -1; }
    onCurrentChanged: if (!current) { selected = -1; finishText(); }
    onToolChanged: { finishText(); draft = null; live = null; if (tool !== "select") selected = -1; }

    function round(v) { return Math.round(v * 100000) / 100000; }
    function deleteSelected() {
        if (selected < 0) return;
        var next = shown.slice();
        next.splice(selected, 1);
        selected = -1;
        edited(next);
    }

    // The item's box in pixels.
    function boxOf(it) {
        if (it.t === "text") {
            var s = canvas.textSize(it.s, it.fs, width / Math.max(1, height));
            var ex = s.width * width * (it.fx ? -1 : 1), ey = s.height * height * (it.fy ? -1 : 1);
            for (var q = 0; q < (it.r || 0); ++q) { var t = ex; ex = ey; ey = -t; }
            return Qt.rect(it.p[0] * width + Math.min(0, ex), it.p[1] * height + Math.min(0, ey), Math.abs(ex), Math.abs(ey));
        }
        var x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
        for (var i = 0; i + 1 < it.p.length; i += 2) {
            x0 = Math.min(x0, it.p[i]); x1 = Math.max(x1, it.p[i]);
            y0 = Math.min(y0, it.p[i + 1]); y1 = Math.max(y1, it.p[i + 1]);
        }
        return Qt.rect(x0 * width, y0 * height, (x1 - x0) * width, (y1 - y0) * height);
    }
    function segmentDistance(px, py, ax, ay, bx, by) {
        var dx = bx - ax, dy = by - ay;
        var len = dx * dx + dy * dy;
        var t = len > 0 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / len)) : 0;
        return Math.hypot(px - ax - t * dx, py - ay - t * dy);
    }
    function touches(it, x, y) {
        var b = boxOf(it);
        if (it.t === "text")
            return x >= b.x - 4 && x <= b.x + b.width + 4 && y >= b.y - 4 && y <= b.y + b.height + 4;
        var reach = Math.max(8, it.w * width / 2 + 4);
        if (it.t === "rect") {
            var r = b.x + b.width, bottom = b.y + b.height;
            return Math.min(segmentDistance(x, y, b.x, b.y, r, b.y), segmentDistance(x, y, r, b.y, r, bottom),
                            segmentDistance(x, y, r, bottom, b.x, bottom), segmentDistance(x, y, b.x, bottom, b.x, b.y)) <= reach;
        }
        if (it.t === "ellipse") {
            var rx = Math.max(1, b.width / 2), ry = Math.max(1, b.height / 2);
            var d = Math.hypot((x - b.x - rx) / rx, (y - b.y - ry) / ry);
            return Math.abs(d - 1) * Math.min(rx, ry) <= reach;
        }
        if (it.p.length === 2)
            return Math.hypot(x - it.p[0] * width, y - it.p[1] * height) <= reach;
        for (var i = 0; i + 3 < it.p.length; i += 2) {
            if (segmentDistance(x, y, it.p[i] * width, it.p[i + 1] * height, it.p[i + 2] * width, it.p[i + 3] * height) <= reach)
                return true;
        }
        return false;
    }
    function hit(x, y, textOnly) {
        for (var i = shown.length - 1; i >= 0; --i) {
            if ((!textOnly || shown[i].t === "text") && touches(shown[i], x, y))
                return i;
        }
        return -1;
    }

    // ---- typing ----
    function startText(index, x, y) {
        var it = index >= 0 ? shown[index] : null;
        textBox.origin = it ? it.p : [round(x / width), round(y / height)];
        textBox.size = it ? it.fs : fontSize;
        textBox.ink = it ? it.c : String(inkColor);
        textBox.turn = it ? (it.r || 0) : turn;
        textBox.flipX = it ? !!it.fx : mirrorX;
        textBox.flipY = it ? !!it.fy : mirrorY;
        input.text = it ? it.s : "";
        editing = index;
        textBox.visible = true;
        input.forceActiveFocus();
        input.cursorPosition = input.length;
    }
    function finishText() {
        if (!textBox.visible) return;
        textBox.visible = false;
        // A hidden field keeps the focus, and with it the Delete key.
        if (input.activeFocus) root.forceActiveFocus();
        var next = (items || []).slice();
        var text = input.text.replace(/\s+$/, "");
        var it = { t: "text", c: textBox.ink, fs: textBox.size, p: textBox.origin, s: text, r: textBox.turn, fx: textBox.flipX, fy: textBox.flipY };
        var index = editing;
        editing = -1;
        if (index >= 0) {
            if (text.length > 0) next[index] = it;
            else next.splice(index, 1);
        } else if (text.length > 0) {
            next.push(it);
        } else {
            return;
        }
        edited(next);
    }

    // Large pages keep a bounded texture; the painter scales to fit it.
    readonly property size canvasTexture: {
        var k = Math.min(1, 3000 / Math.max(1, width, height));
        return Qt.size(Math.ceil(width * k), Math.ceil(height * k));
    }

    AnnotationCanvas {
        id: canvas
        anchors.fill: parent
        visible: root.shown.length > 0
        textureSize: root.canvasTexture
        items: {
            if (root.editing < 0) return JSON.stringify(root.shown);
            return JSON.stringify(root.shown.filter(function(_, i) { return i !== root.editing; }));
        }
    }
    AnnotationCanvas {
        anchors.fill: parent
        visible: root.draft !== null
        textureSize: root.canvasTexture
        items: root.draft !== null ? JSON.stringify([root.draft]) : "[]"
    }

    // Outline of the selected item
    Rectangle {
        readonly property rect box: root.selected >= 0 && root.selected < root.shown.length ? root.boxOf(root.shown[root.selected]) : Qt.rect(0, 0, 0, 0)
        visible: root.selected >= 0
        x: box.x - 8
        y: box.y - 8
        width: box.width + 16
        height: box.height + 16
        radius: 8
        color: "transparent"
        border.width: 2
        border.color: theme.primary
    }

    MouseArea {
        id: area
        anchors.fill: parent
        enabled: root.tool !== ""
        hoverEnabled: root.tool === "select"
        preventStealing: root.tool !== "select" || root.selected >= 0
        cursorShape: root.tool === "select" ? (root.hit(mouseX, mouseY, false) >= 0 || root.overOther ? Qt.SizeAllCursor : Qt.ArrowCursor)
            : root.tool === "text" ? Qt.IBeamCursor : Qt.CrossCursor
        property real startX: 0
        property real startY: 0
        property var before: null

        function eraseAt(x, y) {
            var i = root.hit(x, y, false);
            if (i < 0) return;
            var next = root.shown.slice();
            next.splice(i, 1);
            root.live = next;
        }

        onPressed: function(m) {
            root.touched();
            startX = m.x;
            startY = m.y;
            var x = root.round(m.x / width), y = root.round(m.y / height);
            switch (root.tool) {
            case "select":
                root.selected = root.hit(m.x, m.y, false);
                before = root.selected >= 0 ? root.shown[root.selected].p : null;
                m.accepted = root.selected >= 0;
                break;
            case "eraser":
                eraseAt(m.x, m.y);
                break;
            case "text":
                break;
            case "pen":
            case "hl":
                root.draft = { t: root.tool, c: String(root.inkColor), w: root.strokeWidth, p: [x, y] };
                break;
            default:
                root.draft = { t: root.tool, c: String(root.inkColor), w: root.strokeWidth, p: [x, y, x, y] };
            }
        }
        onPositionChanged: function(m) {
            if (!pressed) {
                if (root.tool !== "select") return;
                var own = root.hit(m.x, m.y, false) >= 0;
                root.pointerAt(own ? -1 : m.x, own ? -1 : m.y);
                return;
            }
            if (root.tool === "eraser") { eraseAt(m.x, m.y); return; }
            if (root.tool === "select") {
                if (!before) return;
                var dx = (m.x - startX) / width, dy = (m.y - startY) / height;
                var next = root.shown.slice();
                next[root.selected] = Object.assign({}, next[root.selected], {
                    p: before.map(function(v, i) { return root.round(v + (i % 2 ? dy : dx)); })
                });
                root.live = next;
                return;
            }
            if (!root.draft) return;
            var p = root.draft.p, x = root.round(m.x / width), y = root.round(m.y / height);
            if (root.tool === "pen" || root.tool === "hl") {
                if (Math.hypot(m.x - p[p.length - 2] * width, m.y - p[p.length - 1] * height) < 2) return;
                p = p.concat([x, y]);
            } else {
                p = [p[0], p[1], x, y];
            }
            root.draft = Object.assign({}, root.draft, { p: p });
        }
        onReleased: function(m) {
            if (root.tool === "text") {
                // A click outside an open text box only closes it.
                if (textBox.visible) root.finishText();
                else root.startText(root.hit(m.x, m.y, true), m.x, m.y);
                return;
            }
            if (root.live !== null) {
                var done = root.live;
                root.live = null;
                root.edited(done);
                return;
            }
            if (!root.draft) return;
            var it = root.draft;
            root.draft = null;
            var freehand = it.t === "pen" || it.t === "hl";
            if (freehand || Math.hypot(m.x - startX, m.y - startY) > 4)
                root.edited((root.items || []).concat([it]));
        }
        onExited: root.pointerAt(-1, -1)
        onCanceled: { root.draft = null; root.live = null; }
        onDoubleClicked: function(m) {
            if (root.tool !== "select") return;
            var i = root.hit(m.x, m.y, true);
            if (i >= 0) { root.selected = -1; root.startText(i, m.x, m.y); }
        }
    }

    Rectangle {
        id: textBox
        property var origin: [0, 0]
        property real size: 0.03
        property string ink: "#000000"
        property int turn: 0
        property bool flipX: false
        property bool flipY: false
        visible: false
        x: origin[0] * root.width - 6
        y: origin[1] * root.height - 6
        transform: [
            Scale { origin.x: 6; origin.y: 6; xScale: textBox.flipX ? -1 : 1; yScale: textBox.flipY ? -1 : 1 },
            Rotation { origin.x: 6; origin.y: 6; angle: -90 * textBox.turn }
        ]
        width: Math.max(40, input.implicitWidth + 12)
        height: input.implicitHeight + 12
        radius: 6
        color: "transparent"
        border.width: 2
        border.color: theme.primary
        TextEdit {
            id: input
            x: 6
            y: 6
            width: Math.max(28, implicitWidth)
            color: textBox.ink
            font.family: "sans-serif"
            font.pixelSize: Math.max(1, Math.round(textBox.size * root.width))
            selectByMouse: true
            selectionColor: theme.primaryContainer
            onActiveFocusChanged: if (!activeFocus) root.finishText()
            Keys.onEscapePressed: root.finishText()
            Keys.onPressed: function(e) {
                if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && (e.modifiers & Qt.ControlModifier)) {
                    root.finishText();
                    e.accepted = true;
                }
            }
        }
    }
}
