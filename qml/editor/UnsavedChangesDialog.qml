import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// "Save changes?" before closing a file tab, leaving it, or quitting.
LoafDialog {
    id: dlg
    dialogWidth: 420

    property var views: []
    property var done: null

    function ask(v, cb) {
        views = v;
        done = cb;
        title = v.length === 1
            ? qsTr("Save changes to “%1”?").arg(v[0].title)
            : qsTr("Save changes to %n files?", "", v.length);
        open();
    }

    function finish(ok) {
        var cb = done;
        done = null;
        close();
        if (cb)
            cb(ok);
    }

    Text {
        Layout.fillWidth: true
        text: qsTr("Your changes will be lost if you don't save them.")
        color: theme.textMuted
        wrapMode: Text.Wrap
        font.pixelSize: theme.fs(14)
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 8
        spacing: 8
        LoafButton { text: qsTr("Don't Save"); variant: "text"; onClicked: dlg.finish(true) }
        Item { Layout.fillWidth: true }
        LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: dlg.finish(false) }
        LoafButton {
            text: qsTr("Save")
            variant: "filled"
            onClicked: {
                for (var i = 0; i < dlg.views.length; ++i) {
                    if (!dlg.views[i].save(false)) {
                        // Leave the dialog; the editor shows why it failed.
                        dlg.finish(false);
                        return;
                    }
                }
                dlg.finish(true);
            }
        }
    }

    onClosed: if (done) { var cb = done; done = null; cb(false); }
}
