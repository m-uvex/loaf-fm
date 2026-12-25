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
    property var lastVolume: ({ i: -1, t: 0 })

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
        var c = duration > 0 ? [{ id: nextId++, start: 0, end: Math.round(duration), volume: 1 }] : [];
        clips = c;
        original = JSON.stringify(c);
        undoStack = [];
        redoStack = [];
        selected = -1;
        playing = 0;
        tpos = 0;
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
    function totalOf(list) {
        var t = 0;
        for (var i = 0; i < list.length; i++) t += list[i].end - list[i].start;
        return t;
    }
    function offsetOf(i) {
        var t = 0;
        for (var k = 0; k < i && k < clips.length; k++) t += clips[k].end - clips[k].start;
        return t;
    }
    function clipAt(t) {
        var acc = 0;
        for (var i = 0; i < clips.length; i++) {
            var len = clips[i].end - clips[i].start;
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
        player.position = clips[c.index].start + c.offset;
        applyVolume();
    }
    function applyVolume() {
        var c = clips[playing];
        out.volume = c ? Math.min(1, c.volume) : 1;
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
        return !!clip && c.offset >= minClip && clip.end - clip.start - c.offset >= minClip;
    }
    // At the playhead, unless a time is given.
    function split(time) {
        if (time === undefined) time = tpos;
        if (!canSplit(time)) return;
        var c = clipAt(time);
        var clip = clips[c.index];
        var at = clip.start + c.offset;
        var next = clips.slice();
        snipped(clip.id, nextId, time);
        next.splice(c.index, 1,
            { id: clip.id, start: clip.start, end: Math.round(at), volume: clip.volume },
            { id: nextId++, start: Math.round(at), end: clip.end, volume: clip.volume });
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
        next[i] = { id: c.id, start: Math.round(start), end: Math.round(end), volume: c.volume };
        commit(next, i);
        seekTimeline(left ? offsetOf(i) : offsetOf(i + 1) - frameMs);
    }
    // Cuts away everything in the clip before or after the playhead.
    function canCut(left) {
        var at = clipAt(tpos), c = clips[at.index];
        return !!c && (left ? at.offset : c.end - c.start - at.offset) >= 1
            && (left ? c.end - c.start - at.offset : at.offset) >= minClip;
    }
    function cutToPlayhead(left) {
        if (!canCut(left)) return;
        var at = clipAt(tpos), c = clips[at.index];
        trimClip(at.index, left ? c.start + at.offset : c.start, left ? c.end : c.start + at.offset, left);
    }
    function duplicateClip(i) {
        var c = clips[i];
        if (!c) return;
        var next = clips.slice();
        next.splice(i + 1, 0, { id: nextId++, start: c.start, end: c.end, volume: c.volume });
        commit(next, i + 1);
    }
    // The selected clip, or the one under the playhead.
    readonly property int target: selected >= 0 ? selected : clipAt(tpos).index
    function jumpToCut(forward) {
        var cuts = [0], t = 0;
        clips.forEach(function(c) { cuts.push(t += c.end - c.start); });
        cuts = cuts.filter(function(x) { return forward ? x > tpos + 1 : x < tpos - 1; });
        if (cuts.length > 0) seekTimeline(forward ? cuts[0] : cuts[cuts.length - 1]);
    }
    function pause() { if (player.playbackState === MediaPlayer.PlayingState) player.pause(); userPlaying = false; }
    // Shows a frame of the source without moving the playhead.
    function showFrame(ms) { player.position = Math.max(0, ms); }
    function setVolume(i, v) {
        if (i < 0) return;
        var next = clips.slice();
        next[i] = { id: clips[i].id, start: clips[i].start, end: clips[i].end, volume: Math.round(v * 100) / 100 };
        // A slider drag is one undo step, not one per tick.
        var now = Date.now();
        if (lastVolume.i === i && now - lastVolume.t < 800) clips = next;
        else commit(next, i);
        lastVolume = { i: i, t: now };
        applyVolume();
    }

    // One step of its own, unlike a drag of the slider.
    function setClipVolume(i, v) {
        lastVolume = { i: -1, t: 0 };
        setVolume(i, v);
        lastVolume = { i: -1, t: 0 };
    }
    function askReset() { resetDialog.open(); }

    LoafDialog {
        id: resetDialog
        title: qsTr("Reset all edits?")
        dialogWidth: 400
        Text {
            Layout.fillWidth: true
            text: qsTr("Every cut, move and volume change goes away and the video is whole again.")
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
            if (now >= c.end - 20 && playbackState === MediaPlayer.PlayingState) {
                if (root.playing + 1 < root.clips.length) {
                    root.playing += 1;
                    position = root.clips[root.playing].start;
                    root.applyVolume();
                } else {
                    pause();
                    root.tpos = root.total;
                    return;
                }
            } else if (now < c.start - 200 || now > c.end + 200) {
                return; // a seek in flight
            }
            root.tpos = root.offsetOf(root.playing) + Math.max(0, Math.min(c.end, now) - c.start);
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
    Shortcut { enabled: root.active; sequence: "N"; onActivated: timeline.snapping = !timeline.snapping }
    Shortcut { enabled: root.active; sequence: "Ctrl+D"; onActivated: root.duplicateClip(root.target) }
    Shortcut { enabled: root.active; sequences: [StandardKey.Delete, "Backspace"]; onActivated: root.removeClip(root.target) }
    Shortcut { enabled: root.active; sequence: StandardKey.Undo; onActivated: root.undo() }
    Shortcut { enabled: root.active; sequences: [StandardKey.Redo, "Ctrl+Shift+Z"]; onActivated: root.redo() }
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

            ToolGroup {
                alwaysTips: true
                TopIconButton { iconName: "arrow-counter-clockwise"; accessibleName: qsTr("Undo (Ctrl+Z)"); enabled: root.undoStack.length > 0; onClicked: root.undo() }
                TopIconButton { iconName: "arrow-clockwise"; accessibleName: qsTr("Redo (Ctrl+Shift+Z)"); enabled: root.redoStack.length > 0; onClicked: root.redo() }
            }
            LoafButton {
                visible: root.dirty
                text: qsTr("Reset")
                variant: "text"
                tooltipText: qsTr("Remove All Edits")
                alwaysTip: true
                onClicked: root.askReset()
            }
            LoafButton {
                text: qsTr("Export")
                icon: "export"
                variant: root.dirty ? "filled" : "tonal"
                enabled: root.dirty && !!root.probe.can_export && root.clips.length > 0
                alwaysTip: true
                tooltipText: root.probe.can_export ? qsTr("Save the edit as a new file next to this one")
                    : qsTr("Install ffmpeg to export edits")
                onClicked: root.exportTo(core.video_export_name(root.path))
            }
        }

        // Preview
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: "black"
            clip: true
            VideoOutput {
                id: video
                anchors.fill: parent
                fillMode: VideoOutput.PreserveAspectFit
            }
            MouseArea {
                anchors.fill: parent
                onClicked: root.togglePlay()
            }
            Text {
                anchors.centerIn: parent
                visible: player.error !== MediaPlayer.NoError
                text: player.errorString
                color: "white"
                font.pixelSize: theme.fs(13)
            }
        }

        // Transport and clip tools
        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            Rectangle {
                id: playButton
                implicitWidth: 56
                implicitHeight: 44
                radius: player.playbackState === MediaPlayer.PlayingState ? 14 : 22
                color: theme.primary
                Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                Accessible.role: Accessible.Button
                Accessible.name: player.playbackState === MediaPlayer.PlayingState ? qsTr("Pause") : qsTr("Play")
                LoafIcon { anchors.centerIn: parent; name: player.playbackState === MediaPlayer.PlayingState ? "pause" : "play"; size: 22; color: theme.primaryFg }
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: tooltip.show(playButton, playButton.Accessible.name + " (Space)", true)
                    onExited: tooltip.hide(playButton)
                    onClicked: root.togglePlay()
                }
            }
            Text {
                text: root.fmt(root.tpos) + "  /  " + root.fmt(root.total)
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                font.family: theme.monoFont
            }
            Item { Layout.fillWidth: true }

            ToolGroup {
                alwaysTips: true
                TopIconButton { iconName: "scissors"; accessibleName: qsTr("Split at Playhead (Ctrl+B)"); enabled: root.clips.length > 0; onClicked: root.split() }
                TopIconButton { iconName: "arrow-line-left"; accessibleName: qsTr("Delete Left of Playhead (Q)"); enabled: root.clips.length > 0; onClicked: root.cutToPlayhead(true) }
                TopIconButton { iconName: "arrow-line-right"; accessibleName: qsTr("Delete Right of Playhead (W)"); enabled: root.clips.length > 0; onClicked: root.cutToPlayhead(false) }
                TopIconButton { iconName: "copy"; accessibleName: qsTr("Duplicate Clip (Ctrl+D)"); enabled: root.target >= 0; onClicked: root.duplicateClip(root.target) }
                TopIconButton { iconName: "trash"; accessibleName: qsTr("Delete Clip (Del)"); enabled: root.target >= 0; onClicked: root.removeClip(root.target) }
            }
            ToolGroup {
                alwaysTips: true
                TopIconButton {
                    iconName: "magnet"
                    opacity: timeline.snapping ? 1 : 0.45
                    accessibleName: timeline.snapping ? qsTr("Turn Snapping Off (N)") : qsTr("Turn Snapping On (N)")
                    onClicked: timeline.snapping = !timeline.snapping
                }
            }

            // Selected clip's volume (up to 200%; the preview plays up to 100%).
            ToolGroup {
                alwaysTips: true
                visible: root.probe.has_audio !== false
                opacity: root.target >= 0 ? 1 : 0.45
                enabled: root.target >= 0
                TopIconButton {
                    readonly property real v: root.target >= 0 && root.clips[root.target] ? root.clips[root.target].volume : 1
                    iconName: v === 0 ? "speaker-x" : "speaker-high"
                    accessibleName: v === 0 ? qsTr("Unmute Clip") : qsTr("Mute Clip")
                    onClicked: root.setClipVolume(root.target, v === 0 ? 1 : 0)
                }
                LoafSlider {
                    id: volumeSlider
                    Layout.preferredWidth: 140
                    from: 0
                    to: 2
                    showValue: false
                    accessibleName: qsTr("Clip Volume")
                    value: root.target >= 0 && root.clips[root.target] ? root.clips[root.target].volume : 1
                    onMoved: function(v) {
                        root.setVolume(root.target, v);
                        value = Qt.binding(function() { return root.target >= 0 && root.clips[root.target] ? root.clips[root.target].volume : 1; });
                    }
                }
                Text {
                    Layout.minimumWidth: 44
                    Layout.rightMargin: 8
                    text: Math.round(volumeSlider.value * 100) + "%"
                    color: theme.textMain
                    font.pixelSize: theme.fs(12)
                    font.weight: Font.Medium
                }
            }

            ZoomGroup {
                alwaysTips: true
                zoom: root.total > 0 ? root.pxPerMs / Math.max(0.0001, (timeline.viewWidth - timeline.inset * 2) / root.total) : 1
                onZoomOut: timeline.zoomBy(1 / 1.5)
                onZoomIn: timeline.zoomBy(1.5)
                onReset: timeline.zoomFit()
            }
        }

        VideoTimeline {
            id: timeline
            Layout.fillWidth: true
            editor: root
            onViewWidthChanged: if (root.clips.length <= 1 && !root.dirty) root.fitTimeline()
        }
    }
}
