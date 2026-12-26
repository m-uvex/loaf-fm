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
    dialogWidth: Math.min(window.width - 80, 560)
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
                font.pixelSize: theme.fs(17)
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
        font.pixelSize: theme.fs(13)
        font.family: theme.fontFamily
        wrapMode: Text.Wrap
    }

    LoafCard {
        visible: dlg.fetchState === "ready"
        Layout.fillWidth: true
        padding: 16

        ScrollView {
            id: notesScroll
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(notesText.implicitHeight, Math.max(160, window.height * 0.46))
            contentWidth: availableWidth
            clip: true
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 4 }

            Text {
                id: notesText
                width: notesScroll.availableWidth
                // Markdown text ignores linkColor, which leaves links dark blue.
                text: dlg.notes.replace(/\[([^\]\[]+)\]\(([^)\s]+)\)/g,
                    '[<font color="' + theme.primary + '">$1</font>]($2)')
                textFormat: Text.MarkdownText
                color: theme.textMain
                linkColor: theme.primary
                font.pixelSize: theme.fs(13)
                font.family: theme.fontFamily
                lineHeight: 1.35
                wrapMode: Text.Wrap
                onLinkActivated: function(link) { Qt.openUrlExternally(link); }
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
