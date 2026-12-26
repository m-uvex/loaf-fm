import QtQuick
import QtQuick.Layouts
import QtMultimedia
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf

// Audio player for a Loaf tab: Quick Look's turning cover, wavy seek bar and
// fold-out volume, laid out for a whole tab.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""
    property var info: ({})
    readonly property bool playing: player.playbackState === MediaPlayer.PlayingState
    readonly property real progress: player.duration > 0 ? player.position / player.duration : 0

    function load(f) {
        file = f;
        info = JSON.parse(core.quick_look(f.path) || "{}");
        player.source = info.media_url || ("file://" + f.path.split("/").map(encodeURIComponent).join("/"));
    }
    function focusEditor() { playButton.forceActiveFocus(); }
    function save() { return true; }
    function reload() { player.stop(); load(file); }
    function toggle() { if (playing) player.pause(); else player.play(); }
    function skip(ms) { player.position = Math.max(0, Math.min(player.duration, player.position + ms)); }
    function fmt(ms) {
        var s = Math.max(0, Math.floor(ms / 1000));
        var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
        return (h > 0 ? h + ":" + (m < 10 ? "0" : "") : "") + m + ":" + (sec < 10 ? "0" : "") + sec;
    }

    onActiveChanged: if (!active && playing) player.pause()
    Component.onDestruction: player.stop()

    MediaPlayer {
        id: player
        audioOutput: AudioOutput { id: out; volume: 0.8 }
    }

    Shortcut { enabled: root.active; sequence: "Space"; onActivated: root.toggle() }
    Shortcut { enabled: root.active; sequence: "Right"; onActivated: root.skip(5000) }
    Shortcut { enabled: root.active; sequence: "Left"; onActivated: root.skip(-5000) }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "music-note"
            title: root.file.name || ""
            subtitle: root.path
            ToolGroup { TopIconButton { iconName: "arrow-square-out"; accessibleName: qsTr("Open in Another App"); onClicked: core.open_outside(root.path) } }
        }

        Rectangle {
            id: card
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainer

            Item {
                id: disc
                anchors.top: parent.top
                anchors.bottom: words.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 24
                scale: press.pressed ? 0.96 : (press.containsMouse ? 1.02 : 1.0)
                Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                MaterialShape {
                    id: discShape
                    anchors.centerIn: parent
                    width: Math.max(0, Math.min(parent.width, parent.height, 520))
                    height: width
                    shape: press.pressed ? MaterialShape.Cookie9Sided : (press.containsMouse ? MaterialShape.Sunny : MaterialShape.Cookie12Sided)
                    animationDuration: theme.animate ? 350 : 0
                    color: theme.primaryContainer
                    NumberAnimation on rotation {
                        from: 0
                        to: 360
                        duration: 18000
                        loops: Animation.Infinite
                        running: root.active && theme.animate
                        paused: running && !root.playing
                    }
                }
                Item {
                    id: cover
                    anchors.centerIn: discShape
                    width: discShape.width * 0.86
                    height: width
                    rotation: discShape.rotation
                    visible: art.status === Image.Ready && art.implicitWidth > 1
                    layer.enabled: true
                    layer.effect: OpacityMask {
                        maskSource: MaterialShape {
                            width: cover.width
                            height: cover.height
                            shape: discShape.shape
                            animationDuration: theme.animate ? 350 : 0
                        }
                    }
                    Image {
                        id: art
                        anchors.fill: parent
                        source: root.info.thumb_id ? "image://thumb/" + root.info.thumb_id : ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        mipmap: true
                        sourceSize.width: 512
                        sourceSize.height: 512
                    }
                }
                LoafIcon {
                    anchors.centerIn: discShape
                    visible: !cover.visible
                    name: "music-note"
                    size: Math.max(40, discShape.width * 0.28)
                    color: theme.primaryContainerFg
                }
                MouseArea {
                    id: press
                    anchors.fill: discShape
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggle()
                }
            }

            Column {
                id: words
                anchors.bottom: controls.top
                anchors.bottomMargin: 28
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - 48, 720)
                spacing: 4
                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.info.title || root.file.name || ""
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(24)
                    font.bold: true
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    visible: text.length > 0
                    text: [root.info.artist, root.info.album].filter(function(x) { return !!x; }).join(" · ")
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(14)
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    visible: player.error !== MediaPlayer.NoError
                    text: player.errorString
                    color: theme.danger
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                    wrapMode: Text.Wrap
                }
            }

            RowLayout {
                id: controls
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 24
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - 48, 900)
                spacing: 12

                TopIconButton { iconName: "rewind"; accessibleName: qsTr("Back 10 Seconds"); onClicked: root.skip(-10000) }
                // Round while paused, a rounded square while playing.
                Rectangle {
                    id: playButton
                    implicitWidth: 56
                    implicitHeight: 56
                    radius: root.playing ? 18 : 28
                    color: theme.primary
                    border.width: nativeBridge.keyboardNav && activeFocus ? 2 : 0
                    border.color: theme.textMain
                    activeFocusOnTab: true
                    Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    Accessible.role: Accessible.Button
                    Accessible.name: root.playing ? qsTr("Pause") : qsTr("Play")
                    Accessible.onPressAction: root.toggle()
                    Keys.onReturnPressed: root.toggle()
                    LoafIcon { anchors.centerIn: parent; name: root.playing ? "pause" : "play"; size: 24; color: theme.primaryFg }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.toggle() }
                }
                TopIconButton { iconName: "fast-forward"; accessibleName: qsTr("Forward 10 Seconds"); onClicked: root.skip(10000) }

                Item {
                    id: seekBar
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34

                    property real progress: root.progress
                    property real phase: 0
                    property bool seeking: false
                    property real seekRatio: progress
                    property real hoverRatio: 0
                    property bool hoverActive: seekMouse.containsMouse || seeking

                    function ratioFromX(mouseX) {
                        return Math.max(0, Math.min(1, mouseX / Math.max(1, width)));
                    }

                    function previewTextAt(ratio) {
                        return root.fmt(Math.max(0, Math.round(ratio * Math.max(0, player.duration))));
                    }

                    function updatePreview(ratio) {
                        hoverRatio = Math.max(0, Math.min(1, ratio));
                    }

                    onProgressChanged: {
                        if (!seeking)
                            seekRatio = progress;
                        seekCanvas.requestPaint();
                    }
                    onSeekRatioChanged: seekCanvas.requestPaint()
                    onWidthChanged: seekCanvas.requestPaint()
                    Component.onCompleted: seekCanvas.requestPaint()

                    NumberAnimation on phase {
                        from: 0
                        to: Math.PI * 2
                        duration: 1400
                        loops: Animation.Infinite
                        running: theme.animate && root.active && root.playing
                    }
                    onPhaseChanged: seekCanvas.requestPaint()

                    Canvas {
                        id: seekCanvas
                        anchors.fill: parent
                        onPaint: {
                            var ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            var mid = height / 2;
                            var startX = 6;
                            var endX = width - 6;
                            var total = Math.max(1, endX - startX);
                            var ratio = seekBar.seeking ? seekBar.seekRatio : seekBar.progress;
                            var splitX = startX + total * ratio;
                            var amp = (theme.animate && root.playing) ? 3.0 : 0.0;
                            var waveLen = 18;
                            var gap = 7;

                            // inactive track
                            ctx.beginPath();
                            ctx.strokeStyle = theme.surfaceContainerHighest;
                            ctx.lineWidth = 4;
                            ctx.lineCap = "round";
                            ctx.moveTo(startX, mid);
                            ctx.lineTo(endX, mid);
                            ctx.stroke();

                            // active track (squiggly when playing, straight when paused)
                            var activeEnd = Math.max(startX, splitX - gap);
                            if (activeEnd > startX + 1) {
                                ctx.beginPath();
                                ctx.strokeStyle = theme.primary;
                                ctx.lineWidth = 4;
                                ctx.lineCap = "round";
                                ctx.lineJoin = "round";
                                for (var x = startX; x <= activeEnd; x += 1) {
                                    var t = (x - startX) / waveLen;
                                    var y = mid + Math.sin(t * Math.PI * 2 + seekBar.phase) * amp;
                                    if (x === startX)
                                        ctx.moveTo(x, y);
                                    else
                                        ctx.lineTo(x, y);
                                }
                                ctx.stroke();
                            }

                            // thumb
                            var thumbX = Math.max(startX, Math.min(endX, splitX));
                            ctx.beginPath();
                            ctx.fillStyle = theme.primary;
                            var thumbW = seekMouse.pressed ? 5 : 4;
                            var thumbH = seekMouse.pressed ? 22 : 18;
                            var r = thumbW / 2;
                            ctx.roundedRect(thumbX - thumbW / 2, mid - thumbH / 2, thumbW, thumbH, r, r);
                            ctx.fill();
                        }
                    }

                    Connections {
                        target: theme
                        function onPrimaryChanged() { seekCanvas.requestPaint(); }
                    }

                    Rectangle {
                        id: seekPreview
                        visible: seekBar.hoverActive
                        z: 10
                        radius: theme.radiusM
                        color: theme.surfaceContainerHigh
                        border.color: theme.outlineAlpha(theme.borderSubtle)
                        border.width: 1
                        width: seekPreviewText.implicitWidth + 24
                        height: previewColumn.implicitHeight + 12
                        y: -height - 8
                        x: {
                            var px = 6 + (seekBar.width - 12) * seekBar.hoverRatio;
                            return Math.max(0, Math.min(seekBar.width - width, px - width / 2));
                        }

                        Column {
                            id: previewColumn
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            anchors.topMargin: 6
                            spacing: 0
                            width: parent.width - 12

                            Text {
                                id: seekPreviewText
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: seekBar.previewTextAt(seekBar.hoverRatio)
                                color: theme.textMain
                                font.pixelSize: theme.fs(11)
                                font.family: theme.fontFamily
                                font.bold: true
                            }
                        }
                    }

                    MouseArea {
                        id: seekMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPressed: function(mouse) {
                            seekBar.seeking = true;
                            seekBar.updatePreview(seekBar.ratioFromX(mouse.x));
                            seekBar.seekRatio = seekBar.hoverRatio;
                        }
                        onPositionChanged: function(mouse) {
                            if (seekBar.hoverActive || pressed)
                                seekBar.updatePreview(seekBar.ratioFromX(mouse.x));
                            if (pressed)
                                seekBar.seekRatio = seekBar.hoverRatio;
                        }
                        onReleased: function(mouse) {
                            var ratio = seekBar.ratioFromX(mouse.x);
                            seekBar.updatePreview(ratio);
                            seekBar.seeking = false;
                            player.position = ratio * player.duration;
                        }
                        onCanceled: {
                            seekBar.seeking = false;
                            seekBar.seekRatio = seekBar.progress;
                        }
                    }
                }

                Text {
                    text: root.fmt(player.position) + " / " + root.fmt(player.duration)
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(12)
                    font.weight: Font.DemiBold
                }

                Item {
                    id: volumeArea
                    visible: true
                    Layout.preferredHeight: 36
                    Layout.preferredWidth: volumeLayout.implicitWidth
                    implicitWidth: volumeLayout.implicitWidth

                    readonly property bool hasAudio: player.hasAudio
                    property bool expanded: hasAudio && (volumeHover.containsMouse || muteButton.hovered || muteButton.containsMouse || volumeSliderMouse.pressed || volumeSliderMouse.containsMouse)

                    MouseArea {
                        id: volumeHover
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }

                    RowLayout {
                        id: volumeLayout
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 4

                        Item {
                            id: volumeSliderWrap
                            visible: volumeArea.hasAudio
                            Layout.preferredWidth: volumeArea.expanded ? 100 : 0
                            Layout.preferredHeight: 32
                            opacity: volumeArea.expanded ? 1.0 : 0.0
                            clip: true

                            Behavior on Layout.preferredWidth {
                                enabled: theme.animate
                                NumberAnimation { duration: theme.durationNormal; easing.type: Easing.OutCubic }
                            }
                            Behavior on opacity {
                                enabled: theme.animate
                                NumberAnimation { duration: theme.durationFast }
                            }

                            Rectangle {
                                id: volumeTrack
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                height: 6
                                radius: 3
                                color: theme.surfaceContainerHighest

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: parent.width * (out.muted ? 0 : Math.max(0, Math.min(1, out.volume)))
                                    radius: 3
                                    color: theme.primary
                                }

                                Rectangle {
                                    width: 14
                                    height: 14
                                    radius: 7
                                    color: theme.primary
                                    y: (parent.height - height) / 2
                                    x: Math.max(0, Math.min(parent.width - width, parent.width * (out.muted ? 0 : Math.max(0, Math.min(1, out.volume))) - width / 2))
                                }
                            }

                            MouseArea {
                                id: volumeSliderMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                function setVolume(mouseX) {
                                    var track = volumeTrack;
                                    var localX = mapToItem(track, mouseX, 0).x;
                                    var v = Math.max(0, Math.min(1, localX / Math.max(1, track.width)));
                                    out.volume = v;
                                    if (v > 0 && out.muted)
                                        out.muted = false;
                                    if (v <= 0)
                                        out.muted = true;
                                }
                                onPressed: function(mouse) { setVolume(mouse.x); }
                                onPositionChanged: function(mouse) { if (pressed) setVolume(mouse.x); }
                            }
                        }

                        Item {
                            id: muteButton
                            implicitWidth: 36
                            implicitHeight: 36
                            Layout.preferredWidth: 36
                            Layout.preferredHeight: 36
                            opacity: volumeArea.hasAudio ? 1.0 : 0.45

                            property bool hovered: muteMouse.containsMouse
                            property bool containsMouse: muteMouse.containsMouse
                            property bool pressedDown: muteMouse.pressed

                            Rectangle {
                                anchors.fill: parent
                                radius: muteMouse.pressed ? theme.scaledRadius(10) : theme.pillRadius(width, height)
                                color: muteMouse.pressed ? theme.secondaryContainer
                                     : (muteMouse.containsMouse ? theme.hoverOverlay : "transparent")
                                Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: volumeArea.hasAudio ? ((out.muted || out.volume === 0) ? "speaker-slash" : (out.volume < 0.5 ? "speaker-low" : "speaker-high")) : "speaker-slash"
                                size: 18
                                color: theme.textMain
                            }

                            MouseArea {
                                id: muteMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: volumeArea.hasAudio ? Qt.PointingHandCursor : Qt.ArrowCursor
                                enabled: volumeArea.hasAudio
                                onClicked: {
                                    if (out.muted) {
                                        out.muted = false;
                                        if (out.volume <= 0)
                                            out.volume = 0.6;
                                    } else {
                                        out.muted = true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
