import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Password prompt for LUKS drives, encrypted archives, and SMB/WebDAV mounts.
LoafDialog {
    id: passwordModal
    dialogWidth: 400

    property var request: ({})
    property bool submitting: false

    title: request.kind === "luks" ? qsTr("Unlock Drive") : (request.kind === "compress" ? qsTr("Encrypted Archive") : ((request.kind === "network" || request.kind === "smb") ? qsTr("Connect to Network Drive") : qsTr("Password Required")))

    function openFor(req) {
        submitting = false;
        request = req;
        pwField.text = "";
        pwRepeat.text = "";
        rememberBox.checked = false;
        open();
    }

    onOpened: pwField.forceActiveFocus()
    onClosed: {
        if (!visible && !submitting && request.kind === "luks" && request.device === window.pendingMountDevice)
            window.cancelDriveOpen();
    }

    readonly property bool needsRepeat: request.kind === "compress"
    readonly property bool mismatch: needsRepeat && pwRepeat.text.length > 0 && pwRepeat.text !== pwField.text
    readonly property bool canAccept: pwField.text.length > 0 && (!needsRepeat || pwRepeat.text === pwField.text)

    function accept() {
        var pw = pwField.text;
        if (!canAccept)
            return;
        var r = request;
        submitting = true;
        close();
        if (r.kind === "compress")
            core.compress(JSON.stringify(r.paths), r.format, pw);
        else if (r.kind === "archive")
            core.extract(r.archive, r.into_subfolder, pw);
        else if (r.kind === "luks")
            core.unlock_drive(r.device, pw, rememberBox.checked);
        else if (r.kind === "network" || r.kind === "smb")
            core.connect_network(r.id, pw, rememberBox.checked);
    }

    function promptText() {
        var r = request;
        if (r.error)
            return qsTr("Wrong password, try again.");
        if (r.kind === "luks")
            return qsTr("Enter the passphrase for %1").arg(r.device || "");
        if (r.kind === "network" || r.kind === "smb") {
            var user = r.username ? r.username + "@" : "";
            return qsTr("Enter the password for %1").arg(user + (r.server || ""));
        }
        if (r.kind === "compress")
            return qsTr("Set a password to protect the archive");
        return qsTr("“%1” is encrypted").arg((r.archive || "").split("/").pop());
    }

    Text {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: passwordModal.request.error ? theme.danger : theme.textMuted
        font.pixelSize: theme.fs(12)
        text: passwordModal.promptText()
    }
    LoafTextField {
        id: pwField
        Layout.fillWidth: true
        echoMode: TextInput.Password
        placeholderText: qsTr("Password")
        color: theme.textMain
        onAccepted: passwordModal.needsRepeat ? pwRepeat.forceActiveFocus() : passwordModal.accept()
    }
    LoafTextField {
        id: pwRepeat
        visible: passwordModal.needsRepeat
        Layout.fillWidth: true
        echoMode: TextInput.Password
        placeholderText: qsTr("Repeat password")
        color: theme.textMain
        onAccepted: passwordModal.accept()
    }
    Text {
        visible: passwordModal.mismatch
        text: qsTr("The passwords don't match")
        color: theme.danger
        font.pixelSize: theme.fs(11)
    }
    LoafCheckBox {
        id: rememberBox
        visible: passwordModal.request.kind === "luks" || passwordModal.request.kind === "smb" || passwordModal.request.kind === "network"
        text: qsTr("Remember in the keyring")
    }
    RowLayout {
        Layout.fillWidth: true
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: passwordModal.close()
        }
        LoafButton {
            text: passwordModal.request.kind === "compress" ? qsTr("Create") : ((passwordModal.request.kind === "smb" || passwordModal.request.kind === "network") ? qsTr("Connect") : qsTr("Unlock"))
            variant: "filled"
            enabled: passwordModal.canAccept
            onClicked: passwordModal.accept()
        }
    }
}
