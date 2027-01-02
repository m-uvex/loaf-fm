import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import app.loaf

// Video tab: a player with a light editor. The edit is a list of clips
// (pieces of the source) that VideoTimeline shows and rearranges. Export
// writes a new file through ffmpeg; the original is never changed.
Item {
    id: root

    property var file: ({})
    property bool active: false
    property string waveform: ""
    readonly property int minClip: 100
    readonly property real frameMs: 1000 / 30
    property int nextId: 1
    // Sent right before the clips change, so the timeline can animate it.
    signal edited()
    // A clip is about to be cut in two, at this time on the timeline.
    signal snipped(int leftId, int rightId, real time)
    readonly property string path: file.path || ""
    property var probe: ({ ok: false })
    readonly property real duration: probe.duration_ms || player.duration || 0

    // Timeline state
    property var clips: []
    property string original: "[]"
    readonly property bool dirty: JSON.stringify(clips) !== original
    property int selected: -1
    property int playing: 0      // clip the player is in
    property var undoStack: []
    property var redoStack: []
    property real pxPerMs: 0.05  // timeline zoom
    readonly property real total: totalOf(clips)
    property real tpos: 0        // playhead, in timeline ms

    // Timeline frames
    property string thumbDir: ""
    readonly property int thumbCount: 80
    property int thumbRev: 0
    property var lastChange: ({ i: -1, key: "", t: 0 })

    // Cropping one clip: the new crop until it is applied.
    property var cropDraft: null
    property int cropClip: -1
    property string cropShape: "free"
    readonly property bool cropping: cropDraft !== null
    // The clip settings beside the preview.
    property bool panelOpen: true
    readonly property var full: [0, 0, 1, 1]

    function load(f) {
        file = f;
        probe = JSON.parse(core.video_probe(f.path) || "{}");
        player.source = "file://" + f.path.split("/").map(encodeURIComponent).join("/");
        resetClips();
        makeStrip();
        Qt.callLater(fitTimeline);
    }
    function makeStrip() {
        if (probe.has_audio) waveform = core.audio_waveform(path, String(theme.accentText).slice(-6));
        if (duration > 0) thumbDir = core.video_thumbs(path, thumbCount, duration);
    }
    function resetClips() {
        var c = duration > 0 ? [{ id: nextId++, start: 0, end: Math.round(duration), volume: 1, speed: 1, crop: null }] : [];
        clips = c;
        original = JSON.stringify(c);
        undoStack = [];
        redoStack = [];
        selected = -1;
        playing = 0;
        tpos = 0;
        cropDraft = null;
    }
    function focusEditor() { surface.forceActiveFocus(); }
    function reload() { player.stop(); load(file); }
    // Unsaved-changes "Save": export the cut next to the original.
    function save() {
        if (!dirty) return true;
        if (!probe.can_export) return false;
        exportTo(core.video_export_name(path));
        return true;
    }
    function exportTo(dest) {
        core.export_video(path, JSON.stringify(clips), dest);
        original = JSON.stringify(clips);
        window.toast("info", qsTr("Exporting to %1").arg(dest.split("/").pop()));
    }

    // ---- timeline math ----
    // How long a clip lasts on the timeline; faster ones are shorter.
    function lengthOf(c) { return (c.end - c.start) / (c.speed || 1); }
    function totalOf(list) {
        var t = 0;
        for (var i = 0; i < list.length; i++) t += lengthOf(list[i]);
        return t;
    }
    function offsetOf(i) {
        var t = 0;
        for (var k = 0; k < i && k < clips.length; k++) t += lengthOf(clips[k]);
        return t;
    }
    function clipAt(t) {
        var acc = 0;
        for (var i = 0; i < clips.length; i++) {
            var len = lengthOf(clips[i]);
            if (t < acc + len || i === clips.length - 1)
                return { index: i, offset: Math.max(0, Math.min(len, t - acc)) };
            acc += len;
        }
        return { index: -1, offset: 0 };
    }
    function seekTimeline(t) {
        if (clips.length === 0) return;
        t = Math.max(0, Math.min(total, t));
        var c = clipAt(t);
        playing = c.index;
        tpos = t;
        player.position = clips[c.index].start + c.offset * clips[c.index].speed;
        applyClip();
    }
    // Sound and speed of the clip being played.
    function applyClip() {
        var c = clips[playing];
        out.volume = c ? Math.min(1, c.volume) : 1;
        if (c && player.playbackRate !== c.speed) player.playbackRate = c.speed;
    }
    function fitTimeline() {
        if (total > 0 && timeline.viewWidth > 0)
            pxPerMs = Math.max(0.002, (timeline.viewWidth - timeline.inset * 2) / total);
    }
    function fmt(ms) {
        var s = Math.max(0, Math.floor(ms / 1000));
        var m = Math.floor(s / 60), sec = s % 60;
        var tenth = Math.floor((Math.max(0, ms) % 1000) / 100);
        return m + ":" + (sec < 10 ? "0" : "") + sec + "." + tenth;
    }

    // ---- edits (each one undoable) ----
    function commit(next, sel) {
        edited();
        undoStack = undoStack.concat([JSON.stringify(clips)]);
        redoStack = [];
        clips = next;
        selected = sel === undefined ? selected : sel;
        if (selected >= clips.length) selected = clips.length - 1;
        seekTimeline(Math.min(tpos, total));
    }
    function undo() {
        if (undoStack.length === 0) return;
        edited();
        redoStack = redoStack.concat([JSON.stringify(clips)]);
        clips = JSON.parse(undoStack[undoStack.length - 1]);
        undoStack = undoStack.slice(0, -1);
        if (selected >= clips.length) selected = clips.length - 1;
        seekTimeline(Math.min(tpos, total));
    }
    function redo() {
        if (redoStack.length === 0) return;
        edited();
        undoStack = undoStack.concat([JSON.stringify(clips)]);
        clips = JSON.parse(redoStack[redoStack.length - 1]);
        redoStack = redoStack.slice(0, -1);
        if (selected >= clips.length) selected = clips.length - 1;
        seekTimeline(Math.min(tpos, total));
    }
    function canSplit(time) {
        var c = clipAt(time), clip = clips[c.index];
        return !!clip && c.offset >= minClip && lengthOf(clip) - c.offset >= minClip;
    }
    // At the playhead, unless a time is given.
    function split(time) {
        if (time === undefined) time = tpos;
        if (!canSplit(time)) return;
        var c = clipAt(time);
        var clip = clips[c.index];
        var at = clip.start + c.offset * clip.speed;
        var next = clips.slice();
        snipped(clip.id, nextId, time);
        next.splice(c.index, 1,
            Object.assign({}, clip, { end: Math.round(at) }),
            Object.assign({}, clip, { id: nextId++, start: Math.round(at) }));
        commit(next, c.index + 1);
    }
    function removeClip(i) {
        if (i < 0 || i >= clips.length) return;
        var next = clips.slice();
        next.splice(i, 1);
        commit(next, Math.min(i, next.length - 1));
    }
    function moveClip(from, to) {
        to = Math.max(0, Math.min(clips.length - 1, to));
        if (from === to || from < 0) return;
        var next = clips.slice();
        var c = next.splice(from, 1)[0];
        next.splice(to, 0, c);
        commit(next, to);
    }
    // Trims a clip and leaves the playhead on the edge that moved.
    function trimClip(i, start, end, left) {
        var next = clips.slice(), c = clips[i];
        next[i] = Object.assign({}, c, { start: Math.round(start), end: Math.round(end) });
        commit(next, i);
        seekTimeline(left ? offsetOf(i) : offsetOf(i + 1) - frameMs);
    }
    // Cuts away everything in the clip before or after the playhead.
    function canCut(left) {
        var at = clipAt(tpos), c = clips[at.index];
        return !!c && (left ? at.offset : lengthOf(c) - at.offset) >= 1
            && (left ? lengthOf(c) - at.offset : at.offset) >= minClip;
    }
    function cutToPlayhead(left) {
        if (!canCut(left)) return;
        var at = clipAt(tpos), c = clips[at.index];
        var cut = c.start + at.offset * c.speed;
        trimClip(at.index, left ? cut : c.start, left ? c.end : cut, left);
    }
    function duplicateClip(i) {
        var c = clips[i];
        if (!c) return;
        var next = clips.slice();
        next.splice(i + 1, 0, Object.assign({}, c, { id: nextId++ }));
        commit(next, i + 1);
    }
    // The selected clip, or the one under the playhead.
    readonly property int target: selected >= 0 ? selected : clipAt(tpos).index
    function jumpToCut(forward) {
        var cuts = [0], t = 0;
        clips.forEach(function(c) { cuts.push(t += lengthOf(c)); });
        cuts = cuts.filter(function(x) { return forward ? x > tpos + 1 : x < tpos - 1; });
        if (cuts.length > 0) seekTimeline(forward ? cuts[0] : cuts[cuts.length - 1]);
    }
    function pause() { if (player.playbackState === MediaPlayer.PlayingState) player.pause(); userPlaying = false; }
    // Shows a frame of the source without moving the playhead.
    function showFrame(ms) { player.position = Math.max(0, ms); }
    // Changes one setting of a clip. A slider drag is one undo step, not one
    // per tick; anything else is a `single` step of its own.
    function change(i, key, v, single) {
        if (i < 0 || !clips[i]) return;
        // The playhead stays on the frame it is on.
        var at = clipAt(tpos), here = at.offset * clips[at.index].speed;
        var next = clips.slice(), now = Date.now();
        next[i] = Object.assign({}, clips[i]);
        next[i][key] = v;
        if (!single && lastChange.i === i && lastChange.key === key && now - lastChange.t < 800) clips = next;
        else commit(next, i);
        lastChange = single ? { i: -1, key: "", t: 0 } : { i: i, key: key, t: now };
        if (key === "speed") seekTimeline(offsetOf(at.index) + here / clips[at.index].speed);
        applyClip();
    }
    function setVolume(i, v, single) { change(i, "volume", Math.round(v * 100) / 100, single); }
    function setSpeed(i, v, single) { change(i, "speed", Math.max(0.25, Math.min(4, Math.round(v * 20) / 20)), single); }
    function speedText(v) { return String(Math.round(v * 100) / 100) + "×"; }
    function changed(c) { return !!c && (c.volume !== 1 || c.speed !== 1 || !!c.crop); }
    function resetClip(i) {
        var next = clips.slice();
        next[i] = Object.assign({}, clips[i], { volume: 1, speed: 1, crop: null });
        commit(next, i);
    }

    // ---- cropping ----
    readonly property real videoAspect: video.sourceRect.height > 0 ? video.sourceRect.width / video.sourceRect.height
        : (probe.height > 0 ? probe.width / probe.height : 16 / 9)
    readonly property var cropShapes: ({ "16:9": 16 / 9, "9:16": 9 / 16, "1:1": 1, "4:5": 4 / 5 })
    // Shape to keep, as a share of the frame's own shape; 0 is free.
    readonly property real cropRatio: cropShapes[cropShape] ? cropShapes[cropShape] / videoAspect : 0
    function beginCrop(i) {
        if (i < 0 || !clips[i]) return;
        pause();
        var from = offsetOf(i), len = lengthOf(clips[i]);
        if (tpos < from || tpos >= from + len) seekTimeline(from + Math.min(len / 2, 500));
        selected = i;
        cropClip = i;
        cropShape = "free";
        glide.restart();
        cropDraft = (clips[i].crop || full).slice();
    }
    function shapeCrop(shape) {
        cropShape = shape;
        if (cropRatio <= 0) return;
        var w = Math.min(1, cropRatio), h = w / cropRatio;
        cropDraft = [(1 - w) / 2, (1 - h) / 2, w, h];
    }
    function endCrop(apply, everyClip) {
        var c = cropDraft, i = cropClip;
        glide.restart();
        cropDraft = null;
        if (!apply) return;
        c = c.map(function(v) { return Math.round(v * 10000) / 10000; });
        var crop = c[2] > 0.999 && c[3] > 0.999 ? null : c;
        commit(clips.map(function(clip, k) { return everyClip || k === i ? Object.assign({}, clip, { crop: crop }) : clip; }), i);
    }
    // The picture only glides when a crop starts or ends, not between clips.
    Timer { id: glide; interval: 420 }
    function askReset() { resetDialog.open(); }

    LoafDialog {
        id: resetDialog
        title: qsTr("Reset all edits?")
        dialogWidth: 400
        Text {
            Layout.fillWidth: true
            text: qsTr("Every cut, move, crop, speed and volume change goes away and the video is whole again.")
            color: theme.textMuted
            wrapMode: Text.Wrap
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(14)
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 8
            spacing: 8
            Item { Layout.fillWidth: true }
            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: resetDialog.close() }
            LoafButton {
                text: qsTr("Reset")
                variant: "filled"
                onClicked: {
                    resetDialog.close();
                    root.commit(JSON.parse(root.original), -1);
                }
            }
        }
    }

    onClipsChanged: {
        if (cropping && !clips[cropClip]) cropDraft = null;
        // A slider drag changes the clips without seeking; the preview follows.
        applyClip();
    }
    onActiveChanged: if (!active && player.playbackState === MediaPlayer.PlayingState) player.pause()
    Component.onDestruction: player.stop()

    MediaPlayer {
        id: player
        videoOutput: video
        audioOutput: AudioOutput { id: out }
        onPositionChanged: function(now) {
            if (out.muted && primed && !root.userPlaying && now > 0) {
                pause();
                position = 0;
                out.muted = false;
                return;
            }
            var c = root.clips[root.playing];
            if (!c || timeline.busy) return;
            if (now >= c.end - 20 * c.speed && playbackState === MediaPlayer.PlayingState) {
                if (root.playing + 1 < root.clips.length) {
                    root.playing += 1;
                    position = root.clips[root.playing].start;
                    root.applyClip();
                } else {
                    pause();
                    root.tpos = root.total;
                    return;
                }
            } else if (now < c.start - 200 || now > c.end + 200) {
                return; // a seek in flight
            }
            root.tpos = root.offsetOf(root.playing) + Math.max(0, Math.min(c.end, now) - c.start) / c.speed;
        }
        property bool primed: false
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.LoadedMedia && root.clips.length === 0 && duration > 0) {
                root.resetClips();
                root.makeStrip();
                root.fitTimeline();
            }
            // Show the first frame instead of a black box: play silently
            // until a frame arrives, then pause.
            if (mediaStatus === MediaPlayer.LoadedMedia && !primed) {
                primed = true;
                out.muted = true;
                play();
            } else if (mediaStatus === MediaPlayer.BufferedMedia && out.muted && playbackState === MediaPlayer.PlayingState && !root.userPlaying) {
                pause();
                position = 0;
                out.muted = false;
            }
        }
    }
    property bool userPlaying: false
    function togglePlay() {
        out.muted = false;
        if (player.playbackState === MediaPlayer.PlayingState) { player.pause(); userPlaying = false; return; }
        userPlaying = true;
        if (tpos >= total - 30) seekTimeline(0);
        else seekTimeline(tpos);
        player.play();
    }

    Timer { interval: 1500; repeat: true; running: (root.thumbDir.length > 0 || root.waveform.length > 0) && root.thumbRev < 80; onTriggered: root.thumbRev++ }

    Shortcut { enabled: root.active; sequence: "Space"; onActivated: root.togglePlay() }
    Shortcut { enabled: root.active; sequences: ["Ctrl+B", "S"]; onActivated: root.split() }
    Shortcut { enabled: root.active; sequence: "Q"; onActivated: root.cutToPlayhead(true) }
    Shortcut { enabled: root.active; sequence: "W"; onActivated: root.cutToPlayhead(false) }
    Shortcut { enabled: root.active && !root.cropping; sequence: "C"; onActivated: root.beginCrop(root.target) }
    Shortcut { enabled: root.active && root.cropping; sequences: ["Return", "Enter"]; onActivated: root.endCrop(true, false) }
    Shortcut { enabled: root.active && root.cropping; sequence: "Escape"; onActivated: root.endCrop(false, false) }
    Shortcut { enabled: root.active; sequence: "N"; onActivated: timeline.snapping = !timeline.snapping }
    Shortcut { enabled: root.active; sequence: "Ctrl+D"; onActivated: root.duplicateClip(root.target) }
    Shortcut { enabled: root.active; sequences: [StandardKey.Delete, "Backspace"]; onActivated: root.removeClip(root.target) }
    Shortcut { enabled: root.active; sequence: StandardKey.Undo; onActivated: root.undo() }
    Shortcut { enabled: root.active; sequences: ["Ctrl+Shift+Z", "Ctrl+Y"]; onActivated: root.redo() }
    Shortcut { enabled: root.active; sequence: "Left"; onActivated: root.seekTimeline(root.tpos - root.frameMs) }
    Shortcut { enabled: root.active; sequence: "Shift+Left"; onActivated: root.seekTimeline(root.tpos - 1000) }
    Shortcut { enabled: root.active; sequence: "Right"; onActivated: root.seekTimeline(root.tpos + root.frameMs) }
    Shortcut { enabled: root.active; sequence: "Shift+Right"; onActivated: root.seekTimeline(root.tpos + 1000) }
    Shortcut { enabled: root.active; sequence: "Up"; onActivated: root.jumpToCut(false) }
    Shortcut { enabled: root.active; sequence: "Down"; onActivated: root.jumpToCut(true) }
    Shortcut { enabled: root.active; sequence: "Home"; onActivated: root.seekTimeline(0) }
    Shortcut { enabled: root.active; sequence: "End"; onActivated: root.seekTimeline(root.total) }

    ColumnLayout {
        id: surface
        anchors.fill: parent
        spacing: 12
        focus: true

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "film-strip"
            title: root.file.name || ""
            dirty: root.dirty
            subtitle: root.probe.ok
                ? [root.probe.width ? root.probe.width + " × " + root.probe.height : "",
                   (root.clips.length !== 1 || Math.abs(root.total - root.duration) > 50)
                       ? qsTr("%1 → %2").arg(root.fmt(root.duration)).arg(root.fmt(root.total)) : root.fmt(root.duration),
                   root.probe.has_audio ? "" : qsTr("No sound")].filter(function(x) { return !!x; }).join(" · ")
                : (root.probe.error || "")

            LoafButton {
                visible: root.dirty
                text: qsTr("Reset")
                variant: "tonal"
                tooltipText: qsTr("Remove All Edits")
                onClicked: root.askReset()
            }
            LoafButton {
                text: qsTr("Export")
                icon: "export"
                variant: "filled"
                enabled: !!root.probe.can_export && root.clips.length > 0
                tooltipText: root.probe.can_export ? qsTr("Save the edit as a new file next to this one")
                    : qsTr("Install ffmpeg to export edits")
                onClicked: root.exportTo(core.video_export_name(root.path))
            }
        }

        // Player on the left, settings of the clip on the right.
        Item {
            id: upper
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 180

            Rectangle {
                id: preview
                width: parent.width - clipPanel.space
                height: parent.height
                radius: theme.radiusL
                color: theme.surfaceContainer
                clip: true
                // The part of the frame that is on screen.
                readonly property var part: root.cropping ? root.full : ((root.clips[root.playing] || {}).crop || root.full)
                property rect shown: Qt.rect(part[0], part[1], part[2], part[3])
                property real room: root.cropping ? 1 : 0
                readonly property real pad: 14 + 14 * room
                readonly property real stageHeight: height - transport.height
                Behavior on shown { enabled: theme.animate && glide.running; PropertyAnimation { duration: 380; easing.type: Easing.OutQuint } }
                Behavior on room { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

                Item {
                    id: frame
                    readonly property real aspect: root.videoAspect * preview.shown.width / preview.shown.height
                    width: Math.max(1, Math.min(preview.width - 2 * preview.pad, (preview.stageHeight - preview.pad - 14 * preview.room) * aspect))
                    height: width / aspect
                    x: (preview.width - width) / 2
                    y: preview.pad + (preview.stageHeight - preview.pad - 14 * preview.room - height) / 2
                    clip: !root.cropping
                    VideoOutput {
                        id: video
                        width: frame.width / preview.shown.width
                        height: frame.height / preview.shown.height
                        x: -preview.shown.x * width
                        y: -preview.shown.y * height
                        fillMode: VideoOutput.Stretch
                    }
                    CropFrame {
                        id: cropBox
                        anchors.fill: video
                        crop: root.cropDraft
                        opacity: root.cropping ? 1 : 0
                        visible: opacity > 0
                        Behavior on opacity { enabled: theme.animate && root.cropping; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }
                }
                MouseArea {
                    width: parent.width
                    height: preview.stageHeight
                    enabled: !root.cropping
                    onClicked: root.togglePlay()
                }
                CropPointer {
                    width: parent.width
                    height: preview.stageHeight
                    visible: root.cropping
                    box: cropBox
                    ratio: root.cropRatio
                    onMoved: function(crop) { root.cropDraft = crop; }
                }
                Text {
                    anchors.centerIn: parent
                    visible: player.error !== MediaPlayer.NoError
                    text: player.errorString
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                }

                // Time on the left, playing in the middle.
                Item {
                    id: transport
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 64
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 20
                        anchors.verticalCenter: parent.verticalCenter
                        visible: parent.width > 380
                        text: root.fmt(root.tpos)
                        color: theme.textMain
                        font.pixelSize: theme.fs(14)
                        font.weight: Font.DemiBold
                        font.family: theme.monoFont
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 20
                        anchors.verticalCenter: parent.verticalCenter
                        visible: parent.width > 380
                        text: root.fmt(root.total)
                        color: theme.textMuted
                        font.pixelSize: theme.fs(14)
                        font.family: theme.monoFont
                    }
                    RowLayout {
                        anchors.centerIn: parent
                        spacing: 8
                        ToolGroup {
                            TopIconButton { iconName: "skip-back"; accessibleName: qsTr("Previous Cut (Up)"); onClicked: root.jumpToCut(false) }
                        }
                        Rectangle {
                            id: playButton
                            readonly property bool on: player.playbackState === MediaPlayer.PlayingState
                            implicitWidth: 72
                            implicitHeight: 44
                            radius: playArea.pressed ? 10 : (on ? 14 : 22)
                            color: playArea.containsMouse ? theme.hoverOn(theme.primary, theme.primaryFg) : theme.primary
                            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            Accessible.role: Accessible.Button
                            Accessible.name: on ? qsTr("Pause") : qsTr("Play")
                            Accessible.onPressAction: root.togglePlay()
                            LoafIcon { anchors.centerIn: parent; name: playButton.on ? "pause" : "play"; size: 22; color: theme.primaryFg }
                            MouseArea {
                                id: playArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: tooltip.show(playButton, playButton.Accessible.name + " (Space)")
                                onExited: tooltip.hide(playButton)
                                onClicked: root.togglePlay()
                            }
                        }
                        ToolGroup {
                            TopIconButton { iconName: "skip-forward"; accessibleName: qsTr("Next Cut (Down)"); onClicked: root.jumpToCut(true) }
                        }
                    }
                }
            }

            // Settings of one clip: the selected one, or the one at the playhead.
            Rectangle {
                id: clipPanel
                readonly property var piece: root.clips[root.target] || { start: 0, end: 0, volume: 1, speed: 1, crop: null }
                readonly property bool open: root.panelOpen || root.cropping
                // 0 to 1: how far the panel is in.
                property real shownBy: open ? 1 : 0
                readonly property real space: (width + 12) * shownBy
                Behavior on shownBy { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                width: root.width < 860 ? 236 : 300
                height: parent.height
                x: parent.width - width * shownBy + 12 * (1 - shownBy)
                visible: shownBy > 0
                opacity: shownBy
                radius: theme.radiusL
                color: theme.surfaceContainer
                clip: true

                component Part: Rectangle {
                    default property alias content: partColumn.data
                    Layout.fillWidth: true
                    implicitHeight: partColumn.implicitHeight + 24
                    radius: theme.radiusM
                    color: theme.surfaceContainerHigh
                    ColumnLayout {
                        id: partColumn
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        spacing: 8
                    }
                }
                component PartTitle: RowLayout {
                    property string icon: ""
                    property string text: ""
                    property string value: ""
                    Layout.fillWidth: true
                    spacing: 10
                    LoafIcon { name: parent.icon; size: 18; color: theme.accentText }
                    Text { Layout.fillWidth: true; text: parent.text; color: theme.textMain; elide: Text.ElideRight; font.family: theme.fontFamily; font.pixelSize: theme.fs(13); font.weight: Font.Medium }
                    Text { text: parent.value; color: theme.accentText; font.family: theme.fontFamily; font.pixelSize: theme.fs(13); font.weight: Font.Bold }
                }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 12
                    contentHeight: panelColumn.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    ColumnLayout {
                        id: panelColumn
                        width: parent.width
                        spacing: 4

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.leftMargin: 6
                            Layout.bottomMargin: 6
                            Layout.preferredHeight: 36
                            spacing: 8
                            Text {
                                text: root.cropping ? qsTr("Crop") : qsTr("Clip %1").arg(root.target + 1)
                                color: theme.textMain
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fs(17)
                                font.weight: Font.DemiBold
                            }
                            Text {
                                Layout.fillWidth: true
                                text: root.cropping ? qsTr("Clip %1").arg(root.cropClip + 1) : root.fmt(root.lengthOf(clipPanel.piece))
                                color: theme.textMuted
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fs(12)
                            }
                            LoafButton {
                                visible: !root.cropping && root.changed(clipPanel.piece)
                                text: qsTr("Reset")
                                variant: "tonal"
                                tooltipText: qsTr("Back to Normal Volume, Speed and Size")
                                onClicked: root.resetClip(root.target)
                            }
                        }

                        // Up to 200%; the preview plays up to 100%.
                        Part {
                            id: volumePart
                            // Stays in place without sound, so it can say why it is off.
                            readonly property bool silent: root.probe.ok === true && !root.probe.has_audio
                            readonly property bool muted: clipPanel.piece.volume === 0
                            visible: !root.cropping
                            PartTitle {
                                icon: volumePart.silent || volumePart.muted ? "speaker-x" : "speaker-high"
                                text: qsTr("Volume")
                                value: volumePart.silent ? qsTr("No sound")
                                    : (volumePart.muted ? qsTr("Muted") : Math.round(clipPanel.piece.volume * 100) + "%")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                TopIconButton {
                                    enabled: !volumePart.silent
                                    iconName: volumePart.muted ? "speaker-x" : "speaker-high"
                                    checked: volumePart.muted && !volumePart.silent
                                    accessibleName: volumePart.muted ? qsTr("Unmute Clip") : qsTr("Mute Clip")
                                    onClicked: root.setVolume(root.target, volumePart.muted ? 1 : 0, true)
                                }
                                LoafSlider {
                                    enabled: !volumePart.silent
                                    Layout.fillWidth: true
                                    Layout.maximumWidth: Number.POSITIVE_INFINITY
                                    from: 0
                                    to: 2
                                    showValue: false
                                    accessibleName: qsTr("Clip Volume")
                                    value: clipPanel.piece.volume
                                    onMoved: function(v) {
                                        root.setVolume(root.target, Math.abs(v - 1) < 0.04 ? 1 : v);
                                        value = Qt.binding(function() { return clipPanel.piece.volume; });
                                    }
                                }
                            }
                            Text {
                                visible: volumePart.silent
                                Layout.fillWidth: true
                                text: qsTr("This video has no audio track.")
                                wrapMode: Text.Wrap
                                color: theme.textMuted
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fs(12)
                            }
                        }

                        // Doubling and halving are the same distance from normal speed.
                        Part {
                            visible: !root.cropping
                            PartTitle { icon: "gauge"; text: qsTr("Speed"); value: root.speedText(clipPanel.piece.speed) }
                            LoafSlider {
                                Layout.fillWidth: true
                                Layout.maximumWidth: Number.POSITIVE_INFINITY
                                from: -2
                                to: 2
                                stepSize: 0.02
                                showValue: false
                                accessibleName: qsTr("Clip Speed")
                                value: Math.log(clipPanel.piece.speed) / Math.LN2
                                onMoved: function(v) {
                                    root.setSpeed(root.target, Math.abs(v) < 0.1 ? 1 : Math.pow(2, v));
                                    value = Qt.binding(function() { return Math.log(clipPanel.piece.speed) / Math.LN2; });
                                }
                            }
                            LoafSegmented {
                                id: speeds
                                allowNone: true
                                options: [0.5, 1, 1.5, 2].map(function(s) { return { value: s, label: root.speedText(s), shortLabel: root.speedText(s) }; })
                                value: clipPanel.piece.speed
                                onSelected: function(v) {
                                    root.setSpeed(root.target, v, true);
                                    value = Qt.binding(function() { return clipPanel.piece.speed; });
                                }
                            }
                        }

                        Part {
                            visible: !root.cropping && (root.probe.width || 0) > 0
                            PartTitle { icon: "crop"; text: qsTr("Picture"); value: clipPanel.piece.crop ? qsTr("Cropped") : qsTr("Whole") }
                            LoafButton {
                                Layout.fillWidth: true
                                text: clipPanel.piece.crop ? qsTr("Change Crop") : qsTr("Crop")
                                variant: "tonal"
                                tooltipText: qsTr("Crop Clip (C)")
                                onClicked: root.beginCrop(root.target)
                            }
                        }

                        Part {
                            visible: root.cropping
                            PartTitle { icon: "crop"; text: qsTr("Shape") }
                            LoafSegmented {
                                options: ["free", "16:9", "9:16", "1:1", "4:5"].map(function(s) {
                                    var name = s === "free" ? qsTr("Free") : s;
                                    return { value: s, label: name, shortLabel: name };
                                })
                                value: root.cropShape
                                onSelected: function(v) { root.shapeCrop(v); value = Qt.binding(function() { return root.cropShape; }); }
                            }
                        }
                        Part {
                            visible: root.cropping
                            LoafButton { Layout.fillWidth: true; text: qsTr("Crop"); icon: "check"; variant: "filled"; onClicked: root.endCrop(true, false) }
                            LoafButton { Layout.fillWidth: true; visible: root.clips.length > 1; text: qsTr("Crop All Clips"); variant: "tonal"; onClicked: root.endCrop(true, true) }
                            LoafButton { Layout.fillWidth: true; text: qsTr("Cancel"); variant: "text"; onClicked: root.endCrop(false, false) }
                        }
                    }
                }
            }
        }

        // Tools and the timeline they work on, in one card.
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 64 + timeline.implicitHeight
            radius: theme.radiusL
            color: theme.surfaceContainer
            clip: true

            RowLayout {
                id: toolRow
                x: 12
                y: 12
                width: parent.width - 24
                height: 44
                spacing: 8
                ToolGroup {
                    TopIconButton { iconName: "arrow-counter-clockwise"; accessibleName: qsTr("Undo (Ctrl+Z)"); enabled: root.undoStack.length > 0; onClicked: root.undo() }
                    TopIconButton { iconName: "arrow-clockwise"; accessibleName: qsTr("Redo (Ctrl+Shift+Z)"); enabled: root.redoStack.length > 0; onClicked: root.redo() }
                }
                LoafButton {
                    Layout.preferredHeight: 44
                    text: qsTr("Split")
                    icon: "scissors"
                    variant: "filled"
                    tooltipText: qsTr("Split at Playhead (Ctrl+B)")
                    onClicked: root.split()
                }
                ToolGroup {
                    TopIconButton { iconName: "arrow-line-left"; accessibleName: qsTr("Delete Left of Playhead (Q)"); onClicked: root.cutToPlayhead(true) }
                    TopIconButton { iconName: "arrow-line-right"; accessibleName: qsTr("Delete Right of Playhead (W)"); onClicked: root.cutToPlayhead(false) }
                    TopIconButton { iconName: "copy"; accessibleName: qsTr("Duplicate Clip (Ctrl+D)"); onClicked: root.duplicateClip(root.target) }
                    TopIconButton { iconName: "trash"; accessibleName: qsTr("Delete Clip (Del)"); onClicked: root.removeClip(root.target) }
                }
                Item { Layout.fillWidth: true }
                ToolGroup {
                    TopIconButton {
                        iconName: "magnet"
                        checked: timeline.snapping
                        accessibleName: timeline.snapping ? qsTr("Turn Snapping Off (N)") : qsTr("Turn Snapping On (N)")
                        onClicked: timeline.snapping = !timeline.snapping
                    }
                    TopIconButton {
                        iconName: "sliders-horizontal"
                        checked: clipPanel.open
                        accessibleName: clipPanel.open ? qsTr("Hide Clip Settings") : qsTr("Show Clip Settings")
                        onClicked: root.panelOpen = !root.panelOpen
                    }
                }
                ZoomGroup {
                    visible: root.width > 700
                    zoom: root.total > 0 ? root.pxPerMs / Math.max(0.0001, (timeline.viewWidth - timeline.inset * 2) / root.total) : 1
                    onZoomOut: timeline.zoomBy(1 / 1.5)
                    onZoomIn: timeline.zoomBy(1.5)
                    onReset: timeline.zoomFit()
                }
            }

            VideoTimeline {
                id: timeline
                y: 64
                width: parent.width
                height: implicitHeight
                color: "transparent"
                editor: root
                onViewWidthChanged: if (root.clips.length <= 1 && !root.dirty) root.fitTimeline()
            }
        }
    }
}
