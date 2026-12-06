import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Qt5Compat.GraphicalEffects
import app.loaf

// Quick Look (Space): preview images, text/code/markdown, archives, and
// large thumbnails of videos, PDFs and fonts without opening an app.
LoafPopup {
    id: quickLook
    parent: Overlay.overlay
    modal: false
    closePolicy: Popup.NoAutoClose
    onClosed: {
        stopMedia();
        window.removeQuickLook(quickLook);
    }

    transformOrigin: Item.Center
    scale: 0.15
    opacity: 0.0

    enter: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 240; easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.15; to: 1.0; duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.15 }
        }
    }

    exit: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 160; easing.type: Easing.InCubic }
            NumberAnimation { property: "scale"; from: 1.0; to: 0.20; duration: 160; easing.type: Easing.InCubic }
        }
    }

    property var info: ({})
    property string sourcePath: ""
    property bool imageFailed: false
    property real moveStartX: 0
    property real moveStartY: 0
    property real resizeStartX: 0
    property real resizeStartY: 0
    property real resizeStartWidth: 0
    property real resizeStartHeight: 0
    // Rendered once per open so scrolling never re-runs the highlighter.
    property string previewHtml: ""

    readonly property bool isCode: info.language !== undefined
        && info.language !== "" && info.language !== "text"
    readonly property bool isMarkdown: info.language === "markdown"

    readonly property bool isAudio: info.kind === "media"
        && /\.(mp3|flac|wav|ogg|oga|m4a|aac|opus|wma)$/i.test(String(info.name || ""))
    readonly property bool hasThumb: (info.kind === "thumbnail" || info.kind === "media")
        && quickLookImage.status === Image.Ready
        && (quickLookImage.implicitWidth > 1 || quickLookImage.implicitHeight > 1)
    readonly property bool isVideo: info.kind === "video"
    readonly property bool isGif: info.kind === "gif"
    readonly property bool isPlayableMedia: isVideo || isGif
    readonly property bool playingNow: isGif ? gifImage.playing : (mediaPlayer.playbackState === MediaPlayer.PlayingState)
    readonly property int mediaPos: isGif ? gifImage.currentFrame : mediaPlayer.position
    readonly property int mediaDur: isGif ? Math.max(1, gifImage.frameCount - 1) : Math.max(1, mediaPlayer.duration)
    readonly property real mediaProgressValue: Math.max(0, Math.min(1, mediaPos / Math.max(1, mediaDur)))
    property real mediaAspect: 16 / 9

    function updateMediaAspect(w, h) {
        if (w > 0 && h > 0) {
            mediaAspect = w / h;
            fitMediaWindow();
        }
    }

    function fitMediaWindow() {
        if (!isPlayableMedia)
            return;
        var aspect = mediaAspect > 0 ? mediaAspect : (16 / 9);
        var padding = (quickLook.leftPadding || 0) + (quickLook.rightPadding || 0);
        if (padding < 20) padding = 40;
        var maxW = Math.min(window.width - 120, 1100);
        var maxH = Math.min(window.height - 140, 860);
        var chromeH = 150;
        var contentW = Math.max(320, Math.min(maxW - padding, (maxH - chromeH) * aspect));
        var w = contentW + padding;
        var h = contentW / aspect + chromeH;
        if (h > maxH) {
            h = maxH;
            contentW = (h - chromeH) * aspect;
            w = contentW + padding;
        }
        width = Math.round(w);
        height = Math.round(h);
        moveTo(Math.round((window.width - width) / 2), Math.round((window.height - height) / 2));
    }

    function mediaIcon() {
        if (isGif) return "gif";
        return info.kind === "archive" ? "file-zip" : info.kind === "folder" ? "folder"
            : (info.kind === "image" ? "image"
            : (info.kind === "media" || info.kind === "video" ? (isAudio ? "music" : "video") : "file-text"));
    }

    function fallbackIcon() {
        if (isGif) return "gif";
        return info.kind === "folder" ? "folder"
            : (info.kind === "media" || info.kind === "video" ? (isAudio ? "music" : "video") : "file");
    }

    function stopMedia() {
        if (mediaPlayer.playbackState !== MediaPlayer.StoppedState)
            mediaPlayer.stop();
        if (previewPlayer.playbackState !== MediaPlayer.StoppedState)
            previewPlayer.stop();
        gifImage.playing = false;
    }

    function togglePlayback() {
        if (isGif) {
            gifImage.playing = !gifImage.playing;
            return;
        }
        if (mediaPlayer.playbackState === MediaPlayer.PlayingState)
            mediaPlayer.pause();
        else
            mediaPlayer.play();
    }

    function seekTo(ratio) {
        var r = Math.max(0, Math.min(1, ratio));
        if (isGif) {
            var frame = Math.round(r * Math.max(0, gifImage.frameCount - 1));
            gifImage.currentFrame = frame;
        } else {
            mediaPlayer.position = Math.round(r * Math.max(0, mediaPlayer.duration));
        }
    }

    function formatTime(ms) {
        var total = Math.max(0, Math.floor(ms / 1000));
        var m = Math.floor(total / 60);
        var s = total % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }

    width: Math.min(window.width - 160, 900)
    height: Math.min(window.height - 160, 640)

    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 3
            anchors.bottomMargin: -3
            radius: theme.radiusL
            color: theme.shadow
        }
        Rectangle {
            anchors.fill: parent
            radius: theme.radiusL
            color: theme.menuSurface
            border.color: theme.outlineAlpha(theme.borderSubtle)
            border.width: 1
        }

        Loader {
            x: 12
            y: 0
            width: parent.width - 24
            height: 12
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromTop = true
        }
        Loader {
            x: 12
            y: parent.height - height
            width: parent.width - 24
            height: 12
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromBottom = true
        }
        Loader {
            x: 0
            y: 12
            width: 12
            height: parent.height - 24
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromLeft = true
        }
        Loader {
            x: parent.width - width
            y: 12
            width: 12
            height: parent.height - 24
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromRight = true
        }
        Loader {
            x: 0
            y: 0
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromLeft = true; item.fromTop = true; }
        }
        Loader {
            x: parent.width - width
            y: 0
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromRight = true; item.fromTop = true; }
        }
        Loader {
            x: 0
            y: parent.height - height
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromLeft = true; item.fromBottom = true; }
        }
        Loader {
            x: parent.width - width
            y: parent.height - height
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromRight = true; item.fromBottom = true; }
        }
    }

    Component {
        id: resizeHandleComponent
        Item {
            property bool fromLeft: false
            property bool fromRight: false
            property bool fromTop: false
            property bool fromBottom: false
            readonly property int resizeCursor: (fromLeft || fromRight) && (fromTop || fromBottom)
                ? (((fromLeft && fromTop) || (fromRight && fromBottom)) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                : ((fromLeft || fromRight) ? Qt.SizeHorCursor : Qt.SizeVerCursor)

            DragHandler {
                target: null
                acceptedButtons: Qt.LeftButton
                onActiveChanged: {
                    if (active) {
                        quickLook.raiseToFront();
                        quickLook.beginResize(parent.fromLeft, parent.fromRight, parent.fromTop, parent.fromBottom, translation.x, translation.y);
                    }
                }
                onTranslationChanged: {
                    if (active)
                        quickLook.resizeFromEdges(parent.fromLeft, parent.fromRight, parent.fromTop, parent.fromBottom, translation.x, translation.y);
                }
            }
            HoverHandler { cursorShape: parent.resizeCursor }
        }
    }

    function moveTo(px, py) {
        var margin = 10;
        x = Math.max(margin, Math.min(px, window.width - width - margin));
        y = Math.max(margin, Math.min(py, window.height - height - margin));
        requestedX = x;
        requestedY = y;
    }

    function beginResize(fromLeft, fromRight, fromTop, fromBottom, dx, dy) {
        resizeStartWidth = width - (fromLeft ? -dx : (fromRight ? dx : 0));
        resizeStartHeight = height - (fromTop ? -dy : (fromBottom ? dy : 0));
        resizeStartX = x - (fromLeft ? dx : 0);
        resizeStartY = y - (fromTop ? dy : 0);
    }

    function resizeFromEdges(fromLeft, fromRight, fromTop, fromBottom, dx, dy) {
        var maxWidth = Math.max(1, window.width - 20);
        var maxHeight = Math.max(1, window.height - 20);
        var minWidth = Math.min(360, maxWidth);
        var minHeight = Math.min(240, maxHeight);
        var newWidth = Math.max(minWidth, Math.min(maxWidth,
            resizeStartWidth + (fromLeft ? -dx : (fromRight ? dx : 0))));
        var newHeight = Math.max(minHeight, Math.min(maxHeight,
            resizeStartHeight + (fromTop ? -dy : (fromBottom ? dy : 0))));
        var newX = resizeStartX + (fromLeft ? resizeStartWidth - newWidth : 0);
        var newY = resizeStartY + (fromTop ? resizeStartHeight - newHeight : 0);

        requestedX = newX;
        requestedY = newY;
        width = newWidth;
        height = newHeight;
        moveTo(newX, newY);
    }

    function showFor(path, instanceIndex) {
        stopMedia();
        sourcePath = path;
        var raw = "{}";
        try {
            raw = core.quick_look(path) || "{}";
        } catch (e) {
            raw = "{}";
        }
        info = JSON.parse(raw);
        imageFailed = false;
        previewHtml = buildPreviewHtml();
        mediaAspect = 16 / 9;
        if (isVideo) {
            mediaPlayer.source = info.media_url || "";
            audioOutput.muted = true;
            audioOutput.volume = 0.8;
            mediaPlayer.play();
        } else if (isGif) {
            gifImage.source = info.media_url || info.image_url || "";
            gifImage.playing = true;
        }
        aspectRetry.ticks = 0;
        aspectRetry.running = isVideo;
        if (isPlayableMedia)
            fitMediaWindow();
        var offset = (instanceIndex % 8) * 28;
        openAt((window.width - width) / 2 + offset, (window.height - height) / 2 + offset);
    }

    function raiseToFront() {
        window.activateQuickLook(quickLook);
    }

    function escapeHtml(s) {
        return String(s)
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;");
    }

    function span(color, text, bold) {
        return "<font color=\"" + color + "\"" + (bold ? " weight=\"bold\"" : "") + ">"
            + escapeHtml(text) + "</font>";
    }

    function keywordSet(language) {
        var common = "if else for while return function class const let var new this null true false import from export default switch case break continue do try catch finally throw async await typeof instanceof extends super static public private protected interface enum implements package void int float double char bool string bool";
        switch (language) {
        case "rust":
            return "fn let mut const static struct enum impl trait pub use mod match if else for while loop return where ref self Self crate as in break continue unsafe move dyn box async await match Some None Ok Err";
        case "python":
            return "def class return if elif else for while import from as with try except finally raise lambda None True False and or not in is pass yield async await global nonlocal assert del";
        case "javascript":
            return common;
        case "c":
        case "cpp":
            return common + " size_t typedef struct union enum namespace template typename operator using virtual override delete nullptr printf malloc free sizeof";
        case "java":
            return common + " public private protected abstract extends implements throws void int long double float boolean char byte short synchronized native final transient";
        case "go":
            return "package import func var const type struct interface map chan go defer if else for range return switch case break continue select fallthrough nil true false";
        case "shell":
        case "nix":
            return "if then else elif fi for while do done case esac function return export local readonly source echo cd exit set unset local in with let rec inherit";
        case "lua":
            return "function local end if then elseif else for while do return break repeat until nil true false and or not in";
        case "sql":
            return "select from where insert into values update set delete create table drop alter index join inner left right outer on group by order having limit offset union distinct as and or not null primary key foreign references default";
        case "css":
            return "important media supports keyframes import charset font-face root inherit initial unset";
        default:
            return common;
        }
    }

    function keywordsFor(language) {
        var set = {};
        var list = keywordSet(language).split(" ");
        for (var i = 0; i < list.length; ++i) {
            if (list[i].length > 0)
                set[list[i]] = true;
        }
        return set;
    }

    function highlightCode(code, language) {
        var keywords = keywordsFor(language);
        var commentColor = theme.outline;
        var stringColor = theme.syntaxString;
        var numberColor = theme.syntaxNumber;
        var keywordColor = theme.syntaxKeyword;

        // One pass over the source: the first alternative that matches at a
        // position wins, so comments/strings are consumed whole.
        var re = language === "python" || language === "shell" || language === "nix" || language === "yaml"
            ? /(^#!.*|\/\/[^\n]*|#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b\d+(?:\.\d+)?\b)|([A-Za-z_][A-Za-z0-9_]*)/gm
            : /(\/\*[\s\S]*?\*\/|\/\/[^\n]*|<!--[\s\S]*?-->|#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|(\b\d+(?:\.\d+)?\b)|([A-Za-z_][A-Za-z0-9_]*)/gm;

        var out = "";
        var last = 0;
        var m;
        while ((m = re.exec(code)) !== null) {
            if (m.index > last)
                out += escapeHtml(code.substring(last, m.index));
            if (m[1])
                out += span(commentColor, m[1]);
            else if (m[2])
                out += span(stringColor, m[2]);
            else if (m[3])
                out += span(numberColor, m[3]);
            else if (m[4])
                out += keywords[m[4]] ? span(keywordColor, m[4], true) : escapeHtml(m[4]);
            last = re.lastIndex;
            if (m[0].length === 0)
                re.lastIndex++;
        }
        out += escapeHtml(code.substring(last));
        return out;
    }

    function renderMarkdownInline(escaped) {
        var out = escaped;
        out = out.replace(/`([^`]+)`/g, "<font color=\"" + theme.primary + "\"><i>$1</i></font>");
        out = out.replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>");
        out = out.replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<i>$2</i>");
        out = out.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g,
            "<font color=\"" + theme.primary + "\" underline=\"single\">$1</font>");
        return out;
    }

    function renderMarkdown(src) {
        var lines = src.split("\n");
        var html = "";
        var inCode = false;
        var headingColor = theme.primary;
        for (var i = 0; i < lines.length; ++i) {
            var line = lines[i];
            var trimmed = line.trim();

            if (/^```/.test(trimmed)) {
                inCode = !inCode;
                html += span(theme.outline, trimmed) + "<br>";
                continue;
            }
            if (inCode) {
                html += span(theme.secondaryContainerFg, line) + "<br>";
                continue;
            }
            if (trimmed.length === 0) {
                html += "<br>";
                continue;
            }
            var heading = /^(#{1,6})\s+(.*)$/.exec(trimmed);
            if (heading) {
                var level = heading[1].length;
                html += "<font color=\"" + headingColor + "\" weight=\"bold\" size=\""
                    + (20 - level * 2) + "\">" + renderMarkdownInline(escapeHtml(heading[2])) + "</font><br>";
                continue;
            }
            if (/^(-{3,}|\*{3,}|_{3,})$/.test(trimmed)) {
                html += span(theme.outline, "──────────") + "<br>";
                continue;
            }
            if (/^>\s?/.test(trimmed)) {
                html += span(theme.textMuted, "│ " + renderMarkdownInline(escapeHtml(trimmed.replace(/^>\s?/, "")))) + "<br>";
                continue;
            }
            var bullet = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/.exec(line);
            if (bullet) {
                var pad = bullet[1].length > 0 ? "&nbsp;".repeat(Math.min(bullet[1].length, 8)) : "";
                var marker = /^\d/.test(bullet[2]) ? bullet[2] + " " : "• ";
                html += pad + span(theme.primary, marker) + renderMarkdownInline(escapeHtml(bullet[3])) + "<br>";
                continue;
            }
            html += renderMarkdownInline(escapeHtml(line)) + "<br>";
        }
        return html;
    }

    function buildPreviewHtml() {
        if (!info || (info.kind !== "text" && info.kind !== "archive"))
            return "";
        if (info.language === "markdown")
            return renderMarkdown(String(info.text || ""));
        var text = String(info.text || "");
        if (info.kind === "archive")
            return "<pre style=\"margin:0px\">" + escapeHtml(text) + "</pre>";
        if (!isCode)
            return escapeHtml(text);
        // Highlighting runs in JS on the UI thread: keep it bounded.
        if (text.length > 65536 || theme.lowPower)
            return "<pre style=\"margin:0px\">" + escapeHtml(text) + "</pre>";
        return "<pre style=\"margin:0px\">" + highlightCode(text, info.language) + "</pre>";
    }

    MediaPlayer {
        id: mediaPlayer
        source: ""
        audioOutput: AudioOutput {
            id: audioOutput
            muted: true
            volume: 0.8
        }
        videoOutput: videoOutput

        onMetaDataChanged: videoOutput.syncAspect()
        onTracksChanged: videoOutput.syncAspect()
        onPlaybackStateChanged: videoOutput.syncAspect()
        onDurationChanged: videoOutput.syncAspect()
        onHasVideoChanged: videoOutput.syncAspect()
    }

    Timer {
        id: aspectRetry
        interval: 200
        repeat: true
        running: quickLook.visible && quickLook.isVideo
        property int ticks: 0
        onTriggered: {
            ticks++;
            videoOutput.syncAspect();
            if (ticks > 30)
                running = false;
        }
    }

    MediaPlayer {
        id: previewPlayer
        source: quickLook.isVideo ? (quickLook.info.media_url || "") : ""
        audioOutput: AudioOutput {
            muted: true
            volume: 0
        }
        videoOutput: previewVideoOutput
    }

    ColumnLayout {
        id: contentColumn
        width: quickLook.width - 2 * quickLook.contentPadding
        spacing: 6

        TapHandler {
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressedChanged: if (pressed) quickLook.raiseToFront()
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            LoafIcon {
                name: quickLook.mediaIcon()
                size: 22
                color: theme.primary
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1

                Text {
                    Layout.fillWidth: true
                    text: quickLook.info.name || ""
                    color: theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.bold: true
                    elide: Text.ElideMiddle
                }
                Text {
                    Layout.fillWidth: true
                    text: (quickLook.info.size_str || "-") + "  ·  "
                        + theme.relativeTime(quickLook.info.modified || 0) + "  ·  "
                        + (quickLook.info.path || "")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                }

                DragHandler {
                    target: null
                    acceptedButtons: Qt.LeftButton
                    onActiveChanged: {
                        if (active) {
                            quickLook.raiseToFront();
                            quickLook.moveStartX = quickLook.x - translation.x;
                            quickLook.moveStartY = quickLook.y - translation.y;
                        }
                    }
                    onTranslationChanged: {
                        if (active)
                            quickLook.moveTo(quickLook.moveStartX + translation.x, quickLook.moveStartY + translation.y);
                    }
                }
                HoverHandler { cursorShape: Qt.SizeAllCursor }
            }

            Item {
                Layout.preferredWidth: 28
                Layout.preferredHeight: 28
                Rectangle {
                    anchors.fill: parent
                    radius: width / 2
                    color: closeMouse.containsMouse ? theme.hoverOverlay : "transparent"
                }
                LoafIcon {
                    anchors.centerIn: parent
                    name: "x"
                    size: 14
                    color: theme.textMuted
                }
                MouseArea {
                    id: closeMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: quickLook.close()
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: theme.outlineAlpha(theme.separator)
        }

        Item {
            visible: quickLook.info.kind === "image" || quickLook.hasThumb
            Layout.fillWidth: true
            Layout.fillHeight: true

            Image {
                id: quickLookImage
                anchors.fill: parent
                anchors.margins: 4
                source: quickLook.info.kind === "image"
                    ? ((quickLook.imageFailed && quickLook.info.thumb_id) ? ("image://thumb/" + quickLook.info.thumb_id) : (quickLook.info.image_url || ""))
                    : ((quickLook.info.kind === "thumbnail" || quickLook.info.kind === "media") && quickLook.info.thumb_id ? ("image://thumb/" + quickLook.info.thumb_id) : "")
                sourceSize.width: 1024
                sourceSize.height: 1024
                onStatusChanged: if (status === Image.Error && quickLook.info.kind === "image") quickLook.imageFailed = true
                fillMode: Image.PreserveAspectFit
                smooth: true
                asynchronous: true
                cache: true
            }

            Text {
                anchors.centerIn: parent
                visible: quickLookImage.status === Image.Error
                    || (quickLookImage.status === Image.Ready && quickLookImage.implicitWidth <= 1 && quickLookImage.implicitHeight <= 1)
                text: qsTr("Could not render this image")
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
            }
        }

        Item {
            id: mediaBlock
            visible: quickLook.isPlayableMedia
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.fill: parent
                spacing: 6

                Item {
                    id: mediaFrame
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.max(120, Math.min(width / Math.max(0.1, quickLook.mediaAspect), Math.max(120, quickLook.height - 150)))

                    Rectangle {
                        id: mediaMask
                        anchors.fill: parent
                        radius: theme.radiusM
                        visible: false
                    }

                    Item {
                        id: mediaSurface
                        anchors.fill: parent
                        visible: false

                        Rectangle {
                            anchors.fill: parent
                            color: "#000000"
                        }

                        VideoOutput {
                            id: videoOutput
                            anchors.fill: parent
                            visible: quickLook.isVideo
                            fillMode: VideoOutput.PreserveAspectFit

                            function syncAspect() {
                                if (quickLook.isVideo && sourceRect.width > 0 && sourceRect.height > 0)
                                    quickLook.updateMediaAspect(sourceRect.width, sourceRect.height);
                            }

                            onSourceRectChanged: syncAspect()
                            Component.onCompleted: syncAspect()
                        }

                        AnimatedImage {
                            id: gifImage
                            anchors.fill: parent
                            visible: quickLook.isGif
                            fillMode: Image.PreserveAspectFit
                            playing: false
                            cache: true
                            asynchronous: true

                            onStatusChanged: {
                                if (status === Image.Ready && quickLook.isGif)
                                    quickLook.updateMediaAspect(implicitWidth, implicitHeight);
                            }
                        }
                    }

                    OpacityMask {
                        anchors.fill: parent
                        source: mediaSurface
                        maskSource: mediaMask
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: quickLook.togglePlayback()
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 10
                        radius: height / 2
                        color: Qt.rgba(0, 0, 0, 0.55)
                        border.color: Qt.rgba(1, 1, 1, 0.10)
                        border.width: 1
                        implicitWidth: timeChipText.implicitWidth + 16
                        implicitHeight: 24
                        width: implicitWidth
                        height: implicitHeight
                        z: 2

                        Text {
                            id: timeChipText
                            anchors.centerIn: parent
                            text: quickLook.isGif
                                ? ((gifImage.currentFrame + 1) + " / " + Math.max(1, gifImage.frameCount))
                                : (quickLook.formatTime(mediaPlayer.position) + " / " + quickLook.formatTime(Math.max(0, mediaPlayer.duration)))
                            color: "#FFFFFF"
                            font.pixelSize: theme.fs(11)
                            font.family: theme.fontFamily
                            font.bold: true
                        }
                    }
                }

                // Controls
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 2
                    Layout.rightMargin: 2
                    spacing: 8

                    TopIconButton {
                        iconName: quickLook.playingNow ? "pause" : "play"
                        accessibleName: quickLook.playingNow ? qsTr("Pause") : qsTr("Play")
                        onClicked: quickLook.togglePlayback()
                    }

                    // Squiggly seekbar
                    Item {
                        id: seekBar
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34

                        property real progress: quickLook.mediaProgressValue
                        property real phase: 0
                        property bool seeking: false
                        property real seekRatio: progress
                        property real hoverRatio: 0
                        property bool hoverActive: seekMouse.containsMouse || seeking
                        property int hoverBucket: -1

                        function ratioFromX(mouseX) {
                            return Math.max(0, Math.min(1, mouseX / Math.max(1, width)));
                        }

                        function previewTextAt(ratio) {
                            if (quickLook.isGif) {
                                var frame = Math.round(Math.max(0, Math.min(1, ratio)) * Math.max(0, gifImage.frameCount - 1));
                                return (frame + 1) + " / " + Math.max(1, gifImage.frameCount);
                            }
                            return quickLook.formatTime(Math.max(0, Math.round(ratio * Math.max(0, mediaPlayer.duration))));
                        }

                        function updatePreview(ratio) {
                            hoverRatio = Math.max(0, Math.min(1, ratio));
                            var bucket = quickLook.isGif
                                ? Math.round(hoverRatio * Math.max(0, gifImage.frameCount - 1))
                                : Math.floor(hoverRatio * Math.max(0, mediaPlayer.duration) / 1000);
                            if (bucket === hoverBucket)
                                return;
                            hoverBucket = bucket;
                            if (quickLook.isGif) {
                                previewGif.currentFrame = bucket;
                            } else if (quickLook.isVideo) {
                                previewPlayer.position = bucket * 1000;
                                previewPlayer.pause();
                            }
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
                            running: theme.animate && quickLook.visible && quickLook.playingNow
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
                                var amp = (theme.animate && quickLook.playingNow) ? 3.0 : 0.0;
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
                            width: 172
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
                                spacing: 6
                                width: parent.width - 12

                                Item {
                                    width: parent.width
                                    height: Math.round(width / Math.max(0.1, quickLook.mediaAspect))

                                    Rectangle {
                                        id: previewMask
                                        anchors.fill: parent
                                        radius: 10
                                        visible: false
                                    }

                                    Item {
                                        id: previewSurface
                                        anchors.fill: parent
                                        visible: false

                                        Rectangle {
                                            anchors.fill: parent
                                            color: "#000000"
                                        }

                                        VideoOutput {
                                            id: previewVideoOutput
                                            anchors.fill: parent
                                            visible: quickLook.isVideo
                                            fillMode: VideoOutput.PreserveAspectFit
                                        }

                                        AnimatedImage {
                                            id: previewGif
                                            anchors.fill: parent
                                            visible: quickLook.isGif
                                            source: quickLook.isGif ? (quickLook.info.media_url || quickLook.info.image_url || "") : ""
                                            playing: false
                                            fillMode: Image.PreserveAspectFit
                                            cache: true
                                            asynchronous: true
                                        }
                                    }

                                    OpacityMask {
                                        anchors.fill: parent
                                        source: previewSurface
                                        maskSource: previewMask
                                    }
                                }

                                Text {
                                    width: parent.width
                                    horizontalAlignment: Text.AlignHCenter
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
                                seekBar.hoverBucket = -1;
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
                                quickLook.seekTo(ratio);
                            }
                            onCanceled: {
                                seekBar.seeking = false;
                                seekBar.seekRatio = seekBar.progress;
                                seekBar.hoverBucket = -1;
                            }
                            onExited: {
                                if (!pressed)
                                    seekBar.hoverBucket = -1;
                            }
                        }
                    }


                    // Mute + volume (videos only)
                    Item {
                        id: volumeArea
                        visible: quickLook.isVideo
                        Layout.preferredHeight: 36
                        Layout.preferredWidth: volumeLayout.implicitWidth
                        implicitWidth: volumeLayout.implicitWidth

                        readonly property bool hasAudio: mediaPlayer.hasAudio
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
                                        width: parent.width * (audioOutput.muted ? 0 : Math.max(0, Math.min(1, audioOutput.volume)))
                                        radius: 3
                                        color: theme.primary
                                    }

                                    Rectangle {
                                        width: 14
                                        height: 14
                                        radius: 7
                                        color: theme.primary
                                        y: (parent.height - height) / 2
                                        x: Math.max(0, Math.min(parent.width - width, parent.width * (audioOutput.muted ? 0 : Math.max(0, Math.min(1, audioOutput.volume))) - width / 2))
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
                                        audioOutput.volume = v;
                                        if (v > 0 && audioOutput.muted)
                                            audioOutput.muted = false;
                                        if (v <= 0)
                                            audioOutput.muted = true;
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
                                    name: volumeArea.hasAudio ? ((audioOutput.muted || audioOutput.volume === 0) ? "speaker-slash" : (audioOutput.volume < 0.5 ? "speaker-low" : "speaker-high")) : "speaker-slash"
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
                                        if (audioOutput.muted) {
                                            audioOutput.muted = false;
                                            if (audioOutput.volume <= 0)
                                                audioOutput.volume = 0.6;
                                        } else {
                                            audioOutput.muted = true;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Flickable {
            id: previewFlick
            visible: quickLook.info.kind === "text" || quickLook.info.kind === "archive"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: Math.max(width, previewText.implicitWidth + 24)
            contentHeight: Math.max(height, previewText.implicitHeight + 24)
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

            Text {
                id: previewText
                x: 12
                y: 12
                text: quickLook.previewHtml
                textFormat: Text.RichText
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                wrapMode: quickLook.isCode && !quickLook.isMarkdown ? Text.NoWrap : Text.Wrap
                width: quickLook.isCode && !quickLook.isMarkdown
                    ? implicitWidth
                    : previewFlick.width - 24
            }
        }

        ColumnLayout {
            visible: quickLook.info.kind !== "image" && quickLook.info.kind !== "text" && quickLook.info.kind !== "archive"
                && !quickLook.hasThumb && !quickLook.isPlayableMedia
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8

            Item { Layout.fillHeight: true }

            LoafIcon {
                Layout.alignment: Qt.AlignHCenter
                name: quickLook.fallbackIcon()
                size: 46
                color: theme.textMuted
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                Layout.fillWidth: true
                text: theme.resolveRustMessage(quickLook.info.note || "")
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            Item { Layout.fillHeight: true }
        }

        Text {
            visible: quickLook.info.truncated === true
            text: qsTr("Preview truncated: showing the first part of the file")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
        }

    }
}
