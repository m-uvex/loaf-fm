import QtQuick
import QtQuick.Layouts
import app.loaf

ColumnLayout {
    id: root

    property string searchQuery: ""
    property string capturingId: ""
    property string pendingChord: ""
    property string captureError: ""
    property string keybindingsError: ""
    property var exportTarget: null
    property var deleteTarget: null

    readonly property var keybindingCatalog: {
        try {
            var parsed = JSON.parse(typeof core !== "undefined" && core ? core.keybinding_files_json : "{}");
            return { files: parsed.files || [], errors: parsed.errors || [] };
        } catch (e) {
            return { files: [], errors: [] };
        }
    }

    readonly property bool filesMatch: {
        var q = (searchQuery || "").trim().toLowerCase();
        if (q.length === 0) return true;
        var hay = "keybinding keybindings file files preset profile apply export import save shortcut shortcuts";
        var parts = q.split(/\s+/);
        for (var i = 0; i < parts.length; ++i)
            if (parts[i].length > 0 && hay.indexOf(parts[i]) === -1)
                return false;
        return true;
    }

    function applyKeybindings(file) {
        root.cancelCapture();
        theme.resetAllKeybindings();
        var keys = file.keys || {};
        for (var id in keys) {
            if (typeof keys[id] === "string" && keys[id].length > 0)
                theme.setShortcut(id, keys[id]);
        }
        if (typeof window !== "undefined" && window && window.toast)
            window.toast("info", qsTr("Applied %1").arg(file.name));
    }

    function cancelCapture() {
        chordTimer.stop();
        pendingChord = "";
        capturingId = "";
        captureError = "";
    }

    function labelFor(id) {
        for (var g = 0; g < groups.length; ++g) {
            for (var i = 0; i < groups[g].items.length; ++i) {
                if (groups[g].items[i].id === id)
                    return groups[g].items[i].label;
            }
        }
        return id;
    }

    function commitCapture() {
        if (capturingId.length === 0)
            return;
        var seq = pendingChord;
        chordTimer.stop();
        pendingChord = "";
        var conflicts = theme.conflictsFor(capturingId, seq);
        if (seq.length > 0 && conflicts.length > 0) {
            captureError = qsTr("Already used by: %1").arg(conflicts.map(labelFor).join(", "));
            capturingId = "";
            return;
        }
        captureError = "";
        if (!theme.setShortcut(capturingId, seq))
            captureError = qsTr("That key sequence could not be assigned");
        capturingId = "";
    }

    readonly property var groups: [
        {
            title: qsTr("Selection & Editing"),
            subtitle: qsTr("Clipboard, selection, rename and delete actions"),
            icon: "selection-all",
            items: [
                { id: "copy", label: qsTr("Copy"), desc: qsTr("Copy selected items to clipboard") },
                { id: "cut", label: qsTr("Cut"), desc: qsTr("Move selected items to clipboard") },
                { id: "paste", label: qsTr("Paste"), desc: qsTr("Paste items into the current folder") },
                { id: "undo", label: qsTr("Undo"), desc: qsTr("Undo the last file operation") },
                { id: "redo", label: qsTr("Redo"), desc: qsTr("Redo the last undone operation") },
                { id: "redoAlt", label: qsTr("Redo (alternate)"), desc: qsTr("Secondary shortcut for redo") },
                { id: "selectAll", label: qsTr("Select all"), desc: qsTr("Select every item in the current view") },
                { id: "invertSelection", label: qsTr("Invert selection"), desc: qsTr("Swap selected and unselected items") },
                { id: "selectPattern", label: qsTr("Select by pattern"), desc: qsTr("Select items matching a wildcard pattern") },
                { id: "rename", label: qsTr("Rename"), desc: qsTr("Rename selected item or batch-rename multiple") },
                { id: "trash", label: qsTr("Move to Trash"), desc: qsTr("Move selected items to Trash") },
                { id: "deletePermanent", label: qsTr("Delete permanently"), desc: qsTr("Bypass Trash and delete permanently") },
                { id: "copyPath", label: qsTr("Copy path"), desc: qsTr("Copy full path of selected items") },
                { id: "properties", label: qsTr("Properties"), desc: qsTr("Inspect file or folder properties") }
            ]
        },
        {
            title: qsTr("Navigation & Search"),
            subtitle: qsTr("Directory traversal, path bar and filtering"),
            icon: "compass",
            items: [
                { id: "back", label: qsTr("Back"), desc: qsTr("Go back in folder history") },
                { id: "backStd", label: qsTr("Back (standard)"), desc: qsTr("Platform-standard shortcut for going back") },
                { id: "backAlt", label: qsTr("Back (alternate)"), desc: qsTr("Secondary shortcut for going back") },
                { id: "forward", label: qsTr("Forward"), desc: qsTr("Go forward in folder history") },
                { id: "forwardStd", label: qsTr("Forward (standard)"), desc: qsTr("Platform-standard shortcut for going forward") },
                { id: "up", label: qsTr("Parent folder"), desc: qsTr("Navigate up one directory") },
                { id: "home", label: qsTr("Home folder"), desc: qsTr("Jump to your Home directory") },
                { id: "editPath", label: qsTr("Edit path bar"), desc: qsTr("Focus and edit the location bar") },
                { id: "editPathAlt", label: qsTr("Edit path bar (alternate)"), desc: qsTr("Secondary shortcut for the location bar") },
                { id: "search", label: qsTr("Search"), desc: qsTr("Filter or search files") },
                { id: "searchEverywhere", label: qsTr("Search everywhere"), desc: qsTr("Search your whole Home folder") },
                { id: "refresh", label: qsTr("Reload"), desc: qsTr("Refresh the current directory") },
                { id: "refreshAlt", label: qsTr("Reload (alternate)"), desc: qsTr("Secondary shortcut for refreshing") },
                { id: "openTerminal", label: qsTr("Open in Terminal"), desc: qsTr("Open a terminal in the current folder") },
                { id: "bookmark", label: qsTr("Bookmark folder"), desc: qsTr("Add current folder to sidebar") }
            ]
        },
        {
            title: qsTr("Tabs, View & Window"),
            subtitle: qsTr("Tabs, split view, zoom and layout modes"),
            icon: "browsers",
            items: [
                { id: "newFolder", label: qsTr("New folder"), desc: qsTr("Create a new folder here") },
                { id: "quickLook", label: qsTr("Quick Look"), desc: qsTr("Preview the selected file") },
                { id: "cloneQuickLook", label: qsTr("Clone Quick Look"), desc: qsTr("Open another preview of the current Quick Look item") },
                { id: "closeQuickLook", label: qsTr("Close Quick Look"), desc: qsTr("Close the most recently opened Quick Look preview") },
                { id: "toggleHidden", label: qsTr("Show hidden files"), desc: qsTr("Toggle dotfile visibility") },
                { id: "toggleBackup", label: qsTr("Show backup files"), desc: qsTr("Toggle editor backup files ending in ~") },
                { id: "newTab", label: qsTr("New tab"), desc: qsTr("Open a new tab") },
                { id: "closeTab", label: qsTr("Close tab"), desc: qsTr("Close the active tab") },
                { id: "nextTab", label: qsTr("Next tab"), desc: qsTr("Switch to the next tab") },
                { id: "nextTabAlt", label: qsTr("Next tab (alternate)"), desc: qsTr("Secondary shortcut for the next tab") },
                { id: "prevTab", label: qsTr("Previous tab"), desc: qsTr("Switch to the previous tab") },
                { id: "prevTabAlt", label: qsTr("Previous tab (alternate)"), desc: qsTr("Secondary shortcut for the previous tab") },
                { id: "newWindow", label: qsTr("New window"), desc: qsTr("Open a new Loaf window") },
                { id: "toggleSplit", label: qsTr("Toggle split view"), desc: qsTr("Show or hide the second pane") },
                { id: "toggleSidebar", label: qsTr("Toggle sidebar"), desc: qsTr("Expand or collapse the navigation rail") },
                { id: "viewGrid", label: qsTr("Grid view"), desc: qsTr("Switch to icon grid layout") },
                { id: "viewList", label: qsTr("List view"), desc: qsTr("Switch to details list layout") },
                { id: "viewBookshelf", label: qsTr("Bookshelf view"), desc: qsTr("Switch to bookshelf layout in games, ROM and library folders") },
                { id: "zoomIn", label: qsTr("Zoom in"), desc: qsTr("Increase icon size") },
                { id: "zoomInAlt", label: qsTr("Zoom in (alternate)"), desc: qsTr("Secondary shortcut for zooming in") },
                { id: "zoomInStd", label: qsTr("Zoom in (standard)"), desc: qsTr("Platform-standard shortcut for zooming in") },
                { id: "zoomOut", label: qsTr("Zoom out"), desc: qsTr("Decrease icon size") },
                { id: "zoomOutAlt", label: qsTr("Zoom out (alternate)"), desc: qsTr("Secondary shortcut for zooming out") },
                { id: "zoomReset", label: qsTr("Reset zoom"), desc: qsTr("Restore default icon size") },
                { id: "extendUp", label: qsTr("Extend selection up"), desc: qsTr("Extend the selection to the row above") },
                { id: "extendDown", label: qsTr("Extend selection down"), desc: qsTr("Extend the selection to the row below") },
                { id: "extendLeft", label: qsTr("Extend selection left"), desc: qsTr("Extend the selection to the previous column") },
                { id: "extendRight", label: qsTr("Extend selection right"), desc: qsTr("Extend the selection to the next column") },
                { id: "extendHome", label: qsTr("Extend selection to start"), desc: qsTr("Extend the selection to the first item") },
                { id: "extendEnd", label: qsTr("Extend selection to end"), desc: qsTr("Extend the selection to the last item") },
                { id: "clearSelection", label: qsTr("Clear selection"), desc: qsTr("Deselect every selected item") },
                { id: "quit", label: qsTr("Quit Loaf"), desc: qsTr("Close the application") }
            ]
        }
    ]

    function matchesItem(it) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var seq = theme.shortcutFor(it.id).toLowerCase();
        var hay = (it.label + " " + it.desc + " " + seq + " shortcut keybinding").toLowerCase();
        var parts = q.split(/\s+/);
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && hay.indexOf(parts[i]) === -1)
                return false;
        }
        return true;
    }

    function groupHasMatches(grp) {
        for (var i = 0; i < grp.items.length; ++i) {
            if (matchesItem(grp.items[i])) return true;
        }
        return false;
    }

    readonly property int matchCount: {
        if (!searchQuery || searchQuery.trim().length === 0) return 0;
        var c = 0;
        for (var g = 0; g < groups.length; ++g) {
            for (var i = 0; i < groups[g].items.length; ++i) {
                if (matchesItem(groups[g].items[i])) c++;
            }
        }
        return c;
    }

    Layout.fillWidth: true
    spacing: 16

    Item {
        id: keyCapture
        focus: root.capturingId.length > 0
        Keys.onPressed: function(event) {
            if (root.capturingId.length === 0) return;
            event.accepted = true;
            if (event.key === Qt.Key_Escape) {
                root.cancelCapture();
                return;
            }
            if (event.key === Qt.Key_Backspace && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier | Qt.ShiftModifier))) {
                theme.resetShortcut(root.capturingId);
                root.cancelCapture();
                return;
            }
            var seq = theme.keyEventToSequence(event);
            if (seq.length === 0) return;
            if (root.pendingChord.length > 0)
                seq = root.pendingChord + ", " + seq;
            // A 1.5 s buffer lets a second keystroke complete a chord. Esc still
            // cancels at any point; a plain key commits immediately.
            root.pendingChord = seq;
            if (theme.isChordPrefix(seq)) {
                chordTimer.restart();
                return;
            }
            root.commitCapture();
        }
    }

    Timer {
        id: chordTimer
        interval: 1500
        repeat: false
        onTriggered: root.commitCapture()
    }

    SettingCard {
        visible: !searchQuery || searchQuery.trim().length === 0 || root.filesMatch
        title: qsTr("Keybinding Files")
        subtitle: qsTr("Load a saved .loaf keybinding file")
        icon: "keyboard"

        Repeater {
            model: root.keybindingCatalog.files
            delegate: ColumnLayout {
                required property var modelData
                required property int index
                Layout.fillWidth: true
                spacing: 0

                SettingDivider { visible: index > 0 }

                SettingRow {
                    title: modelData.name
                    subtitle: qsTr("%1 shortcuts · %2").arg(Object.keys(modelData.keys || {}).length).arg(modelData.id + ".loaf")

                    RowLayout {
                        spacing: 6

                        LoafButton {
                            text: qsTr("Apply")
                            icon: "check"
                            variant: "tonal"
                            onClicked: root.applyKeybindings(modelData)
                        }
                        LoafButton {
                            text: qsTr("Export")
                            icon: "export"
                            variant: "text"
                            onClicked: {
                                root.exportTarget = modelData;
                                exportKeysPrompt.open();
                            }
                        }
                        LoafButton {
                            text: qsTr("Delete")
                            icon: "trash"
                            variant: "danger"
                            onClicked: {
                                root.deleteTarget = modelData;
                                confirmDeleteKeys.open();
                            }
                        }
                    }
                }
            }
        }

        Text {
            visible: root.keybindingCatalog.files.length === 0 && root.keybindingCatalog.errors.length === 0
            Layout.fillWidth: true
            Layout.topMargin: 4
            Layout.bottomMargin: 4
            text: qsTr("No saved keybinding files yet.")
            color: theme.textMuted
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
        }

        Repeater {
            model: root.keybindingCatalog.errors
            delegate: Text {
                required property var modelData
                Layout.fillWidth: true
                text: modelData.line > 0
                    ? qsTr("%1, line %2: %3").arg(modelData.file.split("/").pop()).arg(modelData.line).arg(modelData.message)
                    : qsTr("%1: %2").arg(modelData.file.split("/").pop()).arg(modelData.message)
                color: theme.danger
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                wrapMode: Text.Wrap
            }
        }

        SettingDivider { Layout.topMargin: 8 }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 4
            spacing: 8

            LoafButton {
                text: qsTr("Save current")
                icon: "floppy-disk"
                variant: "tonal"
                onClicked: saveKeysPrompt.open()
            }
            LoafButton {
                text: qsTr("Import")
                icon: "download-simple"
                variant: "outlined"
                onClicked: importKeysPrompt.open()
            }
            Item { Layout.fillWidth: true }
        }

        Text {
            visible: root.keybindingsError.length > 0
            Layout.fillWidth: true
            Layout.topMargin: 4
            text: root.keybindingsError
            color: theme.danger
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }
    }

    SettingCard {
        visible: !searchQuery || searchQuery.trim().length === 0 || root.matchCount > 0
        title: qsTr("Keyboard Shortcuts")
        subtitle: qsTr("Click any shortcut to record a new key combination (Esc to cancel, Backspace to reset)")
        icon: "keyboard"

        SettingRow {
            icon: "export"
            title: qsTr("Export shortcuts")
            subtitle: qsTr("Copy your keybinding overrides to the clipboard")

            LoafButton {
                text: qsTr("Export")
                icon: "export"
                variant: "text"
                onClicked: nativeBridge.setClipboardText(JSON.stringify(theme.keybindings))
            }
        }

        SettingRow {
            icon: "download"
            title: qsTr("Import shortcuts")
            subtitle: qsTr("Apply keybinding overrides copied to the clipboard")

            LoafButton {
                text: qsTr("Import")
                icon: "download"
                variant: "text"
                onClicked: {
                    var data = {};
                    try {
                        data = JSON.parse(nativeBridge.clipboardText() || "{}");
                    } catch (e) {
                        window.toast("error", qsTr("Clipboard does not contain valid shortcut JSON"));
                        return;
                    }
                    theme.resetAllKeybindings();
                    for (var id in data) {
                        if (typeof data[id] === "string")
                            theme.setShortcut(id, data[id]);
                    }
                }
            }
        }

        SettingRow {
            icon: "arrow-counter-clockwise"
            title: qsTr("Reset all shortcuts")
            subtitle: qsTr("Restore every keyboard shortcut back to Loaf defaults")

            LoafButton {
                text: qsTr("Reset Defaults")
                icon: "arrow-counter-clockwise"
                variant: "tonal"
                onClicked: {
                    root.cancelCapture();
                    theme.resetAllKeybindings();
                }
            }
        }

        Text {
            visible: root.captureError.length > 0
            Layout.fillWidth: true
            Layout.leftMargin: 16
            text: root.captureError
            color: theme.danger
            wrapMode: Text.Wrap
            font.pixelSize: theme.fs(11)
        }
    }

    Repeater {
        model: root.groups
        delegate: SettingCard {
            required property var modelData
            visible: root.groupHasMatches(modelData)
            title: modelData.title
            collapsible: true
            subtitle: modelData.subtitle
            icon: modelData.icon

            Repeater {
                model: modelData.items
                delegate: ColumnLayout {
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    spacing: 0
                    visible: root.matchesItem(modelData)

                    SettingDivider { visible: index > 0 }

                    SettingRow {
                        title: modelData.label
                        subtitle: modelData.desc

                        RowLayout {
                            spacing: 6

                            LoafButton {
                                readonly property bool isCapturing: root.capturingId === modelData.id
                                readonly property string seq: theme.shortcutFor(modelData.id)
                                text: isCapturing ? qsTr("Press keys…") : seq
                                variant: isCapturing ? "filled" : "tonal"
                                onClicked: {
                                    root.cancelCapture();
                                    root.capturingId = isCapturing ? "" : modelData.id;
                                    if (root.capturingId.length > 0)
                                        keyCapture.forceActiveFocus();
                                }
                            }

                            LoafButton {
                                visible: theme.keybindings && theme.keybindings[modelData.id] !== undefined
                                icon: "arrow-counter-clockwise"
                                variant: "text"
                                accessibleName: qsTr("Reset shortcut")
                                onClicked: theme.resetShortcut(modelData.id)
                            }
                        }
                    }
                }
            }
        }
    }

    LoafTextPrompt {
        id: saveKeysPrompt
        title: qsTr("Save current keybindings")
        label: qsTr("Name")
        initialText: qsTr("My shortcuts")
        selectBasename: true
        confirmText: qsTr("Save")
        onAccepted: function(text) {
            var keys = Object.assign({}, theme.defaultKeybindings);
            var overrides = theme.keybindings || {};
            for (var id in overrides) {
                if (typeof overrides[id] === "string" && overrides[id].length > 0)
                    keys[id] = overrides[id];
            }
            var reply = JSON.parse(core.keybindings_save("", JSON.stringify({
                name: text.trim(), keys: keys
            })));
            root.keybindingsError = reply.error !== undefined ? reply.error : "";
            if (reply.error === undefined && typeof window !== "undefined" && window && window.toast)
                window.toast("info", qsTr("Keybindings saved as %1").arg(reply.value));
        }
    }

    LoafTextPrompt {
        id: importKeysPrompt
        title: qsTr("Import keybindings")
        label: qsTr("Path of a .loaf file")
        initialText: "~/"
        selectBasename: true
        confirmText: qsTr("Import")
        onAccepted: function(text) {
            var reply = JSON.parse(core.keybindings_import(text.trim()));
            root.keybindingsError = reply.error !== undefined ? reply.error : "";
            if (reply.error === undefined && typeof window !== "undefined" && window && window.toast)
                window.toast("info", qsTr("Keybindings imported"));
        }
    }

    LoafTextPrompt {
        id: exportKeysPrompt
        title: qsTr("Export keybindings")
        label: qsTr("Save the file as")
        initialText: root.exportTarget ? "~/" + root.exportTarget.id + ".loaf" : "~/"
        selectBasename: true
        confirmText: qsTr("Export")
        onAccepted: function(text) {
            if (!root.exportTarget)
                return;
            var reply = JSON.parse(core.keybindings_export(root.exportTarget.id, text.trim()));
            root.keybindingsError = reply.error !== undefined ? reply.error : "";
            if (reply.error === undefined && typeof window !== "undefined" && window && window.toast)
                window.toast("info", qsTr("Keybindings saved to %1").arg(reply.value));
        }
    }

    LoafDialog {
        id: confirmDeleteKeys
        title: qsTr("Delete keybinding file?")

        Text {
            Layout.fillWidth: true
            text: qsTr("The file for “%1” will be removed.").arg(root.deleteTarget ? root.deleteTarget.name : "")
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(13)
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Cancel")
                onClicked: confirmDeleteKeys.close()
            }
            LoafButton {
                text: qsTr("Remove")
                variant: "danger"
                onClicked: {
                    confirmDeleteKeys.close();
                    if (root.deleteTarget) {
                        var reply = JSON.parse(core.keybindings_delete(root.deleteTarget.id));
                        root.keybindingsError = reply.error !== undefined ? reply.error : "";
                    }
                }
            }
        }
    }
}
