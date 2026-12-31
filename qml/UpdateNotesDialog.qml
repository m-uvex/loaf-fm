import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

LoafDialog {
    id: dlg

    property string version: ""
    property string notes: ""
    property string releaseUrl: ""
    // Opened by hand, as opposed to by itself after an update.
    property bool requested: false
    property string fetchState: "ready"
    property string fetchMessage: ""

    title: qsTr("What's new")
    dialogWidth: Math.min(window.width - 48, 1100)
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function showFor(newVersion, changes, url) {
        requested = false;
        fetchState = "ready";
        version = newVersion;
        notes = changes;
        releaseUrl = url || "";
        open();
    }

    function showCurrent() {
        requested = true;
        notes = "";
        releaseUrl = "";
        fetchState = "loading";
        core.fetch_release_notes();
        refresh();
        open();
    }

    function refresh() {
        var status = {};
        try {
            status = JSON.parse(core.update_status_json() || "{}");
        } catch (e) {
            return;
        }
        version = status.label || Qt.application.version;
        fetchState = status.notes_state || "loading";
        fetchMessage = status.notes_message || "";
        notes = status.notes || "";
        releaseUrl = status.notes_url || "";
    }

    Timer {
        interval: 500
        repeat: true
        running: dlg.visible && dlg.fetchState === "loading"
        onTriggered: dlg.refresh()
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
                name: "sparkle"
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
                text: dlg.requested
                    ? qsTr("What changed in the version you are running")
                    : qsTr("The update is installed. Here is what changed.")
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                font.family: theme.fontFamily
                wrapMode: Text.Wrap
            }
        }
    }

    LoafShapeLoader {
        visible: dlg.fetchState === "loading"
        running: visible
        Layout.alignment: Qt.AlignHCenter
    }

    Text {
        visible: dlg.fetchState === "none" || dlg.fetchState === "error"
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        text: dlg.fetchState === "error" ? dlg.fetchMessage : qsTr("No notes were published for this version.")
        color: theme.textMuted
        font.pixelSize: theme.fs(14)
        font.family: theme.fontFamily
        wrapMode: Text.Wrap
    }

    Flickable {
        id: notesFlick
        visible: dlg.fetchState === "ready"
        Layout.fillWidth: true
        // Leaves room for the title, the header and the buttons.
        Layout.preferredHeight: Math.min(notesView.implicitHeight, Math.max(160, dlg.maximumHeight - 240))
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
            visible: dlg.releaseUrl.length > 0
            text: qsTr("View on GitHub")
            icon: "github-logo"
            variant: "text"
            onClicked: Qt.openUrlExternally(dlg.releaseUrl)
        }
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Got it")
            icon: "check"
            variant: "filled"
            onClicked: dlg.close()
        }
    }
}
