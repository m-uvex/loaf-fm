import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// "Send with LocalSend": looks for LocalSend devices once, when opened, and
// sends to the one picked. A device that doesn't show up can be reached by
// the number LocalSend shows under its name. The transfer itself runs in
// the operations panel.
LoafDialog {
    id: dialog

    property var paths: []
    property var devices: []
    property bool searching: false
    // Looking up a device by its number.
    property bool finding: false
    property string findError: ""
    // The row picked, animating while the transfer starts.
    property string sendingId: ""
    // Asking for the PIN of `pinDevice` ({id, name}).
    property var pinDevice: null
    property bool pinWrong: false

    readonly property bool askingPin: pinDevice !== null

    title: askingPin ? qsTr("Enter PIN") : qsTr("Send with LocalSend")
    dialogWidth: 420
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function openFor(p) {
        paths = p;
        devices = [];
        pinDevice = null;
        sendingId = "";
        findError = "";
        numberField.text = "";
        open();
        // One search at a time: its results land here either way.
        if (!searching) search();
    }

    // The receiver wants a PIN: ask for it, then send again with it.
    function askPin(deviceId, name, pathsJson, wrong) {
        try { paths = JSON.parse(pathsJson || "[]"); } catch (e) { paths = []; }
        pinDevice = { id: deviceId, name: name };
        pinWrong = wrong;
        sendingId = "";
        pinField.text = "";
        open();
        pinField.forceActiveFocus();
    }

    function search() {
        searching = true;
        findError = "";
        core.localsend_discover();
    }

    function findByNumber() {
        var text = numberField.text.trim();
        if (text.length === 0 || finding) return;
        finding = true;
        findError = "";
        core.localsend_find(text);
    }

    function send(device, pin) {
        sendingId = device.id;
        core.localsend_send(device.id, device.name, JSON.stringify(paths), pin || "");
        // Long enough to see the shape turn; the transfer goes on in the
        // operations panel.
        closeTimer.restart();
    }

    function sendWithPin() {
        var pin = pinField.text.trim();
        if (pin.length === 0 || !pinDevice) return;
        var device = pinDevice;
        pinDevice = null;
        core.localsend_send(device.id, device.name, JSON.stringify(paths), pin);
        close();
    }

    Timer { id: closeTimer; interval: 900; onTriggered: dialog.close() }

    Connections {
        target: core
        function onLocalsend_devices_ready(json) {
            dialog.searching = false;
            try { dialog.devices = JSON.parse(json || "[]"); } catch (e) { dialog.devices = []; }
        }
        function onLocalsend_device_found(json, error) {
            dialog.finding = false;
            if (error.length > 0) {
                dialog.findError = error;
                return;
            }
            var device;
            try { device = JSON.parse(json); } catch (e) { return; }
            var list = dialog.devices.filter(function(d) { return d.id !== device.id; });
            list.push(device);
            dialog.devices = list;
            numberField.text = "";
        }
    }

    // Status first, so it reads before the list.
    RowLayout {
        visible: !dialog.askingPin
        Layout.fillWidth: true
        spacing: 12

        LoafShapeLoader {
            visible: dialog.searching
            running: visible
            size: 22
        }

        Text {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: theme.textMuted
            font.pixelSize: theme.fs(13)
            text: dialog.searching
                ? qsTr("Looking for LocalSend on this network…")
                : dialog.devices.length === 0
                    ? qsTr("No devices found. Open LocalSend on the other device, or type the number it shows under its name.")
                    : qsTr("Pick where to send %n item(s).", "", dialog.paths.length)
        }
    }

    Repeater {
        model: dialog.askingPin ? [] : dialog.devices
        delegate: LoafListRow {
            required property var modelData
            icon: modelData.type === "mobile" ? "device-mobile"
                : modelData.type === "web" ? "globe" : "desktop"
            title: modelData.name
            subtitle: dialog.sendingId === modelData.id ? qsTr("Starting…") : ""
            busy: dialog.sendingId === modelData.id
            active: dialog.sendingId === "" || busy
            onActivated: if (dialog.sendingId === "") dialog.send(modelData)
        }
    }

    // Reaching a device by number, for when it doesn't show up by itself.
    ColumnLayout {
        visible: !dialog.askingPin && !dialog.searching && dialog.devices.length === 0
        Layout.fillWidth: true
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            LoafTextField {
                id: numberField
                Layout.fillWidth: true
                placeholderText: qsTr("Device number, like 62")
                inputMethodHints: Qt.ImhPreferNumbers
                enabled: !dialog.finding
                onAccepted: dialog.findByNumber()
            }
            LoafButton {
                text: dialog.finding ? qsTr("Connecting…") : qsTr("Connect")
                variant: "filled"
                enabled: !dialog.finding && numberField.text.trim().length > 0
                onClicked: dialog.findByNumber()
            }
        }
        Text {
            visible: dialog.findError.length > 0
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: theme.danger
            font.pixelSize: theme.fs(12)
            text: dialog.findError
        }
    }

    // PIN for a receiver that asked for one.
    ColumnLayout {
        visible: dialog.askingPin
        Layout.fillWidth: true
        spacing: 8

        Text {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: dialog.pinWrong ? theme.danger : theme.textMuted
            font.pixelSize: theme.fs(13)
            text: !dialog.pinDevice ? ""
                : dialog.pinWrong
                    ? qsTr("That PIN didn't work. Check it in LocalSend on %1 and try again.").arg(dialog.pinDevice.name)
                    : qsTr("%1 asks for a PIN. You'll find it in LocalSend's settings on that device.").arg(dialog.pinDevice.name)
        }
        LoafTextField {
            id: pinField
            Layout.fillWidth: true
            placeholderText: qsTr("PIN")
            echoMode: TextInput.Password
            onAccepted: dialog.sendWithPin()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            visible: !dialog.askingPin
            text: qsTr("Search Again")
            enabled: !dialog.searching && dialog.sendingId === ""
            onClicked: dialog.search()
        }
        LoafButton {
            text: qsTr("Cancel")
            onClicked: dialog.close()
        }
        LoafButton {
            visible: dialog.askingPin
            text: qsTr("Send")
            variant: "filled"
            enabled: pinField.text.trim().length > 0
            onClicked: dialog.sendWithPin()
        }
    }
}
