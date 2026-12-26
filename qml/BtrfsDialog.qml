import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

LoafDialog {
    id: dlg

    title: qsTr("Btrfs Subvolumes")
    dialogWidth: Math.min(window.width - 48, 560)

    property var drive: null
    property string mountPoint: ""
    property var subvolumes: []
    property string error: ""
    property string selectedPath: ""
    property string snapshotSource: ""
    property bool loading: false

    readonly property var snapshotOptions: [{
        value: "",
        label: qsTr("Current subvolume (%1)").arg(mountPoint)
    }].concat(subvolumes.map(function (subvolume) {
        return { value: subvolume.path, label: subvolume.path };
    }))

    function suggestedName() {
        return "snapshot-" + Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss");
    }

    function refresh() {
        if (mountPoint.length === 0)
            return;
        loading = true;
        core.btrfs_subvolumes(mountPoint);
    }

    function applyResult(result) {
        loading = false;
        error = result.error || "";
        subvolumes = Array.isArray(result.subvolumes) ? result.subvolumes : [];
        if (selectedPath.length > 0 && !subvolumes.some(function (subvolume) {
                return subvolume.path === selectedPath;
            })) {
            selectedPath = "";
            deleteCheck.checked = false;
        }
        if (snapshotSource.length > 0 && !subvolumes.some(function (subvolume) {
                return subvolume.path === snapshotSource;
            })) {
            snapshotSource = "";
        }
    }

    function showFor(d) {
        drive = d || null;
        mountPoint = d && d.mount_point ? d.mount_point : "";
        selectedPath = "";
        snapshotSource = "";
        error = "";
        subvolumes = [];
        subName.text = "";
        snapName.text = suggestedName();
        deleteCheck.checked = false;
        open();
        refresh();
    }

    LoafCard {
        Layout.fillWidth: true
        padding: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            LoafIcon { name: "tree-structure"; size: 22; color: theme.primary }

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
                    text: dlg.mountPoint
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                    Layout.fillWidth: true
                }
            }

            LoafButton {
                text: qsTr("Refresh")
                icon: "arrow-clockwise"
                variant: "text"
                enabled: !dlg.loading
                onClicked: dlg.refresh()
            }
        }
    }

    Text {
        visible: dlg.error.length > 0
        Layout.fillWidth: true
        text: dlg.error
        color: theme.danger
        font.pixelSize: theme.fs(12)
        wrapMode: Text.WordWrap
    }

    Text {
        visible: dlg.loading && dlg.subvolumes.length === 0
        Layout.fillWidth: true
        text: qsTr("Reading subvolumes…")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }

    ListView {
        id: subvolumeList
        Layout.fillWidth: true
        Layout.preferredHeight: Math.max(48, Math.min(contentHeight, 168))
        clip: true
        spacing: 4
        model: dlg.subvolumes

        delegate: Rectangle {
            required property var modelData
            width: subvolumeList.width
            height: 48
            radius: theme.radiusM
            color: dlg.selectedPath === modelData.path ? theme.secondaryContainer : theme.surfaceContainerLow
            border.width: dlg.selectedPath === modelData.path ? 2 : 1
            border.color: dlg.selectedPath === modelData.path ? theme.primary : theme.outlineAlpha(theme.borderSubtle)

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 10

                LoafIcon {
                    name: "tree-structure"
                    size: 18
                    color: dlg.selectedPath === modelData.path ? theme.primary : theme.textMuted
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    Text {
                        text: modelData.path
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        font.bold: true
                        elide: Text.ElideMiddle
                        Layout.fillWidth: true
                    }
                    Text {
                        text: qsTr("ID %1 · generation %2").arg(modelData.id || "?").arg(modelData.generation || "?")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(11)
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    dlg.selectedPath = modelData.path;
                    deleteCheck.checked = false;
                }
            }
            Accessible.role: Accessible.ListItem
            Accessible.name: modelData.path
            Accessible.selected: dlg.selectedPath === modelData.path
        }
    }

    Text {
        visible: !dlg.loading && dlg.error.length === 0 && dlg.subvolumes.length === 0
        Layout.fillWidth: true
        text: qsTr("No nested subvolumes yet. Create one below, or take a snapshot of a subvolume.")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        wrapMode: Text.WordWrap
    }

    Text {
        text: qsTr("New subvolume")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        LoafTextField {
            id: subName
            Layout.fillWidth: true
            placeholderText: qsTr("Name")
            maximumLength: 255
        }
        LoafButton {
            text: qsTr("Create")
            variant: "tonal"
            icon: "stack-plus"
            enabled: subName.text.trim().length > 0 && !core.busy
            onClicked: {
                core.btrfs_action(dlg.mountPoint, "create", subName.text.trim(), "");
                subName.text = "";
            }
        }
    }

    Text {
        text: qsTr("Snapshot")
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        font.bold: true
    }

    LoafSelect {
        Layout.fillWidth: true
        options: dlg.snapshotOptions
        value: dlg.snapshotSource
        accessibleName: qsTr("Snapshot source")
        onSelected: function (value) { dlg.snapshotSource = value; }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        LoafTextField {
            id: snapName
            Layout.fillWidth: true
            placeholderText: qsTr("Snapshot name")
            maximumLength: 255
        }
        LoafButton {
            text: qsTr("Snapshot")
            variant: "tonal"
            icon: "clock-counter-clockwise"
            enabled: snapName.text.trim().length > 0 && !core.busy
            onClicked: {
                core.btrfs_action(dlg.mountPoint, "snapshot", snapName.text.trim(), dlg.snapshotSource);
                snapName.text = dlg.suggestedName();
            }
        }
    }

    LoafCheckBox {
        id: deleteCheck
        Layout.fillWidth: true
        enabled: dlg.selectedPath.length > 0
        text: dlg.selectedPath.length > 0
            ? qsTr("I understand that deleting “%1” is permanent").arg(dlg.selectedPath)
            : qsTr("Select a subvolume to delete")
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        LoafButton {
            text: qsTr("Delete Selected")
            icon: "trash"
            variant: "danger"
            enabled: dlg.selectedPath.length > 0 && deleteCheck.checked && !core.busy
            onClicked: {
                core.btrfs_action(dlg.mountPoint, "delete", dlg.selectedPath, "");
                dlg.selectedPath = "";
                deleteCheck.checked = false;
            }
        }
        Item { Layout.fillWidth: true }
        LoafButton { text: qsTr("Close"); variant: "text"; onClicked: dlg.close() }
    }

    Connections {
        target: core
        ignoreUnknownSignals: true
        function onOperation_finished(kind, ok, resultJson) {
            if (kind !== "drive" || !dlg.visible)
                return;
            try {
                var result = JSON.parse(resultJson);
                if (!result)
                    return;
                if (result.btrfs_list && result.mount === dlg.mountPoint)
                    dlg.applyResult(result);
                else if (result.btrfs)
                    dlg.refresh();
            } catch (e) {
            }
        }
    }
}
