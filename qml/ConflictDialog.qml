import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Shown when pasting / dropping onto names that already exist.
LoafDialog {
    id: dlg
    title: conflicts.length === 1 ? qsTr("Replace “%1”?").arg(conflicts[0].name) : qsTr("%n item(s) already exist", "", conflicts.length)
    dialogWidth: Math.min(window.width - 80, 480)

    property var conflicts: []
    property var paths: []
    property string dest: ""
    property string mode: "copy"
    property bool fromCut: false
    property int reviewIndex: 0
    readonly property var reviewed: conflicts.length > 0
        ? conflicts[Math.max(0, Math.min(reviewIndex, conflicts.length - 1))]
        : ({})

    function showFor(list, srcPaths, destDir, opMode, cut) {
        conflicts = list;
        paths = srcPaths;
        dest = destDir;
        mode = opMode;
        fromCut = !!cut;
        reviewIndex = 0;
        open();
    }

    function apply(resolution) {
        core.transfer_reviewed(JSON.stringify(paths), dest, mode, resolution, JSON.stringify(conflicts));
        close();
    }

    LoafSelect {
        Layout.fillWidth: true
        visible: dlg.conflicts.length > 1
        accessibleName: qsTr("Review conflict")
        options: dlg.conflicts.map(function(item, index) {
            return { value: String(index), label: item.name || "" };
        })
        value: String(dlg.reviewIndex)
        onSelected: function(value) { dlg.reviewIndex = Number(value); }
    }

    Text {
        Layout.fillWidth: true
        text: dlg.conflicts.length === 1
            ? (dlg.reviewed.is_dir && dlg.reviewed.src_is_dir
                ? qsTr("A folder with this name already exists. Replacing it removes its current contents.")
                : qsTr("An item with this name already exists in the destination."))
            : qsTr("Choose what to do with all of them. Items without a conflict are transferred normally.")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    // Side by side comparison of the currently selected conflict.
    RowLayout {
        visible: dlg.conflicts.length > 0
        Layout.fillWidth: true
        spacing: 10
        Repeater {
            model: dlg.conflicts.length > 0 ? [
                {
                    title: qsTr("Existing"),
                    path: dlg.reviewed.dest_path || dlg.reviewed.name || "",
                    size: dlg.reviewed.dest_size,
                    date: dlg.reviewed.dest_modified,
                    dir: dlg.reviewed.is_dir
                },
                {
                    title: qsTr("Incoming"),
                    path: dlg.reviewed.src_path || dlg.reviewed.name || "",
                    size: dlg.reviewed.src_size,
                    date: dlg.reviewed.src_modified,
                    dir: dlg.reviewed.src_is_dir
                }
            ] : []
            delegate: Rectangle {
                id: card
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                implicitHeight: cardDetails.implicitHeight + 24
                radius: theme.radiusM
                color: theme.surfaceContainer
                RowLayout {
                    id: cardDetails
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10
                    LoafIcon { name: card.modelData.dir ? "folder" : "file"; size: 22; color: theme.primary }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        Text { text: card.modelData.title; color: theme.textMain; font.pixelSize: theme.fs(12); font.bold: true }
                        Text {
                            Layout.fillWidth: true
                            text: card.modelData.path || ""
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                            color: theme.textMain
                            font.pixelSize: theme.fs(11)
                        }
                        Text {
                            text: card.modelData.dir ? qsTr("Folder") : (card.modelData.size || "-")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                        }
                        Text {
                            text: theme.relativeTime(card.modelData.date || 0)
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                        }
                    }
                }
            }
        }
    }

    // Replacing has no undo entry (src/core.rs only records undo pairs when
    // the destination is preserved), so say so before the destructive choice.
    Text {
        Layout.fillWidth: true
        visible: dlg.conflicts.length > 0
        text: qsTr("Replacing permanently deletes the existing %n item(s). This cannot be undone.", "", conflicts.length)
        color: theme.danger
        font.pixelSize: theme.fs(11)
        wrapMode: Text.Wrap
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8
        LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: dlg.close() }
        Item { Layout.fillWidth: true }
        LoafButton { text: qsTr("Skip"); variant: "tonal"; onClicked: dlg.apply("skip") }
        LoafButton {
            id: keepBoth
            text: qsTr("Keep Both")
            variant: "filled"
            onClicked: dlg.apply("rename")
        }
        LoafButton {
            text: dlg.conflicts.length > 1 ? qsTr("Replace All") : qsTr("Replace")
            variant: "danger"
            Accessible.name: qsTr("Replace and permanently delete existing items")
            onClicked: dlg.apply("overwrite")
        }
    }

    Component.onCompleted: {
        // Default focus on the non-destructive action for keyboard users.
        if (keepBoth.enabled)
            keepBoth.forceActiveFocus();
    }
}
