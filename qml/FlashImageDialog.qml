import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

LoafDialog {
    id: dlg

    title: qsTr("Flash image to USB")
    dialogWidth: Math.min(window.width - 48, 520)

    property string imagePath: ""
    property string selectedDisk: ""
    property bool eraseConfirmed: false
    property bool verifyAfterWrite: true
    property bool ejectWhenFinished: true

    readonly property string imageName: imagePath.split("/").pop()
    readonly property var targets: {
        var all = [];
        try {
            all = JSON.parse(core.flash_targets_json || "[]");
        } catch (error) {
            console.warn("FlashImageDialog: could not read USB drive list: " + error);
            return [];
        }
        var result = [];
        for (var i = 0; i < all.length; ++i) {
            var drive = all[i];
            if (!drive || typeof drive.device !== "string" || !drive.device.startsWith("/dev/"))
                continue;
            result.push({
                disk: drive.device,
                name: drive.name || drive.model || drive.device,
                size: Number(drive.size_bytes) || 0,
                mounted: drive.is_mounted === true
            });
        }
        return result;
    }

    readonly property var selectedTarget: {
        for (var i = 0; i < targets.length; ++i) {
            if (targets[i].disk === selectedDisk)
                return targets[i];
        }
        return null;
    }

    function showFor(path) {
        imagePath = path;
        selectedDisk = "";
        eraseConfirmed = false;
        verifyAfterWrite = true;
        ejectWhenFinished = true;
        core.load_drives();
        open();
    }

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

    onTargetsChanged: {
        if (visible && !selectedDisk && targets.length > 0)
            selectedDisk = targets[0].disk;
    }
    onOpened: {
        if (!selectedDisk && targets.length > 0)
            selectedDisk = targets[0].disk;
    }

    LoafCard {
        Layout.fillWidth: true
        padding: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            LoafIcon { name: "file-iso"; size: 22; color: theme.primary }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Text {
                    text: dlg.imageName
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                    font.bold: true
                    elide: Text.ElideMiddle
                    Layout.fillWidth: true
                }
                Text {
                    text: dlg.imagePath
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                    Layout.fillWidth: true
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Text {
            text: qsTr("USB drive")
            color: theme.textMain
            font.pixelSize: theme.fs(13)
            font.bold: true
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Refresh")
            icon: "arrow-clockwise"
            variant: "text"
            onClicked: core.load_drives()
        }
    }

    ListView {
        id: targetList
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(contentHeight, 190)
        visible: dlg.targets.length > 0
        clip: true
        spacing: 6
        model: dlg.targets

        delegate: Rectangle {
            required property var modelData
            width: targetList.width
            height: 58
            radius: theme.radiusM
            color: dlg.selectedDisk === modelData.disk ? theme.secondaryContainer : theme.surfaceContainerLow
            border.width: dlg.selectedDisk === modelData.disk ? 2 : 1
            border.color: dlg.selectedDisk === modelData.disk ? theme.primary : theme.outlineAlpha(theme.borderSubtle)

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 10
                LoafIcon {
                    name: "usb"
                    size: 18
                    color: dlg.selectedDisk === modelData.disk ? theme.primary : theme.textMuted
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        text: modelData.name
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        font.bold: true
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Text {
                        text: modelData.disk + " · " + dlg.formatBytes(modelData.size)
                              + (modelData.mounted ? " · " + qsTr("mounted") : "")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }
                LoafIcon {
                    visible: dlg.selectedDisk === modelData.disk
                    name: "check-circle"
                    size: 18
                    color: theme.primary
                }
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    dlg.selectedDisk = modelData.disk;
                    dlg.eraseConfirmed = false;
                }
            }
            Accessible.role: Accessible.ListItem
            Accessible.name: modelData.name + " " + modelData.disk
            Accessible.selected: dlg.selectedDisk === modelData.disk
        }
    }

    Text {
        visible: dlg.targets.length === 0
        Layout.fillWidth: true
        text: qsTr("No removable USB drives found. Connect a drive, then refresh.")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        wrapMode: Text.WordWrap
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
                text: dlg.selectedTarget
                    ? qsTr("Everything on %1 will be permanently erased. The drive will be unmounted before writing.")
                        .arg(dlg.selectedTarget.disk)
                    : qsTr("Flashing permanently erases the selected drive.")
                color: theme.danger
                font.pixelSize: theme.fs(12)
                wrapMode: Text.WordWrap
            }
        }
    }

    LoafCheckBox {
        Layout.fillWidth: true
        text: qsTr("Verify image after writing (SHA-256)")
        checked: dlg.verifyAfterWrite
        onToggled: dlg.verifyAfterWrite = checked
    }

    LoafCheckBox {
        Layout.fillWidth: true
        text: qsTr("Eject drive when finished")
        checked: dlg.ejectWhenFinished
        onToggled: dlg.ejectWhenFinished = checked
    }

    LoafCheckBox {
        Layout.fillWidth: true
        enabled: dlg.selectedTarget !== null
        text: dlg.selectedTarget
            ? qsTr("I understand that all data on %1 will be erased").arg(dlg.selectedTarget.disk)
            : qsTr("I understand that all data on the drive will be erased")
        checked: dlg.eraseConfirmed
        onToggled: dlg.eraseConfirmed = checked
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: dlg.close() }
        LoafButton {
            text: qsTr("Erase and Flash")
            icon: "usb"
            variant: "danger"
            enabled: dlg.selectedTarget !== null && dlg.eraseConfirmed && !core.busy
            onClicked: {
                var target = dlg.selectedTarget;
                if (!target)
                    return;
                core.flash_drive(dlg.imagePath, target.disk, dlg.verifyAfterWrite, dlg.ejectWhenFinished);
                dlg.close();
            }
        }
    }
}
