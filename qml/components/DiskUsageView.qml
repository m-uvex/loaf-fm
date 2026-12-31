import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Reusable disk usage analyzer card hosted inside Properties > Storage.
Rectangle {
    id: root

    property string targetPath: ""
    property bool supported: false
    property int activeScanId: 0
    property bool scanning: false
    property bool cancelled: false
    property var progressInfo: null
    property var focusData: null
    property int hoveredSegmentIdx: -1

    readonly property bool hasResult: !!(focusData && focusData.valid)
    readonly property bool isFailed: hasResult && focusData.status === "failed"
    readonly property bool isPartial: hasResult && focusData.status === "partial"
    readonly property var rings: (hasResult && focusData.rings) ? focusData.rings : []
    readonly property var entries: (hasResult && focusData.entries) ? focusData.entries : []
    readonly property var breadcrumbs: (hasResult && focusData.breadcrumbs) ? focusData.breadcrumbs : []
    readonly property bool wideLayout: width >= 480

    Layout.fillWidth: true
    implicitHeight: contentCol.implicitHeight + 28
    radius: theme.radiusXl
    color: theme.surfaceContainer
    border.width: 1
    border.color: theme.outlineAlpha(theme.borderSubtle)

    function startScan(path) {
        var target = path && path.length > 0 ? path : targetPath;
        if (!target || target.length === 0)
            return;
        scanning = true;
        cancelled = false;
        progressInfo = null;
        focusData = null;
        hoveredSegmentIdx = -1;
        activeScanId = core.start_disk_usage(target);
        chartCanvas.requestPaint();
    }

    function cancelIfRunning() {
        if (!scanning)
            return;
        scanning = false;
        cancelled = true;
        activeScanId = 0;
        core.cancel_disk_usage();
    }

    function reset() {
        if (scanning || activeScanId > 0)
            core.cancel_disk_usage();
        activeScanId = 0;
        scanning = false;
        cancelled = false;
        progressInfo = null;
        focusData = null;
        hoveredSegmentIdx = -1;
        chartCanvas.requestPaint();
    }

    function focusNode(nodeId) {
        if (activeScanId <= 0 || nodeId < 0)
            return;
        var raw = core.focus_disk_usage(activeScanId, nodeId);
        try {
            var parsed = JSON.parse(raw || "{}");
            if (parsed && parsed.valid) {
                focusData = parsed;
                hoveredSegmentIdx = -1;
                entriesList.currentIndex = (parsed.entries && parsed.entries.length > 0) ? 0 : -1;
                chartCanvas.requestPaint();
                if (theme.animate)
                    chartEnter.restart();
            }
        } catch (e) {}
    }

    function goBack() {
        if (breadcrumbs.length > 1)
            focusNode(breadcrumbs[breadcrumbs.length - 2].node_id);
    }

    function segmentColor(slot, depth, highlight) {
        if (slot < 0 || slot > 1000)
            return highlight > 0 ? theme.outlineVariant : theme.surfaceContainerHighest;
        var baseColors = [
            theme.primary,
            theme.secondaryContainerFg,
            theme.danger,
            Qt.hsla((theme.primary.hslHue + 0.18) % 1.0, 0.58, theme.isDark ? 0.62 : 0.45, 1.0),
            Qt.hsla((theme.primary.hslHue + 0.36) % 1.0, 0.54, theme.isDark ? 0.60 : 0.44, 1.0),
            Qt.hsla((theme.primary.hslHue + 0.54) % 1.0, 0.55, theme.isDark ? 0.62 : 0.46, 1.0),
            Qt.hsla((theme.primary.hslHue + 0.72) % 1.0, 0.52, theme.isDark ? 0.60 : 0.45, 1.0),
            Qt.hsla((theme.primary.hslHue + 0.86) % 1.0, 0.56, theme.isDark ? 0.62 : 0.46, 1.0)
        ];
        var c = baseColors[slot % baseColors.length];
        if (depth === 1)
            c = theme.isDark ? Qt.darker(c, 1.16) : Qt.lighter(c, 1.15);
        else if (depth >= 2)
            c = theme.isDark ? Qt.darker(c, 1.30) : Qt.lighter(c, 1.28);
        return highlight > 0 ? Qt.lighter(c, 1 + 0.18 * highlight) : c;
    }

    Component.onDestruction: cancelIfRunning()
    onHoveredSegmentIdxChanged: chartCanvas.updateHighlight()

    Connections {
        target: core
        function onDisk_usage_progress(scanId, infoJson) {
            if (!root.scanning || scanId !== root.activeScanId)
                return;
            try {
                root.progressInfo = JSON.parse(infoJson || "{}");
            } catch (e) {}
        }
        function onDisk_usage_ready(scanId, focusJson) {
            if (scanId !== root.activeScanId)
                return;
            root.scanning = false;
            root.cancelled = false;
            try {
                root.focusData = JSON.parse(focusJson || "{}");
            } catch (e) {
                root.focusData = null;
            }
            root.hoveredSegmentIdx = -1;
            entriesList.currentIndex = (root.entries && root.entries.length > 0) ? 0 : -1;
            chartCanvas.requestPaint();
            if (theme.animate && !root.isFailed)
                chartEnter.restart();
        }
    }

    // Match the folder view’s entrance fade without moving click targets.
    NumberAnimation {
        id: chartEnter
        target: chartCanvas
        property: "opacity"
        from: 0.25
        to: 1.0
        duration: 170
        easing.type: Easing.OutCubic
    }

    Connections {
        target: theme
        function onAnimateChanged() {
            if (!theme.animate) {
                chartEnter.stop();
                chartCanvas.opacity = 1;
            }
            chartCanvas.updateHighlight();
        }
    }

    ColumnLayout {
        id: contentCol
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Disk Usage")
                    color: theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.bold: true
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Allocated disk blocks on this filesystem (hard links counted once; differs from logical size and volume capacity).")
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    wrapMode: Text.WordWrap
                }
            }

            LoafButton {
                objectName: "diskUsageAnalyzeBtn"
                visible: !root.scanning && !root.hasResult
                enabled: root.supported
                text: qsTr("Analyze Disk Usage")
                icon: "chart-donut"
                variant: "filled"
                onClicked: root.startScan(root.targetPath)
            }

            LoafButton {
                objectName: "diskUsageCancelBtn"
                visible: root.scanning
                text: qsTr("Cancel")
                icon: "x"
                variant: "tonal"
                onClicked: root.cancelIfRunning()
            }

            LoafButton {
                objectName: "diskUsageRescanBtn"
                visible: !root.scanning && root.hasResult
                enabled: root.supported
                text: qsTr("Rescan")
                icon: "arrow-clockwise"
                variant: "tonal"
                onClicked: root.startScan(root.targetPath)
            }
        }

        // Indeterminate progress indicator while worker traverses the folder.
        ColumnLayout {
            visible: root.scanning
            Layout.fillWidth: true
            spacing: 6

            Rectangle {
                id: progressTrack
                Layout.fillWidth: true
                implicitHeight: 6
                radius: 3
                color: theme.track
                clip: true

                Rectangle {
                    id: progressPulse
                    width: Math.max(48, progressTrack.width * 0.32)
                    height: parent.height
                    radius: 3
                    color: theme.primary
                    x: 0

                    SequentialAnimation on x {
                        running: root.scanning && theme.animate && progressTrack.width > 0
                        loops: Animation.Infinite
                        NumberAnimation {
                            from: -progressPulse.width
                            to: progressTrack.width
                            duration: 1100
                            easing.type: Easing.InOutQuad
                        }
                    }
                }
            }

            Text {
                objectName: "diskUsageStatusText"
                Layout.fillWidth: true
                text: root.progressInfo
                    ? qsTr("Scanning… %1 items · %2 allocated").arg(root.progressInfo.items || 0).arg(root.progressInfo.allocated_str || "0 B")
                    : qsTr("Scanning folder…")
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
                elide: Text.ElideMiddle
            }
        }

        // Status banner for cancelled, partial, or failed scans.
        Rectangle {
            visible: !root.scanning && (root.cancelled || root.isPartial || root.isFailed)
            Layout.fillWidth: true
            implicitHeight: statusRow.implicitHeight + 12
            radius: theme.radiusS
            color: root.isFailed ? theme.dangerContainer : theme.surfaceContainerHighest

            RowLayout {
                id: statusRow
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                LoafIcon {
                    name: root.isFailed ? "warning-circle" : "warning"
                    size: 16
                    color: root.isFailed ? theme.danger : theme.textMain
                }
                Text {
                    objectName: "diskUsageBannerText"
                    Layout.fillWidth: true
                    text: root.cancelled
                        ? qsTr("Disk usage scan cancelled.")
                        : (root.focusData ? (root.focusData.error_message || qsTr("Scan finished with warnings.")) : "")
                    color: root.isFailed ? theme.danger : theme.textMain
                    font.pixelSize: theme.fs(11)
                    wrapMode: Text.WordWrap
                }
            }
        }

        // Metric comparison strip (explicit allocated vs logical vs filesystem capacity).
        Text {
            objectName: "diskUsageMetricsText"
            visible: root.hasResult && !root.isFailed
            Layout.fillWidth: true
            text: root.hasResult
                ? qsTr("Allocated: %1  ·  Logical: %2  ·  Items: %3 files, %4 folders")
                    .arg(root.focusData.allocated_str || "0 B")
                    .arg(root.focusData.logical_str || "0 B")
                    .arg(root.focusData.file_count || 0)
                    .arg(root.focusData.dir_count || 0)
                : ""
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            wrapMode: Text.WordWrap
        }

        // Breadcrumb bar to navigate ancestors using the cached scan.
        RowLayout {
            visible: root.hasResult && !root.isFailed && root.breadcrumbs.length > 0
            Layout.fillWidth: true
            spacing: 4

            LoafButton {
                objectName: "diskUsageBackBtn"
                visible: root.breadcrumbs.length > 1
                icon: "arrow-left"
                text: qsTr("Back")
                variant: "outlined"
                onClicked: root.goBack()
            }

            Flow {
                id: crumbFlow
                Layout.fillWidth: true
                spacing: 4
                clip: true

                Repeater {
                    model: root.breadcrumbs
                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property bool isCurrent: index === root.breadcrumbs.length - 1
                        objectName: "diskUsageCrumb_" + index
                        implicitWidth: Math.max(0, Math.min(crumbFlow.width, crumbLabel.implicitWidth + 14))
                        implicitHeight: 24
                        radius: 12
                        clip: true
                        color: isCurrent ? theme.primaryContainer : (crumbMouse.containsMouse ? theme.hoverOverlay : theme.surfaceContainerHighest)

                        Text {
                            id: crumbLabel
                            anchors.centerIn: parent
                            width: Math.max(0, parent.width - 14)
                            horizontalAlignment: Text.AlignHCenter
                            text: modelData.name || "/"
                            color: parent.isCurrent ? theme.primaryContainerFg : theme.textMain
                            font.pixelSize: theme.fs(11)
                            font.bold: parent.isCurrent
                            elide: Text.ElideMiddle
                            maximumLineCount: 1
                        }

                        MouseArea {
                            id: crumbMouse
                            anchors.fill: parent
                            enabled: !parent.isCurrent
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: root.focusNode(modelData.node_id)
                        }
                    }
                }
            }
        }

        // Radial sunburst chart + keyboard-accessible sorted entry list.
        GridLayout {
            visible: root.hasResult && !root.isFailed
            Layout.fillWidth: true
            columns: root.wideLayout ? 2 : 1
            columnSpacing: 12
            rowSpacing: 10

            ColumnLayout {
                Layout.preferredWidth: root.wideLayout ? Math.min(310, (root.width - 28) * 0.43) : -1
                Layout.fillWidth: !root.wideLayout
                Layout.alignment: Qt.AlignTop
                spacing: 4

                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: Math.max(1, Math.min(300, (root.width - 28) * (root.wideLayout ? 0.43 : 1)))
                    Layout.preferredHeight: width

                    Canvas {
                        id: chartCanvas
                        objectName: "diskUsageChart"
                        anchors.fill: parent
                        renderStrategy: Canvas.Cooperative

                        readonly property real cx: width / 2
                        readonly property real cy: height / 2
                        readonly property real maxR: Math.max(24, Math.min(width, height) / 2 - 4)
                        readonly property real centerR: maxR * 0.41
                        readonly property real ringSpan: (maxR - centerR) / 3
                        readonly property var segments: root.rings
                        property int highlightedIndex: -1
                        property real highlight: 0

                        onSegmentsChanged: requestPaint()
                        onWidthChanged: requestPaint()
                        onHeightChanged: requestPaint()
                        onHighlightChanged: requestPaint()

                        function updateHighlight() {
                            var hovered = root.hoveredSegmentIdx;
                            highlightMotion.stop();
                            if (!theme.animate) {
                                highlightedIndex = hovered;
                                highlight = hovered >= 0 ? 1 : 0;
                            } else {
                                if (hovered >= 0 && hovered !== highlightedIndex) {
                                    highlightedIndex = hovered;
                                    highlight = 0;
                                }
                                highlightMotion.to = hovered < 0 ? 0 : (ringMouse.pressed ? 1.6 : 1);
                                highlightMotion.start();
                            }
                            requestPaint();
                        }

                        NumberAnimation {
                            id: highlightMotion
                            target: chartCanvas
                            property: "highlight"
                            duration: theme.durationFast
                            easing.type: Easing.OutCubic
                        }

                        function segmentIndexAt(mx, my) {
                            var dx = mx - cx;
                            var dy = my - cy;
                            var r = Math.hypot(dx, dy);
                            if (r <= centerR)
                                return -2;
                            if (r > maxR)
                                return -1;
                            var depth = Math.floor((r - centerR) / ringSpan);
                            var ang = (Math.atan2(dy, dx) + Math.PI / 2 + Math.PI * 2) % (Math.PI * 2);
                            var frac = ang / (Math.PI * 2);
                            for (var i = 0; i < segments.length; i++) {
                                var seg = segments[i];
                                if (seg.depth === depth && frac >= seg.start_frac && frac <= seg.end_frac)
                                    return i;
                            }
                            return -1;
                        }

                        onPaint: {
                            var ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);

                            // Subtle track circle so 0-byte folders still show a crisp chart frame.
                            ctx.beginPath();
                            ctx.arc(cx, cy, maxR - 1, 0, Math.PI * 2);
                            ctx.fillStyle = theme.surfaceContainerLow;
                            ctx.fill();

                            var segs = segments || [];
                            for (var i = 0; i < segs.length; i++) {
                                var seg = segs[i];
                                var emphasis = i === highlightedIndex ? highlight : 0;
                                var spread = theme.animate ? emphasis * 0.8 : 0;
                                var r0 = centerR + seg.depth * ringSpan + 1.5 - spread;
                                var r1 = centerR + (seg.depth + 1) * ringSpan - 1.5 + spread;
                                if (r1 <= r0)
                                    continue;
                                var a0 = -Math.PI / 2 + seg.start_frac * Math.PI * 2;
                                var a1 = -Math.PI / 2 + seg.end_frac * Math.PI * 2;
                                if (a1 <= a0)
                                    continue;

                                ctx.beginPath();
                                ctx.arc(cx, cy, r1, a0, a1, false);
                                ctx.arc(cx, cy, r0, a1, a0, true);
                                ctx.closePath();
                                ctx.fillStyle = root.segmentColor(seg.color_slot, seg.depth, emphasis);
                                ctx.fill();
                                ctx.lineWidth = 1.25;
                                ctx.strokeStyle = theme.surfaceContainer;
                                ctx.stroke();
                            }

                            // Center hub
                            ctx.beginPath();
                            ctx.arc(cx, cy, Math.max(4, centerR - 2), 0, Math.PI * 2);
                            ctx.fillStyle = theme.surfaceContainerHigh;
                            ctx.fill();
                            ctx.lineWidth = 1;
                            ctx.strokeStyle = theme.outlineAlpha(theme.borderSubtle);
                            ctx.stroke();
                        }

                        Column {
                            anchors.centerIn: parent
                            width: chartCanvas.centerR * 1.65
                            spacing: 1
                            Text {
                                objectName: "diskUsageCenterSize"
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                text: root.hasResult ? (root.focusData.allocated_str || "0 B") : ""
                                color: theme.textMain
                                font.pixelSize: theme.fs(12)
                                font.bold: true
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: theme.fs(9)
                            }
                            Text {
                                id: centerName
                                objectName: "diskUsageCenterName"
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                text: root.hasResult ? (root.focusData.focus_name || "") : ""
                                color: theme.textMuted
                                font.pixelSize: theme.fs(10)
                                wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                visible: contentHeight <= chartCanvas.centerR * 0.65
                            }
                        }

                        MouseArea {
                            id: ringMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            onPressedChanged: chartCanvas.updateHighlight()
                            cursorShape: {
                                if (root.hoveredSegmentIdx === -2 && root.breadcrumbs.length > 1)
                                    return Qt.PointingHandCursor;
                                if (root.hoveredSegmentIdx >= 0 && root.rings[root.hoveredSegmentIdx] && root.rings[root.hoveredSegmentIdx].is_dir)
                                    return Qt.PointingHandCursor;
                                return Qt.ArrowCursor;
                            }
                            onPositionChanged: function(mouse) {
                                root.hoveredSegmentIdx = chartCanvas.segmentIndexAt(mouse.x, mouse.y);
                            }
                            onExited: root.hoveredSegmentIdx = -1
                            onClicked: function(mouse) {
                                var hit = chartCanvas.segmentIndexAt(mouse.x, mouse.y);
                                if (hit === -2) {
                                    root.goBack();
                                } else if (hit >= 0) {
                                    var seg = root.rings[hit];
                                    if (seg && seg.is_dir && seg.node_id >= 0)
                                        root.focusNode(seg.node_id);
                                }
                            }
                        }
                    }
                }

                Text {
                    objectName: "diskUsageFullCenterName"
                    Layout.fillWidth: true
                    visible: !centerName.visible && centerName.text.length > 0
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    text: centerName.text
                    color: theme.textMuted
                    font.pixelSize: theme.fs(10)
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: {
                        if (root.hoveredSegmentIdx >= 0 && root.rings[root.hoveredSegmentIdx]) {
                            var s = root.rings[root.hoveredSegmentIdx];
                            return s.name + " · " + s.allocated_str + " (" + s.share_percent.toFixed(1) + "%)";
                        }
                        if (root.hasResult && root.focusData.allocated_bytes === 0)
                            return qsTr("0 B allocated in this folder");
                        return qsTr("Click a folder ring to focus");
                    }
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                }
            }

            // Keyboard-accessible, size-sorted folder/file list.
            FocusScope {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(110, Math.min(240, entriesList.contentHeight + 4))

                ListView {
                    id: entriesList
                    objectName: "diskUsageList"
                    anchors.fill: parent
                    clip: true
                    focus: true
                    activeFocusOnTab: true
                    keyNavigationEnabled: true
                    model: root.entries
                    spacing: 2
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    Accessible.role: Accessible.List
                    Accessible.name: qsTr("Folder contents by allocated size")

                    Keys.onReturnPressed: activateCurrent()
                    Keys.onEnterPressed: activateCurrent()
                    Keys.onSpacePressed: activateCurrent()
                    Keys.onLeftPressed: root.goBack()
                    Keys.onPressed: function(event) {
                        if (event.key === Qt.Key_Backspace) {
                            root.goBack();
                            event.accepted = true;
                        }
                    }

                    function activateCurrent() {
                        if (currentIndex < 0 || currentIndex >= root.entries.length)
                            return;
                        var item = root.entries[currentIndex];
                        if (item && item.is_dir && item.node_id >= 0)
                            root.focusNode(item.node_id);
                    }

                    delegate: Rectangle {
                        required property var modelData
                        required property int index
                        readonly property bool isCurrent: entriesList.currentIndex === index
                        objectName: "diskUsageRow_" + index
                        width: entriesList.width - 8
                        height: 32
                        radius: theme.radiusS
                        color: isCurrent
                            ? theme.primaryContainer
                            : (rowMouse.containsMouse ? theme.hoverOverlay : "transparent")
                        Behavior on color {
                            enabled: theme.animate
                            ColorAnimation { duration: theme.durationFast }
                        }

                        Accessible.role: Accessible.ListItem
                        Accessible.name: modelData.name + ", " + modelData.allocated_str

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            spacing: 8

                            LoafIcon {
                                name: modelData.is_dir ? "folder" : "file"
                                size: 15
                                color: isCurrent
                                    ? theme.primaryContainerFg
                                    : (modelData.is_dir ? theme.primary : theme.textMuted)
                            }

                            Text {
                                Layout.fillWidth: true
                                text: modelData.name || ""
                                color: isCurrent ? theme.primaryContainerFg : theme.textMain
                                font.pixelSize: theme.fs(12)
                                font.bold: modelData.is_dir
                                elide: Text.ElideMiddle
                            }

                            Text {
                                text: modelData.allocated_str || "0 B"
                                color: isCurrent ? theme.primaryContainerFg : theme.textMain
                                font.pixelSize: theme.fs(11)
                                font.bold: true
                            }

                            Text {
                                Layout.preferredWidth: 42
                                horizontalAlignment: Text.AlignRight
                                text: modelData.allocated_bytes > 0
                                    ? (modelData.share_percent < 0.1 ? "<0.1%" : modelData.share_percent.toFixed(1) + "%")
                                    : "0%"
                                color: isCurrent ? theme.primaryContainerFg : theme.textMuted
                                font.pixelSize: theme.fs(11)
                            }
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: (modelData.is_dir && modelData.node_id >= 0) ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                entriesList.currentIndex = index;
                                entriesList.forceActiveFocus();
                                if (modelData.is_dir && modelData.node_id >= 0)
                                    root.focusNode(modelData.node_id);
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: root.entries.length === 0
                        text: qsTr("This folder is empty")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(12)
                    }
                }
            }
        }
    }
}
