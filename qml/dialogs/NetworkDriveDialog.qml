import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Add or edit a saved SMB or WebDAV network drive profile.
LoafDialog {
    id: networkDialog
    dialogWidth: 460

    property string editingId: ""
    property string editingProtocol: "smb"
    title: editingId.length > 0 ? qsTr("Edit Network Drive") : qsTr("Add Network Drive")

    function openFor(profile) {
        var p = profile || {};
        editingId = p.profile_id || p.id || "";
        editingProtocol = p.protocol || "smb";
        networkProtocolSelect.value = editingProtocol;
        networkNameField.text = theme.resolveRustMessage(p.name || p.label || "");
        networkServerField.text = p.server || "";
        networkShareField.text = p.share || "";
        networkUserField.text = p.username || "";
        networkDomainField.text = p.domain || "";
        networkPortField.text = (p.port && p.port > 0) ? p.port.toString() : "";
        networkSslSwitch.checked = (p.ssl !== undefined) ? p.ssl : true;
        open();
    }

    LoafSegmented {
        id: networkProtocolSelect
        Layout.fillWidth: true
        options: [
            {
                value: "smb",
                label: qsTr("SMB / CIFS")
            },
            {
                value: "webdav",
                label: qsTr("WebDAV")
            }
        ]
        value: networkDialog.editingProtocol
        onSelected: function (v) {
            networkDialog.editingProtocol = v;
        }
    }

    Text {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        text: networkDialog.editingProtocol === "webdav" ? qsTr("Connect to a WebDAV cloud storage (Nextcloud, ownCloud, Apache) with your credentials.") : qsTr("Connect to a Windows, Samba or NAS share with your username and password.")
    }

    Text {
        text: qsTr("Display name")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }
    LoafTextField {
        id: networkNameField
        Layout.fillWidth: true
        color: theme.textMain
        placeholderText: networkDialog.editingProtocol === "webdav" ? qsTr("My Cloud") : qsTr("Studio NAS")
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 12
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6
            Text {
                text: qsTr("Server / Host")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: networkServerField
                Layout.fillWidth: true
                color: theme.textMain
                placeholderText: networkDialog.editingProtocol === "webdav" ? "cloud.example.com" : "192.168.1.20"
            }
        }
        ColumnLayout {
            Layout.preferredWidth: 90
            spacing: 6
            Text {
                text: qsTr("Port (opt)")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: networkPortField
                Layout.fillWidth: true
                color: theme.textMain
                placeholderText: networkDialog.editingProtocol === "webdav" ? (networkSslSwitch.checked ? "443" : "80") : "445"
            }
        }
    }

    Text {
        text: networkDialog.editingProtocol === "webdav" ? qsTr("Remote path") : qsTr("Share name")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }
    LoafTextField {
        id: networkShareField
        Layout.fillWidth: true
        color: theme.textMain
        placeholderText: networkDialog.editingProtocol === "webdav" ? "/remote.php/webdav" : "media"
    }

    RowLayout {
        visible: networkDialog.editingProtocol === "webdav"
        Layout.fillWidth: true
        spacing: 12
        Text {
            text: qsTr("Use HTTPS (SSL)")
            color: theme.textMain
            font.pixelSize: theme.fs(13)
            Layout.fillWidth: true
        }
        LoafSwitch {
            id: networkSslSwitch
            checked: true
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 12
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6
            Text {
                text: qsTr("Username (optional)")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: networkUserField
                Layout.fillWidth: true
                color: theme.textMain
                placeholderText: "alice"
            }
        }
        ColumnLayout {
            visible: networkDialog.editingProtocol === "smb"
            Layout.fillWidth: true
            spacing: 6
            Text {
                text: qsTr("Domain (optional)")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
            }
            LoafTextField {
                id: networkDomainField
                Layout.fillWidth: true
                color: theme.textMain
                placeholderText: "WORKGROUP"
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: networkDialog.close()
        }
        LoafButton {
            text: networkDialog.editingId.length > 0 ? qsTr("Save") : qsTr("Add")
            variant: "filled"
            enabled: networkServerField.text.trim().length > 0 && (networkDialog.editingProtocol === "webdav" || networkShareField.text.trim().length > 0)
            onClicked: {
                var portNum = parseInt(networkPortField.text.trim(), 10);
                if (isNaN(portNum) || portNum <= 0 || portNum > 65535)
                    portNum = 0;
                var proto = networkDialog.editingProtocol;
                var id = core.save_network_profile(networkDialog.editingId, proto, networkNameField.text, networkServerField.text, networkShareField.text, networkUserField.text, networkDomainField.text, portNum, networkSslSwitch.checked);
                if (id.length === 0) {
                    window.toast("error", qsTr("Server address is required"));
                    return;
                }
                networkDialog.editingId = id;
                networkDialog.close();
                window.toast("info", qsTr("Network drive saved"));
            }
        }
    }
}
