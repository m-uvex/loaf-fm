import QtQuick
import QtQuick.Layouts
import app.loaf

ColumnLayout {
    id: root

    property string searchQuery: ""

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var parts = q.split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1) {
                return false;
            }
        }
        return true;
    }

    readonly property bool matchOpenDirs: matches("open folders directories navigation split view new tab current view files editor viewer")
    readonly property bool matchClickToOpen: matches("click to open single click double click behavior folder file")
    readonly property bool matchArchives: matches("open archives zip tar 7z enter extract browse default app delete as you go space")
    readonly property bool matchQuickLook: matches("quick look preview space floating fixed window single popup position")
    readonly property bool matchNewWindow: matches("new window for each launch again instance running tab other apps folders")
    readonly property bool matchDrag: matches("left click drag action selection box pan scroll view rubberband marquee mouse")
    readonly property bool matchScrollStrength: matches("scroll scrolling speed strength wheel touchpad mouse sensitivity")
    readonly property bool matchRename: matches("click rename inline single click")
    readonly property bool matchTrackpad: matches("trackpad touchpad gestures swipe pinch circle shake back forward tabs zoom icons reload parent hidden view switch reset")
    readonly property bool matchDrives: matches("show internal drives sidebar disks hard drive")
    readonly property bool matchSession: matches("session restore continue tabs remember last folder window startup start launch home this pc")

    readonly property bool startsSomewhere: theme.startupMode === "addFolder" || theme.startupMode === "folder"
    // Which of the three places is selected; a folder is any stored path.
    property string startPlace: theme.startupFolder === "" ? "home" : (theme.startupFolder === "pc://" ? "pc" : "folder")

    readonly property var swipeOptions: [
        { value: "history", label: qsTr("Back / Forward") },
        { value: "tabs", label: qsTr("Switch tabs") },
        { value: "off", label: qsTr("Off") }
    ]
    readonly property var pinchOptions: [
        { value: "zoom", label: qsTr("Zoom") },
        { value: "off", label: qsTr("Off") }
    ]
    readonly property var circleOptions: [
        { value: "off", label: qsTr("Off") },
        { value: "reload", label: qsTr("Reload") },
        { value: "parent", label: qsTr("Parent folder") },
        { value: "new_tab", label: qsTr("New tab") },
        { value: "close_tab", label: qsTr("Close tab") },
        { value: "hidden", label: qsTr("Show hidden files") },
        { value: "view_toggle", label: qsTr("Switch view") }
    ]
    readonly property var shakeOptions: [
        { value: "off", label: qsTr("Off") },
        { value: "hidden", label: qsTr("Show hidden files") },
        { value: "view_toggle", label: qsTr("Switch view") },
        { value: "reload", label: qsTr("Reload") }
    ]

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchOpenDirs ? 1 : 0) + (matchClickToOpen ? 1 : 0) + (matchArchives ? 1 : 0) + (matchQuickLook ? 1 : 0) + (matchNewWindow ? 1 : 0) + (matchDrag ? 1 : 0) + (matchScrollStrength ? 1 : 0) + (matchRename ? 1 : 0) + (matchTrackpad ? 1 : 0) + (matchSession ? 1 : 0) + (matchDrives ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    // Opening: what a click or Enter does
    SettingCard {
        visible: root.matchOpenDirs || root.matchClickToOpen || root.matchArchives || root.matchQuickLook || root.matchNewWindow
        title: qsTr("Opening")
        subtitle: qsTr("How folders, files and archives open")
        icon: "folder-open"

        SettingRow {
            visible: root.matchOpenDirs
            icon: "folder-open"
            title: qsTr("Open folders in")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "current", label: qsTr("Current"), icon: "folder", shortLabel: qsTr("Current") },
                    { value: "split", label: qsTr("Split"), icon: "columns", shortLabel: qsTr("Split") },
                    //: Short label for New Tab in folder opening segment control. Must stay short.
                    { value: "tab", label: qsTr("New Tab"), icon: "plus-square", shortLabel: qsTr("Tab") }
                ]
                value: theme.openFolderMode
                onSelected: function(v) { theme.openFolderMode = v; }
            }
        }

        SettingDivider { visible: root.matchOpenDirs }

        SettingRow {
            visible: root.matchOpenDirs
            icon: "file-text"
            title: qsTr("Open files in")
            subtitle: qsTr("For text, code, PDFs, images, video, audio, fonts and ebooks. Set Default Application changes a single type")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "app", label: qsTr("Their App"), shortLabel: qsTr("App"), icon: "app-window" },
                    { value: "loaf", label: qsTr("Loaf"), shortLabel: qsTr("Loaf"), icon: "tabs" }
                ]
                value: theme.openFilesMode
                onSelected: function(v) { theme.openFilesMode = v; }
            }
        }

        SettingDivider { visible: root.matchOpenDirs && root.matchClickToOpen }

        SettingRow {
            visible: root.matchClickToOpen
            icon: "cursor-click"
            title: qsTr("Click to open")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "double", label: qsTr("Double-click"), shortLabel: qsTr("Double"), icon: "cursor-click" },
                    { value: "single", label: qsTr("Single-click"), shortLabel: qsTr("Single"), icon: "cursor" }
                ]
                value: theme.clickToOpen
                onSelected: function(v) { theme.clickToOpen = v; }
            }
        }

        SettingDivider { visible: (root.matchOpenDirs || root.matchClickToOpen) && root.matchArchives }

        SettingRow {
            visible: root.matchArchives
            icon: "archive"
            title: qsTr("Open archives on Enter")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "browse", label: qsTr("Browse"), icon: "folder-open", shortLabel: "Browse" },
                    { value: "extract", label: qsTr("Extract"), icon: "archive", shortLabel: "Extract" },
                    { value: "open", label: qsTr("Default App"), icon: "arrow-square-out", shortLabel: "App" }
                ]
                value: theme.archiveOpenAction
                onSelected: function(v) { theme.archiveOpenAction = v; }
            }
        }

        SettingDivider { visible: root.matchArchives }

        SettingRow {
            visible: root.matchArchives
            icon: "archive"
            title: qsTr("Delete as you go")
            subtitle: qsTr("Zip and unzip free each part once it is done, and delete the originals")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("deleteAsYouGo") === "true" : false
                onToggled: if (typeof core !== "undefined" && core) core.set_setting("deleteAsYouGo", checked ? "true" : "false")
            }
        }

        SettingDivider { visible: (root.matchOpenDirs || root.matchClickToOpen || root.matchArchives) && root.matchQuickLook }

        SettingRow {
            visible: root.matchQuickLook
            icon: "eye"
            title: qsTr("Quick Look")
            subtitle: qsTr("Floating windows can be moved and opened in multiples")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "floating", label: qsTr("Floating"), shortLabel: qsTr("Float"), icon: "app-window" },
                    { value: "fixed", label: qsTr("Fixed"), shortLabel: qsTr("Fixed"), icon: "square" }
                ]
                value: theme.quickLookMode
                onSelected: function(v) { theme.quickLookMode = v; }
            }
        }

        SettingDivider { visible: (root.matchOpenDirs || root.matchClickToOpen || root.matchArchives || root.matchQuickLook) && root.matchNewWindow }

        SettingRow {
            visible: root.matchNewWindow
            icon: "app-window"
            title: qsTr("New window for each launch")
            subtitle: qsTr("When Loaf is already running and you start it again, or another app opens a folder in it. Off adds a tab instead")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("openInNewWindow") !== "false" : true
                onToggled: function(checked) { if (typeof core !== "undefined" && core) core.set_setting("openInNewWindow", checked ? "true" : "false") }
            }
        }
    }

    // Mouse: pointer and wheel behavior
    SettingCard {
        visible: root.matchDrag || root.matchScrollStrength || root.matchRename
        title: qsTr("Mouse & Scrolling")
        subtitle: qsTr("Drag, scroll and click-to-rename")
        icon: "cursor-click"

        SettingRow {
            visible: root.matchDrag
            icon: "cursor-click"
            title: qsTr("Left-click drag action")
            subtitle: qsTr("Dragging on empty space")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "select", label: qsTr("Selection Box"), icon: "bounding-box" },
                    { value: "scroll", label: qsTr("Pan View"), icon: "hand-grabbing" }
                ]
                value: theme.dragAction
                onSelected: function(v) { theme.dragAction = v; }
            }
        }

        SettingDivider { visible: root.matchDrag && root.matchScrollStrength }

        SettingRow {
            visible: root.matchScrollStrength
            icon: "sliders-horizontal"
            title: qsTr("Scroll strength")
            subtitle: qsTr("33% is the default speed")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 1
                to: 100
                stepSize: 1
                value: theme.scrollStrength
                formatPercent: false
                unit: "%"
                accessibleName: qsTr("Scroll strength")
                onMoved: function(v) { theme.scrollStrength = Math.round(v); }
            }
        }

        SettingDivider { visible: (root.matchDrag || root.matchScrollStrength) && root.matchRename }

        SettingRow {
            visible: root.matchRename
            icon: "pencil-simple-line"
            title: qsTr("Click selected item to rename")
            subtitle: qsTr("F2 always renames")

            LoafSwitch {
                checked: theme.clickToRename
                onToggled: function(c) { theme.clickToRename = c; }
            }
        }
    }

    // Trackpad: two-finger gestures
    SettingCard {
        visible: root.matchTrackpad
        title: qsTr("Trackpad")
        subtitle: qsTr("Two-finger gestures on a touchpad")
        icon: "hand"

        SettingRow {
            icon: "arrows-left-right"
            title: qsTr("Swipe left or right")
            subtitle: qsTr("Two fingers, sideways")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("Swipe left or right")
                options: root.swipeOptions
                value: theme.gestureSwipe
                onSelected: function(v) { theme.gestureSwipe = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "magnifying-glass"
            title: qsTr("Pinch")
            subtitle: qsTr("Two fingers, together or apart")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("Pinch")
                options: root.pinchOptions
                value: theme.gesturePinch
                onSelected: function(v) { theme.gesturePinch = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrows-clockwise"
            title: qsTr("Circle clockwise")
            subtitle: qsTr("Draw a circle with two fingers")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("Circle clockwise")
                options: root.circleOptions
                value: theme.gestureCircle
                onSelected: function(v) { theme.gestureCircle = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrows-counter-clockwise"
            title: qsTr("Circle counterclockwise")
            subtitle: qsTr("Draw a circle the other way")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("Circle counterclockwise")
                options: root.circleOptions
                value: theme.gestureCircleBack
                onSelected: function(v) { theme.gestureCircleBack = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "vibrate"
            title: qsTr("Shake left and right")
            subtitle: qsTr("Two fingers, quickly side to side")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("Shake left and right")
                options: root.shakeOptions
                value: theme.gestureShake
                onSelected: function(v) { theme.gestureShake = v; }
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrow-counter-clockwise"
            title: qsTr("Reset gestures")
            subtitle: qsTr("Restore every trackpad gesture to its default action")

            LoafButton {
                text: qsTr("Reset Defaults")
                icon: "arrow-counter-clockwise"
                variant: "tonal"
                onClicked: theme.resetGestureSettings()
            }
        }
    }

    // Drives
    SettingCard {
        visible: root.matchDrives
        title: qsTr("Drives")
        subtitle: qsTr("Which drives the sidebar lists")
        icon: "hard-drive"

        SettingRow {
            visible: root.matchDrives
            icon: "hard-drive"
            title: qsTr("Show internal drives")
            subtitle: qsTr("In the sidebar")

            LoafSwitch {
                checked: theme.sidebarShowInternalDrives
                onToggled: function(c) { theme.sidebarShowInternalDrives = c; }
            }
        }
    }

    // Startup
    SettingCard {
        visible: root.matchSession
        title: qsTr("Startup")
        subtitle: qsTr("What the first Loaf window opens with")
        icon: "clock-counter-clockwise"

        SettingRow {
            visible: root.matchSession
            icon: "clock-counter-clockwise"
            title: qsTr("When Loaf starts")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 200 : 300
                accessibleName: qsTr("When Loaf starts")
                options: [
                    { value: "continue", label: qsTr("Continue where I left off") },
                    { value: "current", label: qsTr("Continue with the last tab only") },
                    { value: "addFolder", label: qsTr("Keep my tabs, start in a place") },
                    { value: "folder", label: qsTr("Start fresh in a place") }
                ]
                value: theme.startupMode
                onSelected: function(v) { theme.startupMode = v; }
            }
        }

        SettingDivider { visible: root.startsSomewhere }

        SettingRow {
            visible: root.matchSession && root.startsSomewhere
            icon: "folder-open"
            title: qsTr("Start in")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "home", label: qsTr("Home"), shortLabel: qsTr("Home"), icon: "house" },
                    { value: "pc", label: qsTr("This PC"), shortLabel: qsTr("PC"), icon: "laptop" },
                    { value: "folder", label: qsTr("Folder"), shortLabel: qsTr("Folder"), icon: "folder" }
                ]
                value: root.startPlace
                onSelected: function(v) {
                    theme.startupFolder = v === "home" ? "" : (v === "pc" ? "pc://" : core.user_dir("HOME"));
                    // Picking Home as a folder must still show the path field.
                    root.startPlace = v;
                }
            }
        }

        SettingRow {
            visible: root.matchSession && root.startsSomewhere && root.startPlace === "folder"
            title: qsTr("Folder")
            subtitle: folderField.valid ? qsTr("Tab completes the name") : qsTr("No such folder, so Home opens instead")

            LoafTextField {
                id: folderField
                readonly property bool valid: nativeBridge.isDirectory(text)
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 120 : 300
                Accessible.name: qsTr("Start folder")
                text: root.startPlace === "folder" ? theme.startupFolder : ""
                onTextEdited: {
                    // Clearing the field to retype it must not switch to Home.
                    root.startPlace = "folder";
                    theme.startupFolder = text;
                }
                Keys.onTabPressed: {
                    root.startPlace = "folder";
                    text = core.complete_path(text, false);
                    theme.startupFolder = text;
                }
            }

            LoafButton {
                text: qsTr("Use current")
                variant: "tonal"
                // The folder behind this settings tab.
                enabled: window.engine.location_kind === "dir"
                onClicked: {
                    theme.startupFolder = window.engine.current_path;
                    folderField.text = theme.startupFolder;
                }
            }
        }
    }
}
