import QtQuick
import QtQuick.Layouts
import Loaf.Theme
import Loaf.Components

// Reusable queued confirmation dialog for destructive actions.
LoafDialog {
    id: confirmDialog
    dialogWidth: 420

    property string message: ""
    property string actionText: qsTr("OK")
    property var onConfirm: null
    property var queue: []

    function ask(t, msg, action, fn) {
        if (visible) {
            queue = queue.concat([[t, msg, action, fn]]);
            return;
        }
        title = t;
        message = msg;
        actionText = action;
        onConfirm = fn;
        open();
    }

    onClosed: {
        if (queue.length > 0) {
            var next = queue[0];
            queue = queue.slice(1);
            Qt.callLater(function () {
                confirmDialog.ask(next[0], next[1], next[2], next[3]);
            });
        }
    }

    Text {
        Layout.fillWidth: true
        text: confirmDialog.message
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    RowLayout {
        Layout.fillWidth: true
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: confirmDialog.close()
        }
        LoafButton {
            text: confirmDialog.actionText
            variant: "danger"
            onClicked: {
                var fn = confirmDialog.onConfirm;
                confirmDialog.close();
                if (fn)
                    fn();
            }
        }
    }
}
