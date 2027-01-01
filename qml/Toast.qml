import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Snackbar for short messages; "undo" messages carry an Undo button.
Rectangle {
    id: toast

    property string kind: "info"
    property string message: ""
    // Rapid toasts wait their turn instead of overwriting the visible one.
    property var queue: []

    function show(k, text) {
        if (visible) {
            queue = queue.concat([[k, text]]);
            return;
        }
        present(k, text);
    }

    function present(k, text) {
        kind = k;
        message = text;
        visible = true;
        opacity = 1.0;
        scale = 1.0;
        hideTimer.interval = k === "error" ? 8000 : 5000;
        hideTimer.restart();
    }

    function next() {
        if (queue.length === 0)
            return;
        var item = queue[0];
        queue = queue.slice(1);
        Qt.callLater(function() { toast.present(item[0], item[1]); });
    }

    function dismiss() {
        opacity = 0.0;
        scale = 0.85;
        closeTimer.restart();
    }

    visible: false
    opacity: 0.0
    scale: 0.85
    transformOrigin: Item.Center

    Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

    Timer {
        id: closeTimer
        interval: 180
        onTriggered: {
            toast.visible = false;
            toast.next();
        }
    }

    width: Math.min(row.implicitWidth + 32, parent ? parent.width - 40 : 600)
    height: 46
    radius: theme.scaledRadius(12)
    color: kind === "error" ? theme.dangerContainer : theme.inverseSurface
    Accessible.role: Accessible.AlertMessage
    Accessible.name: theme.resolveRustMessage(toast.message)

    Timer { id: hideTimer; onTriggered: toast.dismiss() }

    HoverHandler { onHoveredChanged: if (hovered) hideTimer.stop(); else hideTimer.restart() }

    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 12
        LoafIcon {
            name: toast.kind === "error" ? "warning" : (toast.kind === "undo" ? "check-circle" : "info")
            size: 18
            color: toast.kind === "error" ? theme.danger : theme.inverseSurfaceFg
        }
        Text {
            text: theme.resolveRustMessage(toast.message)
            color: toast.kind === "error" ? theme.danger : theme.inverseSurfaceFg
            font.pixelSize: theme.fs(12)
            elide: Text.ElideRight
            Layout.maximumWidth: 520
        }
        LoafButton {
            visible: toast.kind === "undo" && core.can_undo
            text: qsTr("Undo")
            tint: toast.kind === "error" ? theme.danger : theme.inverseSurfaceFg
            onClicked: {
                core.undo();
                toast.dismiss();
            }
        }
        LoafButton {
            icon: "x"
            tint: toast.kind === "error" ? theme.danger : theme.inverseSurfaceFg
            accessibleName: qsTr("Dismiss")
            onClicked: toast.dismiss()
        }
    }
}
