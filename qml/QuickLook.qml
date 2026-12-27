import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf
import "components"

// Quick Look (Space): preview images, text/code/markdown, archives, and
// large thumbnails of videos, PDFs and fonts without opening an app.
LoafPopup {
    id: quickLook
    parent: Overlay.overlay
    modal: false
    closePolicy: quickLook.fixedMode ? (Popup.CloseOnEscape | Popup.CloseOnPressOutside) : Popup.NoAutoClose
    onClosed: {
        suppressReposition = false;
        openAnim.stop();
        stopMedia();
        window.removeQuickLook(quickLook);
    }

    property bool hasAnimOrigin: false
    property bool suppressReposition: false

    function reposition() {
        if (suppressReposition)
            return;
        var margin = 10;
        var w = width > 0 ? width : (implicitWidth > 0 ? implicitWidth : 200);
        var h = (typeof computeHeight === "function") ? computeHeight()
            : (height > 0 ? height : (implicitHeight > 0 ? implicitHeight : 120));
        var winW = winWidth();
        var winH = winHeight();
        var tx = requestedX;
        var ty = requestedY;
        if (tx + w > winW - margin)
            tx = requestedX - w;
        if (ty + h > winH - margin)
            ty = requestedY - flipVerticalOffset - h;
        tx = Math.max(margin, Math.min(tx, Math.max(margin, winW - w - margin)));
        ty = Math.max(margin, Math.min(ty, Math.max(margin, winH - h - margin)));
        x = tx;
        y = ty;
    }

    transformOrigin: Item.Center
    scale: 0.15
    opacity: 0.0

    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: quickLook.visible
            && (typeof window === "undefined" || !window || window.quickLook === quickLook)
        onActivated: quickLook.openCurrent()
    }

    function openCurrent() {
        if (!quickLook.sourcePath || quickLook.sourcePath.length === 0)
            return;
        if (quickLook.isArchive && quickLook.archiveSelectedRow >= 0
            && quickLook.archiveSelectedRow < quickLook.archiveRows.length) {
            var row = quickLook.archiveRows[quickLook.archiveSelectedRow];
            quickLook.openArchiveMember(row.path, row.is_dir);
            return;
        }
        if (quickLook.isFolder) {
            var pane = (typeof window !== "undefined" && window && window.activePane) ? window.activePane : null;
            if (pane && pane.engine) {
                pane.engine.set_path(quickLook.sourcePath);
                if (typeof window.showFiles === "function") window.showFiles();
            }
            quickLook.close();
            return;
        }
        core.open_item(quickLook.sourcePath);
        quickLook.close();
    }

    // Rebuilds the visible tree from the depth-first entries supplied by Rust.
    // Filtering keeps the ancestors of every match so the hierarchy stays clear.
    function rebuildArchiveRows() {
        var src = info.archive_entries || [];
        var parents = {};
        for (var i = 0; i < src.length; i++) {
            var parts = src[i].path.split("/");
            for (var j = 1; j < parts.length; j++)
                parents[parts.slice(0, j).join("/")] = true;
        }
        var term = archiveFilter.trim().toLowerCase();
        var keep = null;
        if (term.length > 0) {
            keep = {};
            for (var k = 0; k < src.length; k++) {
                var e = src[k];
                if ((e.name || "").toLowerCase().indexOf(term) >= 0
                    || (e.path || "").toLowerCase().indexOf(term) >= 0) {
                    keep[e.path] = true;
                    var segs = e.path.split("/");
                    for (var m = 1; m < segs.length; m++)
                        keep[segs.slice(0, m).join("/")] = true;
                }
            }
        }
        var out = [];
        for (var r = 0; r < src.length; r++) {
            var item = src[r];
            if (keep && !keep[item.path])
                continue;
            if (!keep) {
                var seg = item.path.split("/");
                var hidden = false;
                for (var a = 1; a < seg.length; a++) {
                    if (archiveCollapsed[seg.slice(0, a).join("/")] === true) {
                        hidden = true;
                        break;
                    }
                }
                if (hidden)
                    continue;
            }
            out.push({
                name: item.name,
                path: item.path,
                is_dir: item.is_dir,
                icon: item.icon,
                size_str: item.size_str,
                modified: item.modified,
                depth: item.depth,
                hasChildren: !!parents[item.path],
                expanded: archiveCollapsed[item.path] !== true
            });
        }
        archiveRows = out;
        if (archiveSelectedRow >= out.length)
            archiveSelectedRow = out.length - 1;
    }

    function toggleArchiveFolder(path) {
        var next = {};
        for (var key in archiveCollapsed)
            next[key] = archiveCollapsed[key];
        next[path] = next[path] !== true;
        archiveCollapsed = next;
        rebuildArchiveRows();
    }

    function setArchiveCollapse(collapse) {
        var next = {};
        var src = info.archive_entries || [];
        var parents = {};
        for (var i = 0; i < src.length; i++) {
            var segs = src[i].path.split("/");
            for (var j = 1; j < segs.length; j++)
                parents[segs.slice(0, j).join("/")] = true;
        }
        if (collapse) {
            for (var p in parents)
                next[p] = true;
        }
        archiveCollapsed = next;
        rebuildArchiveRows();
    }

    function browseArchive() {
        if (!quickLook.sourcePath)
            return;
        var pane = (typeof window !== "undefined" && window && window.activePane) ? window.activePane : null;
        if (pane && pane.engine) {
            pane.engine.set_path("archive://" + quickLook.sourcePath + "#");
            if (typeof window.showFiles === "function") window.showFiles();
            quickLook.close();
            return;
        }
        core.open_item(quickLook.sourcePath);
        quickLook.close();
    }

    // Opens a member without extracting the whole archive: folders navigate in
    // Loaf's archive browser, files are extracted individually to a temp folder
    // and launched with their default application.
    function openArchiveMember(path, isDir) {
        var url = "archive://" + quickLook.sourcePath + "#" + path;
        if (isDir) {
            var pane = (typeof window !== "undefined" && window && window.activePane) ? window.activePane : null;
            if (pane && pane.engine) {
                pane.engine.set_path(url);
                if (typeof window.showFiles === "function") window.showFiles();
                quickLook.close();
                return;
            }
        }
        core.open_item(url);
        quickLook.close();
    }

    enter: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.08; to: 1.0; duration: 420; easing.type: Easing.OutBack; easing.overshoot: 1.8 }
        }
    }

    ParallelAnimation {
        id: openAnim
        property real toX: 0
        property real toY: 0
        SpringAnimation { target: quickLook; property: "x"; to: openAnim.toX; spring: 4.0; damping: 0.23; mass: 1.0; epsilon: 0.5 }
        SpringAnimation { target: quickLook; property: "y"; to: openAnim.toY; spring: 4.0; damping: 0.23; mass: 1.0; epsilon: 0.5 }
        onFinished: {
            quickLook.suppressReposition = false;
            quickLook.moveTo(openAnim.toX, openAnim.toY);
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
    property string pendingPath: ""
    property bool loading: false
    property int loadToken: 0
    property bool imageFailed: false
    property real moveStartX: 0
    property real moveStartY: 0
    property real resizeStartX: 0
    property real resizeStartY: 0
    property real resizeStartWidth: 0
    property real resizeStartHeight: 0
    // Rendered once per open so scrolling never re-runs the highlighter.
    property string previewHtml: ""
    property var previewProperties: []

    readonly property bool fixedMode: theme.quickLookMode === "fixed"

    readonly property bool isCode: info.language !== undefined
        && info.language !== "" && info.language !== "text"
    readonly property bool isMarkdown: info.language === "markdown"

    readonly property bool isAudio: info.kind === "audio"
    readonly property bool hasThumb: (info.kind === "thumbnail" || info.kind === "media")
        && quickLookImage.status === Image.Ready
        && (quickLookImage.implicitWidth > 1 || quickLookImage.implicitHeight > 1)
    readonly property bool isVideo: info.kind === "video"
    readonly property bool isGif: info.kind === "gif"
    readonly property bool isPlayableMedia: isVideo || isGif || isAudio
    readonly property bool isFolder: info.kind === "folder"
    readonly property bool isArchive: info.kind === "archive"
    readonly property bool isDocument: info.kind === "document"

    // Archive browser state: collapsed folders keyed by member path, plus the
    // flattened (depth-first) rows currently shown after filtering.
    property string archiveFilter: ""
    property var archiveCollapsed: ({})
    property var archiveRows: []
    property int archiveSelectedRow: -1
    property int documentPageMode: 1
    property int docTick: 0
    property real docPageAspect: 0.707
    property bool docAspectLocked: false
    onDocumentPageModeChanged: if (isDocument) fitDocumentWindow()

    Timer {
        id: docRefresh
        interval: 350
        repeat: true
        running: quickLook.visible && quickLook.isDocument
        onTriggered: quickLook.docTick++
    }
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

    function fitDocumentWindow(recenter) {
        if (!isDocument) return;
        var winW = winWidth();
        var winH = winHeight();
        var maxW = Math.min(winW - 160, 1200);
        var maxH = Math.min(winH - 140, 860);
        var frameW = 32;
        var frameH = 118; // header + divider + margins
        var aspect = docPageAspect > 0 ? docPageAspect : 0.707;
        var pageAspect = (documentPageMode === 2) ? (aspect * 2) : aspect;
        var h = maxH;
        var w = (h - frameH) * pageAspect + frameW;
        if (w > maxW) {
            w = maxW;
            h = (w - frameW) / pageAspect + frameH;
        }
        if (h > maxH) h = maxH;
        width = Math.max(420, Math.round(w));
        height = Math.max(360, Math.round(h));
        var doRecenter = (recenter === undefined) ? true : recenter;
        var cx = Math.round((winW - width) / 2);
        var cy = Math.round((winH - height) / 2);
        if (doRecenter && openAnim.running) {
            openAnim.toX = cx;
            openAnim.toY = cy;
        } else if (doRecenter && !suppressReposition) {
            if (!visible)
                openAt(cx, cy);
            else
                moveTo(cx, cy);
        }
    }

    function fitMediaWindow(recenter) {
        if (!isPlayableMedia)
            return;
        var winW = winWidth();
        var winH = winHeight();
        var aspect = isAudio ? 1 : (mediaAspect > 0 ? mediaAspect : (16 / 9));
        var padding = (quickLook.leftPadding || 0) + (quickLook.rightPadding || 0);
        if (padding < 20) padding = 40;
        var maxW = Math.min(winW - 120, isAudio ? 480 : 1100);
        var maxH = Math.min(winH - 140, isAudio ? 560 : 860);
        var chromeH = isAudio ? 150 : 132;
        var contentW = Math.max(isAudio ? 280 : 320, Math.min(maxW - padding, (maxH - chromeH) * aspect));
        var w = contentW + padding;
        var h = contentW / aspect + chromeH;
        if (h > maxH) {
            h = maxH;
            contentW = (h - chromeH) * aspect;
            w = contentW + padding;
        }
        width = Math.round(w);
        height = Math.round(h);
        var doRecenter = (recenter === undefined) ? true : recenter;
        var cx = Math.round((winW - width) / 2);
        var cy = Math.round((winH - height) / 2);
        if (doRecenter && openAnim.running) {
            openAnim.toX = cx;
            openAnim.toY = cy;
        } else if (doRecenter && !suppressReposition) {
            moveTo(cx, cy);
        }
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

    contentPadding: 8
    width: Math.min(window.width - 200, 820)
    height: Math.min(window.height - 200, 580)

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
            visible: !quickLook.fixedMode
            x: 12
            y: 0
            width: parent.width - 24
            height: 12
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromTop = true
        }
        Loader {
            visible: !quickLook.fixedMode
            x: 12
            y: parent.height - height
            width: parent.width - 24
            height: 12
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromBottom = true
        }
        Loader {
            visible: !quickLook.fixedMode
            x: 0
            y: 12
            width: 12
            height: parent.height - 24
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromLeft = true
        }
        Loader {
            visible: !quickLook.fixedMode
            x: parent.width - width
            y: 12
            width: 12
            height: parent.height - 24
            sourceComponent: resizeHandleComponent
            onLoaded: item.fromRight = true
        }
        Loader {
            visible: !quickLook.fixedMode
            x: 0
            y: 0
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromLeft = true; item.fromTop = true; }
        }
        Loader {
            visible: !quickLook.fixedMode
            x: parent.width - width
            y: 0
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromRight = true; item.fromTop = true; }
        }
        Loader {
            visible: !quickLook.fixedMode
            x: 0
            y: parent.height - height
            width: 14
            height: 14
            sourceComponent: resizeHandleComponent
            onLoaded: { item.fromLeft = true; item.fromBottom = true; }
        }
        Loader {
            visible: !quickLook.fixedMode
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
        var winW = winWidth();
        var winH = winHeight();
        x = Math.max(margin, Math.min(px, winW - width - margin));
        y = Math.max(margin, Math.min(py, winH - height - margin));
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
        if (fixedMode)
            return;
        var winW = winWidth();
        var winH = winHeight();
        var maxWidth = Math.max(1, winW - 20);
        var maxHeight = Math.max(1, winH - 20);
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

    function clearPreviewState() {
        stopMedia();
        imageFailed = false;
        previewHtml = "";
        previewProperties = [];
        archiveFilter = "";
        archiveCollapsed = ({});
        archiveRows = [];
        archiveSelectedRow = -1;
        info = ({});
        mediaAspect = 16 / 9;
        aspectRetry.running = false;
        aspectRetry.ticks = 0;
        gifImage.source = "";
        gifImage.currentFrame = 0;
        mediaPlayer.source = "";
        previewPlayer.source = "";
    }

    function applyPreview(raw, path) {
        if (path !== sourcePath)
            return;
        var parsed = {};
        try {
            parsed = JSON.parse(raw || "{}");
        } catch (e) {
            parsed = {};
        }
        info = parsed;
        imageFailed = false;
        if (isArchive) {
            archiveSelectedRow = 0;
            rebuildArchiveRows();
        }
        previewHtml = buildPreviewHtml();
        mediaAspect = isAudio ? 1 : (16 / 9);
        if (isVideo || isAudio) {
            mediaPlayer.source = info.media_url || "";
            audioOutput.muted = isVideo ? true : false;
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
        if (isDocument) {
            docTick = 0;
            docAspectLocked = false;
            docPageAspect = 0.707;
            fitDocumentWindow();
        }
        if (isFolder)
            folderGrid.positionViewAtBeginning();
        loading = false;
        if (!openAnim.running) {
            suppressReposition = false;
            Qt.callLater(function() {
                if (quickLook.visible)
                    quickLook.reposition();
            });
        }
    }

    function loadPath(path) {
        loadToken += 1;
        sourcePath = path;
        clearPreviewState();
        loading = true;
        core.request_quick_look(path);
    }

    function anchorOriginPoint(anchorX, anchorY, anchorW, anchorH, popupX, popupY, popupW, popupH) {
        if (anchorX === undefined || anchorX === null || anchorX < 0)
            return Qt.point(popupW / 2, popupH / 2);
        var cx = anchorX + (anchorW > 0 ? anchorW / 2 : 0);
        var cy = anchorY + (anchorH > 0 ? anchorH / 2 : 0);
        var ox = Math.max(0, Math.min(popupW, cx - popupX));
        var oy = Math.max(0, Math.min(popupH, cy - popupY));
        return Qt.point(ox, oy);
    }

    function showFor(path, anchorX, anchorY, anchorW, anchorH, instanceIndex) {
        var ax = anchorX;
        var ay = anchorY;
        var aw = anchorW;
        var ah = anchorH;
        var idx = instanceIndex === undefined ? 0 : instanceIndex;
        // Legacy call: showFor(path, instanceIndex)
        if (arguments.length === 2 && typeof anchorX === "number") {
            ax = -1;
            ay = -1;
            aw = 0;
            ah = 0;
            idx = anchorX;
        }
        loadPath(path);
        var w = width > 0 ? width : implicitWidth;
        var h = height > 0 ? height : implicitHeight;
        var winW = winWidth();
        var winH = winHeight();

        function guessKind(p) {
            var ext = p.substring(p.lastIndexOf(".") + 1).toLowerCase();
            if (["mp3", "flac", "ogg", "wav", "m4a", "aac", "opus", "m4b"].includes(ext)) return "audio";
            if (["mp4", "webm", "mkv", "mov", "avi", "flv", "wmv", "m4v"].includes(ext)) return "video";
            if (["gif"].includes(ext)) return "gif";
            if (["pdf"].includes(ext)) return "document";
            return "unknown";
        }
        var kind = guessKind(path);
        var needsSizeCalc = (kind === "audio" || kind === "document" || kind === "video" || kind === "gif");
        if (needsSizeCalc) {
            if (kind === "audio") {
                var aspectA = 1;
                var paddingA = 40;
                var maxWA = Math.min(winW - 120, 480);
                var maxHA = Math.min(winH - 140, 560);
                var chromeHA = 150;
                var contentWA = Math.max(280, Math.min(maxWA - paddingA, (maxHA - chromeHA) * aspectA));
                w = Math.round(contentWA + paddingA);
                h = Math.round(contentWA / aspectA + chromeHA);
                if (h > maxHA) {
                    h = maxHA;
                    contentWA = (h - chromeHA) * aspectA;
                    w = Math.round(contentWA + paddingA);
                }
            } else if (kind === "document") {
                var maxWD = Math.min(winW - 160, 1200);
                var maxHD = Math.min(winH - 140, 860);
                var frameW = 32;
                var frameH = 118;
                var aspectD = 0.707;
                var pageAspect = aspectD;
                h = maxHD;
                w = (h - frameH) * pageAspect + frameW;
                if (w > maxWD) {
                    w = maxWD;
                    h = (w - frameW) / pageAspect + frameH;
                }
                if (h > maxHD) h = maxHD;
                w = Math.max(420, Math.round(w));
                h = Math.max(360, Math.round(h));
            } else if (kind === "video" || kind === "gif") {
                var aspectV = (mediaAspect > 0 && isFinite(mediaAspect)) ? mediaAspect : (16 / 9);
                if (aspectV < 0.25 || aspectV > 4) aspectV = 16 / 9;
                var paddingV = 40;
                var maxWV = Math.min(winW - 120, 1100);
                var maxHV = Math.min(winH - 140, 860);
                var chromeHV = 132;
                var contentWV = Math.max(320, Math.min(maxWV - paddingV, (maxHV - chromeHV) * aspectV));
                w = Math.round(contentWV + paddingV);
                h = Math.round(contentWV / aspectV + chromeHV);
                if (h > maxHV) {
                    h = maxHV;
                    contentWV = (h - chromeHV) * aspectV;
                    w = Math.round(contentWV + paddingV);
                }
            }
        }

        var offset = fixedMode ? 0 : ((idx % 8) * 28);
        var px = Math.round((winW - w) / 2 + offset);
        var py = Math.round((winH - h) / 2 + offset);
        px = Math.max(10, Math.min(px, winW - w - 10));
        py = Math.max(10, Math.min(py, winH - h - 10));

        if (!visible) {
            hasAnimOrigin = (ax !== undefined && ax !== null && ax >= 0);
            var fromX = px;
            var fromY = py;
            if (hasAnimOrigin) {
                fromX = Math.round(ax + (aw > 0 ? aw / 2 : 0) - w / 2);
                fromY = Math.round(ay + (ah > 0 ? ah / 2 : 0) - h / 2);
                fromX = Math.max(10, Math.min(fromX, winW - w - 10));
                fromY = Math.max(10, Math.min(fromY, winH - h - 10));
            }
            requestedX = px;
            requestedY = py;
            suppressReposition = true;

            // Apply precomputed size before opening so anchor math and centering are correct.
            if (needsSizeCalc) {
                width = w;
                height = h;
            }

            x = fromX;
            y = fromY;
            if (!theme.animate) {
                scale = 1.0;
                opacity = 1.0;
            }
            open();
            if (hasAnimOrigin && theme.animate) {
                openAnim.stop();
                openAnim.toX = px;
                openAnim.toY = py;
                openAnim.start();
            } else {
                suppressReposition = false;
                moveTo(px, py);
            }
        } else if (fixedMode) {
            hasAnimOrigin = false;
            suppressReposition = false;
            if (needsSizeCalc) {
                width = w;
                height = h;
            }
            openAt(px, py);
        }
    }

    function resolveNoteLink(target) {
        var name = String(target || "");
        if (name.length === 0) return "";
        var dir = String(sourcePath || "");
        var slash = dir.lastIndexOf("/");
        dir = slash >= 0 ? dir.substring(0, slash) : "";
        var candidates = [];
        if (name.charAt(0) === "/") {
            candidates.push(name);
        } else {
            candidates.push(dir + "/" + name);
            if (!/\.[A-Za-z0-9]+$/.test(name)) {
                candidates.push(dir + "/" + name + ".md");
                candidates.push(dir + "/" + name + ".markdown");
                candidates.push(dir + "/" + name + ".txt");
            }
        }
        for (var i = 0; i < candidates.length; i++) {
            var p = candidates[i];
            try {
                var infoRaw = core.quick_look(p);
                if (infoRaw) {
                    var q = JSON.parse(infoRaw || "{}");
                    if (q.kind && q.kind !== "none")
                        return p;
                }
            } catch (e) {}
        }
        // Fallback to same-dir .md path even if stat check was inconclusive.
        if (name.charAt(0) !== "/") {
            if (/\.[A-Za-z0-9]+$/.test(name))
                return dir + "/" + name;
            return dir + "/" + name + ".md";
        }
        return name;
    }

    function openLink(link) {
        var raw = String(link || "");
        if (raw.indexOf("obsidian://") === 0) {
            var target = decodeURIComponent(raw.substring("obsidian://".length));
            var hash = target.indexOf("#");
            if (hash >= 0) target = target.substring(0, hash);
            var resolved = resolveNoteLink(target);
            if (resolved.length > 0)
                loadPath(resolved);
            return;
        }
        if (raw.indexOf("http://") === 0 || raw.indexOf("https://") === 0 || raw.indexOf("mailto:") === 0) {
            Qt.openUrlExternally(raw);
            return;
        }
        if (raw.indexOf("file://") === 0) {
            loadPath(decodeURIComponent(raw.replace(/^file:\/\//, "")));
            return;
        }
        if (raw.charAt(0) === "/" || /^[A-Za-z]:[\\/]/.test(raw)) {
            loadPath(raw);
            return;
        }
        // Relative link (e.g. other-note.md) - resolve next to current file.
        var dir = String(sourcePath || "");
        var slash = dir.lastIndexOf("/");
        dir = slash >= 0 ? dir.substring(0, slash) : "";
        var resolvedRel = resolveNoteLink(raw);
        if (resolvedRel.length > 0)
            loadPath(resolvedRel);
        else if (dir.length > 0)
            loadPath(dir + "/" + raw);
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
        var common = "if else for while return function class const let var new this null true false import from export default switch case break continue do try catch finally throw async await typeof instanceof extends super static public private protected interface enum implements package void int float double char bool string boolean";
        switch (language) {
        case "rust":
            return "fn let mut const static struct enum impl trait pub use mod match if else for while loop return where ref self Self crate as in break continue unsafe move dyn box async await Some None Ok Err true false type";
        case "python":
            return "def class return if elif else for while import from as with try except finally raise lambda None True False and or not in is pass yield async await global nonlocal assert del match case";
        case "javascript":
            return common + " undefined NaN Infinity of yield";
        case "typescript":
            return common + " type interface readonly declare namespace keyof infer unknown never any satisfies as";
        case "c":
        case "cpp":
            return common + " include define ifdef ifndef endif pragma size_t typedef struct union namespace template typename operator using virtual override delete nullptr printf malloc free sizeof auto constexpr inline extern volatile register signed unsigned";
        case "java":
            return common + " public private protected abstract extends implements throws int long double float boolean char byte short synchronized native final transient volatile record sealed permits";
        case "go":
            return "package import func var const type struct interface map chan go defer if else for range return switch case break continue select fallthrough default nil true false";
        case "shell":
            return "if then else elif fi for while do done case esac function return export local readonly source echo cd exit set unset in select trap";
        case "nix":
            return "if then else let in rec inherit with import builtins true false null or and";
        case "lua":
            return "function local end if then elseif else for while do return break repeat until nil true false and or not in";
        case "sql":
            return "select from where insert into values update set delete create table drop alter index join inner left right outer on group by order having limit offset union distinct as and or not null primary key foreign references default";
        case "css":
            return "important media supports keyframes import charset font-face root inherit initial unset from to";
        case "yaml":
            return "true false null yes no";
        case "json":
            return "true false null";
        case "ruby":
            return "def end class module if elsif else unless while until do return yield begin rescue ensure raise require include extend attr_reader attr_writer attr_accessor self nil true false and or not in then";
        case "perl":
            return "my our local sub use require package return if elsif else unless while until for foreach do next last redo goto die warn print say chomp chop shift unshift push pop splice scalar defined exists delete bless ref undef and or not eq ne lt gt le ge";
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
        var commentColor = theme.textMuted;
        var stringColor = theme.syntaxString;
        var numberColor = theme.syntaxNumber;
        var keywordColor = theme.syntaxKeyword;
        var typeColor = theme.secondaryContainerFg;
        var fnColor = theme.primary;
        var lang = String(language || "text");

        if (lang === "diff") {
            var dlines = String(code).split("\n");
            var dout = [];
            for (var di = 0; di < dlines.length; di++) {
                var dl = dlines[di];
                if (dl.indexOf("+++") === 0 || dl.indexOf("---") === 0)
                    dout.push(span(theme.textMuted, dl));
                else if (dl.indexOf("@@") === 0)
                    dout.push(span(theme.primary, dl, true));
                else if (dl.indexOf("+") === 0)
                    dout.push(span(theme.syntaxString, dl));
                else if (dl.indexOf("-") === 0)
                    dout.push(span(theme.danger, dl));
                else
                    dout.push(escapeHtml(dl));
            }
            return dout.join("\n");
        }

        var re;
        if (lang === "python" || lang === "shell" || lang === "nix" || lang === "yaml" || lang === "json" || lang === "perl") {
            re = /(^#!.*|#[^\n]*)|("""[\s\S]*?"""|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b0x[0-9a-fA-F_]+\b|\b0b[01_]+\b|\b\d[\d_]*(?:\.\d[\d_]*)?\b)|(\b[A-Za-z_][A-Za-z0-9_]*\b)/gm;
        } else if (lang === "markup" || lang === "html" || lang === "xml" || lang === "svg" || lang === "qml") {
            re = /(<!--[\s\S]*?-->|\/\/[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b\d+(?:\.\d+)?\b)|(<\/?[A-Za-z][A-Za-z0-9:._-]*|\/?>|[A-Za-z_:][A-Za-z0-9:._-]*(?=\s*=))|(\b[A-Za-z_][A-Za-z0-9_]*\b)/gm;
        } else if (lang === "css") {
            re = /(\/\*[\s\S]*?\*\/)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b\d+(?:\.\d+)?(?:px|em|rem|%|vh|vw|s|ms|deg|fr)?\b|#[0-9a-fA-F]{3,8}\b)|(@[A-Za-z_-]+)|(\b[A-Za-z_-][A-Za-z0-9_-]*\b)/gm;
        } else if (lang === "asm") {
            re = /(;[^\n]*|#[^\n]*)|("(?:\\.|[^\"\\\n])*"|'(?:\\.|[^'\\\n])*')|(\b0x[0-9a-fA-F]+\b|\$[0-9a-fA-F]+\b|\b\d+\b)|(\b[A-Za-z_.$][A-Za-z0-9_.$]*\b)/gm;
        } else {
            re = /(\/\*[\s\S]*?\*\/|\/\/[^\n]*|<!--[\s\S]*?-->)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|(\b0x[0-9a-fA-F_]+\b|\b0b[01_]+\b|\b\d[\d_]*(?:\.\d[\d_]*)?(?:px|ms|s)?\b)|(@[A-Za-z_][A-Za-z0-9_.]*|#![^\n]*|#\[[^\]\n]*\])|(\b[A-Za-z_][A-Za-z0-9_]*\b)/gm;
        }

        var out = "";
        var last = 0;
        var m;
        while ((m = re.exec(code)) !== null) {
            if (m.index > last)
                out += escapeHtml(code.substring(last, m.index));

            var token = m[0];
            if (m[1]) {
                out += span(commentColor, token);
            } else if (m[2]) {
                out += span(stringColor, token);
            } else if (m[3]) {
                out += span(numberColor, token);
            } else if (lang === "markup" || lang === "html" || lang === "xml" || lang === "svg" || lang === "qml") {
                if (m[4]) {
                    out += span(keywordColor, token, true);
                } else if (m[5]) {
                    out += keywords[token] ? span(keywordColor, token, true) : span(typeColor, token);
                } else {
                    out += escapeHtml(token);
                }
            } else if (lang === "css") {
                if (m[4]) {
                    out += span(typeColor, token);
                } else if (m[5]) {
                    out += keywords[token] ? span(keywordColor, token, true) : escapeHtml(token);
                } else {
                    out += escapeHtml(token);
                }
            } else {
                var hashMode = (lang === "python" || lang === "shell" || lang === "nix" || lang === "yaml" || lang === "json" || lang === "perl" || lang === "asm");
                if (hashMode) {
                    if (m[4]) {
                        if (keywords[token])
                            out += span(keywordColor, token, true);
                        else if (/^[A-Z][A-Za-z0-9_]*$/.test(token))
                            out += span(typeColor, token);
                        else {
                            var nextH = code.substring(re.lastIndex, re.lastIndex + 1);
                            if (nextH === "(")
                                out += span(fnColor, token);
                            else
                                out += escapeHtml(token);
                        }
                    } else {
                        out += escapeHtml(token);
                    }
                } else {
                    if (m[4]) {
                        out += span(typeColor, token);
                    } else if (m[5]) {
                        if (keywords[token]) {
                            out += span(keywordColor, token, true);
                        } else if (/^[A-Z][A-Za-z0-9_]*$/.test(token)) {
                            out += span(typeColor, token);
                        } else {
                            var next = code.substring(re.lastIndex, re.lastIndex + 1);
                            if (next === "(")
                                out += span(fnColor, token);
                            else
                                out += escapeHtml(token);
                        }
                    } else {
                        out += escapeHtml(token);
                    }
                }
            }

            last = re.lastIndex;
            if (token.length === 0)
                re.lastIndex++;
        }
        out += escapeHtml(code.substring(last));
        return out;
    }

    function escapeForMd(text) {
        var s = String(text);
        s = s.replace(/&(?!(?:amp|lt|gt|quot|nbsp|#\d+|#x[0-9a-fA-F]+);)/g, "&amp;");
        // Allow HTML tags through, but escape stray angle brackets.
        s = s.replace(/<(?!\/?[A-Za-z][A-Za-z0-9-]*(?:\s[^>]*)?\/?>)/g, "&lt;");
        return s;
    }

    function mdInline(text) {
        var out = escapeForMd(text);
        out = out.replace(/!\[\[([^\]|#]+)(#[^\]|]+)?(?:\|([^\]]+))?\]\]/g, function(_, target, anchor, alias) {
            var name = alias || (target + (anchor || ""));
            return "<font color=\"" + theme.primary + "\">" + escapeHtml(name) + "</font>";
        });
        out = out.replace(/\[\[([^\]|#]+)(#[^\]|]+)?(?:\|([^\]]+))?\]\]/g, function(_, target, anchor, alias) {
            var name = alias || (target + (anchor || ""));
            var href = "obsidian://" + encodeURIComponent(String(target)) + (anchor ? encodeURIComponent(String(anchor)) : "");
            return "<a href=\"" + href + "\" style=\"color:" + theme.primary + "; text-decoration:underline;\">" + escapeHtml(name) + "</a>";
        });
        out = out.replace(/`([^`\n]+)`/g, function(_, code) {
            return "<font face=\"" + theme.monoFont + "\" color=\"" + theme.primary + "\">" + escapeHtml(code) + "</font>";
        });
        out = out.replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, function(_, alt) {
            return "<font color=\"" + theme.textMuted + "\">[" + escapeHtml(alt || "image") + "]</font>";
        });
        out = out.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, function(_, label, url) {
            var safeUrl = escapeHtml(url);
            return "<a href=\"" + safeUrl + "\" style=\"color:" + theme.primary + "; text-decoration:underline;\">" + escapeForMd(label) + "</a>";
        });
        out = out.replace(/\*\*([^*\n]+)\*\*/g, "<b>$1</b>");
        out = out.replace(/__([^_\n]+)__/g, "<b>$1</b>");
        out = out.replace(/~~([^~\n]+)~~/g, "<s>$1</s>");
        out = out.replace(/==([^=\n]+)==/g, "<font color=\"" + theme.primary + "\"><u>$1</u></font>");
        out = out.replace(/(^|[^\*])\*([^*\n]+)\*(?!\*)/g, "$1<i>$2</i>");
        out = out.replace(/(^|[^_])_([^_\n]+)_(?!_)/g, "$1<i>$2</i>");
        out = out.replace(/(^|[\s(])#([A-Za-z0-9_\-\/]+)/g, "$1<font color=\"" + theme.secondary + "\">#$2</font>");
        return out;
    }

    function mdHeadingSize(level) {
        var sizes = [24, 20, 17, 15, 14, 13];
        var idx = Math.max(1, Math.min(6, level)) - 1;
        return theme.fs(sizes[idx]);
    }

    function mdTableRow(line) {
        var cells = String(line).trim();
        if (cells.charAt(0) === "|") cells = cells.substring(1);
        if (cells.charAt(cells.length - 1) === "|") cells = cells.substring(0, cells.length - 1);
        return cells.split("|").map(function(c) { return c.trim(); });
    }

    function mdIsTableSep(line) {
        var trimmed = String(line).trim();
        if (trimmed.indexOf("|") === -1 || trimmed.indexOf("-") === -1) return false;
        var cells = mdTableRow(trimmed);
        if (cells.length === 0) return false;
        var ok = 0;
        for (var i = 0; i < cells.length; i++) {
            if (/^:?-+:?$/.test(cells[i]))
                ok++;
        }
        return ok > 0 && ok === cells.length;
    }

    function mdIsTableLine(line) {
        var t = String(line).trim();
        return t.indexOf("|") !== -1;
    }

    function parseFrontmatterLines(lines, from, to) {
        var props = [];
        var current = null;
        for (var i = from; i <= to; i++) {
            var line = lines[i];
            var m = /^([A-Za-z0-9_\- ]+):\s*(.*)$/.exec(line);
            if (m) {
                var key = m[1].trim();
                var val = m[2].trim();
                var isList = false;
                var values = [];
                if (val === "") {
                    // may be followed by list items
                } else if (val.charAt(0) === "[" && val.charAt(val.length - 1) === "]") {
                    values = val.slice(1, -1).split(",").map(function(s) { return s.trim().replace(/^["']|["']$/g, ""); }).filter(function(s) { return s.length > 0; });
                    isList = values.length > 1;
                    val = values.join(", ");
                } else {
                    val = val.replace(/^["']|["']$/g, "");
                }
                current = { key: key, value: val, values: values, kind: "text" };
                if (/^(true|false)$/i.test(val)) current.kind = "checkbox";
                if (/^\d{4}-\d{2}-\d{2}/.test(val)) current.kind = "date";
                if (isList || values.length > 1) current.kind = "list";
                props.push(current);
                continue;
            }
            var li = /^\s*-\s+(.*)$/.exec(line);
            if (li && current) {
                var item = li[1].trim().replace(/^["']|["']$/g, "");
                if (item.length > 0) {
                    current.values.push(item);
                    current.value = current.values.join(", ");
                    current.kind = current.values.length > 1 ? "list" : current.kind;
                }
            }
        }
        // detect list kind for single-item lists that were started as empty key:
        for (var j = 0; j < props.length; j++) {
            if (props[j].values.length === 1 && props[j].value === props[j].values[0] && props[j].kind === "text")
                props[j].kind = "text";
            if (props[j].values.length > 0 && props[j].kind !== "checkbox" && props[j].kind !== "date")
                props[j].kind = props[j].values.length > 1 ? "list" : (props[j].values.length === 1 ? "pill" : props[j].kind);
            if (props[j].values.length === 0 && props[j].value.length > 0 && /^(true|false)$/i.test(props[j].value))
                props[j].kind = "checkbox";
            if (props[j].values.length === 0 && /^\d{4}-\d{2}-\d{2}/.test(props[j].value))
                props[j].kind = "date";
        }
        return props;
    }

    function parseFrontmatter(src) {
        var text = String(src).replace(/\r\n/g, "\n");
        text = text.replace(/%%[\s\S]*?%%/g, "");
        var lines = text.split("\n");
        if (lines.length === 0 || lines[0].trim() !== "---")
            return { properties: [], body: text };
        var end = -1;
        for (var fi = 1; fi < lines.length; fi++) {
            if (lines[fi].trim() === "---") { end = fi; break; }
        }
        if (end <= 0)
            return { properties: [], body: text };
        return {
            properties: parseFrontmatterLines(lines, 1, end - 1),
            body: lines.slice(end + 1).join("\n")
        };
    }

    function renderMarkdown(src) {
        var text = String(src).replace(/\r\n/g, "\n");
        // Strip Obsidian comments.
        text = text.replace(/%%[\s\S]*?%%/g, "");
        var lines = text.split("\n");
        var start = 0;
        var html = "";
        var inCode = false;
        var codeLang = "";
        var codeLines = [];
        var inList = false;
        var listType = "";

        function closeList() {
            if (!inList) return;
            html += listType === "ol" ? "</ol>" : "</ul>";
            inList = false;
            listType = "";
        }

        function openList(type) {
            if (inList && listType === type) return;
            closeList();
            listType = type;
            inList = true;
            html += type === "ol" ? "<ol style=\"margin-top:4px; margin-bottom:4px;\">" : "<ul style=\"margin-top:4px; margin-bottom:4px;\">";
        }

        function flushCode() {
            var rendered = [];
            for (var ci = 0; ci < codeLines.length; ci++) {
                var cl = escapeHtml(codeLines[ci]);
                var lead = cl.match(/^ */);
                if (lead && lead[0].length > 0)
                    cl = "&nbsp;".repeat(lead[0].length) + cl.substring(lead[0].length);
                rendered.push(cl);
            }
            var langLabel = codeLang ? ("<tr><td bgcolor=\"" + theme.surfaceContainerHigh + "\" cellpadding=\"6\">"
                + "<font color=\"" + theme.textMuted + "\" size=\"" + theme.fs(10) + "\" face=\"" + theme.monoFont + "\">"
                + escapeHtml(codeLang) + "</font></td></tr>") : "";
            html += "<table width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" style=\"margin-top:6px; margin-bottom:8px;\">"
                + langLabel
                + "<tr><td bgcolor=\"" + theme.surfaceContainer + "\">"
                + "<table width=\"100%\" cellpadding=\"10\" cellspacing=\"0\"><tr><td>"
                + "<font face=\"" + theme.monoFont + "\" color=\"" + theme.textMain + "\" size=\"" + theme.fs(12) + "\">"
                + rendered.join("<br>") + "</font></td></tr></table>"
                + "</td></tr></table>";
            codeLines = [];
            codeLang = "";
        }

        for (var i = start; i < lines.length; ++i) {
            var line = lines[i];
            var trimmed = line.trim();

            if (/^(```|~~~)/.test(trimmed)) {
                if (inCode) {
                    inCode = false;
                    flushCode();
                } else {
                    closeList();
                    inCode = true;
                    codeLang = trimmed.replace(/^(```|~~~)\s*/, "");
                    codeLines = [];
                }
                continue;
            }
            if (inCode) {
                codeLines.push(line);
                continue;
            }

            // Table
            if (mdIsTableLine(trimmed) && i + 1 < lines.length && mdIsTableSep(lines[i + 1])) {
                closeList();
                var headers = mdTableRow(line);
                i += 2; // skip header + separator
                html += "<table cellpadding=\"5\" cellspacing=\"0\" border=\"1\" style=\"margin-top:6px; margin-bottom:6px;\">";
                html += "<tr>";
                for (var h = 0; h < headers.length; h++)
                    html += "<th align=\"left\"><font color=\"" + theme.textMuted + "\"><b>" + mdInline(headers[h]) + "</b></font></th>";
                html += "</tr>";
                while (i < lines.length && mdIsTableLine(lines[i]) && !mdIsTableSep(lines[i])) {
                    var row = mdTableRow(lines[i]);
                    html += "<tr>";
                    for (var c = 0; c < headers.length; c++) {
                        var cell = c < row.length ? row[c] : "";
                        html += "<td valign=\"top\"><font color=\"" + theme.textMain + "\">" + mdInline(cell) + "</font></td>";
                    }
                    html += "</tr>";
                    i++;
                }
                i--;
                html += "</table>";
                continue;
            }

            if (trimmed.length === 0) {
                closeList();
                html += "<div style=\"margin-top:6px;\"></div>";
                continue;
            }

            var heading = /^(#{1,6})\s+(.*)$/.exec(trimmed);
            if (heading) {
                closeList();
                var level = heading[1].length;
                var headingText = heading[2].replace(/\s+#+\s*$/, "");
                html += "<div style=\"margin-top:" + (level <= 2 ? 10 : 6) + "px; margin-bottom:4px;\">"
                    + "<font color=\"" + theme.primary + "\" size=\"" + mdHeadingSize(level) + "\"><b>"
                    + mdInline(headingText) + "</b></font></div>";
                continue;
            }

            if (/^(-{3,}|\*{3,}|_{3,})$/.test(trimmed)) {
                closeList();
                html += "<table width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" style=\"margin-top:10px; margin-bottom:10px;\">"
                    + "<tr><td bgcolor=\"" + theme.outlineAlpha(theme.separator) + "\" height=\"1\">"
                    + "<font size=\"1\">&nbsp;</font></td></tr></table>";
                continue;
            }

            // Obsidian callout / blockquote
            var quote = /^>\s?(.*)$/.exec(line);
            if (quote) {
                closeList();
                var qtext = quote[1];
                var callout = /^\[!([A-Za-z]+)\]([+-]?)\s*(.*)$/.exec(qtext.trim());
                if (callout) {
                    var kind = callout[1].toLowerCase();
                    var title = callout[3] || (kind.charAt(0).toUpperCase() + kind.slice(1));
                    var cColor = theme.primary;
                    if (kind === "warning" || kind === "caution" || kind === "attention") cColor = theme.warning;
                    if (kind === "danger" || kind === "error" || kind === "bug" || kind === "failure") cColor = theme.danger;
                    if (kind === "success" || kind === "tip" || kind === "done" || kind === "check") cColor = theme.success;
                    if (kind === "note" || kind === "info" || kind === "abstract" || kind === "summary" || kind === "tldr") cColor = theme.primary;
                    if (kind === "example" || kind === "question" || kind === "quote") cColor = theme.secondary;
                    html += "<table width=\"100%\" cellpadding=\"8\" cellspacing=\"0\" style=\"margin-top:6px; margin-bottom:6px;\"><tr>"
                        + "<td width=\"4\" bgcolor=\"" + cColor + "\"></td>"
                        + "<td bgcolor=\"" + theme.surfaceContainer + "\"><font color=\"" + cColor + "\"><b>" + escapeHtml(title) + "</b></font>";
                    // consume following quote lines
                    while (i + 1 < lines.length && /^>\s?/.test(lines[i + 1])) {
                        i++;
                        var nextQ = lines[i].replace(/^>\s?/, "");
                        if (nextQ.trim().length === 0)
                            html += "<div style=\"margin-top:4px;\"></div>";
                        else
                            html += "<div><font color=\"" + theme.textMain + "\">" + mdInline(nextQ) + "</font></div>";
                    }
                    html += "</td></tr></table>";
                    continue;
                }
                var quoteLines = [mdInline(qtext)];
                while (i + 1 < lines.length && /^>\s?/.test(lines[i + 1])) {
                    i++;
                    var nq = lines[i].replace(/^>\s?/, "");
                    if (nq.trim().length === 0)
                        quoteLines.push("");
                    else
                        quoteLines.push(mdInline(nq));
                }
                var quoteBody = "";
                for (var qi = 0; qi < quoteLines.length; qi++) {
                    if (quoteLines[qi].length === 0)
                        quoteBody += "<div style=\"margin-top:4px;\"></div>";
                    else
                        quoteBody += "<div><font color=\"" + theme.textMuted + "\">" + quoteLines[qi] + "</font></div>";
                }
                html += "<table width=\"100%\" cellpadding=\"6\" cellspacing=\"0\" style=\"margin-top:4px; margin-bottom:4px;\"><tr>"
                    + "<td width=\"3\" bgcolor=\"" + theme.outline + "\"></td>"
                    + "<td>" + quoteBody + "</td></tr></table>";
                continue;
            }

            // Task list
            var task = /^(\s*)[-*+]\s+\[([ xX])\]\s+(.*)$/.exec(line);
            if (task) {
                openList("ul");
                var checked = task[2].toLowerCase() === "x";
                var box = checked ? "☑" : "☐";
                var taskText = mdInline(task[3]);
                if (checked)
                    taskText = "<s><font color=\"" + theme.textMuted + "\">" + taskText + "</font></s>";
                html += "<li><font color=\"" + (checked ? theme.success : theme.textMuted) + "\">" + box + "</font> " + taskText + "</li>";
                continue;
            }

            // Unordered list
            var bullet = /^(\s*)[-*+]\s+(.*)$/.exec(line);
            if (bullet) {
                openList("ul");
                var indent = Math.floor(bullet[1].length / 2);
                var pad = indent > 0 ? " style=\"margin-left:" + (indent * 14) + "px;\"" : "";
                html += "<li" + pad + ">" + mdInline(bullet[2]) + "</li>";
                continue;
            }

            // Ordered list
            var ordered = /^(\s*)\d+[.)]\s+(.*)$/.exec(line);
            if (ordered) {
                openList("ol");
                html += "<li>" + mdInline(ordered[2]) + "</li>";
                continue;
            }

            closeList();
            html += "<p style=\"margin-top:2px; margin-bottom:6px;\">" + mdInline(line) + "</p>";
        }

        closeList();
        if (inCode)
            flushCode();
        return html;
    }

    function splitHighlightedLines(html) {
        var parts = String(html).split("\n");
        var openTag = "";
        for (var i = 0; i < parts.length; i++) {
            var line = parts[i];
            if (openTag.length > 0)
                line = openTag + line;
            var tagRe = /<font\b[^>]*>|<\/font>/g;
            var m;
            var stack = [];
            while ((m = tagRe.exec(line)) !== null) {
                if (m[0].charAt(1) === "/")
                    stack.pop();
                else
                    stack.push(m[0]);
            }
            if (stack.length > 0) {
                openTag = stack[stack.length - 1];
                for (var s = 0; s < stack.length; s++)
                    line += "</font>";
            } else {
                openTag = "";
            }
            parts[i] = line;
        }
        return parts;
    }

    function codeToHtml(text, language, showLineNumbers) {
        var source = String(text).replace(/\r\n/g, "\n");
        var maxLines = 800;
        var rawLines = source.split("\n");
        var truncatedByLines = rawLines.length > maxLines;
        if (truncatedByLines)
            source = rawLines.slice(0, maxLines).join("\n");

        var highlighted;
        if (source.length > 65536 || theme.lowPower)
            highlighted = escapeHtml(source);
        else
            highlighted = highlightCode(source, language || "text");
        var lines = splitHighlightedLines(highlighted);

        var gutter = [];
        var code = [];
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i];
            var lead = line.match(/^ */);
            if (lead && lead[0].length > 0)
                line = "&nbsp;".repeat(lead[0].length) + line.substring(lead[0].length);
            if (line.length === 0)
                line = "&nbsp;";
            gutter.push(String(i + 1));
            code.push(line);
        }
        if (truncatedByLines) {
            gutter.push("...");
            code.push("<font color=\"" + theme.textMuted + "\">preview truncated</font>");
        }

        if (!showLineNumbers)
            return "<pre style=\"margin:0; font-family:'" + theme.monoFont + "';\">"
                + code.join("<br>") + "</pre>";

        return "<table cellpadding=\"0\" cellspacing=\"0\">"
            + "<tr>"
            + "<td valign=\"top\" align=\"right\" style=\"padding-right:12px;\">"
            + "<font color=\"" + theme.textMuted + "\" face=\"" + theme.monoFont + "\">" + gutter.join("<br>") + "</font></td>"
            + "<td valign=\"top\">"
            + "<font color=\"" + theme.textMain + "\" face=\"" + theme.monoFont + "\">" + code.join("<br>") + "</font></td>"
            + "</tr></table>";
    }

    function buildPreviewHtml() {
        if (!info || info.kind !== "text") {
            previewProperties = [];
            return "";
        }
        var text = String(info.text || "");
        if (info.language === "markdown") {
            var parsed = parseFrontmatter(text);
            previewProperties = parsed.properties || [];
            return renderMarkdown(parsed.body);
        }
        previewProperties = [];
        if (isCode)
            return codeToHtml(text, info.language, true);
        return escapeHtml(text).replace(/\n/g, "<br>");
    }

    Connections {
        target: core
        function onQuick_look_ready(path, json) {
            if (path === quickLook.sourcePath)
                quickLook.applyPreview(json, path);
        }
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
                    enabled: !quickLook.fixedMode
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
                HoverHandler { cursorShape: quickLook.fixedMode ? Qt.ArrowCursor : Qt.SizeAllCursor }
            }

            LoafSegmented {
                visible: quickLook.isDocument
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredWidth: 96
                Layout.maximumWidth: 96
                Layout.preferredHeight: 32
                implicitHeight: 32
                segmentWidth: 47
                iconOnly: true
                options: [{ value: 1, label: qsTr("Single page"), icon: "file-text" }, { value: 2, label: qsTr("Two pages"), icon: "book-open" }]
                value: quickLook.documentPageMode
                onSelected: function(v) { quickLook.documentPageMode = v; }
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

        ListView {
            id: docList
            visible: quickLook.isDocument
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 12
            boundsBehavior: Flickable.StopAtBounds
            model: quickLook.isDocument ? Math.ceil((quickLook.info.page_count || 0) / quickLook.documentPageMode) : 0
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: Item {
                required property int index
                width: docList.width
                height: docList.height

                property int leftPage: index * quickLook.documentPageMode + 1
                property int rightPage: leftPage + 1

                Rectangle {
                    id: pageCard
                    anchors.centerIn: parent
                    width: quickLook.documentPageMode === 1 ? parent.width : parent.width
                    height: parent.height
                    radius: theme.radiusM
                    color: theme.surfaceContainerHigh
                    border.color: theme.outlineAlpha(theme.separator)
                    border.width: 1
                    clip: true

                    Row {
                        anchors.fill: parent
                        anchors.margins: 0
                        spacing: 0

                        Item {
                            width: quickLook.documentPageMode === 1 ? parent.width : parent.width / 2
                            height: parent.height

                            Image {
                                id: leftImg
                                anchors.fill: parent
                                anchors.margins: 1
                                fillMode: Image.PreserveAspectFit
                                smooth: true
                                asynchronous: true
                                cache: true
                                property int renderWidth: quickLook.documentPageMode === 2 ? 900 : 1200
                                property string renderPath: {
                                    quickLook.docTick;
                                    return quickLook.isDocument ? core.document_page(quickLook.sourcePath, leftPage, renderWidth) : "";
                                }
                                source: renderPath.length > 0 ? ("file://" + renderPath) : ""
                                onStatusChanged: {
                                    if (status === Image.Ready && implicitWidth > 0 && implicitHeight > 0 && !quickLook.docAspectLocked) {
                                        quickLook.docPageAspect = implicitWidth / implicitHeight;
                                        quickLook.docAspectLocked = true;
                                        quickLook.fitDocumentWindow();
                                    }
                                }
                            }

                            Rectangle {
                                anchors.fill: parent
                                visible: leftImg.status !== Image.Ready
                                color: "transparent"

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    LoafIcon { anchors.horizontalCenter: parent.horizontalCenter; name: "file-pdf"; size: 28; color: theme.textMuted; opacity: 0.6 }
                                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: qsTr("Loading page %1").arg(leftPage); color: theme.textMuted; font.pixelSize: theme.fs(12); font.family: theme.fontFamily }
                                }
                            }
                        }

                        Rectangle {
                            visible: quickLook.documentPageMode === 2
                            width: 1
                            height: parent.height
                            color: theme.outlineAlpha(theme.separator)
                        }

                        Item {
                            visible: quickLook.documentPageMode === 2
                            width: quickLook.documentPageMode === 2 ? parent.width / 2 - 1 : 0
                            height: parent.height

                            Image {
                                id: rightImg
                                anchors.fill: parent
                                anchors.margins: 1
                                fillMode: Image.PreserveAspectFit
                                smooth: true
                                asynchronous: true
                                cache: true
                                property int renderWidth: 900
                                property string renderPath: {
                                    quickLook.docTick;
                                    return (quickLook.isDocument && quickLook.documentPageMode === 2 && rightPage <= (quickLook.info.page_count || 0))
                                        ? core.document_page(quickLook.sourcePath, rightPage, renderWidth) : "";
                                }
                                source: renderPath.length > 0 ? ("file://" + renderPath) : ""
                            }

                            Rectangle {
                                anchors.fill: parent
                                visible: rightImg.status !== Image.Ready && rightPage <= (quickLook.info.page_count || 0)
                                color: "transparent"

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    LoafIcon { anchors.horizontalCenter: parent.horizontalCenter; name: "file-pdf"; size: 28; color: theme.textMuted; opacity: 0.6 }
                                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: qsTr("Loading page %1").arg(rightPage); color: theme.textMuted; font.pixelSize: theme.fs(12); font.family: theme.fontFamily }
                                }
                            }
                        }
                    }
                }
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

                    Item {
                        id: mediaSurface
                        anchors.fill: parent
                        layer.enabled: true
                        layer.effect: OpacityMask {
                            maskSource: Rectangle {
                                width: mediaSurface.width
                                height: mediaSurface.height
                                radius: theme.radiusM
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            color: quickLook.isAudio ? theme.surfaceContainerHigh : "#000000"
                        }

                        Item {
                            id: audioDisc
                            visible: quickLook.isAudio
                            anchors.fill: parent
                            scale: mediaPress.pressed ? 0.96 : (mediaPress.containsMouse ? 1.02 : 1.0)
                            Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                            MaterialShape {
                                id: audioShape
                                anchors.centerIn: parent
                                width: Math.min(parent.width, parent.height) * 0.62
                                height: width
                                shape: mediaPress.pressed ? MaterialShape.Cookie9Sided : (mediaPress.containsMouse ? MaterialShape.Sunny : MaterialShape.Cookie12Sided)
                                animationDuration: theme.animate ? 350 : 0
                                color: theme.primaryContainer
                                rotation: 0

                                NumberAnimation on rotation {
                                    id: audioSpin
                                    from: 0
                                    to: 360
                                    duration: 18000
                                    loops: Animation.Infinite
                                    running: quickLook.visible && quickLook.isAudio && theme.animate
                                    paused: running && !quickLook.playingNow
                                }
                            }

                            Item {
                                id: audioCoverFrame
                                anchors.centerIn: audioShape
                                width: audioShape.width * 0.86
                                height: width
                                rotation: audioShape.rotation
                                visible: quickLook.info.thumb_id !== undefined && quickLook.info.thumb_id !== ""
                                layer.enabled: true
                                layer.effect: OpacityMask {
                                    maskSource: MaterialShape {
                                        width: audioCoverFrame.width
                                        height: audioCoverFrame.height
                                        shape: audioShape.shape
                                        animationDuration: theme.animate ? 350 : 0
                                    }
                                }

                                Image {
                                    anchors.fill: parent
                                    source: quickLook.info.thumb_id ? ("image://thumb/" + quickLook.info.thumb_id) : ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    cache: true
                                    smooth: true
                                    mipmap: true
                                    sourceSize.width: 512
                                    sourceSize.height: 512
                                }
                            }

                            LoafIcon {
                                anchors.centerIn: audioShape
                                visible: !audioCoverFrame.visible
                                name: "music-note"
                                size: Math.max(40, audioShape.width * 0.28)
                                color: theme.primary
                            }

                            Column {
                                anchors.top: audioShape.bottom
                                anchors.topMargin: 14
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: Math.min(parent.width - 40, 420)
                                spacing: 4
                                visible: quickLook.isAudio

                                Text {
                                    width: parent.width
                                    visible: text.length > 0
                                    text: quickLook.info.title || ""
                                    color: theme.textMain
                                    font.pixelSize: theme.fs(15)
                                    font.bold: true
                                    font.family: theme.fontFamily
                                    horizontalAlignment: Text.AlignHCenter
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: parent.width
                                    visible: text.length > 0
                                    text: {
                                        var parts = [];
                                        if (quickLook.info.artist && quickLook.info.artist.length > 0) parts.push(quickLook.info.artist);
                                        if (quickLook.info.album && quickLook.info.album.length > 0) parts.push(quickLook.info.album);
                                        return parts.join(" · ");
                                    }
                                    color: theme.textMuted
                                    font.pixelSize: theme.fs(12)
                                    font.family: theme.fontFamily
                                    horizontalAlignment: Text.AlignHCenter
                                    elide: Text.ElideRight
                                }
                            }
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

                    MouseArea {
                        id: mediaPress
                        anchors.fill: parent
                        hoverEnabled: true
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
                            width: quickLook.isAudio ? (seekPreviewText.implicitWidth + 24) : 172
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
                                spacing: quickLook.isAudio ? 0 : 6
                                width: parent.width - 12

                                Item {
                                    visible: !quickLook.isAudio
                                    width: parent.width
                                    height: visible ? Math.round(width / Math.max(0.1, quickLook.mediaAspect)) : 0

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
                        visible: quickLook.isVideo || quickLook.isAudio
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
            visible: quickLook.info.kind === "text"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            readonly property bool codeLike: quickLook.isCode && !quickLook.isMarkdown
            contentWidth: codeLike ? Math.max(width, contentCol.implicitWidth + 24) : width
            contentHeight: Math.max(height, contentCol.implicitHeight + 24)
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            ScrollBar.horizontal: ScrollBar { policy: previewFlick.codeLike ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

            Column {
                id: contentCol
                x: 12
                y: 12
                width: previewFlick.codeLike ? Math.max(previewFlick.width - 24, previewText.implicitWidth) : (previewFlick.width - 24)
                spacing: 10

                Rectangle {
                    id: propertiesCard
                    visible: quickLook.previewProperties.length > 0
                    width: parent.width
                    radius: theme.radiusM
                    color: theme.surfaceContainerLow
                    border.color: theme.outlineAlpha(theme.borderSubtle)
                    border.width: 1
                    implicitHeight: propsCol.implicitHeight + 16

                    Column {
                        id: propsCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 10
                        spacing: 8

                        Text {
                            text: qsTr("Properties")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(10)
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.4
                        }

                        Repeater {
                            model: quickLook.previewProperties

                            RowLayout {
                                width: propsCol.width
                                spacing: 12

                                Text {
                                    Layout.preferredWidth: Math.max(84, propsCol.width * 0.3)
                                    Layout.alignment: Qt.AlignTop
                                    text: modelData.key || ""
                                    color: theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    elide: Text.ElideRight
                                }

                                Loader {
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                    sourceComponent: (modelData.kind === "checkbox") ? checkboxValue
                                        : (modelData.kind === "date") ? dateValue
                                        : (modelData.kind === "list" || modelData.kind === "pill") ? listValue
                                        : textValue

                                    property var prop: modelData

                                    Component {
                                        id: textValue
                                        Text {
                                            width: parent ? parent.width : implicitWidth
                                            text: (prop.value && prop.value.length > 0) ? prop.value : "—"
                                            color: (prop.value && prop.value.length > 0) ? theme.textMain : theme.textMuted
                                            font.pixelSize: theme.fs(12)
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Component {
                                        id: checkboxValue
                                        Row {
                                            spacing: 8
                                            Rectangle {
                                                width: 16
                                                height: 16
                                                radius: Math.min(height / 2, theme.radiusS)
                                                color: String(prop.value).toLowerCase() === "true" ? theme.primary : "transparent"
                                                border.color: String(prop.value).toLowerCase() === "true" ? theme.primary : theme.outline
                                                border.width: 1
                                                LoafIcon {
                                                    anchors.centerIn: parent
                                                    visible: String(prop.value).toLowerCase() === "true"
                                                    name: "check"
                                                    size: 10
                                                    color: theme.primaryFg
                                                }
                                            }
                                            Text {
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: String(prop.value).toLowerCase() === "true" ? qsTr("Yes") : qsTr("No")
                                                color: theme.textMuted
                                                font.pixelSize: theme.fs(11)
                                            }
                                        }
                                    }

                                    Component {
                                        id: dateValue
                                        Rectangle {
                                            implicitWidth: dateRow.implicitWidth + 12
                                            implicitHeight: 22
                                            radius: Math.min(height / 2, theme.radiusM)
                                            color: theme.surfaceContainerHigh
                                            border.color: theme.outlineAlpha(theme.borderSubtle)
                                            border.width: 1

                                            Row {
                                                id: dateRow
                                                anchors.centerIn: parent
                                                spacing: 6
                                                LoafIcon {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    name: "calendar-blank"
                                                    size: 11
                                                    color: theme.textMuted
                                                }
                                                Text {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: prop.value || "—"
                                                    color: theme.textMain
                                                    font.pixelSize: theme.fs(11)
                                                }
                                            }
                                        }
                                    }

                                    Component {
                                        id: listValue
                                        Flow {
                                            width: parent ? parent.width : 0
                                            spacing: 6
                                            Repeater {
                                                model: (prop.values && prop.values.length > 0) ? prop.values : ((prop.value && prop.value.length > 0) ? [prop.value] : [])
                                                Rectangle {
                                                    implicitWidth: pillText.implicitWidth + 12
                                                    implicitHeight: 22
                                                    radius: Math.min(height / 2, theme.radiusM)
                                                    color: theme.surfaceContainerHigh
                                                    border.color: theme.outlineAlpha(theme.borderSubtle)
                                                    border.width: 1
                                                    Text {
                                                        id: pillText
                                                        anchors.centerIn: parent
                                                        text: String(modelData)
                                                        color: theme.textMain
                                                        font.pixelSize: theme.fs(11)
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

                Text {
                    id: previewText
                    width: previewFlick.codeLike ? Math.max(parent.width, implicitWidth) : parent.width
                    visible: quickLook.previewHtml.length > 0
                    text: quickLook.previewHtml
                    textFormat: Text.RichText
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                    font.family: previewFlick.codeLike ? theme.monoFont : theme.fontFamily
                    wrapMode: previewFlick.codeLike ? Text.NoWrap : Text.Wrap
                    lineHeight: quickLook.isMarkdown ? 1.35 : 1.2
                    onLinkActivated: function(link) { quickLook.openLink(link) }

                    HoverHandler {
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        cursorShape: previewText.hoveredLink.length > 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
                    }
                }
            }
        }

        Item {
            visible: quickLook.isFolder
            Layout.fillWidth: true
            Layout.fillHeight: true

            GridView {
                id: folderGrid
                anchors.fill: parent
                anchors.margins: 4
                clip: true
                cellWidth: 112
                cellHeight: 112
                model: quickLook.info.entries || []
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Item {
                    id: folderCard
                    width: folderGrid.cellWidth
                    height: folderGrid.cellHeight

                    readonly property var entry: modelData
                    property bool hovered: folderMouse.containsMouse

                    scale: folderMouse.pressed ? 0.94 : (folderMouse.containsMouse ? 1.03 : 1.0)
                    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 4
                        radius: theme.radiusM
                        color: folderMouse.containsMouse ? theme.hoverOverlay : "transparent"
                        visible: folderMouse.containsMouse

                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }

                    Column {
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 8

                        Item {
                            width: parent.width
                            height: 56

                            Image {
                                id: entryThumb
                                anchors.centerIn: parent
                                width: 48
                                height: 48
                                visible: status === Image.Ready && !entry.is_dir && (entry.image_url || entry.thumb_id)
                                source: {
                                    if (entry.is_dir) return "";
                                    if (entry.image_url) return entry.image_url;
                                    if (entry.thumb_id) return "image://thumb/" + entry.thumb_id;
                                    return "";
                                }
                                sourceSize.width: 96
                                sourceSize.height: 96
                                fillMode: Image.PreserveAspectCrop
                                smooth: true
                                asynchronous: true
                                cache: true
                            }

                            LoafIcon {
                                anchors.centerIn: parent
                                visible: !entryThumb.visible
                                name: entry.icon || (entry.is_dir ? "folder" : "file")
                                size: 40
                                color: entry.is_dir ? theme.primary : theme.textMain
                            }
                        }

                        Text {
                            width: parent.width
                            text: entry.name || ""
                            color: theme.textMain
                            font.pixelSize: theme.fs(11)
                            font.family: theme.fontFamily
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideMiddle
                            maximumLineCount: 2
                            wrapMode: Text.Wrap
                        }
                    }

                    MouseArea {
                        id: folderMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: quickLook.showFor(entry.path, 0)
                    }
                }
            }
        }

        // Dedicated archive browser: a hierarchical, filterable tree of members
        // that opens individual files on demand without extracting everything.
        ColumnLayout {
            visible: quickLook.isArchive
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                    Layout.fillWidth: true
                    text: (quickLook.info.archive_entries || []).length > 0
                        ? qsTr("Archive · %1 · %2 · %3 uncompressed")
                            .arg(theme.plural(quickLook.info.archive_file_count || 0,
                                qsTr("1 file"), qsTr("%1 files")))
                            .arg(theme.plural(quickLook.info.archive_folder_count || 0,
                                qsTr("1 folder"), qsTr("%1 folders")))
                            .arg(quickLook.info.archive_size_str || "0 B")
                        : (quickLook.info.note ? theme.resolveRustMessage(quickLook.info.note) : "")
                    color: quickLook.info.archive_encrypted ? theme.danger : theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                }

                LoafButton {
                    text: qsTr("Browse archive")
                    icon: "folder-open"
                    variant: "tonal"
                    onClicked: quickLook.browseArchive()
                }
            }

            RowLayout {
                id: archiveFilterBar
                visible: (quickLook.info.archive_entries || []).length > 0
                Layout.fillWidth: true
                spacing: 6

                LoafTextField {
                    id: archiveFilterField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Filter archive contents")
                    text: quickLook.archiveFilter
                    onTextChanged: quickLook.rebuildArchiveRows()
                    Keys.onEscapePressed: {
                        if (text.length > 0) {
                            text = "";
                            event.accepted = true;
                        }
                    }
                    Keys.onReturnPressed: {
                        event.accepted = true;
                        if (archiveList.count > 0) {
                            quickLook.archiveSelectedRow = 0;
                            archiveList.forceActiveFocus();
                        }
                    }
                    Keys.onDownPressed: {
                        archiveList.forceActiveFocus();
                        quickLook.archiveSelectedRow = 0;
                        event.accepted = true;
                    }
                }

                LoafButton {
                    icon: "arrows-in-simple"
                    variant: "text"
                    tooltipText: qsTr("Collapse all folders")
                    onClicked: quickLook.setArchiveCollapse(true)
                }

                LoafButton {
                    icon: "arrows-out-simple"
                    variant: "text"
                    tooltipText: qsTr("Expand all folders")
                    onClicked: quickLook.setArchiveCollapse(false)
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: theme.outlineAlpha(theme.separator)
                visible: archiveFilterBar.visible
            }

            ListView {
                id: archiveList
                objectName: "archiveList"
                visible: quickLook.archiveRows.length > 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: quickLook.archiveRows
                boundsBehavior: Flickable.StopAtBounds
                focus: true
                onVisibleChanged: if (visible) forceActiveFocus()
                onCountChanged: if (count > 0 && quickLook.archiveSelectedRow < 0) quickLook.archiveSelectedRow = 0

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                Keys.onUpPressed: {
                    quickLook.archiveSelectedRow = Math.max(0, quickLook.archiveSelectedRow - 1);
                    event.accepted = true;
                }
                Keys.onDownPressed: {
                    quickLook.archiveSelectedRow = Math.min(quickLook.archiveRows.length - 1, quickLook.archiveSelectedRow + 1);
                    event.accepted = true;
                }
                Keys.onLeftPressed: {
                    var r = quickLook.archiveRows[quickLook.archiveSelectedRow];
                    if (r && r.is_dir && r.hasChildren && r.expanded)
                        quickLook.toggleArchiveFolder(r.path);
                    event.accepted = true;
                }
                Keys.onRightPressed: {
                    var r = quickLook.archiveRows[quickLook.archiveSelectedRow];
                    if (r && r.is_dir && r.hasChildren && !r.expanded)
                        quickLook.toggleArchiveFolder(r.path);
                    event.accepted = true;
                }

                delegate: Item {
                    property var entry: modelData
                    property int rowIndex: index
                    width: archiveList.width
                    height: 36

                    readonly property bool selected: rowIndex === quickLook.archiveSelectedRow

                    Rectangle {
                        anchors.fill: parent
                        anchors.leftMargin: 4
                        anchors.rightMargin: 4
                        radius: theme.radiusS
                        color: selected ? theme.secondaryContainer : (rowMouse.containsMouse ? theme.hoverOverlay : "transparent")
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8 + entry.depth * 18
                        anchors.rightMargin: 8
                        spacing: 8

                        Item {
                            Layout.preferredWidth: 14
                            Layout.preferredHeight: 14
                            visible: entry.is_dir && entry.hasChildren

                            LoafIcon {
                                anchors.centerIn: parent
                                name: "caret-right"
                                size: 12
                                color: theme.textMuted
                                rotation: entry.expanded ? 90 : 0
                                Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
                            }
                        }

                        LoafIcon {
                            Layout.preferredWidth: 20
                            Layout.preferredHeight: 20
                            name: entry.is_dir && entry.expanded && entry.hasChildren
                                ? "folder-open" : (entry.icon || "file")
                            size: 20
                            color: entry.is_dir ? theme.primary : theme.textMain
                        }

                        Text {
                            Layout.fillWidth: true
                            text: entry.name || ""
                            color: theme.textMain
                            font.pixelSize: theme.fs(12)
                            elide: Text.ElideMiddle
                        }

                        Text {
                            visible: (entry.modified || "").length >= 10
                            text: (entry.modified || "").substring(0, 10)
                            color: theme.textMuted
                            font.pixelSize: theme.fs(10)
                        }

                        Text {
                            Layout.preferredWidth: 64
                            horizontalAlignment: Text.AlignRight
                            text: entry.size_str || ""
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            archiveList.forceActiveFocus();
                            quickLook.archiveSelectedRow = rowIndex;
                            if (entry.is_dir && entry.hasChildren)
                                quickLook.toggleArchiveFolder(entry.path);
                        }
                        onDoubleClicked: {
                            archiveList.forceActiveFocus();
                            quickLook.archiveSelectedRow = rowIndex;
                            quickLook.openArchiveMember(entry.path, entry.is_dir);
                        }
                    }
                }
            }

            Text {
                visible: (quickLook.info.archive_entries || []).length > 0
                    && quickLook.archiveRows.length === 0
                Layout.fillWidth: true
                text: qsTr("No matching entries")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                horizontalAlignment: Text.AlignHCenter
            }
        }

        ColumnLayout {
            visible: quickLook.info.kind !== "image" && quickLook.info.kind !== "text" && !quickLook.isArchive
                && !quickLook.hasThumb && !quickLook.isPlayableMedia && !quickLook.isFolder && !quickLook.isDocument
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
            text: quickLook.isArchive
                ? qsTr("Preview truncated: showing the first %1 entries")
                    .arg(theme.number((quickLook.info.archive_entries || []).length))
                : qsTr("Preview truncated: showing the first part of the file")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
        }

    }
}
