import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import QtQuick.Pdf
import app.loaf

// Quick Look (Space): preview images, text/code/markdown, archives, and
// large thumbnails of videos, PDFs and fonts without opening an app.
LoafPopup {
    id: quickLook
    parent: Overlay.overlay
    modal: false
    closePolicy: Popup.NoAutoClose
    onClosed: window.removeQuickLook(quickLook)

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

    readonly property bool isAudio: info.kind === "audio" || (info.kind === "media"
        && /\.(mp3|flac|wav|ogg|oga|m4a|aac|opus|wma|aiff|ape)$/i.test(String(info.name || "")))
    readonly property bool isVideo: info.kind === "video"
    readonly property bool isGif: info.kind === "gif"
    readonly property bool isPdf: info.kind === "pdf"
    readonly property bool isExcalidraw: info.kind === "excalidraw"
    readonly property bool isGit: info.kind === "git"
    readonly property bool hasThumb: (info.kind === "thumbnail" || info.kind === "media")
        && quickLookImage.status === Image.Ready
        && (quickLookImage.implicitWidth > 1 || quickLookImage.implicitHeight > 1)

    function mediaIcon() {
        if (info.kind === "archive") return "file-zip";
        if (info.kind === "folder") return "folder";
        if (info.kind === "pdf") return "file-pdf";
        if (info.kind === "git") return "git-branch";
        if (info.kind === "excalidraw") return "pen-nib";
        if (info.kind === "gif") return "file-image";
        if (info.kind === "image") return "image";
        if (isAudio) return "music";
        if (isVideo) return "video";
        return "file-text";
    }

    function fallbackIcon() {
        return info.kind === "folder" ? "folder"
            : (info.kind === "media" ? (isAudio ? "music" : "video") : "file");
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
        Qt.callLater(function() { excalidrawCanvas.requestPaint(); });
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
        if (!info || (info.kind !== "text" && info.kind !== "archive"
            && info.kind !== "folder" && info.kind !== "git"))
            return "";
        if (info.language === "markdown")
            return renderMarkdown(String(info.text || ""));
        var text = String(info.text || "");
        if (info.kind === "archive" || info.kind === "folder" || info.kind === "git")
            return "<pre style=\"margin:0px\">" + escapeHtml(text) + "</pre>";
        if (!isCode)
            return escapeHtml(text);
        // Highlighting runs in JS on the UI thread: keep it bounded.
        if (text.length > 65536 || theme.lowPower)
            return "<pre style=\"margin:0px\">" + escapeHtml(text) + "</pre>";
        return "<pre style=\"margin:0px\">" + highlightCode(text, info.language) + "</pre>";
    }

    ColumnLayout {
        width: quickLook.width - 2 * quickLook.contentPadding
        spacing: 10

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
            visible: quickLook.isPdf
            Layout.fillWidth: true
            Layout.fillHeight: true

            PdfDocument {
                id: pdfDocument
                source: quickLook.isPdf ? (quickLook.info.media_url || "") : ""
            }

            PdfMultiPageView {
                anchors.fill: parent
                document: pdfDocument
            }
        }

        Item {
            visible: quickLook.isGif
            Layout.fillWidth: true
            Layout.fillHeight: true

            AnimatedImage {
                id: gifImage
                anchors.fill: parent
                anchors.bottomMargin: 48
                source: quickLook.isGif ? (quickLook.info.image_url || "") : ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
            }

            RowLayout {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 42
                spacing: 8

                LoafButton {
                    Layout.preferredWidth: 38
                    Layout.preferredHeight: 38
                    icon: gifImage.paused ? "play" : "pause"
                    onClicked: gifImage.paused = !gifImage.paused
                }
                Slider {
                    Layout.fillWidth: true
                    from: 0
                    to: Math.max(1, gifImage.frameCount - 1)
                    stepSize: 1
                    value: gifImage.currentFrame
                    onMoved: gifImage.currentFrame = value
                }
            }
        }

        Item {
            visible: quickLook.isVideo
            Layout.fillWidth: true
            Layout.fillHeight: true

            MediaPlayer {
                id: videoPlayer
                source: quickLook.isVideo ? (quickLook.info.media_url || "") : ""
                audioOutput: AudioOutput {}
                videoOutput: videoOutput
            }

            VideoOutput {
                id: videoOutput
                anchors.fill: parent
                anchors.bottomMargin: 48
                fillMode: VideoOutput.PreserveAspectFit
            }

            RowLayout {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 42
                spacing: 8

                LoafButton {
                    Layout.preferredWidth: 38
                    Layout.preferredHeight: 38
                    icon: videoPlayer.playbackState === MediaPlayer.PlayingState ? "pause" : "play"
                    onClicked: videoPlayer.playbackState === MediaPlayer.PlayingState ? videoPlayer.pause() : videoPlayer.play()
                }
                Slider {
                    Layout.fillWidth: true
                    from: 0
                    to: Math.max(1, videoPlayer.duration)
                    value: videoPlayer.position
                    onMoved: videoPlayer.position = value
                }
                LoafButton {
                    Layout.preferredWidth: 38
                    Layout.preferredHeight: 38
                    icon: videoPlayer.audioOutput.muted ? "speaker-x" : "speaker-high"
                    onClicked: videoPlayer.audioOutput.muted = !videoPlayer.audioOutput.muted
                }
            }
        }

        Item {
            visible: quickLook.isAudio
            Layout.fillWidth: true
            Layout.fillHeight: true

            MediaPlayer {
                id: audioPlayer
                source: quickLook.isAudio ? (quickLook.info.media_url || "") : ""
                audioOutput: AudioOutput {}
            }

            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(parent.width - 40, 560)
                spacing: 12

                LoafIcon {
                    Layout.alignment: Qt.AlignHCenter
                    name: "music-note"
                    size: 64
                    color: theme.primary
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: quickLook.info.name || ""
                    color: theme.textMain
                    font.pixelSize: theme.fs(16)
                    font.bold: true
                    elide: Text.ElideMiddle
                }
                Text {
                    visible: String(quickLook.info.tags || "").length > 0
                    Layout.alignment: Qt.AlignHCenter
                    Layout.maximumWidth: parent.width
                    text: String(quickLook.info.tags || "").replace(/\n/g, "  ·  ")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                    elide: Text.ElideMiddle
                    horizontalAlignment: Text.AlignHCenter
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    LoafButton {
                        Layout.preferredWidth: 38
                        Layout.preferredHeight: 38
                        icon: audioPlayer.playbackState === MediaPlayer.PlayingState ? "pause" : "play"
                        onClicked: audioPlayer.playbackState === MediaPlayer.PlayingState ? audioPlayer.pause() : audioPlayer.play()
                    }
                    Slider {
                        Layout.fillWidth: true
                        from: 0
                        to: Math.max(1, audioPlayer.duration)
                        value: audioPlayer.position
                        onMoved: audioPlayer.position = value
                    }
                    LoafButton {
                        Layout.preferredWidth: 38
                        Layout.preferredHeight: 38
                        icon: audioPlayer.audioOutput.muted ? "speaker-x" : "speaker-high"
                        onClicked: audioPlayer.audioOutput.muted = !audioPlayer.audioOutput.muted
                    }
                }
            }
        }

        Canvas {
            id: excalidrawCanvas
            visible: quickLook.isExcalidraw
            Layout.fillWidth: true
            Layout.fillHeight: true
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()
            onPaint: {
                var ctx = getContext("2d");
                ctx.reset();
                ctx.fillStyle = theme.menuSurface;
                ctx.fillRect(0, 0, width, height);
                var data;
                try { data = JSON.parse(quickLook.info.text || "{}"); } catch (e) { return; }
                var elements = data.elements || [];
                if (!elements.length)
                    return;
                var minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
                for (var i = 0; i < elements.length; ++i) {
                    var e = elements[i];
                    if (e.isDeleted) continue;
                    minX = Math.min(minX, e.x || 0);
                    minY = Math.min(minY, e.y || 0);
                    maxX = Math.max(maxX, (e.x || 0) + (e.width || 0));
                    maxY = Math.max(maxY, (e.y || 0) + (e.height || 0));
                }
                var sx = width / Math.max(1, maxX - minX);
                var sy = height / Math.max(1, maxY - minY);
                var scale = Math.min(sx, sy) * 0.92;
                ctx.save();
                ctx.translate((width - (maxX - minX) * scale) / 2 - minX * scale,
                              (height - (maxY - minY) * scale) / 2 - minY * scale);
                ctx.scale(scale, scale);
                for (var j = 0; j < elements.length; ++j) {
                    var el = elements[j];
                    if (el.isDeleted) continue;
                    var x = el.x || 0, y = el.y || 0;
                    var w = el.width || 0, h = el.height || 0;
                    ctx.strokeStyle = el.strokeColor || "#888";
                    ctx.fillStyle = el.backgroundColor === "transparent" ? "transparent" : (el.backgroundColor || "transparent");
                    ctx.lineWidth = Math.max(1, el.strokeWidth || 1) / scale;
                    ctx.beginPath();
                    if (el.type === "ellipse") ctx.ellipse(x + w / 2, y + h / 2, Math.abs(w / 2), Math.abs(h / 2), 0, 0, Math.PI * 2);
                    else if (el.type === "diamond") {
                        ctx.moveTo(x + w / 2, y); ctx.lineTo(x + w, y + h / 2);
                        ctx.lineTo(x + w / 2, y + h); ctx.lineTo(x, y + h / 2); ctx.closePath();
                    } else if (el.type === "line" || el.type === "arrow") {
                        var pts = el.points || [[0, 0], [w, h]];
                        ctx.moveTo(x + pts[0][0], y + pts[0][1]);
                        for (var k = 1; k < pts.length; ++k) ctx.lineTo(x + pts[k][0], y + pts[k][1]);
                    } else ctx.rect(x, y, w, h);
                    if (ctx.fillStyle !== "transparent") ctx.fill();
                    ctx.stroke();
                    if (el.type === "text" && el.text) {
                        ctx.fillStyle = el.strokeColor || "#888";
                        ctx.font = ((el.fontSize || 20) + "px sans-serif");
                        ctx.fillText(el.text, x, y + (el.fontSize || 20));
                    }
                }
                ctx.restore();
            }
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

        Flickable {
            id: previewFlick
            visible: quickLook.info.kind === "text" || quickLook.info.kind === "archive"
                || quickLook.info.kind === "folder" || quickLook.info.kind === "git"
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
                && quickLook.info.kind !== "folder" && quickLook.info.kind !== "git"
                && quickLook.info.kind !== "pdf" && quickLook.info.kind !== "gif" && quickLook.info.kind !== "video"
                && quickLook.info.kind !== "audio" && quickLook.info.kind !== "excalidraw"
                && !quickLook.hasThumb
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
