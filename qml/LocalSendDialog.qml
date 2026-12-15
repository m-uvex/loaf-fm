import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// "Send with LocalSend": looks for LocalSend devices on the network and
// sends the chosen files to the one picked.
LoafDialog {
    id: dialog

    property var paths: []
    property var devices: []
    property bool searching: false

    title: qsTr("Send with LocalSend")
    dialogWidth: 400
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function openFor(p) {
        paths = p;
        devices = [];
        open();
        // One search at a time: its results land here either way.
        if (!searching) search();
    }

    function search() {
        searching = true;
        core.localsend_discover();
    }

    Connections {
        target: core
        function onLocalsend_devices_ready(json) {
            dialog.searching = false;
            try { dialog.devices = JSON.parse(json || "[]"); } catch (e) { dialog.devices = []; }
        }
    }

    LoafShapeLoader {
        visible: dialog.searching && dialog.devices.length === 0
        running: visible
        Layout.alignment: Qt.AlignHCenter
        Layout.topMargin: 8
    }

    Text {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        color: theme.textMuted
        font.pixelSize: theme.fs(13)
        text: dialog.searching && dialog.devices.length === 0
            ? qsTr("Looking for devices on this network…")
            : dialog.devices.length === 0
                ? qsTr("No devices found. Open LocalSend on the other device and make sure it's on the same network.")
                : qsTr("Send %n item(s) to:", "", dialog.paths.length)
    }

    Repeater {
        model: dialog.devices
        delegate: LoafListRow {
            required property var modelData
            icon: modelData.type === "mobile" ? "device-mobile"
                : modelData.type === "web" ? "globe" : "desktop"
            title: qsTr("%1 (LocalSend)").arg(modelData.name)
            onActivated: {
                window.toast("info", qsTr("Waiting for %1 to accept…").arg(modelData.name));
                core.share_to_device("localsend", modelData.id, JSON.stringify(dialog.paths));
                dialog.close();
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            text: dialog.searching ? qsTr("Searching…") : qsTr("Search Again")
            enabled: !dialog.searching
            onClicked: dialog.search()
        }
        LoafButton {
            text: qsTr("Cancel")
            onClicked: dialog.close()
        }
    }
}
