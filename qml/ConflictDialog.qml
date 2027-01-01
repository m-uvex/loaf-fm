import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Shown when pasting / dropping onto names that already exist.
LoafDialog {
    id: dlg
    title: conflicts.length === 1
        ? qsTr("“%1” already exists").arg(conflicts[0].name)
        : qsTr("%n item(s) already exist", "", conflicts.length)
    dialogWidth: Math.min(window.width - 80, 480)

    property var conflicts: []
    property var resolutions: []
    property var paths: []
    property string dest: ""
    property string mode: "copy"
    property bool fromCut: false
    // -1 selects "All conflicts" in the review dropdown.
    property int reviewIndex: 0
    readonly property bool allSelected: conflicts.length > 1 && reviewIndex < 0
    readonly property var reviewed: conflicts.length > 0
        ? conflicts[Math.max(0, Math.min(reviewIndex, conflicts.length - 1))]
        : ({})
    readonly property string allResolution: {
        if (resolutions.length === 0)
            return "";
        var first = resolutions[0];
        for (var i = 1; i < resolutions.length; ++i) {
            if (resolutions[i] !== first)
                return "";
        }
        return first;
    }
    readonly property string allLabel: resolutions.length === 0
        ? "" : (allResolution.length > 0 ? resolutionLabel(allResolution) : qsTr("Mixed"))
    readonly property string currentResolution: allSelected
        ? allResolution
        : (reviewIndex >= 0 && reviewIndex < resolutions.length
            ? resolutions[reviewIndex]
            : "rename")
    readonly property int replaceCount: {
        var n = 0;
        for (var i = 0; i < resolutions.length; ++i) {
            if (resolutions[i] === "overwrite")
                n++;
        }
        return n;
    }

    function resolutionLabel(value) {
        if (value === "skip")
            return qsTr("Skip");
        if (value === "overwrite")
            return qsTr("Replace");
        return qsTr("Keep Both");
    }

    function showFor(list, srcPaths, destDir, opMode, cut) {
        conflicts = list;
        resolutions = list.map(function() { return "rename"; });
        paths = srcPaths;
        dest = destDir;
        mode = opMode;
        fromCut = !!cut;
        reviewIndex = list.length > 1 ? -1 : 0;
        open();
    }

    function setResolution(value) {
        if (allSelected) {
            resolutions = conflicts.map(function() { return value; });
            return;
        }
        if (reviewIndex < 0 || reviewIndex >= conflicts.length)
            return;
        var next = resolutions.slice();
        next[reviewIndex] = value;
        resolutions = next;
    }

    function applyAll() {
        var bySource = {};
        for (var i = 0; i < conflicts.length; ++i)
            bySource[conflicts[i].src_path] = resolutions[i] || "rename";
        core.transfer_reviewed(JSON.stringify(paths), dest, mode, JSON.stringify(bySource), JSON.stringify(conflicts));
        close();
    }

    Text {
        Layout.fillWidth: true
        text: dlg.conflicts.length === 1
            ? (dlg.reviewed.is_dir && dlg.reviewed.src_is_dir
                ? qsTr("A folder with this name already exists. Replacing it removes its current contents.")
                : qsTr("An item with this name already exists in the destination."))
            : qsTr("Choose what to do with all of them or one at a time. Items without a conflict are transferred normally.")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        wrapMode: Text.Wrap
    }

    LoafSelect {
        Layout.fillWidth: true
        visible: dlg.conflicts.length > 1
        accessibleName: qsTr("Review conflict")
        options: {
            var opts = [{
                value: "-1",
                label: qsTr("All conflicts") + (dlg.allLabel.length > 0 ? " - " + dlg.allLabel : "")
            }];
            for (var i = 0; i < dlg.conflicts.length; ++i) {
                opts.push({
                    value: String(i),
                    label: (dlg.conflicts[i].name || "") + " - " + dlg.resolutionLabel(dlg.resolutions[i])
                });
            }
            return opts;
        }
        value: String(dlg.reviewIndex)
        onSelected: function(value) { dlg.reviewIndex = Number(value); }
    }

    // Side by side comparison of the currently selected conflict.
    RowLayout {
        visible: dlg.conflicts.length > 0 && !dlg.allSelected
        Layout.fillWidth: true
        spacing: 10
        Repeater {
            model: dlg.conflicts.length > 0 && !dlg.allSelected ? [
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

    LoafSegmented {
        Layout.fillWidth: true
        label: dlg.allSelected ? qsTr("All items") : qsTr("This item")
        options: [
            { value: "skip", label: qsTr("Skip") },
            { value: "rename", label: qsTr("Keep Both") },
            { value: "overwrite", label: qsTr("Replace") }
        ]
        value: dlg.currentResolution
        allowNone: true
        onSelected: function(value) { dlg.setResolution(value); }
    }

    // Replacing has no undo entry (src/core.rs only records undo pairs when
    // the destination is preserved), so say so before the destructive choice.
    Text {
        Layout.fillWidth: true
        visible: dlg.replaceCount > 0
        text: qsTr("Replacing permanently deletes the existing %n item(s). This cannot be undone.", "", dlg.replaceCount)
        color: theme.danger
        font.pixelSize: theme.fs(11)
        wrapMode: Text.Wrap
    }

    footer: RowLayout {
        Layout.fillWidth: true
        spacing: 8
        LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: dlg.close() }
        Item { Layout.fillWidth: true }
        LoafButton {
            id: applyBtn
            text: qsTr("Apply")
            variant: "filled"
            onClicked: dlg.applyAll()
        }
    }

    Component.onCompleted: {
        // Applying keeps every conflicting item by default, so it is safe to
        // start focused for keyboard users.
        if (applyBtn.enabled)
            applyBtn.forceActiveFocus();
    }
}
