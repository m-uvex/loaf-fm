import QtQuick
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Running file operations, bottom right: one summary row that opens into a
// card per operation.
Item {
    id: panel

    readonly property var ops: {
        try {
            return JSON.parse(core.operations_json || "[]");
        } catch (e) {
            return [];
        }
    }
    property bool expanded: false
    // Don't flash the panel for operations that finish in a blink.
    property bool shown: false
    // The last running operations, so the panel isn't empty while it fades.
    property var held: []
    property var byId: ({})
    onOpsChanged: {
        if (ops.length > 0) {
            var map = {};
            ops.forEach(function(o) { map[o.id] = o; });
            byId = map;
            held = ops;
            sync();
            showDelay.start();
        } else {
            showDelay.stop();
            shown = false;
        }
    }
    Timer { id: showDelay; interval: 350; onTriggered: panel.shown = panel.ops.length > 0 }

    // Cards are kept by id: progress arrives several times a second and must
    // not rebuild them under the pointer.
    ListModel { id: keys }
    function sync() {
        for (var i = keys.count - 1; i >= 0; --i)
            if (!byId[keys.get(i).opId]) keys.remove(i);
        held.forEach(function(o, at) {
            for (var k = at; k < keys.count; ++k)
                if (keys.get(k).opId === String(o.id)) break;
            if (k === keys.count) keys.insert(at, { opId: String(o.id) });
            else if (k !== at) keys.move(k, at, 1);
        });
    }

    readonly property var first: held[0] || ({ title: "", progress: -1 })
    readonly property bool single: held.length === 1
    readonly property bool allPaused: held.length > 0 && held.every(function(o) { return o.paused; })
    // Average of the operations that know how far they are, or -1.
    readonly property real progress: {
        var known = held.filter(function(o) { return o.progress >= 0; });
        return known.length === 0 ? -1 : known.reduce(function(sum, o) { return sum + o.progress; }, 0) / known.length;
    }
    function percent(p) { return p < 0 ? "" : Math.floor(Math.min(1, p) * 100) + "%"; }

    readonly property real headHeight: 64
    readonly property real roomHeight: Math.max(160, window.height - 140)
    width: Math.min(expanded ? 400 : 320, window.width - 32)
    height: expanded ? Math.min(headHeight + cards.implicitHeight + 12, roomHeight) : headHeight
    Behavior on width { enabled: theme.animate && panel.shown; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
    Behavior on height { enabled: theme.animate && panel.shown; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }

    opacity: shown ? 1 : 0
    visible: opacity > 0
    scale: shown ? 1 : 0.85
    transformOrigin: Item.BottomRight
    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
    onVisibleChanged: if (!visible) { expanded = false; keys.clear(); }

    Accessible.role: Accessible.ProgressBar
    Accessible.name: theme.resolveRustMessage(first.title)

    Rectangle {
        id: surface
        anchors.fill: parent
        radius: panel.expanded ? theme.radiusL : theme.pillRadius(width, panel.headHeight)
        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        color: theme.surfaceContainerHigh
        border.color: theme.outlineAlpha(theme.outlineVariant)
        border.width: 1
        clip: true

        // Nothing below the panel should react through it.
        MouseArea { anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.AllButtons; onWheel: function(w) { w.accepted = true; } }

        // The whole row opens and closes the panel.
        Item {
            id: header
            width: parent.width
            height: panel.headHeight
            activeFocusOnTab: true
            Accessible.role: Accessible.Button
            Accessible.name: panel.expanded ? qsTr("Collapse") : qsTr("Expand")
            Accessible.onPressAction: toggle()
            function toggle() { panel.expanded = !panel.expanded; }
            Keys.onSpacePressed: toggle()
            Keys.onReturnPressed: toggle()
            Keys.onEnterPressed: toggle()

            Rectangle {
                anchors.fill: parent
                anchors.margins: 5
                radius: panel.expanded ? theme.radiusM : theme.pillRadius(width, height)
                color: headMouse.containsMouse ? theme.hoverOverlay : "transparent"
                border.width: nativeBridge.keyboardNav && header.activeFocus ? 2 : 0
                border.color: theme.primary
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }
            MouseArea {
                id: headMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: header.toggle()
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 18
                spacing: 12

                Item {
                    implicitWidth: 38
                    implicitHeight: 38
                    // Keeps turning into the next shape while work runs.
                    MaterialShape {
                        id: loadingShape
                        anchors.fill: parent
                        readonly property bool busy: panel.visible && !panel.allPaused && theme.animate
                        readonly property var sequence: [MaterialShape.Cookie9Sided, MaterialShape.SoftBurst,
                            MaterialShape.Pentagon, MaterialShape.Sunny, MaterialShape.Cookie4Sided, MaterialShape.Oval]
                        property int step: 0
                        shape: panel.allPaused ? MaterialShape.Square : sequence[step]
                        color: theme.primaryContainer
                        animationDuration: theme.animate ? 650 : 0
                        Timer {
                            interval: 900; repeat: true
                            running: loadingShape.busy
                            onTriggered: loadingShape.step = (loadingShape.step + 1) % loadingShape.sequence.length
                        }
                        NumberAnimation on rotation { running: loadingShape.busy; from: loadingShape.rotation; to: loadingShape.rotation + 360; duration: 6000; loops: Animation.Infinite }
                    }
                    LoafIcon {
                        anchors.centerIn: parent
                        name: panel.allPaused ? "pause" : (panel.single ? panel.iconFor(panel.first) : "stack")
                        size: 18
                        color: theme.primaryContainerFg
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 3
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        Text {
                            Layout.fillWidth: true
                            text: panel.expanded ? qsTr("Operations") : (panel.single ? theme.resolveRustMessage(panel.first.title) : qsTr("%n operation(s)", "", panel.held.length))
                            color: theme.textMain
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(13)
                            font.weight: Font.DemiBold
                            elide: Text.ElideMiddle
                        }
                        Text {
                            visible: text.length > 0 && !(panel.single && panel.expanded)
                            text: panel.percent(panel.progress)
                            color: theme.accentText
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(12)
                            font.weight: Font.Bold
                        }
                    }
                    // Closed, the bar is what matters; open, every card has its own.
                    UsageBar {
                        Layout.fillWidth: true
                        visible: !panel.expanded
                        value: panel.progress
                        indeterminate: panel.progress < 0
                        calm: panel.allPaused
                        amplitude: 2.5
                        wavelength: 28
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: panel.expanded
                        text: panel.allPaused ? qsTr("Paused") : qsTr("%n in progress", "", panel.held.filter(function(o) { return !o.paused; }).length)
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(11)
                        elide: Text.ElideRight
                    }
                }

                LoafIcon {
                    name: "caret-up"
                    size: 14
                    color: theme.textMuted
                    rotation: panel.expanded ? 180 : 0
                    Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                }
            }
        }

        Flickable {
            id: scroller
            anchors.top: header.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            anchors.bottomMargin: 12
            contentHeight: cards.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            opacity: panel.expanded ? 1 : 0
            visible: opacity > 0
            enabled: panel.expanded
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: panel.expanded ? 260 : 120; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

            Column {
                id: cards
                // The open width, so text doesn't rewrap while the panel grows.
                width: Math.min(400, window.width - 32) - 24
                spacing: 2
                move: Transition { enabled: theme.animate; NumberAnimation { property: "y"; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Repeater {
                    model: keys
                    delegate: OperationCard {
                        required property string opId
                        required property int index
                        first: index === 0
                        last: index === keys.count - 1
                        width: cards.width
                        op: panel.byId[opId] || op
                        iconName: panel.iconFor(op)
                    }
                }
            }
        }
    }

    function iconFor(op) {
        return ({ "delete": "trash", trash: "trash", empty: "trash", restore: "arrow-counter-clockwise", copy: "copy", extract: "archive",
                  compress: "file-archive", send: "paper-plane-tilt", network: "globe", rclone: "cloud", drive: "hard-drive" })[op.kind] || "files";
    }
}
