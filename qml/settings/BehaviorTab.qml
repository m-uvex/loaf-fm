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
    readonly property bool matchArchives: matches("open archives zip tar 7z enter extract browse default app")
    readonly property bool matchQuickLook: matches("quick look preview space floating fixed window single popup position")
    readonly property bool matchNewWindow: matches("open in new window instance running tab folders")
    readonly property bool matchDrag: matches("left click drag action selection box pan scroll view rubberband marquee mouse")
    readonly property bool matchScrollStrength: matches("scroll scrolling speed strength wheel touchpad mouse sensitivity")
    readonly property bool matchRename: matches("click rename inline single click")
    readonly property bool matchSession: matches("session restore tabs remember last folder window startup launch")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchOpenDirs ? 1 : 0) + (matchClickToOpen ? 1 : 0) + (matchArchives ? 1 : 0) + (matchQuickLook ? 1 : 0) + (matchNewWindow ? 1 : 0) + (matchDrag ? 1 : 0) + (matchScrollStrength ? 1 : 0) + (matchRename ? 1 : 0) + (matchSession ? 1 : 0))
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
            title: qsTr("Open in new window")
            subtitle: qsTr("Otherwise opens as a tab in the running window")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("openInNewWindow") !== "false" : true
                onToggled: if (typeof core !== "undefined" && core) core.set_setting("openInNewWindow", checked ? "true" : "false")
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

    // Startup
    SettingCard {
        visible: root.matchSession
        title: qsTr("Startup")
        subtitle: qsTr("What Loaf restores when it launches")
        icon: "clock-counter-clockwise"

        SettingRow {
            visible: root.matchSession
            icon: "clock-counter-clockwise"
            title: qsTr("Restore session on launch")
            subtitle: qsTr("Reopen tabs and split panes on launch")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("restoreSession") !== "false" : true
                onToggled: if (typeof core !== "undefined" && core) core.set_setting("restoreSession", checked ? "true" : "false")
            }
        }
    }
}
