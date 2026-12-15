import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// "Sync with Syncthing…": checks Syncthing, then asks which devices get the
// folder, adds it, and shows that it's syncing.
LoafDialog {
    id: dialog

    property string phase: "loading" // loading, off, already, form, saving, done, error
    property string path: ""
    property string errorText: ""
    property var info: ({})
    property var picked: []
    property var existing: null
    property bool starting: false

    readonly property var devices: info.devices || []
    readonly property string folderName: path.split("/").filter(function (s) { return s.length > 0; }).pop() || path

    title: phase === "loading" ? qsTr("Checking Syncthing")
        : phase === "off" ? qsTr("Syncthing is off")
        : phase === "already" ? qsTr("Already syncing")
        : phase === "saving" ? qsTr("Adding folder")
        : phase === "done" ? qsTr("Syncing")
        : phase === "error" ? qsTr("Couldn't add folder")
        : qsTr("Sync with Syncthing")
    dialogWidth: 420
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function openFor(p) {
        path = p;
        picked = [];
        existing = null;
        errorText = "";
        phase = "loading";
        open();
        core.syncthing_overview();
    }

    function take(json) {
        try { info = JSON.parse(json || "{}"); } catch (e) { info = {}; }
        if (phase === "saving") return;
        if (phase !== "loading") return;
        if (!info.running) { phase = "off"; return; }
        var folders = info.folders || [];
        for (var i = 0; i < folders.length; ++i) {
            var f = folders[i].path;
            if (dialog.path === f || dialog.path.indexOf(f + "/") === 0) {
                existing = folders[i];
                phase = "already";
                return;
            }
        }
        // Share with every device by default: that's why most people sync.
        picked = devices.map(function (d) { return d.id; });
        nameField.text = folderName;
        phase = "form";
    }

    function toggle(id) {
        var out = picked.slice();
        var i = out.indexOf(id);
        if (i >= 0) out.splice(i, 1); else out.push(id);
        picked = out;
    }

    function openSyncSettings() {
        close();
        window.settingsTab = 11;
        if (window.activeView !== "settings") window.openSettings();
    }

    Connections {
        target: core
        function onSyncthing_overview_ready(json) {
            if (dialog.visible) dialog.take(json);
        }
        function onSyncthing_action_done(action, error) {
            if (!dialog.visible) return;
            if (action === "start") {
                dialog.starting = false;
                dialog.phase = "loading";
                core.syncthing_overview();
            } else if (action === "add_folder" && dialog.phase === "saving") {
                if (error.length > 0) {
                    dialog.errorText = error;
                    dialog.phase = "error";
                } else {
                    dialog.phase = "done";
                }
            }
        }
    }

    // Loading and saving share the shape loader.
    ColumnLayout {
        visible: dialog.phase === "loading" || dialog.phase === "saving"
        Layout.fillWidth: true
        Layout.topMargin: 8
        Layout.bottomMargin: 8
        spacing: 18

        LoafShapeLoader {
            Layout.alignment: Qt.AlignHCenter
            running: parent.visible
        }
        Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            color: theme.textMuted
            font.pixelSize: theme.fs(14)
            text: dialog.phase === "saving" && dialog.starting
                ? qsTr("Starting Syncthing…")
                : dialog.phase === "saving"
                ? qsTr("Adding “%1” to Syncthing…").arg(nameField.text || dialog.folderName)
                : qsTr("Looking for Syncthing and your devices…")
        }
    }

    // The folder being synced, as a header for the other states.
    Rectangle {
        visible: dialog.phase === "form" || dialog.phase === "already" || dialog.phase === "done"
        Layout.fillWidth: true
        implicitHeight: folderRow.implicitHeight + 24
        radius: theme.radiusL
        color: theme.surfaceContainerHigh

        RowLayout {
            id: folderRow
            anchors.fill: parent
            anchors.margins: 12
            spacing: 14

            Item {
                Layout.preferredWidth: 44
                Layout.preferredHeight: 44
                MaterialShape {
                    anchors.fill: parent
                    shape: dialog.phase === "done" ? MaterialShape.Cookie12Sided : MaterialShape.Cookie9Sided
                    color: dialog.phase === "done" ? theme.primary : theme.primaryContainer
                    animationDuration: theme.animate ? 450 : 0
                    rotation: dialog.phase === "done" ? 45 : 0
                    Behavior on rotation { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }
                }
                LoafIcon {
                    anchors.centerIn: parent
                    size: 20
                    name: dialog.phase === "done" ? "check" : "folder-simple"
                    color: dialog.phase === "done" ? theme.primaryFg : theme.primaryContainerFg
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Text {
                    Layout.fillWidth: true
                    text: dialog.existing ? dialog.existing.label : (nameField.text || dialog.folderName)
                    color: theme.textMain
                    font.pixelSize: theme.fs(14)
                    font.weight: theme.fw(true)
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    text: dialog.path
                    color: theme.textMuted
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                }
            }
        }
    }

    // Choose devices.
    ColumnLayout {
        visible: dialog.phase === "form"
        Layout.fillWidth: true
        spacing: 12

        LoafTextField {
            id: nameField
            Layout.fillWidth: true
            placeholderText: qsTr("Name shown on other devices")
        }

        Text {
            text: dialog.devices.length > 0 ? qsTr("Share with") : qsTr("No other devices yet")
            color: theme.textMain
            font.pixelSize: theme.fs(13)
            font.weight: theme.fw(true)
        }
        Text {
            visible: dialog.devices.length === 0
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            text: qsTr("The folder will be watched on this computer. Add a device in Settings › Sync to share it.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }

        Flow {
            Layout.fillWidth: true
            spacing: 8
            Repeater {
                model: dialog.devices
                delegate: Rectangle {
                    id: chip
                    required property var modelData
                    readonly property bool on: dialog.picked.indexOf(modelData.id) >= 0
                    implicitWidth: chipRow.implicitWidth + 28
                    implicitHeight: 36
                    radius: on ? theme.radiusM : height / 2
                    color: on ? theme.secondaryContainer : "transparent"
                    border.width: on ? 0 : 1
                    border.color: theme.outlineAlpha(theme.outline)
                    scale: chipMouse.pressed ? 0.95 : 1.0
                    Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    Accessible.role: Accessible.CheckBox
                    Accessible.name: modelData.name
                    Accessible.checked: on

                    Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: 6
                        LoafIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            size: 16
                            name: chip.on ? "check" : "device-mobile"
                            color: chip.on ? theme.secondaryContainerFg : theme.textMuted
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: chip.modelData.name
                            color: chip.on ? theme.secondaryContainerFg : theme.textMain
                            font.pixelSize: theme.fs(13)
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 6; height: 6; radius: 3
                            color: chip.modelData.connected ? theme.primary : theme.outlineAlpha(theme.outline)
                        }
                    }
                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: dialog.toggle(chip.modelData.id)
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 4
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Cancel")
                variant: "text"
                onClicked: dialog.close()
            }
            LoafButton {
                text: qsTr("Start Syncing")
                icon: "arrows-clockwise"
                variant: "filled"
                onClicked: {
                    dialog.phase = "saving";
                    core.syncthing_manage("add_folder", JSON.stringify({
                        path: dialog.path, label: nameField.text, devices: dialog.picked
                    }));
                }
            }
        }
    }

    // Done, already synced, off, error: a line and a way on.
    Text {
        visible: dialog.phase === "done" || dialog.phase === "already" || dialog.phase === "off" || dialog.phase === "error"
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        color: dialog.phase === "error" ? theme.danger : theme.textMuted
        font.pixelSize: theme.fs(13)
        text: dialog.phase === "done"
            ? (dialog.picked.length > 0
                ? qsTr("It goes to the other devices once they accept it there.")
                : qsTr("It's watched on this computer. Share it from Settings › Sync."))
            : dialog.phase === "already"
                ? qsTr("This folder is already synced as “%1”.").arg(dialog.existing ? dialog.existing.label : "")
                : dialog.phase === "off"
                    ? (dialog.info.installed ? qsTr("Syncthing isn't running.") : qsTr("Syncthing isn't installed on this computer."))
                    : dialog.errorText
    }

    RowLayout {
        visible: dialog.phase !== "form" && dialog.phase !== "loading" && dialog.phase !== "saving"
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Open Sync Settings")
            variant: "text"
            visible: dialog.phase !== "off" || dialog.info.installed === true
            onClicked: dialog.openSyncSettings()
        }
        LoafButton {
            visible: dialog.phase === "off" && dialog.info.installed === true
            text: qsTr("Start Syncthing")
            icon: "play"
            variant: "filled"
            onClicked: { dialog.starting = true; dialog.phase = "saving"; core.syncthing_manage("start", "{}"); }
        }
        LoafButton {
            visible: dialog.phase !== "off" || dialog.info.installed !== true
            text: qsTr("Done")
            variant: "filled"
            onClicked: dialog.close()
        }
    }
}
