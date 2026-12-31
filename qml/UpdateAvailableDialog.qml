import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

LoafDialog {
    id: dlg

    signal ignoreRequested(string updateVersion)
    signal laterRequested(string updateVersion)

    property string version: ""
    property string notes: ""
    property string releaseUrl: ""
    property string phase: "available"
    property string statusMessage: ""

    title: phase === "ready" ? qsTr("Update downloaded") : qsTr("Update available")
    dialogWidth: Math.min(window.width - 48, 1100)
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function showFor(newVersion, changes, url) {
        version = newVersion;
        notes = changes || "";
        releaseUrl = url || "";
        phase = "available";
        statusMessage = "";
        open();
    }

    function refreshStatus() {
        var status = {};
        try {
            status = JSON.parse(core.update_status_json() || "{}");
        } catch (e) {
            return;
        }
        if (status.state === "ready") {
            phase = "ready";
            statusMessage = status.message || qsTr("Restart Loaf to use the update.");
        } else if (status.state === "error") {
            phase = "error";
            statusMessage = status.message || qsTr("The update could not be installed.");
        } else if (status.state === "checking" || status.state === "downloading") {
            phase = "downloading";
            statusMessage = status.message || qsTr("Downloading the update…");
        }
    }

    Timer {
        interval: 500
        repeat: true
        running: dlg.visible && (dlg.phase === "downloading" || dlg.phase === "available")
        onTriggered: dlg.refreshStatus()
    }

    LoafShapeLoader {
        visible: dlg.phase === "downloading"
        running: visible
        Layout.alignment: Qt.AlignHCenter
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 14

        Item {
            Layout.preferredWidth: 56
            Layout.preferredHeight: 56

            MaterialShape {
                anchors.centerIn: parent
                width: 56
                height: 56
                shape: MaterialShape.Sunny
                color: theme.primaryContainer
                animationDuration: theme.animate ? 450 : 0
            }
            LoafIcon {
                anchors.centerIn: parent
                name: phase === "ready" ? "check" : "download-simple"
                size: 26
                color: theme.primaryContainerFg
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 3

            Text {
                Layout.fillWidth: true
                text: dlg.version.indexOf("Nightly") === 0
                    ? dlg.version
                    : qsTr("Loaf %1").arg(dlg.version)
                color: theme.textMain
                font.pixelSize: theme.fs(16)
                font.bold: true
                font.weight: theme.fw(true)
                font.family: theme.fontFamily
                elide: Text.ElideRight
            }
            Text {
                Layout.fillWidth: true
                text: dlg.phase === "ready"
                    ? qsTr("The update is ready. Restart Loaf to use it.")
                    : dlg.phase === "error"
                        ? dlg.statusMessage
                        : dlg.phase === "downloading"
                            ? dlg.statusMessage
                            : qsTr("A newer version is available. Here's what's new.")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                font.family: theme.fontFamily
                wrapMode: Text.Wrap
            }
        }
    }

    Text {
        visible: dlg.notes.trim().length === 0
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        text: qsTr("No release notes were published for this version.")
        color: theme.textMuted
        font.pixelSize: theme.fs(14)
        font.family: theme.fontFamily
        wrapMode: Text.Wrap
    }

    Flickable {
        id: notesFlick
        visible: dlg.notes.trim().length > 0
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(notesView.implicitHeight, Math.max(140, dlg.maximumHeight - 260))
        contentWidth: width
        contentHeight: notesView.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 4 }

        ReleaseNotesView {
            id: notesView
            width: notesFlick.width - 10
            notes: dlg.notes
            flick: notesFlick
            onNotesChanged: notesFlick.contentY = 0
            onLinkActivated: function(link) {
                if (/^(https?:|mailto:)/i.test(link))
                    Qt.openUrlExternally(link);
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        LoafButton {
            visible: dlg.phase === "available" || dlg.phase === "error"
            text: qsTr("Ignore this version")
            variant: "text"
            onClicked: {
                dlg.ignoreRequested(dlg.version);
                dlg.close();
            }
        }
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Later")
            variant: "tonal"
            onClicked: {
                dlg.laterRequested(dlg.version);
                dlg.close();
            }
        }
        LoafButton {
            visible: dlg.phase === "available"
            text: qsTr("Update now")
            icon: "download-simple"
            variant: "filled"
            onClicked: {
                dlg.phase = "downloading";
                core.start_update(true);
                dlg.refreshStatus();
            }
        }
        LoafButton {
            visible: dlg.phase === "ready"
            text: qsTr("View on GitHub")
            icon: "github-logo"
            variant: "text"
            onClicked: if (dlg.releaseUrl.length > 0) Qt.openUrlExternally(dlg.releaseUrl)
        }
    }
}
