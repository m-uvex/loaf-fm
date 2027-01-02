import QtQuick
import QtQuick.Layouts
import app.loaf

// LoafSwitch -- Material 3 switch row (label left, springy thumb right).
Item {
    id: root

    Layout.fillWidth: label.length > 0
    Layout.preferredHeight: 32
    implicitHeight: 32
    implicitWidth: label.length > 0 ? 180 : 46

    opacity: enabled ? 1.0 : 0.38
    activeFocusOnTab: enabled
    Keys.onReturnPressed: root.toggle()
    Keys.onEnterPressed: root.toggle()
    Keys.onSpacePressed: root.toggle()

    property bool checked: false
    property string label: ""
    // Optional shortcut hint rendered between the label and the track.
    property string shortcut: ""

    signal toggled(bool checked)

    // The handler runs first. A caller that bound `checked` to its setting
    // updates it from there and keeps the binding; only a switch nobody
    // updated flips itself.
    function toggle() {
        var next = !root.checked;
        root.toggled(next);
        if (root.checked !== next)
            root.checked = next;
    }

    transform: Translate { id: switchTranslate; y: 0 }

    ParallelAnimation {
        id: switchPopAnim
        property int delayMs: 0
        SequentialAnimation {
            PauseAnimation { duration: switchPopAnim.delayMs }
            ParallelAnimation {
                NumberAnimation { target: switchTranslate; property: "y"; from: -10; to: 0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                NumberAnimation { target: root; property: "scale"; from: 0.90; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                NumberAnimation { target: root; property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            }
        }
    }

    function popIn(delayMs) {
        switchPopAnim.stop();
        switchTranslate.y = -10;
        root.scale = 0.90;
        root.opacity = 0.0;
        switchPopAnim.delayMs = delayMs || 0;
        switchPopAnim.start();
    }
    function playPop(delayMs) { popIn(delayMs); }
    function reset() {
        switchPopAnim.stop();
        switchTranslate.y = 0;
        root.scale = 1.0;
        root.opacity = 1.0;
    }


    RowLayout {
        anchors.fill: parent
        spacing: root.label.length > 0 ? 10 : 0

        Text {
            text: root.label
            visible: root.label.length > 0
            color: theme.textMain
            font.pixelSize: theme.fs(13)
            Layout.fillWidth: root.label.length > 0
            elide: Text.ElideRight
        }

        Text {
            visible: root.shortcut.length > 0
            text: root.shortcut
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
            Layout.alignment: Qt.AlignHCenter
        }

        Rectangle {
            id: track
            Layout.alignment: Qt.AlignVCenter
            Layout.preferredWidth: 46
            Layout.preferredHeight: 26
            // Soft hover halo, revealed when the pointer is over the switch
            // (a child drawn behind the track: anchors can't reach across the layout).
            Rectangle {
                z: -1
                anchors.fill: parent
                anchors.margins: -5
                radius: theme.pillRadius(width, height)
                color: theme.primary
                opacity: switchMouse.containsMouse ? (root.checked ? 0.16 : 0.09) : 0.0
                visible: opacity > 0.01

                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            radius: theme.pillRadius(width, height)
            color: root.checked ? theme.primary : theme.surfaceContainerHighest
            border.width: root.checked ? 0 : 2
            border.color: theme.outline

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

            Rectangle {
                id: thumb
                height: width
                radius: theme.pillRadius(width, height)
                y: (track.height - height) / 2
                width: switchMouse.pressed ? 22 : (root.checked ? 20 : 14)
                x: (root.checked ? track.width - 13 : 13) - width / 2
                color: root.checked ? theme.primaryFg : theme.outline

                Behavior on x { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            Rectangle {
                anchors.fill: parent
                anchors.margins: -4
                radius: theme.pillRadius(width, height)
                color: "transparent"
                border.width: 2
                border.color: theme.secondary
                visible: nativeBridge.keyboardNav && root.activeFocus
            }

            MouseArea {
                id: switchMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.toggle()
            }
        }
    }

    // Switches inside a SettingRow carry that row's title as their
    // accessible name instead of being announced as an unnamed checkbox.
    readonly property string rowTitle: {
        var p = root.parent;
        while (p) {
            if (p.title !== undefined && p.subtitle !== undefined)
                return String(p.title);
            p = p.parent;
        }
        return "";
    }

    Accessible.role: Accessible.CheckBox
    Accessible.name: root.label.length > 0 ? root.label : root.rowTitle
    Accessible.description: root.checked ? qsTr("On") : qsTr("Off")
    Accessible.checked: root.checked
    Accessible.onPressAction: root.toggle()
}
