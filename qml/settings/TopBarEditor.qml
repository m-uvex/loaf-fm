import QtQuick
import QtQuick.Layouts
import app.loaf

// The top bar's parts in order, with their options underneath.
LoafSegmentColumn {
    id: editor

    Layout.fillWidth: true
    // Each row is its own tile, flush with the group it sits in.
    readonly property bool bare: true
    verticalPadding: 12
    horizontalPadding: 16
    Layout.leftMargin: -parent.x
    Layout.rightMargin: -parent.x

    readonly property real segmentWidth: typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92

    function part(key) {
        switch (key) {
        case "nav":
            return { label: qsTr("Back and forward"), icon: "arrow-left", shown: theme.toolbarOperations !== "hidden" };
        case "refresh":
            return { label: qsTr("Refresh"), icon: "arrow-clockwise", shown: theme.showRefreshButton };
        case "newTab":
            return { label: qsTr("New tab"), icon: "tabs", shown: theme.showNewTabButton };
        case "newWindow":
            return { label: qsTr("New window"), icon: "app-window", shown: theme.showNewWindowButton };
        case "pathBar":
            return { label: qsTr("Path bar"), icon: "bread", shown: theme.showPathBar,
                     detail: theme.showPathBar ? "" : qsTr("%1 still opens it").arg(theme.shortcutFor("editPath")) };
        case "search":
            return { label: qsTr("Search bar"), icon: "magnifying-glass", shown: theme.showSearchBar,
                     detail: theme.showSearchBar ? "" : qsTr("%1 still opens it").arg(theme.shortcutFor("search")) };
        case "view":
            return { label: qsTr("View options"), icon: "squares-four", hideable: false };
        default:
            return { label: qsTr("Notifications"), icon: "bell", shown: theme.notificationsButton !== "off" };
        }
    }

    function setShown(key, shown) {
        if (key === "nav")
            theme.toolbarOperations = shown ? "auto" : "hidden";
        else if (key === "refresh")
            theme.showRefreshButton = shown;
        else if (key === "newTab")
            theme.showNewTabButton = shown;
        else if (key === "newWindow")
            theme.showNewWindowButton = shown;
        else if (key === "pathBar")
            theme.showPathBar = shown;
        else if (key === "search")
            theme.showSearchBar = shown;
        else if (key === "notifications")
            theme.notificationsButton = shown ? "auto" : "off";
    }

    ArrangeList {
        rows: theme.topBarKeys().map(function(key) {
            return Object.assign({ key: key, group: "bar" }, editor.part(key));
        })
        onMoved: function(key, beforeKey) { theme.moveTopBar(key, beforeKey); }
        onToggled: function(key, shown) { editor.setShown(key, shown); }
    }


    SettingRow {
        title: qsTr("Back and forward buttons")
        subtitle: qsTr("Automatic shows forward only when there is somewhere to go")

        LoafSegmented {
            id: navMode
            segmentWidth: editor.segmentWidth
            options: [
                //: Short label for Automatic toolbar buttons. Must stay short.
                { value: "auto", label: qsTr("Automatic"), icon: "arrows-clockwise", shortLabel: qsTr("Auto") },
                //: Short label for Always toolbar buttons. Must stay short.
                { value: "always", label: qsTr("Always"), icon: "arrow-left", shortLabel: qsTr("Show") },
                //: Short label for Hidden toolbar buttons. Must stay short.
                { value: "hidden", label: qsTr("Hidden"), icon: "eye-slash", shortLabel: qsTr("Hide") }
            ]
            onSelected: function(v) { theme.toolbarOperations = v; }
        }

        // The row switches change this too, and a click would end a plain binding.
        Binding {
            target: navMode
            property: "value"
            value: theme.toolbarOperations
        }
    }

    SettingDivider {}

    SettingRow {
        title: qsTr("Path bar display")

        LoafSegmented {
            id: pathMode
            segmentWidth: editor.segmentWidth
            options: [
                //: Short label for Breadcrumbs path bar mode. Must stay short.
                { value: "chips", label: qsTr("Breadcrumbs"), icon: "bread", shortLabel: qsTr("Chips") },
                //: Short label for Text Only path bar mode. Must stay short.
                { value: "text", label: qsTr("Text Only"), icon: "text-t", shortLabel: qsTr("Text") }
            ]
            onSelected: function(v) { theme.pathBarMode = v; }
        }

        // The row switches change this too, and a click would end a plain binding.
        Binding {
            target: pathMode
            property: "value"
            value: theme.pathBarMode
        }
    }

    SettingDivider {}

    SettingRow {
        title: qsTr("Notifications button")
        subtitle: qsTr("Automatic shows it only when there is something to read")

        LoafSegmented {
            id: notificationMode
            segmentWidth: editor.segmentWidth
            options: [
                { value: "auto", label: qsTr("Automatic"), icon: "arrows-clockwise", shortLabel: qsTr("Auto") },
                { value: "always", label: qsTr("Always"), icon: "bell", shortLabel: qsTr("Show") },
                { value: "off", label: qsTr("Off"), icon: "eye-slash", shortLabel: qsTr("Off") }
            ]
            onSelected: function(v) { theme.notificationsButton = v; }
        }

        // The row switches change this too, and a click would end a plain binding.
        Binding {
            target: notificationMode
            property: "value"
            value: theme.notificationsButton
        }
    }

    SettingDivider {}

    SettingRow {
        title: qsTr("Button order")
        subtitle: qsTr("Put the top bar back in its original order")

        LoafButton {
            text: qsTr("Reset order")
            icon: "arrow-counter-clockwise"
            variant: "tonal"
            enabled: theme.topBarOrder.length > 0
            onClicked: theme.topBarOrder = []
        }
    }
}
