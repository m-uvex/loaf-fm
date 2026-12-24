import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// The video editor's timeline: one gapless track, like CapCut's main track.
// Clips always close up, so deleting, trimming or moving one ripples the
// rest. The ruler scrubs, clips drag to a new place while the others make
// room, and edges trim with the frame under them on screen.
Rectangle {
    id: root

    property var editor: null
    readonly property var clips: editor ? editor.clips : []
    readonly property real px: editor ? editor.pxPerMs : 0.05
    readonly property real inset: 24
    readonly property real viewWidth: strip.width
    readonly property real trackY: 38
    readonly property real trackHeight: 84
    property bool snapping: true

    // Clip being moved: where it is drawn, and the place it would drop into.
    property int dragIndex: -1
    property int dropIndex: -1
    property real dragX: 0
    // Clip being trimmed, with its edges as they are right now.
    property int trimIndex: -1
    property bool trimLeft: false
    property real liveStart: 0
    property real liveEnd: 0
    // Content x of the snap line, -1 when nothing snaps.
    property real snapX: -1
    readonly property bool busy: dragIndex >= 0 || trimIndex >= 0
    // Clips glide only after an edit; on zoom and scroll they stay put.
    property bool settling: false

    implicitHeight: 146
    radius: theme.radiusL
    color: theme.surfaceContainer
    clip: true

    function settle() { settling = true; settleTimer.restart(); }
    Timer { id: settleTimer; interval: 380; onTriggered: root.settling = false }

    function lengthOf(i) {
        var c = clips[i];
        return !c ? 0 : (i === trimIndex && !trimLeft ? liveEnd - liveStart : c.end - c.start);
    }
    // Left edge of a clip, with the clip being dragged already in its new place.
    function slotX(i) {
        var order = clips.map(function(c, k) { return k; });
        if (dragIndex >= 0 && dropIndex >= 0)
            order.splice(dropIndex, 0, order.splice(dragIndex, 1)[0]);
        var t = 0;
        for (var k = 0; k < order.length && order[k] !== i; ++k)
            t += lengthOf(order[k]);
        return inset + t * px;
    }
    function timeAt(x) { return (x - inset) / px; }

    // Snaps a time to cuts (and optionally the playhead) a few pixels away.
    function snapped(t, targets) {
        snapX = -1;
        if (!snapping)
            return t;
        var best = 8 / px, out = t;
        targets.forEach(function(s) {
            if (Math.abs(s - t) < best) {
                best = Math.abs(s - t);
                out = s;
                root.snapX = root.inset + s * root.px;
            }
        });
        return out;
    }
    function cuts() {
        var t = 0, list = [0];
        for (var i = 0; i < clips.length; ++i)
            list.push(t += clips[i].end - clips[i].start);
        return list;
    }

    function scrub(viewX) { editor.seekTimeline(snapped(timeAt(viewX + strip.contentX), cuts())); }

    function beginDrag(i, viewX) {
        dragX = slotX(i);
        grab = viewX + strip.contentX - dragX;
        dropIndex = i;
        dragIndex = i;
    }
    property real grab: 0
    property real pointerX: 0
    // What the pointer is doing at a viewport x; also run while auto-scrolling.
    property var follow: null
    function moveDrag(viewX) {
        dragX = viewX + strip.contentX - grab;
        var left = timeAt(dragX), right = left + lengthOf(dragIndex), t = 0, to = dragIndex;
        for (var i = 0; i < clips.length; ++i) {
            var len = lengthOf(i), middle = t + len / 2;
            if (i > dragIndex && right > middle)
                to = i;
            else if (i < dragIndex && left < middle) {
                to = i;
                break;
            }
            t += len;
        }
        dropIndex = to;
    }
    function endDrag() {
        var from = dragIndex, to = dropIndex;
        settle();
        dragIndex = -1;
        dropIndex = -1;
        if (from !== to)
            editor.moveClip(from, to);
    }

    function beginTrim(i, left, viewX) {
        editor.pause();
        liveStart = clips[i].start;
        liveEnd = clips[i].end;
        trimLeft = left;
        trimIndex = i;
        grab = viewX + strip.contentX - (left ? slotX(i) : slotX(i) + (liveEnd - liveStart) * px);
    }
    function moveTrim(viewX) {
        var c = clips[trimIndex], at = editor.offsetOf(trimIndex);
        var t = snapped(timeAt(viewX + strip.contentX - grab), [editor.tpos]);
        // Timeline time of the edge, turned into a time in the source.
        if (trimLeft)
            liveStart = Math.max(0, Math.min(c.end - editor.minClip, c.start + t - at));
        else
            liveEnd = Math.min(editor.duration, Math.max(c.start + editor.minClip, c.start + t - at));
        editor.showFrame(trimLeft ? liveStart : liveEnd - 40);
    }
    function endTrim() {
        var i = trimIndex, s = liveStart, e = liveEnd, left = trimLeft, c = clips[i];
        settle();
        snapX = -1;
        trimIndex = -1;
        if (Math.round(s) !== c.start || Math.round(e) !== c.end)
            editor.trimClip(i, s, e, left);
        else
            editor.seekTimeline(editor.tpos);
    }

    function zoomTo(value, viewX) {
        var at = viewX === undefined ? playhead.x - strip.contentX : viewX;
        if (at < 0 || at > strip.width)
            at = strip.width / 2;
        var t = timeAt(at + strip.contentX);
        var fit = (strip.width - inset * 2) / Math.max(1, editor.total);
        editor.pxPerMs = Math.max(Math.min(fit, 0.02), Math.min(1.5, value));
        strip.contentX = Math.max(0, Math.min(strip.contentWidth - strip.width, inset + t * editor.pxPerMs - at));
    }
    function showPlayhead() {
        var x = playhead.x - strip.contentX;
        if (x < 0 || x > strip.width - 24)
            strip.contentX = Math.max(0, Math.min(strip.contentWidth - strip.width, playhead.x - 60));
    }
    Connections {
        target: root.editor
        function onTposChanged() { if (!root.busy && !scrubArea.pressed) root.showPlayhead(); }
        function onEdited() { root.settle(); }
        function onClipsChanged() { root.syncKeys(); }
    }

    HoverHandler { id: hover }
    Connections {
        target: nativeBridge
        enabled: root.editor && root.editor.active && hover.hovered
        function onCtrlScroll(delta) { root.zoomTo(root.px * (delta > 0 ? 1.25 : 0.8), hover.point.position.x); }
    }

    // One row per clip, keyed, so an edit keeps every other clip's frames.
    ListModel { id: keys }
    function syncKeys() {
        var want = clips.map(function(c) { return c.id; });
        for (var i = keys.count - 1; i >= 0; --i) {
            if (want.indexOf(keys.get(i).cid) < 0)
                keys.remove(i);
        }
        for (var j = 0; j < want.length; ++j) {
            var at = -1;
            for (var k = j; k < keys.count && at < 0; ++k) {
                if (keys.get(k).cid === want[j])
                    at = k;
            }
            if (at < 0)
                keys.insert(j, { cid: want[j] });
            else if (at !== j)
                keys.move(at, j, 1);
        }
    }
    onEditorChanged: syncKeys()

    Flickable {
        id: strip
        anchors.fill: parent
        contentWidth: Math.max(width, root.inset * 2 + (root.editor ? root.editor.total : 0) * root.px)
        contentHeight: height
        // The wheel scrolls it; the mouse is for editing.
        interactive: false
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded; interactive: true }

        // Ruler. Pressing it anywhere, or empty track, moves the playhead.
        Item {
            id: ruler
            readonly property real step: {
                var steps = [100, 200, 500, 1000, 2000, 5000, 10000, 15000, 30000, 60000, 120000, 300000, 600000, 1800000];
                for (var i = 0; i < steps.length; i++)
                    if (steps[i] * root.px >= 80) return steps[i];
                return 3600000;
            }
            readonly property int first: Math.max(0, Math.floor(root.timeAt(strip.contentX) / step))
            Repeater {
                model: Math.ceil(strip.width / (ruler.step * root.px)) + 2
                delegate: Item {
                    id: tick
                    required property int index
                    readonly property real t: (ruler.first + index) * ruler.step
                    x: root.inset + t * root.px
                    Rectangle { y: 22; width: 1; height: 8; color: theme.outline }
                    Repeater {
                        model: 4
                        Rectangle { required property int index; x: (index + 1) * ruler.step * root.px / 5; y: 26; width: 1; height: 4; color: theme.outlineVariant }
                    }
                    Text {
                        x: 5
                        y: 8
                        text: root.editor ? root.editor.fmt(tick.t).replace(ruler.step >= 1000 ? /\.\d$/ : /$^/, "") : ""
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(10)
                    }
                }
            }
        }
        MouseArea {
            id: scrubArea
            width: strip.contentWidth
            height: strip.height
            preventStealing: true
            onPressed: function(m) {
                root.editor.pause();
                if (m.y > root.trackY)
                    root.editor.selected = -1;
                root.follow = root.scrub;
                root.pointerX = m.x - strip.contentX;
                root.scrub(root.pointerX);
            }
            onPositionChanged: function(m) { root.pointerX = m.x - strip.contentX; root.scrub(root.pointerX); }
            onReleased: { root.follow = null; root.snapX = -1; }
            onCanceled: { root.follow = null; root.snapX = -1; }
        }

        Repeater {
            model: keys
            delegate: Item {
                id: clipItem
                required property int index
                required property int cid
                readonly property var clip: root.clips[index] || { start: 0, end: 0, volume: 1 }
                readonly property bool sel: root.editor.selected === index
                readonly property bool dragged: root.dragIndex === index
                readonly property bool trimming: root.trimIndex === index
                readonly property real from: trimming ? root.liveStart : clip.start
                readonly property real to: trimming ? root.liveEnd : clip.end

                // While the left edge is trimmed the right one stays still;
                // the gap closes on release.
                x: dragged ? root.dragX : root.slotX(index) + (from - clip.start) * root.px
                y: root.trackY
                z: dragged ? 10 : (sel || trimming ? 2 : 1)
                width: Math.max(4, (to - from) * root.px - 2)
                height: root.trackHeight
                scale: dragged ? 1.04 : 1
                opacity: dragged ? 0.92 : 1
                Behavior on x { enabled: theme.animate && !clipItem.dragged && root.trimIndex < 0 && (root.settling || root.dragIndex >= 0); NumberAnimation { duration: 260; easing.type: Easing.OutQuint } }
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                Rectangle {
                    id: body
                    anchors.fill: parent
                    radius: Math.min(12, width / 2)
                    color: theme.primaryContainer
                    clip: true

                    // Frames sit at fixed points of the source, so trimming
                    // uncovers them instead of sliding them. Only the ones on
                    // screen exist.
                    readonly property real tile: 72
                    readonly property real sourceX: clipItem.from * root.px
                    readonly property int firstTile: Math.floor((sourceX + Math.max(0, strip.contentX - clipItem.x)) / tile)
                    readonly property real frameHeight: root.editor.waveform ? height - 24 : height
                    Repeater {
                        model: Math.min(Math.ceil(body.width / body.tile) + 1, Math.ceil(strip.width / body.tile) + 2)
                        delegate: Image {
                            id: frame
                            required property int index
                            readonly property int slot: body.firstTile + index
                            readonly property int k: Math.max(0, Math.min(root.editor.thumbCount - 1,
                                Math.floor((slot + 0.5) * body.tile / root.px / Math.max(1, root.editor.duration) * root.editor.thumbCount)))
                            property int rev: 0
                            x: slot * body.tile - body.sourceX
                            width: body.tile
                            height: body.frameHeight
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            source: root.editor.thumbDir ? "file://" + root.editor.thumbDir + "/" + k + ".jpg?" + rev : ""
                            Connections {
                                target: root.editor
                                enabled: frame.status !== Image.Ready
                                function onThumbRevChanged() { frame.rev = root.editor.thumbRev; }
                            }
                        }
                    }
                    Image {
                        id: wave
                        property int rev: 0
                        visible: status === Image.Ready
                        x: -body.sourceX
                        y: body.frameHeight
                        width: root.editor.duration * root.px
                        height: parent.height - y
                        asynchronous: true
                        opacity: clipItem.clip.volume === 0 ? 0.2 : Math.min(1, 0.4 + clipItem.clip.volume * 0.6)
                        source: root.editor.waveform ? "file://" + root.editor.waveform + "?" + rev : ""
                        Connections {
                            target: root.editor
                            enabled: wave.status !== Image.Ready
                            function onThumbRevChanged() { wave.rev = root.editor.thumbRev; }
                        }
                    }
                    Rectangle {
                        visible: clipItem.width > 70 && (clipItem.clip.volume !== 1 || clipItem.trimming)
                        x: 18
                        y: 6
                        width: tag.implicitWidth + 14
                        height: 20
                        radius: 10
                        color: theme.surfaceContainerHighest
                        Text {
                            id: tag
                            anchors.centerIn: parent
                            text: clipItem.trimming ? root.editor.fmt(clipItem.to - clipItem.from)
                                : (clipItem.clip.volume === 0 ? qsTr("Muted") : Math.round(clipItem.clip.volume * 100) + "%")
                            color: theme.textMain
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(10)
                            font.weight: Font.DemiBold
                        }
                    }
                }
                Rectangle {
                    anchors.fill: parent
                    radius: body.radius
                    color: "transparent"
                    border.width: clipItem.sel || clipItem.dragged ? 3 : 0
                    border.color: theme.primary
                }

                MouseArea {
                    id: bodyArea
                    anchors.fill: parent
                    hoverEnabled: true
                    preventStealing: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: clipItem.dragged ? Qt.ClosedHandCursor : Qt.ArrowCursor
                    property real pressX: 0
                    function viewX(m) { return mapToItem(strip, m.x, 0).x; }
                    onPressed: function(m) {
                        pressX = viewX(m);
                        root.editor.selected = clipItem.index;
                    }
                    onPositionChanged: function(m) {
                        if (!(pressedButtons & Qt.LeftButton))
                            return;
                        var v = viewX(m);
                        if (!clipItem.dragged) {
                            if (Math.abs(v - pressX) < 6 || root.clips.length < 2)
                                return;
                            root.editor.pause();
                            root.beginDrag(clipItem.index, pressX);
                            root.follow = root.moveDrag;
                        }
                        root.pointerX = v;
                        root.moveDrag(v);
                    }
                    onReleased: function(m) {
                        root.follow = null;
                        if (clipItem.dragged)
                            root.endDrag();
                        else if (m.button === Qt.LeftButton)
                            root.editor.seekTimeline(root.timeAt(viewX(m) + strip.contentX));
                    }
                    onCanceled: { root.follow = null; if (clipItem.dragged) { root.dropIndex = clipItem.index; root.endDrag(); } }
                }

                Repeater {
                    model: 2
                    delegate: Rectangle {
                        id: grip
                        required property int index
                        readonly property bool isLeft: index === 0
                        readonly property bool shown: clipItem.width > 30 && !clipItem.dragged
                            && (clipItem.sel || bodyArea.containsMouse || gripArea.containsMouse || gripArea.pressed)
                        x: isLeft ? 0 : clipItem.width - width
                        width: 14
                        height: clipItem.height
                        radius: body.radius
                        color: theme.primary
                        opacity: shown ? 1 : 0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 120 } }
                        Rectangle { anchors.centerIn: parent; width: 3; height: gripArea.pressed ? 34 : 24; radius: 1.5; color: theme.primaryFg; Behavior on height { enabled: theme.animate; NumberAnimation { duration: 120 } } }
                        MouseArea {
                            id: gripArea
                            anchors.fill: parent
                            anchors.leftMargin: grip.isLeft ? -5 : 0
                            anchors.rightMargin: grip.isLeft ? 0 : -5
                            enabled: clipItem.width > 30
                            hoverEnabled: true
                            preventStealing: true
                            cursorShape: Qt.SizeHorCursor
                            function viewX(m) { return mapToItem(strip, m.x, 0).x; }
                            onPressed: function(m) {
                                root.editor.selected = clipItem.index;
                                root.beginTrim(clipItem.index, grip.isLeft, viewX(m));
                                root.pointerX = viewX(m);
                                root.follow = root.moveTrim;
                            }
                            onPositionChanged: function(m) {
                                if (!pressed)
                                    return;
                                root.pointerX = viewX(m);
                                root.moveTrim(root.pointerX);
                            }
                            onReleased: { root.follow = null; root.endTrim(); }
                            onCanceled: { root.follow = null; root.endTrim(); }
                        }
                    }
                }
            }
        }

        Rectangle {
            visible: root.snapX >= 0
            x: root.snapX - 1
            y: 30
            z: 19
            width: 2
            height: root.height - y - 12
            color: theme.isDark ? "#ffd54f" : "#e09f00"
        }

        Item {
            id: playhead
            x: root.inset + (root.editor ? root.editor.tpos : 0) * root.px
            z: 20
            height: root.height
            Rectangle { x: -1; y: 14; width: 2; height: parent.height - 24; radius: 1; color: theme.textMain }
            Rectangle {
                x: -7
                y: 6
                width: 14
                height: 18
                radius: 5
                color: theme.textMain
                scale: scrubArea.pressed ? 1.2 : 1
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
            }
        }
    }
    // Keeps going when the pointer is held at either end.
    Timer {
        interval: 16
        repeat: true
        running: root.follow !== null && (root.pointerX < 32 || root.pointerX > strip.width - 32)
        onTriggered: {
            var step = root.pointerX < 32 ? (root.pointerX - 32) / 3 : (root.pointerX - strip.width + 32) / 3;
            var next = Math.max(0, Math.min(strip.contentWidth - strip.width, strip.contentX + Math.max(-16, Math.min(16, step))));
            if (next === strip.contentX)
                return;
            strip.contentX = next;
            root.follow(root.pointerX);
        }
    }

    Text {
        anchors.centerIn: parent
        visible: root.clips.length === 0 && !!root.editor && root.editor.probe.ok
        text: qsTr("The timeline is empty. Undo to bring clips back.")
        color: theme.textMuted
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(13)
    }
}
