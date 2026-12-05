import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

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
            NumberAnimation {
                property: "opacity"
                from: 0.0
                to: 1.0
                duration: 240
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                property: "scale"
                from: 0.15
                to: 1.0
                duration: 280
                easing.type: Easing.OutBack
                easing.overshoot: 1.15
            }
        }
    }

    exit: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation {
                property: "opacity"
                from: 1.0
                to: 0.0
                duration: 160
                easing.type: Easing.InCubic
            }
            NumberAnimation {
                property: "scale"
                from: 1.0
                to: 0.20
                duration: 160
                easing.type: Easing.InCubic
            }
        }
    }

    property var info: ({})
    property string sourcePath: ""
    property real moveStartX: 0
    property real moveStartY: 0
    property real resizeStartX: 0
    property real resizeStartY: 0
    property real resizeStartWidth: 0
    property real resizeStartHeight: 0
    // Rendered once per open so scrolling never re-runs the highlighter.
    property string previewHtml: ""

    readonly property bool isCode: info.language !== undefined && info.language !== "" && info.language !== "text"
    readonly property bool isMarkdown: info.language === "markdown"
    readonly property bool isAudio: info.kind === "media" && /\.(mp3|flac|wav|ogg|oga|m4a|aac|opus|wma)$/i.test(String(info.name || ""))

    function mediaIcon() {
        return info.kind === "archive" ? "file-zip" : info.kind === "folder" ? "folder" : (info.kind === "image" ? "image" : (info.kind === "media" ? (isAudio ? "music" : "video") : "file-text"));
    }

    function fallbackIcon() {
        return info.kind === "folder" ? "folder" : (info.kind === "media" ? (isAudio ? "music" : "video") : "file");
    }

    width: Math.min((Window.window ? Window.window.width : 1200) - 160, 900)
    height: Math.min((Window.window ? Window.window.height : 800) - 160, 640)

    component ResizeEdge: Item {
        id: edge
        property bool fromLeft: false
        property bool fromRight: false
        property bool fromTop: false
        property bool fromBottom: false
        readonly property int resizeCursor: (fromLeft || fromRight) && (fromTop || fromBottom) ? (((fromLeft && fromTop) || (fromRight && fromBottom)) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor) : ((fromLeft || fromRight) ? Qt.SizeHorCursor : Qt.SizeVerCursor)

        DragHandler {
            target: null
            acceptedButtons: Qt.LeftButton
            onActiveChanged: {
                if (active) {
                    quickLook.raiseToFront();
                    quickLook.beginResize(edge.fromLeft, edge.fromRight, edge.fromTop, edge.fromBottom, translation.x, translation.y);
                }
            }
            onTranslationChanged: {
                if (active)
                    quickLook.resizeFromEdges(edge.fromLeft, edge.fromRight, edge.fromTop, edge.fromBottom, translation.x, translation.y);
            }
        }
        HoverHandler {
            cursorShape: edge.resizeCursor
        }
    }

    background: Item {
        id: bgRoot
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

        Repeater {
            model: [
                {
                    l: false,
                    r: false,
                    t: true,
                    b: false
                },
                {
                    l: false,
                    r: false,
                    t: false,
                    b: true
                },
                {
                    l: true,
                    r: false,
                    t: false,
                    b: false
                },
                {
                    l: false,
                    r: true,
                    t: false,
                    b: false
                },
                {
                    l: true,
                    r: false,
                    t: true,
                    b: false
                },
                {
                    l: false,
                    r: true,
                    t: true,
                    b: false
                },
                {
                    l: true,
                    r: false,
                    t: false,
                    b: true
                },
                {
                    l: false,
                    r: true,
                    t: false,
                    b: true
                }
            ]
            delegate: ResizeEdge {
                required property var modelData
                fromLeft: modelData.l
                fromRight: modelData.r
                fromTop: modelData.t
                fromBottom: modelData.b
                readonly property bool corner: (fromLeft || fromRight) && (fromTop || fromBottom)
                x: fromRight ? (bgRoot.width - width) : (fromLeft ? 0 : 12)
                y: fromBottom ? (bgRoot.height - height) : (fromTop ? 0 : 12)
                width: corner ? 14 : ((fromLeft || fromRight) ? 12 : Math.max(0, bgRoot.width - 24))
                height: corner ? 14 : ((fromTop || fromBottom) ? 12 : Math.max(0, bgRoot.height - 24))
            }
        }
    }

    function moveTo(px, py) {
        var win = Window.window || window;
        var margin = 10;
        x = Math.max(margin, Math.min(px, win.width - width - margin));
        y = Math.max(margin, Math.min(py, win.height - height - margin));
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
        var win = Window.window || window;
        var maxWidth = Math.max(1, win.width - 20);
        var maxHeight = Math.max(1, win.height - 20);
        var minWidth = Math.min(360, maxWidth);
        var minHeight = Math.min(240, maxHeight);
        var newWidth = Math.max(minWidth, Math.min(maxWidth, resizeStartWidth + (fromLeft ? -dx : (fromRight ? dx : 0))));
        var newHeight = Math.max(minHeight, Math.min(maxHeight, resizeStartHeight + (fromTop ? -dy : (fromBottom ? dy : 0))));
        var newX = resizeStartX + (fromLeft ? resizeStartWidth - newWidth : 0);
        var newY = resizeStartY + (fromTop ? resizeStartHeight - newHeight : 0);

        requestedX = newX;
        requestedY = newY;
        width = newWidth;
        height = newHeight;
        moveTo(newX, newY);
    }

    Connections {
        target: core
        function onQuick_look_ready(path, raw) {
            if (path !== quickLook.sourcePath)
                return;
            try {
                quickLook.info = JSON.parse(raw || "{}");
            } catch (e) {
                quickLook.info = {};
            }
            quickLook.previewHtml = quickLook.buildPreviewHtml();
        }
    }

    function showFor(path, instanceIndex) {
        sourcePath = path;
        info = {
            name: path.substring(path.lastIndexOf("/") + 1),
            path: path,
            kind: "loading",
            note: ""
        };
        previewHtml = "";
        var win = Window.window || window;
        var offset = (instanceIndex % 8) * 28;
        openAt((win.width - width) / 2 + offset, (win.height - height) / 2 + offset);
        core.start_quick_look(path);
    }

    function raiseToFront() {
        window.activateQuickLook(quickLook);
    }

    function buildPreviewHtml() {
        if (!info || (info.kind !== "text" && info.kind !== "archive"))
            return "";
        return LoafFormat.formatQuickLookHtml(String(info.text || ""), String(info.kind || ""), String(info.language || ""), theme.lowPower, {
            primary: String(theme.primary),
            comment: String(theme.outline),
            string: String(theme.syntaxString),
            number: String(theme.syntaxNumber),
            keyword: String(theme.syntaxKeyword),
            codeFg: String(theme.secondaryContainerFg),
            muted: String(theme.textMuted)
        });
    }

    readonly property bool isImageKind: info.kind === "image" || ((info.kind === "thumbnail" || info.kind === "media") && !!info.thumb_id)
    readonly property bool isTextKind: info.kind === "text" || info.kind === "archive"

    ColumnLayout {
        width: quickLook.width - 2 * quickLook.contentPadding
        spacing: 10

        TapHandler {
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressedChanged: if (pressed)
                quickLook.raiseToFront()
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
                    text: (quickLook.info.size_str || "-") + "  ·  " + theme.relativeTime(quickLook.info.modified || 0) + "  ·  " + (quickLook.info.path || "")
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
                HoverHandler {
                    cursorShape: Qt.SizeAllCursor
                }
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

        Loader {
            id: bodyLoader
            Layout.fillWidth: true
            Layout.fillHeight: true
            sourceComponent: quickLook.isTextKind ? textViewComp : (quickLook.isImageKind ? imageViewComp : fallbackViewComp)
        }

        Component {
            id: imageViewComp
            QuickLookImageView {
                info: quickLook.info
            }
        }

        Component {
            id: textViewComp
            QuickLookTextView {
                previewHtml: quickLook.previewHtml
                nowrapCode: quickLook.isCode && !quickLook.isMarkdown
            }
        }

        Component {
            id: fallbackViewComp
            QuickLookFallbackView {
                iconName: quickLook.fallbackIcon()
                noteText: quickLook.info.note || ""
            }
        }

        Text {
            visible: quickLook.info.truncated === true
            text: qsTr("Preview truncated: showing the first part of the file")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
        }
    }
}
