import QtQuick
import QtQuick.Layouts
import app.loaf

// StatusBar -- fixed 30px strip below the panes: item/selection counts, free
// space, Undo/Redo and a host button for the notification center. Text is
// refreshed from change signals through Qt.callLater, never from a circular
// height/width binding (CONTRIBUTING.md:157-160).
Item {
    id: bar

    Layout.fillWidth: true
    Layout.preferredHeight: 30
    Layout.minimumHeight: 30
    Layout.maximumHeight: 30
    Layout.leftMargin: 20
    Layout.rightMargin: 20
    Layout.bottomMargin: 10
    implicitHeight: 30

    signal notificationClicked()

    property string itemText: ""
    property string selectionText: ""
    property string freeText: ""
    property bool canUndo: false
    property bool canRedo: false
    property string undoText: ""
    property string redoText: ""

    property bool refreshQueued: false

    function scheduleRefresh() {
        if (bar.refreshQueued) return;
        bar.refreshQueued = true;
        Qt.callLater(refresh);
    }

    function refresh() {
        bar.refreshQueued = false;
        var count = window.engine ? window.engine.item_count : 0;
        bar.itemText = qsTr("%n item(s)", "", count);

        var selection = window.activePane && window.activePane.selection
            ? window.activePane.selection : {};
        var paths = Object.keys(selection);
        var bytes = 0;
        if (paths.length > 0 && window.engine) {
            for (var row = 0; row < count; ++row) {
                try {
                    var entry = JSON.parse(window.engine.item_json(row));
                    if (selection[entry.path]) bytes += Number(entry.size) || 0;
                } catch (e) {}
            }
        }
        bar.selectionText = paths.length > 0
            ? qsTr("%n selected", "", paths.length) + "  ·  " + theme.formatBytes(bytes)
            : "";

        var current = window.engine ? window.engine.current_path : "";
        var drives = [];
        try { drives = JSON.parse(core.drives_json() || "[]"); } catch (e) {}
        var best = null;
        for (var i = 0; i < drives.length; ++i) {
            var mp = drives[i].mount_point || "";
            if (current.indexOf(mp) === 0 && (!best || mp.length > best.mount_point.length))
                best = drives[i];
        }
        bar.freeText = best && best.free_str ? best.free_str + qsTr(" free") : "";

        bar.canUndo = core.can_undo;
        bar.canRedo = core.can_redo;
        bar.undoText = core.undo_text || "";
        bar.redoText = core.redo_text || "";
    }

    Component.onCompleted: bar.scheduleRefresh()

    Connections {
        target: core
        function onCan_undoChanged() { bar.scheduleRefresh(); }
        function onCan_redoChanged() { bar.scheduleRefresh(); }
        function onUndo_textChanged() { bar.scheduleRefresh(); }
        function onRedo_textChanged() { bar.scheduleRefresh(); }
        function onDrives_jsonChanged() { bar.scheduleRefresh(); }
        function onNotify() { bar.scheduleRefresh(); }
    }

    Connections {
        target: window.engine
        function onItem_countChanged() { bar.scheduleRefresh(); }
        function onCurrent_pathChanged() { bar.scheduleRefresh(); }
        function onLocation_kindChanged() { bar.scheduleRefresh(); }
    }

    Connections {
        target: window
        function onActivePaneChanged() { bar.scheduleRefresh(); }
    }

    Connections {
        target: window.activePane
        function onSelectionChanged() { bar.scheduleRefresh(); }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 10
        clip: true

        Text {
            id: itemCountLabel
            objectName: "statusItemCount"
            text: bar.itemText
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            elide: Text.ElideRight
            Layout.maximumWidth: 220
        }
        Text {
            id: selectionLabel
            objectName: "statusSelection"
            visible: bar.selectionText.length > 0
            text: bar.selectionText
            color: theme.textMain
            font.pixelSize: theme.fs(11)
            elide: Text.ElideRight
            Layout.maximumWidth: 260
        }

        Item { Layout.fillWidth: true }

        Text {
            id: freeSpaceLabel
            objectName: "statusFreeSpace"
            visible: bar.freeText.length > 0
            text: bar.freeText
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            elide: Text.ElideRight
            Layout.maximumWidth: 180
        }

        Rectangle {
            Layout.preferredWidth: 1
            Layout.fillHeight: true
            Layout.maximumHeight: 16
            color: theme.outlineAlpha(theme.outlineVariant)
        }

        TopIconButton {
            id: undoStatusBarButton
            objectName: "statusUndoButton"
            small: true
            iconName: "arrow-counter-clockwise"
            systemIcon: "edit-undo-symbolic"
            enabled: bar.canUndo
            accessibleName: bar.canUndo
                ? qsTr("Undo %1").arg(bar.undoText) : qsTr("Nothing to undo")
            onClicked: core.undo()
        }
        TopIconButton {
            id: redoStatusBarButton
            objectName: "statusRedoButton"
            small: true
            iconName: "arrow-clockwise"
            systemIcon: "edit-redo-symbolic"
            enabled: bar.canRedo
            accessibleName: bar.canRedo
                ? qsTr("Redo %1").arg(bar.redoText) : qsTr("Nothing to redo")
            onClicked: core.redo()
        }
        TopIconButton {
            id: notificationBell
            objectName: "statusNotificationBell"
            small: true
            iconName: "bell"
            systemIcon: "notifications-symbolic"
            accessibleName: qsTr("Notifications")
            onClicked: bar.notificationClicked()
        }
    }
}
