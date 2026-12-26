import QtQuick
import QtQuick.Layouts
import app.loaf

// Everything the sidebar lists, in the order it lists it. Used inline in
// Settings and in the sidebar's Customize dialog.
ColumnLayout {
    id: editor

    Layout.fillWidth: true
    spacing: 8

    // Something else is about to take over the window.
    signal leaving()

    property var places: []
    property var drives: []

    // "Empty Trash" needs two clicks: the first arms it for a few seconds.
    property bool trashArmed: false
    readonly property bool trashEmpty: typeof core !== "undefined" && core && core.trash_empty

    function resetTrashConfirm() {
        trashArmed = false;
        trashConfirmTimer.stop();
    }

    function clickEmptyTrash() {
        if (trashEmpty || typeof core === "undefined" || !core)
            return;
        if (trashArmed) {
            resetTrashConfirm();
            core.empty_trash();
            return;
        }
        trashArmed = true;
        trashConfirmTimer.restart();
    }

    onLeaving: resetTrashConfirm()
    onVisibleChanged: if (!visible) resetTrashConfirm()

    Timer {
        id: trashConfirmTimer
        interval: 4000
        onTriggered: editor.resetTrashConfirm()
    }

    Connections {
        target: core
        function onTrash_emptyChanged() { if (core.trash_empty) editor.resetTrashConfirm(); }
    }

    function reload() {
        places = JSON.parse(core.all_places_json() || "[]");
        try { drives = JSON.parse(core.drives_json || "[]"); } catch (e) { drives = []; }
    }
    Component.onCompleted: reload()
    Connections {
        target: core
        function onPlaces_jsonChanged() { editor.reload(); }
        function onDrives_jsonChanged() { editor.reload(); }
    }

    function isNetwork(p) {
        return p.kind === "network" || p.kind === "smb" || p.kind === "smb-discovery";
    }
    function netId(p) {
        return p.id || p.path || p.name;
    }
    function driveId(d) {
        return d.device || d.name || "";
    }

    function placeRow(p) {
        var bookmark = p.kind === "bookmark";
        var actions = [];
        if (bookmark || p.kind === "place")
            actions.push({ icon: "pencil-simple", label: qsTr("Rename or change folder"),
                           run: function() { window.openLazy(placeEditLoader, "openFor", [p]); } });
        if (bookmark)
            actions.push({ icon: "x", label: qsTr("Remove bookmark"),
                           run: function() { core.remove_bookmark(p.path); editor.reload(); } });
        return { key: p.id, group: "places", label: theme.resolveRustMessage(p.name || ""),
                 icon: p.icon || "folder", shown: !p.hidden, detail: bookmark ? p.path : "", actions: actions };
    }

    function networkRow(p) {
        var actions = [];
        if (p.profile_id)
            actions.push({ icon: "pencil-simple", label: qsTr("Edit drive"),
                           run: function() { editor.leaving(); window.openNetworkEditor(p); } });
        if (p.profile_id || p.kind === "smb-discovery" || (p.kind === "network" && p.path))
            actions.push({ icon: "x", label: qsTr("Remove network share"), run: function() {
                if (p.profile_id)
                    window.removeNetworkDrive(p.profile_id, p.name);
                else if (p.kind === "smb-discovery")
                    core.ignore_smb_server(p.server);
                else
                    core.remove_bookmark(p.path);
                editor.reload();
            } });
        return { key: netId(p), group: "network", label: theme.resolveRustMessage(p.name || p.server || ""),
                 icon: p.icon || "network", shown: !theme.isDriveHiddenInSidebar(netId(p)),
                 detail: p.kind === "smb-discovery" ? qsTr("Discovered") : (p.path || ""), actions: actions };
    }

    function driveRow(d) {
        var internal = !d.is_external && d.provider !== "mtp";
        var offBySetting = internal && !theme.sidebarShowInternalDrives;
        return { key: driveId(d), group: "drives", movable: false,
                 label: theme.resolveRustMessage(d.name || d.device || ""),
                 icon: d.icon || (d.provider === "mtp" ? "device-mobile" : (d.is_external ? "usb" : "hard-drive")),
                 shown: !offBySetting && !theme.isDriveHiddenInSidebar(driveId(d)),
                 detail: offBySetting ? qsTr("Internal drives are off") : (d.mount_point || d.device || "") };
    }

    function tabRows(tab) {
        var rows = [{
            key: tab.id, group: "tabs", label: tab.name, icon: tab.icon || "tag", hideable: false,
            actions: [
                { icon: "folder-plus", label: qsTr("Add folder to tab"),
                  run: function() { window.openLazy(addFolderToTabPromptLoader, "openFor", [tab.id]); } },
                { icon: "pencil-simple", label: qsTr("Rename tab"),
                  run: function() { window.openLazy(renameCustomTabPromptLoader, "openFor", [tab.id]); } },
                { icon: "trash", label: qsTr("Delete tab"),
                  run: function() { theme.removeCustomTab(tab.id); } }
            ]
        }];
        (tab.items || []).forEach(function(item) {
            rows.push({
                key: item.id, group: "tab:" + tab.id, depth: 1, label: item.name, icon: item.icon || "folder",
                hideable: false, detail: item.path,
                actions: [{ icon: "x", label: qsTr("Remove folder"),
                            run: function() { theme.removeCustomTabItem(tab.id, item.id); } }]
            });
        });
        return rows;
    }

    // Trash is pinned to the bottom of the sidebar, so it is only the switch below.
    readonly property var rows: {
        var out = [{ header: true, label: qsTr("Places"), actions: [
            { icon: "plus", label: qsTr("Add place"),
              run: function() { window.openLazy(addPlacePromptLoader, "open", []); } }] }];
        places.forEach(function(p) {
            if (p.id !== "trash" && !isNetwork(p))
                out.push(placeRow(p));
        });
        out.push({ header: true, label: qsTr("Your tabs"), actions: [
            { icon: "plus", label: qsTr("New tab"),
              run: function() { window.openLazy(newCustomTabPromptLoader, "open", []); } }] });
        (theme.sidebarCustomTabs || []).forEach(function(tab) {
            if (tab)
                out = out.concat(tabRows(tab));
        });
        if (drives.length > 0) {
            out.push({ header: true, label: qsTr("Drives and devices") });
            drives.forEach(function(d) { out.push(driveRow(d)); });
        }
        out.push({ header: true, label: qsTr("Network"), actions: [
            { icon: "plus", label: qsTr("Add share"),
              run: function() { editor.leaving(); window.openNetworkEditor({}); } }] });
        places.forEach(function(p) {
            if (isNetwork(p))
                out.push(networkRow(p));
        });
        return out;
    }

    // core.move_place takes a position among all places.
    function movePlace(key, beforeKey, group) {
        var ids = places.map(function(p) { return group === "network" ? netId(p) : p.id; });
        var from = ids.indexOf(key);
        if (from < 0)
            return;
        var id = places[from].id;
        ids.splice(from, 1);
        var to = ids.indexOf(beforeKey);
        if (to < 0) {
            // The end of the group: after its last other member.
            var rest = places.filter(function(p, i) { return i !== from; });
            for (var i = 0; i < rest.length; ++i)
                if (rest[i].id !== "trash" && isNetwork(rest[i]) === (group === "network"))
                    to = i + 1;
        }
        core.move_place(id, to);
        reload();
    }

    function move(key, beforeKey, group) {
        if (group === "tabs")
            theme.moveCustomTab(key, beforeKey);
        else if (group.indexOf("tab:") === 0)
            theme.moveCustomTabItem(group.slice(4), key, beforeKey);
        else
            movePlace(key, beforeKey, group);
    }

    function setShown(key, shown, group) {
        if (group === "places") {
            core.set_place_hidden(key, !shown);
            reload();
            return;
        }
        // Showing an internal drive while they are all off turns them back on.
        if (group === "drives" && shown && !theme.sidebarShowInternalDrives
                && drives.some(function(d) { return driveId(d) === key && !d.is_external && d.provider !== "mtp"; }))
            theme.sidebarShowInternalDrives = true;
        theme.setDriveHiddenInSidebar(key, !shown);
    }

    ArrangeList {
        rows: editor.rows
        onMoved: function(key, beforeKey, group) { editor.move(key, beforeKey, group); }
        onToggled: function(key, shown, group) { editor.setShown(key, shown, group); }
    }

    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

    LoafSwitch {
        Layout.fillWidth: true
        label: qsTr("Hide Trash when empty (shows when dragging)")
        checked: theme.hideTrashWhenEmpty
        onToggled: function(c) { theme.hideTrashWhenEmpty = c; }
    }

    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: theme.separator }

    RowLayout {
        Layout.fillWidth: true
        spacing: 12
        Layout.topMargin: 4
        Layout.bottomMargin: 4

        ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: 2

            Text {
                text: qsTr("Empty Trash")
                color: editor.trashArmed ? theme.danger : theme.textMain
                font.pixelSize: theme.fs(13)
                font.bold: true
                font.weight: theme.fw(true)
                font.family: theme.fontFamily
                Layout.fillWidth: true
            }

            Text {
                text: editor.trashArmed ? qsTr("Click again to permanently delete everything in Trash")
                    : editor.trashEmpty ? qsTr("Trash is already empty")
                    : qsTr("Permanently delete everything in Trash")
                color: editor.trashArmed ? theme.danger : theme.textMuted
                font.pixelSize: theme.fs(11)
                font.weight: theme.fontWeight
                font.family: theme.fontFamily
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.minimumWidth: 0
            }
        }

        LoafButton {
            id: emptyTrashButton
            text: editor.trashArmed ? qsTr("Confirm empty trash") : qsTr("Empty Trash")
            icon: editor.trashArmed ? "warning" : "trash"
            variant: editor.trashArmed ? "danger" : "outlined"
            enabled: !editor.trashEmpty
            onClicked: editor.clickEmptyTrash()
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Reset places and hidden items")
            icon: "arrow-counter-clockwise"
            variant: "text"
            onClicked: {
                core.reset_places();
                theme.sidebarHiddenDrives = {};
                editor.reload();
            }
        }
    }
}
