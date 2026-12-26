import QtQuick
import QtQuick.Layouts
import app.loaf

ColumnLayout {
    id: root

    property string searchQuery: ""
    property string capturingId: ""
    property string pendingChord: ""
    property string captureError: ""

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

    readonly property var gestureActions: [
        { value: "off", label: qsTr("Off") },
        { value: "reload", label: qsTr("Reload") },
        { value: "parent", label: qsTr("Parent folder") },
        { value: "new_tab", label: qsTr("New tab") },
        { value: "close_tab", label: qsTr("Close tab") },
        { value: "hidden", label: qsTr("Show or hide hidden files") },
        { value: "view_toggle", label: qsTr("Change view") },
        { value: "search", label: qsTr("Search") },
        { value: "split", label: qsTr("Split view") },
        { value: "new_folder", label: qsTr("New folder") }
    ]

    SettingCard {
        visible: !searchQuery || searchQuery.trim().length === 0
            || "trackpad touchpad gestures swipe circle shake pinch back forward reload zoom tab folder hidden".indexOf(searchQuery.toLowerCase().trim()) >= 0
        title: qsTr("Trackpad Gestures")
        subtitle: qsTr("Two-finger gestures on a touchpad")
        icon: "hand"

        SettingRow {
            icon: "arrows-left-right"
            title: qsTr("Swipe left or right")

            LoafSegmented {
                options: [
                    { value: "history", label: qsTr("History") },
                    { value: "tabs", label: qsTr("Switch tabs") },
                    { value: "off", label: qsTr("Off") }
                ]
                value: theme.gestureSwipe
                onSelected: function(v) { theme.gestureSwipe = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrows-clockwise"
            title: qsTr("Circle clockwise")

            LoafSelect {
                options: root.gestureActions
                value: theme.gestureCircle
                onSelected: function(v) { theme.gestureCircle = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrows-counter-clockwise"
            title: qsTr("Circle counterclockwise")

            LoafSelect {
                options: root.gestureActions
                value: theme.gestureCircleBack
                onSelected: function(v) { theme.gestureCircleBack = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "vibrate"
            title: qsTr("Shake left and right")

            LoafSelect {
                options: root.gestureActions
                value: theme.gestureShake
                onSelected: function(v) { theme.gestureShake = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "magnifying-glass"
            title: qsTr("Pinch")

            LoafSegmented {
                options: [
                    { value: "zoom", label: qsTr("Icon size") },
                    { value: "off", label: qsTr("Off") }
                ]
                value: theme.gesturePinch
                onSelected: function(v) { theme.gesturePinch = v; }
            }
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
}
