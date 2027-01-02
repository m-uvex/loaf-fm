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
        return !c ? 0 : (i === trimIndex && !trimLeft ? liveEnd - liveStart : c.end - c.start) / c.speed;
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
            list.push(t += editor.lengthOf(clips[i]));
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
        grab = viewX + strip.contentX - (left ? slotX(i) : slotX(i) + lengthOf(i) * px);
    }
    function moveTrim(viewX) {
        var c = clips[trimIndex], at = editor.offsetOf(trimIndex);
        var t = snapped(timeAt(viewX + strip.contentX - grab), [editor.tpos]);
        // Timeline time of the edge, turned into a time in the source.
        if (trimLeft)
            liveStart = Math.max(0, Math.min(c.end - editor.minClip, c.start + (t - at) * c.speed));
        else
            liveEnd = Math.min(editor.duration, Math.max(c.start + editor.minClip, c.start + (t - at) * c.speed));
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

    // Zooming keeps the time under one point of the view where it is: the
    // pointer, or the playhead when the buttons are used.
    property real heldTime: 0
    property real heldX: 0
    readonly property real fitPx: (strip.width - inset * 2) / Math.max(1, editor ? editor.total : 1)
    function zoomTo(value, viewX) {
        var at = viewX === undefined ? playhead.x - strip.contentX : viewX;
        if (at < 0 || at > strip.width)
            at = strip.width / 2;
        heldTime = timeAt(at + strip.contentX);
        heldX = at;
        glideTo(Math.max(Math.min(fitPx, 0.02), Math.min(1.5, value)));
    }
    // Steps add up when they come faster than the animation.
    function zoomBy(factor, viewX) { zoomTo((zoomAnim.running ? zoomAnim.to : px) * factor, viewX); }
    function zoomFit() {
        heldTime = 0;
        heldX = inset;
        glideTo(Math.max(0.002, fitPx));
    }
    function glideTo(value) {
        zoomAnim.stop();
        settling = false;
        if (!theme.animate) {
            editor.pxPerMs = value;
            hold();
            return;
        }
        zoomAnim.to = value;
        zoomAnim.start();
    }
    function hold() {
        var end = Math.max(strip.width, inset * 2 + editor.total * px);
        strip.contentX = Math.max(0, Math.min(end - strip.width, inset + heldTime * px - heldX));
    }
    onPxChanged: if (zoomAnim.running) hold()
    NumberAnimation { id: zoomAnim; target: root.editor; property: "pxPerMs"; onFinished: root.hold(); duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }

    // Holds on to every frame, so clips that show another one while zooming
    // or trimming get it at once instead of blinking.
    property var frames: []
    Repeater {
        id: store
        model: root.editor && root.editor.thumbDir ? root.editor.thumbCount : 0
        delegate: Image {
            id: kept
            required property int index
            property int rev: 0
            visible: false
            asynchronous: true
            source: "file://" + root.editor.thumbDir + "/" + index + ".jpg?" + rev
            onStatusChanged: if (status === Image.Ready) Qt.callLater(root.collectFrames)
            Connections {
                target: root.editor
                enabled: kept.status !== Image.Ready
                function onThumbRevChanged() { kept.rev = root.editor.thumbRev; }
            }
        }
    }
    function collectFrames() {
        // Frames that aren't made yet borrow the one before them.
        var out = [], last = "";
        for (var i = 0; i < store.count; ++i) {
            var f = store.itemAt(i);
            if (f && f.status === Image.Ready) last = String(f.source);
            out.push(last);
        }
        frames = out;
    }

    // ---- edits, animated ----
    // Where every clip was before the edit, by id.
    property var before: ({})
    // Clips this edit added, which pop in.
    property var added: []
    // The two halves of a fresh cut spring apart for a moment.
    property int cutLeft: -1
    property int cutRight: -1
    property real cutX: 0
    property real cutGap: 0
    function remember() {
        var was = {};
        for (var i = 0; i < clips.length; ++i) {
            var c = clips[i];
            was[c.id] = { x: slotX(i), from: c.start, to: c.end, volume: c.volume, speed: c.speed, cropped: !!c.crop };
        }
        before = was;
    }
    function showEdit() {
        var ids = clips.map(function(c) { return c.id; });
        var any = Object.keys(before).length > 0;
        added = any ? ids.filter(function(id) { return !before[id] && id !== cutRight; }) : [];
        for (var id in before) {
            if (theme.animate && ids.indexOf(Number(id)) < 0)
                leaving.append(before[id]);
        }
        before = {};
    }
    function snip(leftId, rightId, time) {
        cutLeft = leftId;
        cutRight = rightId;
        cutX = inset + time * px;
        if (theme.animate)
            cutAnim.restart();
    }
    SequentialAnimation {
        id: cutAnim
        PropertyAction { target: scissors; property: "opacity"; value: 1 }
        ParallelAnimation {
            NumberAnimation { target: root; property: "cutGap"; from: 0; to: 9; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
            NumberAnimation { target: scissors; property: "scale"; from: 0.3; to: 1; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
        }
        ParallelAnimation {
            NumberAnimation { target: root; property: "cutGap"; to: 0; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
            SequentialAnimation {
                PauseAnimation { duration: 140 }
                NumberAnimation { target: scissors; property: "opacity"; to: 0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            }
        }
    }
    ListModel { id: leaving }

    function showPlayhead() {
        var x = playhead.x - strip.contentX;
        if (x < 0 || x > strip.width - 24)
            strip.contentX = Math.max(0, Math.min(strip.contentWidth - strip.width, playhead.x - 60));
    }
    Connections {
        target: root.editor
        function onTposChanged() { if (!root.busy && !scrubArea.pressed) root.showPlayhead(); }
        function onEdited() { root.remember(); root.settle(); }
        function onSnipped(leftId, rightId, time) { root.snip(leftId, rightId, time); }
        function onClipsChanged() { root.showEdit(); root.syncKeys(); }
    }

    // Ghosts of one edit end together.
    function dropGhosts() { leaving.clear(); }

    // ---- right-click menus ----
    function openMenu(items, area, m) {
        var p = area.mapToItem(null, m.x, m.y);
        tooltip.hide();
        window.openContextMenu(items, p.x, p.y);
    }
    function clipMenu(i, time) {
        var e = editor, c = clips[i], under = e.clipAt(e.tpos).index === i;
        var volume = function(v) {
            return { text: Math.round(v * 100) + "%", checkable: true, checked: c.volume === v, action: function() { e.setVolume(i, v, true); } };
        };
        var speed = function(v) {
            return { text: e.speedText(v), checkable: true, checked: c.speed === v, action: function() { e.setSpeed(i, v, true); } };
        };
        var items = [
            { itemKey: "video_split", text: qsTr("Split Here"), icon: "scissors", enabled: e.canSplit(time), action: function() { e.split(time); } },
            { itemKey: "video_split_playhead", text: qsTr("Split at Playhead"), icon: "scissors", shortcut: "Ctrl+B", enabled: under && e.canSplit(e.tpos), action: function() { e.split(); } },
            { itemKey: "video_cut_left", text: qsTr("Delete Left of Playhead"), icon: "arrow-line-left", shortcut: "Q", enabled: under && e.canCut(true), action: function() { e.cutToPlayhead(true); } },
            { itemKey: "video_cut_right", text: qsTr("Delete Right of Playhead"), icon: "arrow-line-right", shortcut: "W", enabled: under && e.canCut(false), action: function() { e.cutToPlayhead(false); } },
            { itemKey: "video_duplicate", text: qsTr("Duplicate"), icon: "copy", shortcut: "Ctrl+D", action: function() { e.duplicateClip(i); } },
            { itemKey: "video_move_left", text: qsTr("Move Left"), icon: "arrow-left", enabled: i > 0, action: function() { e.moveClip(i, i - 1); } },
            { itemKey: "video_move_right", text: qsTr("Move Right"), icon: "arrow-right", enabled: i < clips.length - 1, action: function() { e.moveClip(i, i + 1); } }
        ];
        if (e.probe.has_audio !== false) {
            items.push({ itemKey: "video_mute", text: c.volume === 0 ? qsTr("Unmute") : qsTr("Mute"), icon: c.volume === 0 ? "speaker-high" : "speaker-x",
                action: function() { e.setVolume(i, c.volume === 0 ? 1 : 0, true); } });
            items.push({ itemKey: "video_volume", text: qsTr("Volume"), icon: "speaker-high", submenu: [0.25, 0.5, 0.75, 1, 1.5, 2].map(volume) });
        }
        items.push({ itemKey: "video_speed", text: qsTr("Speed"), icon: "gauge", submenu: [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4].map(speed) });
        if (e.probe.width > 0)
            items.push({ itemKey: "video_crop", text: qsTr("Crop…"), icon: "crop", shortcut: "C", action: function() { e.beginCrop(i); } });
        if (e.changed(c))
            items.push({ itemKey: "video_reset_clip", text: qsTr("Reset Clip"), icon: "arrow-u-up-left", action: function() { e.resetClip(i); } });
        items.push({ itemKey: "video_delete", text: qsTr("Delete Clip"), icon: "trash", shortcut: "Del", danger: true, action: function() { e.removeClip(i); } });
        return items;
    }
    function timelineMenu() {
        var e = editor;
        return [
            { itemKey: "video_play", text: e.userPlaying ? qsTr("Pause") : qsTr("Play"), icon: e.userPlaying ? "pause" : "play", shortcut: "Space", enabled: clips.length > 0, action: function() { e.togglePlay(); } },
            { itemKey: "video_split_playhead", text: qsTr("Split at Playhead"), icon: "scissors", shortcut: "Ctrl+B", enabled: e.canSplit(e.tpos), action: function() { e.split(); } },
            { itemKey: "video_undo", text: qsTr("Undo"), icon: "arrow-counter-clockwise", shortcut: "Ctrl+Z", enabled: e.undoStack.length > 0, action: function() { e.undo(); } },
            { itemKey: "video_redo", text: qsTr("Redo"), icon: "arrow-clockwise", shortcut: "Ctrl+Shift+Z", enabled: e.redoStack.length > 0, action: function() { e.redo(); } },
            { itemKey: "video_snapping", text: qsTr("Snapping"), icon: "magnet", shortcut: "N", checkable: true, checked: snapping, action: function() { root.snapping = !root.snapping; } },
            { itemKey: "video_zoom_in", text: qsTr("Zoom In"), icon: "magnifying-glass-plus", action: function() { root.zoomBy(1.5); } },
            { itemKey: "video_zoom_out", text: qsTr("Zoom Out"), icon: "magnifying-glass-minus", action: function() { root.zoomBy(1 / 1.5); } },
            { itemKey: "video_zoom_fit", text: qsTr("Fit the Whole Video"), icon: "arrows-out-line-horizontal", action: function() { root.zoomFit(); } },
            { itemKey: "video_reset_all", text: qsTr("Reset All Edits…"), icon: "arrow-u-up-left", danger: true, enabled: e.dirty, action: function() { e.askReset(); } }
        ];
    }

    HoverHandler { id: hover }
    Connections {
        target: nativeBridge
        enabled: root.editor && root.editor.active && hover.hovered
        function onCtrlScroll(delta) { root.zoomBy(delta > 0 ? 1.25 : 0.8, hover.point.position.x); }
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
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressed: function(m) {
                if (m.button === Qt.RightButton)
                    return;
                root.editor.pause();
                if (m.y > root.trackY)
                    root.editor.selected = -1;
                root.follow = root.scrub;
                root.pointerX = m.x - strip.contentX;
                root.scrub(root.pointerX);
            }
            onPositionChanged: function(m) {
                if (!(pressedButtons & Qt.LeftButton))
                    return;
                root.pointerX = m.x - strip.contentX;
                root.scrub(root.pointerX);
            }
            onReleased: function(m) {
                root.follow = null;
                root.snapX = -1;
                if (m.button === Qt.RightButton)
                    root.openMenu(root.timelineMenu(), scrubArea, m);
            }
            onCanceled: { root.follow = null; root.snapX = -1; }
        }

        Repeater {
            model: keys
            delegate: Item {
                id: clipItem
                required property int index
                required property int cid
                readonly property var seg: root.clips[index] || { start: 0, end: 0, volume: 1, speed: 1, crop: null }
                readonly property bool sel: root.editor.selected === index
                readonly property bool dragged: root.dragIndex === index
                readonly property bool trimming: root.trimIndex === index
                property real from: trimming ? root.liveStart : seg.start
                property real to: trimming ? root.liveEnd : seg.end
                property real speed: seg.speed
                // Pixels per millisecond of the source.
                readonly property real px: root.px / speed
                Behavior on speed { enabled: theme.animate && root.settling; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                Behavior on from { enabled: theme.animate && root.settling && !clipItem.trimming; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                Behavior on to { enabled: theme.animate && root.settling && !clipItem.trimming; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

                // While the left edge is trimmed the right one stays still;
                // the gap closes on release.
                x: dragged ? root.dragX : root.slotX(index) + (trimming ? (from - seg.start) * px : 0)
                y: root.trackY
                z: dragged ? 10 : (sel || trimming ? 2 : 1)
                width: Math.max(4, (to - from) * px - 2)
                height: root.trackHeight
                scale: dragged ? 1.04 : 1
                opacity: dragged ? 0.92 : 1
                transform: Translate { x: clipItem.cid === root.cutLeft ? -root.cutGap : (clipItem.cid === root.cutRight ? root.cutGap : 0) }
                Component.onCompleted: if (theme.animate && root.added.indexOf(cid) >= 0) popIn.start()
                ParallelAnimation {
                    id: popIn
                    NumberAnimation { target: clipItem; property: "opacity"; from: 0; to: 1; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                    NumberAnimation { target: clipItem; property: "scale"; from: 0.7; to: 1; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                }
                Behavior on x { enabled: theme.animate && !clipItem.dragged && root.trimIndex < 0 && (root.settling || root.dragIndex >= 0); NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                TimelineClip {
                    id: body
                    anchors.fill: parent
                    editor: root.editor
                    frames: root.frames
                    px: clipItem.px
                    from: clipItem.from
                    to: clipItem.to
                    volume: clipItem.seg.volume
                    speed: clipItem.seg.speed
                    cropped: !!clipItem.seg.crop
                    trimming: clipItem.trimming
                    hiddenLeft: Math.max(0, strip.contentX - clipItem.x)
                    viewWidth: strip.width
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
                        popIn.complete();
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
                        else if (m.button === Qt.RightButton)
                            root.openMenu(root.clipMenu(clipItem.index, root.timeAt(viewX(m) + strip.contentX)), bodyArea, m);
                        else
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
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        Rectangle { anchors.centerIn: parent; width: 3; height: gripArea.pressed ? 34 : 24; radius: 1.5; color: theme.primaryFg; Behavior on height { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } } }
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

        // Clips that were just removed, shrinking away.
        Repeater {
            model: leaving
            delegate: TimelineClip {
                id: ghost
                required property var model
                required property int index
                editor: root.editor
                frames: root.frames
                px: root.px / speed
                from: model.from
                to: model.to
                volume: model.volume
                speed: model.speed
                cropped: model.cropped
                x: model.x
                y: root.trackY
                z: 5
                width: Math.max(4, (to - from) * px - 2)
                height: root.trackHeight
                hiddenLeft: Math.max(0, strip.contentX - x)
                viewWidth: strip.width
                ParallelAnimation {
                    running: true
                    NumberAnimation { target: ghost; property: "scale"; to: 0.6; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                    NumberAnimation { target: ghost; property: "opacity"; to: 0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
                    onFinished: Qt.callLater(root.dropGhosts)
                }
            }
        }
        Rectangle {
            id: scissors
            x: root.cutX - width / 2
            y: root.trackY + (root.trackHeight - height) / 2
            z: 21
            width: 34
            height: 34
            radius: 17
            opacity: 0
            visible: opacity > 0
            color: theme.primary
            LoafIcon { anchors.centerIn: parent; name: "scissors"; size: 18; color: theme.primaryFg }
        }

        Rectangle {
            visible: root.snapX >= 0
            x: root.snapX - 1
            y: 30
            z: 19
            width: 2
            height: root.height - y - 12
            color: theme.textMain
        }

        Item {
            id: playhead
            x: root.inset + (root.editor ? root.editor.tpos : 0) * root.px
            z: 20
            height: root.height
            Rectangle { x: -1; y: 14; width: 2; height: parent.height - 24; radius: 1; color: theme.primary }
            Rectangle {
                x: -7
                y: 6
                width: 14
                height: 18
                radius: 5
                color: theme.primary
                scale: scrubArea.pressed ? 1.2 : 1
                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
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
