import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// LoafSegmented -- Material 3 Expressive connected button group
// (replaces the segmented button). Segments sit 2dp apart with fully round
// outer corners and 8dp inner corners; pressing tightens the inner corners
// to 4dp, and the selected segment morphs fully round in the accent colour.
// options: [{ value, label, icon, shortLabel }]
Item {
    id: root

    // segmentWidth > 0 gives every segment the same fixed width, so groups
    // with the same button count line up row to row. The group still
    // shrinks if the row is too narrow.
    property real segmentWidth: 0
    readonly property real naturalWidth: segmentWidth > 0
        ? segmentWidth * Math.max(1, (options ? options.length : 1)) + 2 * Math.max(0, (options ? options.length : 1) - 1)
        : -1

    Layout.fillWidth: true
    Layout.maximumWidth: naturalWidth > 0 ? naturalWidth : Number.POSITIVE_INFINITY
    Layout.preferredWidth: naturalWidth > 0 ? naturalWidth : -1
    Layout.preferredHeight: 36
    implicitHeight: 36
    implicitWidth: 160

    property var options: []
    property var value
    property string label: ""
    property bool iconOnly: false
    // Selects nothing, instead of the first segment, when no value matches.
    property bool allowNone: false

    signal selected(var value)

    readonly property bool hasIcons: {
        var opts = root.options || [];
        if (opts.length === 0) return false;
        for (var i = 0; i < opts.length; i++) {
            if (!opts[i] || !opts[i].icon || String(opts[i].icon).length === 0) return false;
        }
        return true;
    }

    readonly property bool isCompact: (typeof settingsView !== "undefined" && settingsView.isCompact) || root.width < (root.options ? root.options.length * 68 : 150)
    // Icon-only is opt-in; segments shed icons and switch to short
    // labels on their own when narrow.
    readonly property bool effectiveIconOnly: iconOnly

    transform: Translate { id: segTranslate; y: 0 }

    ParallelAnimation {
        id: segPopAnim
        property int delayMs: 0
        SequentialAnimation {
            PauseAnimation { duration: segPopAnim.delayMs }
            ParallelAnimation {
                NumberAnimation { target: segTranslate; property: "y"; from: -10; to: 0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                NumberAnimation { target: root; property: "scale"; from: 0.90; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                NumberAnimation { target: root; property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            }
        }
    }

    function popIn(delayMs) {
        segPopAnim.stop();
        segTranslate.y = -10;
        root.scale = 0.90;
        root.opacity = 0.0;
        segPopAnim.delayMs = delayMs || 0;
        segPopAnim.start();
    }
    function playPop(delayMs) { popIn(delayMs); }
    function reset() {
        segPopAnim.stop();
        segTranslate.y = 0;
        root.scale = 1.0;
        root.opacity = 1.0;
    }

    // Same order as LoafSwitch: a bound `value` follows the handler and keeps
    // its binding; an unbound one is set here.
    function pick(next) {
        root.selected(next);
        if (root.value !== next)
            root.value = next;
    }

    readonly property int currentIndex: {
        var opts = root.options || [];
        for (var i = 0; i < opts.length; i++) {
            if (opts[i] && opts[i].value === root.value)
                return i;
        }
        return allowNone ? -1 : 0;
    }

    function moveSelection(delta) {
        var opts = root.options || [];
        if (opts.length === 0)
            return;
        var start = root.currentIndex >= 0 ? root.currentIndex : (delta > 0 ? -1 : opts.length);
        for (var step = 1; step <= opts.length; ++step) {
            var nextIdx = (start + delta * step + opts.length * 2) % opts.length;
            if (opts[nextIdx] && !opts[nextIdx].disabled) {
                root.pick(opts[nextIdx].value);
                return;
            }
        }
    }

    // One Tab stop for the group; the arrow keys move the choice.
    activeFocusOnTab: enabled
    readonly property int forward: LayoutMirroring.enabled || Qt.application.layoutDirection === Qt.RightToLeft ? -1 : 1
    Keys.onLeftPressed: function(event) { moveSelection(-forward); event.accepted = true; }
    Keys.onRightPressed: function(event) { moveSelection(forward); event.accepted = true; }
    Keys.onSpacePressed: function(event) {
        var opts = root.options || [];
        if (root.currentIndex >= 0 && root.currentIndex < opts.length && !opts[root.currentIndex].disabled)
            root.pick(opts[root.currentIndex].value);
        else
            moveSelection(1);
        event.accepted = true;
    }
    Keys.onReturnPressed: function(event) {
        var opts = root.options || [];
        if (root.currentIndex >= 0 && root.currentIndex < opts.length && !opts[root.currentIndex].disabled)
            root.pick(opts[root.currentIndex].value);
        event.accepted = true;
    }
    Keys.onEnterPressed: function(event) { Keys.returnPressed(event); }

    RowLayout {
        anchors.fill: parent
        spacing: 10

        Text {
            text: root.label
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            visible: root.label.length > 0
        }

        Item {
            id: track
            Layout.fillWidth: true
            Layout.preferredHeight: root.height
            clip: true

            readonly property int count: Math.max(1, (root.options ? root.options.length : 1))
            readonly property real gap: 2
            readonly property real baseWidth: Math.max(0, (width - gap * (count - 1)) / count)
            // Pressing a segment widens it 15% and its neighbours give up
            // the room (M3 Expressive button group width interaction).
            property int pressedIndex: -1
            function segFactor(i) {
                var p = pressedIndex;
                if (p < 0) return 1.0;
                if (i === p) return 1.15;
                var neighbours = (p > 0 ? 1 : 0) + (p < count - 1 ? 1 : 0);
                return Math.abs(i - p) === 1 && neighbours > 0 ? 1.0 - 0.15 / neighbours : 1.0;
            }

            Row {
                anchors.fill: parent
                spacing: track.gap

                Repeater {
                    model: root.options

                    delegate: Item {
                        id: segItem
                        // Animate a dimensionless factor so parent resize follows immediately without overflow lag.
                        property real widthFactor: track.segFactor(index)
                        Behavior on widthFactor { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                        width: Math.max(0, track.baseWidth * widthFactor)
                        height: track.height
                        clip: true

                        readonly property bool isCurrent: index === root.currentIndex
                        readonly property bool hasIcon: !!(modelData && modelData.icon && String(modelData.icon).length > 0)
                        readonly property bool isDisabled: !!(modelData && modelData.disabled)
                        readonly property bool first: index === 0
                        readonly property bool last: index === track.count - 1
                        readonly property real outer: theme.pillRadius(width, height)
                        readonly property real inner: isCurrent ? theme.pillRadius(width, height) : theme.scaledRadius(segMouse.pressed ? 4 : 8)
                        readonly property color fg: isCurrent ? theme.primaryFg : theme.textMain

                        // Fit order when space runs out: full label with icon,
                        // full label alone, short label, then elide.
                        readonly property string fullText: modelData && modelData.label ? modelData.label : ""
                        readonly property string shortText: modelData && modelData.shortLabel ? modelData.shortLabel : fullText
                        readonly property real avail: (track.width - track.gap * (track.count - 1)) / track.count - 16
                        readonly property bool fullFits: fullMetrics.advanceWidth <= avail
                        readonly property string shownText: fullFits ? fullText : shortText
                        readonly property bool showIcon: hasIcon && (root.effectiveIconOnly
                            || (fullFits ? fullMetrics.advanceWidth : shortMetrics.advanceWidth) + 20 <= avail)

                        TextMetrics { id: fullMetrics; text: segItem.fullText; font.pixelSize: theme.fs(12); font.weight: Font.DemiBold; font.family: theme.fontFamily }
                        TextMetrics { id: shortMetrics; text: segItem.shortText; font.pixelSize: theme.fs(12); font.weight: Font.DemiBold; font.family: theme.fontFamily }

                        opacity: isDisabled ? 0.38 : 1.0

                        SideRoundedRect {
                            anchors.fill: parent
                            color: segItem.isCurrent ? theme.primary
                                : (segMouse.containsMouse ? theme.hoverOn(theme.surfaceContainerHighest, theme.textMain) : theme.surfaceContainerHighest)
                            leftRadius: segItem.first ? segItem.outer : segItem.inner
                            rightRadius: segItem.last ? segItem.outer : segItem.inner

                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            Behavior on leftRadius { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                            Behavior on rightRadius { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                        }

                        Row {
                            anchors.centerIn: parent
                            spacing: root.effectiveIconOnly ? 0 : 6

                            LoafIcon {
                                id: segIcon
                                anchors.verticalCenter: parent.verticalCenter
                                visible: segItem.showIcon
                                name: segItem.hasIcon ? modelData.icon : ""
                                size: root.effectiveIconOnly ? 16 : 14
                                color: segItem.fg
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: !root.effectiveIconOnly && !!(modelData && modelData.label)
                                width: Math.max(0, Math.min(implicitWidth, segItem.width - 16 - (segIcon.visible ? segIcon.width + 6 : 0)))
                                elide: Text.ElideRight
                                text: segItem.shownText
                                color: segItem.fg
                                font.pixelSize: theme.fs(12)
                                font.weight: segItem.isCurrent ? Font.DemiBold : Font.Medium
                                font.family: theme.fontFamily
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: segItem.isCurrent ? theme.pillRadius(width, height) : theme.scaledRadius(8)
                            color: "transparent"
                            border.width: 2
                            border.color: segItem.isCurrent ? theme.primaryFg : theme.primary
                            visible: nativeBridge.keyboardNav && root.activeFocus && segItem.isCurrent
                        }

                        Accessible.role: Accessible.RadioButton
                        Accessible.name: modelData && modelData.label ? modelData.label : ""
                        Accessible.checked: isCurrent
                        Accessible.onPressAction: if (!segItem.isDisabled) root.pick(modelData.value)

                        MouseArea {
                            id: segMouse
                            anchors.fill: parent
                            enabled: !segItem.isDisabled
                            hoverEnabled: !segItem.isDisabled
                            cursorShape: segItem.isDisabled ? Qt.ArrowCursor : Qt.PointingHandCursor
                            onPressedChanged: track.pressedIndex = pressed ? index : (track.pressedIndex === index ? -1 : track.pressedIndex)
                            onEntered: if ((root.effectiveIconOnly || segItem.shownText !== segItem.fullText) && !!(modelData && modelData.label) && typeof tooltip !== "undefined")
                                tooltip.show(segMouse, modelData.label)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(segMouse)

                            onClicked: if (!segItem.isDisabled) root.pick(modelData.value)
                        }
                    }
                }
            }
        }
    }
}
