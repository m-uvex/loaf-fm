import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

LoafDialog {
    id: dlg

    title: qsTr("Format Drive")
    dialogWidth: Math.min(window.width - 48, 520)

    property var drive: null
    property string filesystem: ""
    property string table: "gpt"
    property bool wholeDisk: false
    property bool customSize: false
    property bool encryptVolume: false
    property bool autoRemount: true

    readonly property string device: drive && drive.device ? drive.device : ""
    readonly property string disk: drive && drive.disk ? drive.disk : ""
    readonly property string cryptDevice: drive && drive.crypt_device ? drive.crypt_device : ""
    readonly property bool hasPartition: device.length > 0 && disk.length > 0 && device !== disk
    readonly property string targetDevice: wholeDisk ? (disk || device) : (cryptDevice || device)
    readonly property bool passphraseMismatch: encryptVolume && encryptConfirmField.text.length > 0
        && encryptConfirmField.text !== encryptPassField.text
    readonly property bool passphraseValid: !encryptVolume
        || (encryptPassField.text.length > 0 && encryptPassField.text === encryptConfirmField.text)
    readonly property real targetBytes: wholeDisk
        ? Number(drive && drive.disk_size_bytes) || 0
        : Number(drive && drive.total_bytes) || 0

    readonly property var filesystems: {
        var list = [];
        try {
            list = JSON.parse(core.format_filesystems_json() || "[]");
        } catch (error) {
            console.warn("FormatDriveDialog: could not read filesystem list: " + error);
        }
        return Array.isArray(list) ? list : [];
    }
    readonly property var filesystemOptions: filesystems.map(function (fs) {
        return { value: fs.id, label: fs.label };
    })
    readonly property var currentFilesystem: {
        for (var i = 0; i < filesystems.length; ++i) {
            if (filesystems[i].id === dlg.filesystem)
                return filesystems[i];
        }
        return null;
    }
    readonly property int labelLimit: currentFilesystem ? Number(currentFilesystem.max_label) || 255 : 255
    readonly property var targetOptions: hasPartition ? [
        { value: "partition", label: qsTr("Partition (%1)").arg(device), icon: "hard-drive" },
        { value: "disk", label: qsTr("Whole drive (%1)").arg(disk), icon: "hard-drives" }
    ] : [
        { value: "disk", label: qsTr("Whole drive (%1)").arg(disk || device), icon: "hard-drives" }
    ]

    function formatBytes(bytes) {
        var value = Number(bytes) || 0;
        var units = ["B", "KB", "MB", "GB", "TB"];
        var unit = 0;
        while (value >= 1024 && unit < units.length - 1) {
            value /= 1024;
            ++unit;
        }
        return (unit === 0 ? value.toFixed(0) : value.toFixed(1)) + " " + units[unit];
    }

    function showFor(d) {
        drive = d || null;
        wholeDisk = !(d && d.device && d.disk && d.device !== d.disk);
        customSize = false;
        sizeField.text = "";
        table = "gpt";
        labelField.text = "";
        encryptVolume = false;
        encryptPassField.text = "";
        encryptConfirmField.text = "";
        autoRemount = true;
        eraseCheck.checked = false;
        confirmCheck.checked = false;

        var initial = "";
        if (d && d.fs_type) {
            var current = d.fs_type === "ntfs3" || d.fs_type === "fuseblk" ? "ntfs" : d.fs_type;
            for (var i = 0; i < filesystems.length; ++i) {
                if (filesystems[i].id === current) {
                    initial = current;
                    break;
                }
            }
        }
        if (!initial) {
            for (var j = 0; j < filesystems.length; ++j) {
                if (filesystems[j].id === "ext4") {
                    initial = "ext4";
                    break;
                }
            }
        }
        filesystem = initial || (filesystems.length > 0 ? filesystems[0].id : "");
        open();
    }

    LoafCard {
        Layout.fillWidth: true
        padding: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            LoafIcon {
                name: dlg.drive && dlg.drive.is_external ? "usb" : "hard-drive"
                size: 22
                color: theme.primary
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Text {
                    text: dlg.drive ? theme.resolveRustMessage(dlg.drive.name || "") : ""
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                    font.bold: true
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: dlg.targetDevice + " · " + dlg.formatBytes(dlg.targetBytes)
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                    Layout.fillWidth: true
                }
            }
        }
    }

    Text {
        visible: dlg.filesystems.length === 0
        Layout.fillWidth: true
        text: qsTr("No filesystem tools were found. Install UDisks2 and the tools for the filesystem you want to use.")
        color: theme.danger
        font.pixelSize: theme.fs(12)
        wrapMode: Text.WordWrap
    }

    Text {
        visible: dlg.hasPartition
        text: qsTr("Format target")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    LoafSelect {
        visible: dlg.hasPartition
        Layout.fillWidth: true
        options: dlg.targetOptions
        value: dlg.wholeDisk ? "disk" : "partition"
        accessibleName: qsTr("Format target")
        onSelected: function (value) {
            dlg.wholeDisk = value === "disk";
            dlg.table = "gpt";
            eraseCheck.checked = false;
            confirmCheck.checked = false;
        }
    }

    Text {
        text: qsTr("Filesystem")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    LoafSelect {
        Layout.fillWidth: true
        options: dlg.filesystemOptions
        value: dlg.filesystem
        placeholder: qsTr("Choose a filesystem")
        accessibleName: qsTr("Filesystem")
        onSelected: function (value) {
            dlg.filesystem = value;
            if (labelField.text.length > dlg.labelLimit)
                labelField.text = labelField.text.substring(0, dlg.labelLimit);
            confirmCheck.checked = false;
        }
    }

    Text {
        visible: dlg.wholeDisk
        text: qsTr("Partition table")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    LoafSelect {
        visible: dlg.wholeDisk
        Layout.fillWidth: true
        options: [
            { value: "gpt", label: qsTr("GPT (recommended)") },
            { value: "dos", label: qsTr("MBR / DOS (legacy)") }
        ]
        value: dlg.table
        accessibleName: qsTr("Partition table")
        onSelected: function (value) {
            dlg.table = value;
            confirmCheck.checked = false;
        }
    }

    Text {
        visible: dlg.wholeDisk
        text: qsTr("Partition size")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    RowLayout {
        visible: dlg.wholeDisk
        Layout.fillWidth: true
        spacing: 8

        LoafSelect {
            Layout.fillWidth: true
            options: [
                { value: "full", label: qsTr("Use entire drive") },
                { value: "custom", label: qsTr("Custom size") }
            ]
            value: dlg.customSize ? "custom" : "full"
            accessibleName: qsTr("Partition size")
            onSelected: function (value) {
                dlg.customSize = value === "custom";
                confirmCheck.checked = false;
            }
        }

        LoafTextField {
            id: sizeField
            visible: dlg.customSize
            Layout.preferredWidth: 120
            placeholderText: qsTr("GiB")
            inputMethodHints: Qt.ImhFormattedNumbersOnly
            validator: DoubleValidator { bottom: 0.1; decimals: 2 }
        }
    }

    Text {
        text: qsTr("Label (optional)")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    LoafTextField {
        id: labelField
        Layout.fillWidth: true
        maximumLength: dlg.labelLimit
        placeholderText: dlg.currentFilesystem
            ? qsTr("Up to %1 characters").arg(dlg.labelLimit)
            : qsTr("Drive label")
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: warningText.implicitHeight + 24
        radius: theme.radiusM
        color: theme.dangerContainer
        RowLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 10
            LoafIcon { name: "warning"; size: 18; color: theme.danger }
            Text {
                id: warningText
                Layout.fillWidth: true
                text: dlg.wholeDisk
                    ? qsTr("The partition table on %1 will be recreated and every partition on it will be erased.").arg(dlg.targetDevice)
                    : qsTr("Everything on %1 will be permanently erased.").arg(dlg.targetDevice)
                color: theme.danger
                font.pixelSize: theme.fs(12)
                wrapMode: Text.WordWrap
            }
        }
    }

    LoafCheckBox {
        id: encryptCheck
        Layout.fillWidth: true
        text: qsTr("Encrypt with password (LUKS2)")
        checked: dlg.encryptVolume
        onToggled: {
            dlg.encryptVolume = checked;
            if (!checked) {
                encryptPassField.text = "";
                encryptConfirmField.text = "";
            }
            confirmCheck.checked = false;
        }
    }

    ColumnLayout {
        visible: dlg.encryptVolume
        Layout.fillWidth: true
        spacing: 6

        LoafTextField {
            id: encryptPassField
            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: qsTr("Encryption passphrase")
        }

        LoafTextField {
            id: encryptConfirmField
            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: qsTr("Confirm passphrase")
        }

        Text {
            visible: dlg.passphraseMismatch
            text: qsTr("The passphrases don't match")
            color: theme.danger
            font.pixelSize: theme.fs(11)
        }
    }

    LoafCheckBox {
        id: autoRemountCheck
        Layout.fillWidth: true
        text: qsTr("Mount drive after formatting")
        checked: dlg.autoRemount
        onToggled: dlg.autoRemount = checked
    }

    LoafCheckBox {
        id: eraseCheck
        Layout.fillWidth: true
        text: qsTr("Overwrite the drive with zeros first (slower)")
    }

    LoafCheckBox {
        id: confirmCheck
        Layout.fillWidth: true
        text: qsTr("I understand that all data on %1 will be erased").arg(dlg.targetDevice)
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: dlg.close() }
        LoafButton {
            text: qsTr("Format")
            icon: "eraser"
            variant: "danger"
            enabled: dlg.filesystems.length > 0 && dlg.filesystem.length > 0
                && dlg.passphraseValid && confirmCheck.checked && !core.busy
                && (!dlg.wholeDisk || !dlg.customSize || Number(sizeField.text.replace(",", ".")) > 0)
            onClicked: {
                if (!dlg.drive || !dlg.targetDevice)
                    return;
                var sizeBytes = 0;
                if (dlg.wholeDisk && dlg.customSize) {
                    var gib = Number(sizeField.text.replace(",", "."));
                    if (isFinite(gib) && gib > 0)
                        sizeBytes = Math.floor(gib * 1024 * 1024 * 1024);
                }
                var passphrase = dlg.encryptVolume ? encryptPassField.text : "";
                encryptPassField.text = "";
                encryptConfirmField.text = "";
                core.format_drive(dlg.device, dlg.disk, dlg.cryptDevice, dlg.wholeDisk,
                                  dlg.filesystem, labelField.text, dlg.table, eraseCheck.checked,
                                  sizeBytes, passphrase, dlg.autoRemount);
                dlg.close();
            }
        }
    }
}
