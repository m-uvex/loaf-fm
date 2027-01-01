import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf
import "components"

// Handle where the two panes meet. Drag it to resize them or to move it up and
// down; press it or rest on it to open the tools.
Item {
    id: tools
    property bool open: false
    signal dragStarted()
    signal dragMoved(real dx, real dy)
    // 0 = handle, 1 = open tools. Every part of the shape follows this.
    property real morph: open ? 1 : 0
    Behavior on morph { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
    readonly property real bubbleWidth: transferGroup.implicitWidth + 12
    function blend(from, to) { return from + (to - from) * morph; }
    function blendColor(from, to) {
        const k = Math.max(0, Math.min(1, morph));
        return Qt.rgba(from.r + (to.r - from.r) * k, from.g + (to.g - from.g) * k,
                       from.b + (to.b - from.b) * k, from.a + (to.a - from.a) * k);
    }
    width: Math.max(14, blend(14, bubbleWidth))
    height: Math.max(72, blend(72, transferGroup.implicitHeight + folderGroup.implicitHeight + 27))
    readonly property var secondPane: window.splitView ? pane1Loader.item : null
    readonly property bool fromLeft: window.activePane === pane0
    readonly property bool localFolders: pane0.engine.location_kind === "dir"
        && (!window.splitView || (!!secondPane && secondPane.engine.location_kind === "dir"))
    readonly property bool canTransfer: visible && localFolders && window.gridKeyboardReady
        && window.activePane.selectedCount > 0
    property bool linked: false
    property string leftRoot
    property string rightRoot
    readonly property bool dialogOpen: results.visible
    property string mode
    property string scope
    property bool busy: false
    property string error
    property var rows: []

    function within(path, root) {
        return path === root || path.startsWith(root === "/" ? "/" : root + "/");
    }

    function transfer(action) {
        if (!canTransfer || (action === "move" && window.engine.read_only)) return;
        const destination = (fromLeft ? secondPane : pane0).engine;
        const dest = destination.current_path;
        const target = nativeBridge.canonicalPath(dest);
        const paths = window.activePane.selectedPaths();
        if (destination.read_only || !target || !nativeBridge.isWritable(dest)) {
            window.toast("error", qsTr("The other folder is not writable."));
            return;
        }
        if (target === nativeBridge.canonicalPath(window.engine.current_path)
            || paths.some(p => nativeBridge.isDirectory(p) && within(target, nativeBridge.canonicalPath(p)))) {
            window.toast("info", qsTr("Choose a different destination folder."));
            return;
        }
        window.transfer(paths, dest, action, false);
    }

    function toggleLink() {
        leftRoot = window.normalizeTabPath(pane0.engine.current_path);
        rightRoot = window.normalizeTabPath(secondPane.engine.current_path);
        linked = !linked;
    }

    function follow(pane, root, other, base) {
        if (!linked || !other) return;
        const path = window.normalizeTabPath(pane.engine.current_path);
        const suffix = path.slice(root.length).replace(/^\//, "");
        const target = suffix ? (base === "/" ? "/" : base + "/") + suffix : base;
        if (within(path, root) && localFolders && nativeBridge.isDirectory(target)
            && within(nativeBridge.canonicalPath(path), nativeBridge.canonicalPath(root))
            && within(nativeBridge.canonicalPath(target), nativeBridge.canonicalPath(base))) {
            if (target === window.normalizeTabPath(other.engine.current_path) || other.engine.set_path(target)) return;
        }
        linked = false;
        window.toast("info", qsTr("Folders unlinked. No matching folder under the linked roots."));
    }
    onVisibleChanged: if (!visible) { linked = false; open = false; }
    onLocalFoldersChanged: if (!localFolders) linked = false
    Connections {
        target: pane0.engine
        enabled: tools.linked
        function onCurrent_pathChanged() { tools.follow(pane0, tools.leftRoot, tools.secondPane, tools.rightRoot); }
    }
    Connections {
        target: tools.secondPane ? tools.secondPane.engine : null
        enabled: tools.linked
        function onCurrent_pathChanged() { tools.follow(tools.secondPane, tools.rightRoot, pane0, tools.leftRoot); }
    }

    function compareFiles() {
        const a = pane0.selectedPaths();
        const b = secondPane ? secondPane.selectedPaths() : [];
        const selected = window.activePane.selectedPaths();
        if (selected.length === 2) {
            scan("diff", selected[0], selected[1]);
        } else if (a.length === 1 && b.length === 1) {
            scan("diff", a[0], b[0]);
        } else if (secondPane && selected.length === 1) {
            const name = selected[0].slice(selected[0].lastIndexOf("/"));
            scan("diff", pane0.engine.current_path.replace(/\/$/, "") + name,
                 secondPane.engine.current_path.replace(/\/$/, "") + name);
        } else {
            window.toast("info", qsTr("Select two files, or one in each pane."));
        }
    }

    function scan(kind, first, second) {
        if (!localFolders) return;
        const a = first || pane0.engine.current_path;
        const b = second || (secondPane ? secondPane.engine.current_path : "");
        mode = kind;
        scope = a + (b ? "   ·   " + b : "");
        busy = true;
        rows = [];
        error = "";
        results.open();
        core.start_pane_tools(kind, a, b);
    }
    Connections {
        target: core
        function onPane_tools_ready(json, error) {
            tools.busy = false;
            tools.error = error;
            tools.rows = JSON.parse(json);
        }
    }

    function reveal(path, pane) {
        results.close();
        linked = false;
        window.setActivePane(pane);
        const folder = path.slice(0, path.lastIndexOf("/")) || "/";
        if (pane.engine.current_path !== folder) pane.engine.set_path(folder);
        pane.pendingSelect = [path];
    }

    HoverHandler {
        cursorShape: tools.open ? Qt.ArrowCursor : Qt.SizeAllCursor
        onHoveredChanged: {
            if (hovered) {
                closeDelay.stop();
                if (!tools.open && !drag.active) openDelay.restart();
            } else {
                openDelay.stop();
                closeDelay.restart();
            }
        }
    }
    Timer { id: openDelay; interval: 500; onTriggered: tools.open = true }
    Timer { id: closeDelay; interval: 300; onTriggered: tools.open = false }
    TapHandler {
        enabled: !tools.open
        onTapped: {
            openDelay.stop();
            tools.open = true;
        }
    }
    DragHandler {
        id: drag
        target: null
        onActiveChanged: {
            if (!active) return;
            openDelay.stop();
            tools.open = false;
            tools.dragStarted();
        }
        onCentroidChanged: if (active) tools.dragMoved(centroid.scenePosition.x - centroid.scenePressPosition.x,
                                                       centroid.scenePosition.y - centroid.scenePressPosition.y)
    }

    // The handle is these two pieces joined; opening stretches them apart.
    component Bubble: Item {
        id: bubble
        property real openHeight
        property bool outerOnTop: true
        property real outer: Math.max(0, tools.blend(2.5, theme.radiusXl))
        property real inner: Math.max(0, tools.blend(0, theme.scaledRadius(5)))
        x: (tools.width - width) / 2
        width: Math.max(5, tools.blend(5, tools.bubbleWidth))
        height: Math.max(22, tools.blend(22, openHeight))
        readonly property color fillColor: tools.blendColor(tools.linked || drag.active ? theme.primary : theme.outlineVariant, theme.surfaceContainerHigh)
        readonly property real outlineWidth: tools.morph > 0.05 ? 1 : 0
        readonly property color outlineColor: theme.outlineAlpha(theme.outlineVariant)
        clip: true

        // Clip two full-size rectangles to keep independent corner radii on Qt 6.4.
        Item {
            id: topHalf
            width: bubble.width
            height: Math.ceil(bubble.height / 2)
            clip: true
            Rectangle {
                width: bubble.width
                height: bubble.height
                radius: bubble.outerOnTop ? bubble.outer : bubble.inner
                color: bubble.fillColor
                border.width: bubble.outlineWidth
                border.color: bubble.outlineColor
            }
        }
        Item {
            y: topHalf.height
            width: bubble.width
            height: Math.max(0, bubble.height - y)
            clip: true
            Rectangle {
                y: -topHalf.height
                width: bubble.width
                height: bubble.height
                radius: bubble.outerOnTop ? bubble.inner : bubble.outer
                color: bubble.fillColor
                border.width: bubble.outlineWidth
                border.color: bubble.outlineColor
            }
        }
    }

    // Swallows clicks so they do not reach the pane under the open rail.
    MouseArea { anchors.fill: parent; enabled: tools.open; acceptedButtons: Qt.AllButtons }

    readonly property real splitGap: Math.max(0, 3 * morph)
    readonly property real shapeTop: (height - topBubble.height - splitGap - bottomBubble.height) / 2
    readonly property real iconOpacity: Math.max(0, Math.min(1, (morph - 0.4) / 0.6))

    Bubble {
        id: topBubble
        y: tools.shapeTop
        openHeight: transferGroup.implicitHeight + 12

        ColumnLayout {
            id: transferGroup
            anchors.centerIn: parent
            spacing: 4
            opacity: tools.iconOpacity
            enabled: tools.open

            LoafButton {
                icon: tools.fromLeft ? "arrow-right" : "arrow-left"
                accessibleName: qsTr("Copy to the other pane (F5)")
                tooltipText: accessibleName
                enabled: tools.canTransfer
                variant: "tonal"
                onClicked: tools.transfer("copy")
            }
            LoafButton {
                icon: "arrows-left-right"
                accessibleName: qsTr("Move to the other pane (F6)")
                tooltipText: accessibleName
                enabled: tools.canTransfer && !window.engine.read_only
                onClicked: tools.transfer("move")
            }
        }
    }

    Bubble {
        id: bottomBubble
        y: tools.shapeTop + topBubble.height + tools.splitGap
        openHeight: folderGroup.implicitHeight + 12
        outerOnTop: false

        ColumnLayout {
            id: folderGroup
            anchors.centerIn: parent
            spacing: 4
            opacity: tools.iconOpacity
            enabled: tools.open

            LoafButton {
                icon: "link"
                accessibleName: tools.linked ? qsTr("Unlink folders") : qsTr("Navigate matching subfolders together")
                tooltipText: accessibleName
                checked: tools.linked
                variant: checked ? "filled" : "text"
                enabled: tools.localFolders
                onClicked: tools.toggleLink()
            }
            LoafButton {
                icon: "columns"
                accessibleName: qsTr("Compare folders by name, type, size and modification time")
                tooltipText: accessibleName
                enabled: tools.localFolders
                onClicked: tools.scan("compare")
            }
            LoafButton {
                icon: "files"
                accessibleName: qsTr("Find duplicates in both folders and subfolders")
                tooltipText: accessibleName
                enabled: tools.localFolders
                onClicked: tools.scan("duplicates")
            }
            LoafButton {
                icon: "git-diff"
                accessibleName: qsTr("Compare selected text files")
                tooltipText: accessibleName
                enabled: tools.localFolders
                onClicked: tools.compareFiles()
            }
        }
    }

    LoafDialog {
        id: results
        parent: Overlay.overlay
        dialogWidth: 860
        title: tools.mode === "compare" ? qsTr("Compare folders")
             : tools.mode === "duplicates" ? qsTr("Duplicate files") : qsTr("Compare files")
        onAboutToHide: core.cancel_pane_tools()
        onClosed: tools.rows = []
        titleButton: LoafButton {
            icon: "x"
            accessibleName: qsTr("Close")
            onClicked: results.close()
        }
        Text {
            Layout.fillWidth: true
            text: tools.scope
            textFormat: Text.PlainText
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(13)
            color: theme.textMuted
            elide: Text.ElideMiddle
        }
        Text {
            Layout.fillWidth: true
            text: tools.busy ? qsTr("Scanning…") : tools.error || (tools.rows.length
                  ? (tools.mode === "compare" ? tools.rows.length === 1 ? qsTr("1 difference at this level") : qsTr("%n differences at this level", "", tools.rows.length)
                    : tools.rows.length === 1 ? qsTr("1 duplicate copy") : qsTr("%n duplicate copies", "", tools.rows.length))
                  : tools.mode === "diff" ? qsTr("These files are identical.")
                  : tools.mode === "duplicates" ? qsTr("No duplicates found.")
                  : qsTr("Names, types, sizes and modification times match at this level."))
            visible: tools.mode !== "diff" || !tools.rows.length
            color: tools.error ? theme.danger : theme.textMain
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(14)
        }
        ListView {
            id: matches
            visible: count > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(results.maximumHeight - 180, contentHeight)
            clip: true
            model: tools.rows
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}
            delegate: Rectangle {
                id: entry
                required property var modelData
                required property int index
                readonly property string kind: modelData[0]
                readonly property bool diff: tools.mode === "diff"
                readonly property bool pair: kind === "duplicate"
                readonly property color accent: kind === "remove" ? theme.danger
                    : kind === "add" ? theme.syntaxString
                    : kind === "context" ? theme.textMain : theme.primary
                width: ListView.view.width
                implicitHeight: diff ? line.implicitHeight + 4 : pair ? 78 : 56
                color: diff && kind !== "context" ? Qt.alpha(accent, 0.09)
                    : index % 2 ? "transparent" : theme.surfaceContainerLow
                radius: diff ? 0 : theme.radiusM
                Text {
                    id: line
                    visible: parent.diff
                    anchors.verticalCenter: parent.verticalCenter
                    x: 8
                    width: parent.width - 22
                    text: parent.diff ? (parent.kind === "add" ? "+ " : parent.kind === "remove" ? "- " : "  ") + parent.modelData[3] : ""
                    color: parent.accent
                    textFormat: Text.PlainText
                    font.family: theme.monoFont
                    font.pixelSize: theme.fs(13)
                    wrapMode: Text.WrapAnywhere
                }
                Loader {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 14
                    active: !entry.diff
                    sourceComponent: RowLayout {
                        spacing: 8
                        Text {
                            Layout.preferredWidth: theme.fs(110)
                            color: theme.primary
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(13)
                            font.weight: Font.DemiBold
                            text: ({"left-only": qsTr("Left only"), "right-only": qsTr("Right only"),
                                    "newer-left": qsTr("Left newer"), "newer-right": qsTr("Right newer"),
                                    "different": qsTr("Different"), "duplicate": entry.modelData[3]})[entry.modelData[0]] || ""
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1
                            Repeater {
                                model: 2
                                delegate: Text {
                                    required property int index
                                    Layout.fillWidth: true
                                    text: entry.modelData[0] === "duplicate" ? entry.modelData[index + 1]
                                        : index ? entry.modelData[3] : (entry.modelData[1] || entry.modelData[2]).split("/").pop()
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    color: index && entry.modelData[0] !== "duplicate" ? theme.textMuted : theme.textMain
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fs(13)
                                }
                            }
                        }
                        LoafButton {
                            visible: !!entry.modelData[1] && !!entry.modelData[2] && entry.modelData[0] !== "duplicate"
                            icon: "git-diff"
                            accessibleName: qsTr("Compare file contents")
                            tooltipText: accessibleName
                            onClicked: tools.scan("diff", entry.modelData[1], entry.modelData[2])
                        }
                        GridLayout {
                            columns: entry.pair ? 1 : 2
                            rowSpacing: 0
                            columnSpacing: 0
                            LoafButton {
                                visible: !!entry.modelData[1]
                                icon: "arrow-left"
                                accessibleName: qsTr("Reveal first file")
                                tooltipText: accessibleName
                                onClicked: tools.reveal(entry.modelData[1], pane0)
                            }
                            LoafButton {
                                visible: !!entry.modelData[2]
                                icon: "arrow-right"
                                accessibleName: qsTr("Reveal second file")
                                tooltipText: accessibleName
                                onClicked: tools.reveal(entry.modelData[2], tools.secondPane || pane0)
                            }
                        }
                    }
                }
            }
        }
    }
}
