import QtQuick
import QtQuick.Layouts
import app.loaf

Rectangle {
    id: root

    readonly property var details: {
        if (typeof core === "undefined" || !core || !core.update_details_json) return ({});
        try { return JSON.parse(core.update_details_json); } catch (e) { return ({}); }
    }
    readonly property bool checked: !!details.checked
    readonly property var conflicts: Array.isArray(details.conflicts) ? details.conflicts : []
    readonly property var backup: (details.backup && typeof details.backup === "object") ? details.backup : null
    readonly property string stateName: typeof details.state === "string" ? details.state : ""

    readonly property bool hasStatus: (typeof core !== "undefined" && core)
        && ((!core.update_supported && checked)
            || core.update_busy
            || core.update_status.length > 0
            || conflicts.length > 0
            || backup !== null)

    visible: hasStatus
    Layout.fillWidth: true
    Layout.minimumWidth: 0
    Layout.topMargin: 8
    radius: theme.radiusM
    color: theme.backdropSurface(theme.surfaceContainerHigh)
    border.width: 1
    border.color: stateName === "failed" ? theme.danger : theme.outlineAlpha(theme.borderSubtle)
    implicitHeight: statusCol.implicitHeight + 20

    ColumnLayout {
        id: statusCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 10
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: 8

            LoafIcon {
                name: (typeof core !== "undefined" && core && core.update_busy)
                    ? "arrow-clockwise"
                    : (root.stateName === "succeeded" ? "check-circle" : (root.stateName === "failed" ? "warning" : "info"))
                size: 16
                color: root.stateName === "failed" ? theme.danger : (root.stateName === "succeeded" ? theme.primary : theme.textMuted)
                Layout.alignment: Qt.AlignTop
            }

            Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: (typeof core !== "undefined" && core) ? core.update_status : ""
                textFormat: Text.PlainText
                color: root.stateName === "failed" ? theme.danger : theme.textMain
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
                Accessible.role: Accessible.StaticText
                Accessible.name: text
            }
        }

        Text {
            visible: root.conflicts.length > 0
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            text: qsTr("Conflicting paths:\n") + root.conflicts.map(function(p) { return "• " + p; }).join("\n")
            textFormat: Text.PlainText
            color: theme.danger
            font.pixelSize: theme.fs(11)
            wrapMode: Text.WrapAnywhere
            Accessible.role: Accessible.StaticText
            Accessible.name: text
        }

        Text {
            visible: root.backup !== null
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            text: {
                if (!root.backup) return "";
                var parts = [];
                if (root.backup.stash_oid) parts.push(qsTr("Backup stash: %1").arg(root.backup.stash_oid));
                if (root.backup.stash_marker) parts.push(qsTr("Marker: %1").arg(root.backup.stash_marker));
                if (root.backup.journal_path) parts.push(qsTr("Journal: %1").arg(root.backup.journal_path));
                if (root.backup.source_root) parts.push(qsTr("Source: %1").arg(root.backup.source_root));
                return parts.join("\n");
            }
            textFormat: Text.PlainText
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            wrapMode: Text.WrapAnywhere
            Accessible.role: Accessible.StaticText
            Accessible.name: text
        }
    }
}
