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

    readonly property bool matchDensity: matches("layout density compact comfortable spacious row height spacing")
    readonly property bool matchIconSize: matches("icon size zoom view grid thumbnails scale")
    readonly property bool matchThumbShape: matches("thumbnail shape square crop original aspect ratio preview image photo")
    readonly property bool matchThumbnails: matches("picture thumbnails preview image photo svg gallery")
    readonly property bool matchHidden: matches("show hidden files dot dotfiles folders")
    readonly property bool matchDisambig: matches("disambiguate duplicate names parent folder prefix search")
    readonly property bool matchSearch: matches("search file contents text inside")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchDensity ? 1 : 0) + (matchIconSize ? 1 : 0) + (matchThumbShape ? 1 : 0) + (matchThumbnails ? 1 : 0) + (matchHidden ? 1 : 0) + (matchDisambig ? 1 : 0) + (matchSearch ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    // Layout: how items are sized and spaced
    SettingCard {
        visible: root.matchDensity || root.matchIconSize || root.matchThumbShape
        title: qsTr("Layout")
        subtitle: qsTr("Row density, icon size and thumbnail shape")
        icon: "squares-four"

        SettingRow {
            visible: root.matchDensity
            icon: "rows"
            title: qsTr("Layout density")
            subtitle: qsTr("Adjust vertical spacing and row height in file lists and grids")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 360
                options: [
                    { value: "compact", label: qsTr("Compact"), shortLabel: qsTr("Compact") },
                    { value: "comfortable", label: qsTr("Comfortable"), shortLabel: qsTr("Normal") },
                    { value: "spacious", label: qsTr("Spacious"), shortLabel: qsTr("Spacious") }
                ]
                value: theme.density
                onSelected: function(v) { theme.density = v; }
            }
        }

        SettingDivider { visible: root.matchDensity && root.matchIconSize }

        SettingRow {
            visible: root.matchIconSize
            icon: "squares-four"
            title: qsTr("Icon zoom size")
            subtitle: qsTr("Default icon and thumbnail sizing for directory views (Ctrl + Scroll)")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0
                to: theme.zoomLevels.length - 1
                stepSize: 1
                value: theme.zoomIndex
                customValueText: Math.round(theme.zoom * 100) + "%"
                accessibleName: qsTr("Icon zoom size")
                onMoved: function(v) { window.viewPrefs.setZoom(v); }
            }
        }

        SettingDivider { visible: (root.matchDensity || root.matchIconSize) && root.matchThumbShape }

        SettingRow {
            visible: root.matchThumbShape
            icon: "crop"
            title: qsTr("Thumbnail shape")
            subtitle: qsTr("Crop picture thumbnails to a square, or keep their original aspect ratio")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                enabled: theme.showThumbnails
                options: [
                    { value: "square", label: qsTr("Square"), shortLabel: qsTr("Square"), icon: "square" },
                    { value: "original", label: qsTr("Original"), shortLabel: qsTr("Orig."), icon: "image" }
                ]
                value: theme.thumbnailShape
                onSelected: function(v) { theme.thumbnailShape = v; }
            }
        }
    }

    // Content: what shows up in folders and searches
    SettingCard {
        visible: root.matchThumbnails || root.matchHidden || root.matchDisambig || root.matchSearch
        title: qsTr("Content")
        subtitle: qsTr("Thumbnails, hidden files and search results")
        icon: "folder-notch-open"

        SettingRow {
            visible: root.matchThumbnails
            icon: "image"
            title: qsTr("Picture thumbnails")
            subtitle: qsTr("Render background thumbnail previews for images, video posters, and SVGs")

            LoafSwitch {
                id: thumbSwitch
                checked: theme.showThumbnails
                onToggled: theme.showThumbnails = checked
            }
        }

        SettingDivider { visible: root.matchThumbnails && root.matchHidden }

        SettingRow {
            visible: root.matchHidden
            icon: "eye"
            title: qsTr("Show hidden files")
            subtitle: qsTr("Display files and folders prefixed with a dot (Ctrl+H)")

            LoafSwitch {
                id: hiddenSwitch
                checked: typeof window !== "undefined" ? window.showHidden : false
                onToggled: if (typeof window !== "undefined") window.toggleShowHidden()
            }
        }

        SettingDivider { visible: (root.matchThumbnails || root.matchHidden) && root.matchSearch }

        SettingRow {
            visible: root.matchSearch
            icon: "file-text"
            title: qsTr("Search inside file contents")
            subtitle: qsTr("Match text inside text and code files in subfolder searches (indexed, slightly slower)")

            LoafSwitch {
                checked: theme.searchContents
                onToggled: function(c) { theme.searchContents = c; }
            }
        }

        SettingDivider { visible: (root.matchThumbnails || root.matchHidden || root.matchSearch) && root.matchDisambig }

        SettingRow {
            visible: root.matchDisambig
            icon: "text-t"
            title: qsTr("Disambiguate duplicate names")
            subtitle: qsTr("Display parent directory prefixes for search results with identical names")

            LoafSwitch {
                id: disambigSwitch
                checked: typeof core !== "undefined" && core ? core.get_setting("disambiguate_duplicates") !== "false" : true
                onToggled: if (typeof core !== "undefined" && core) core.set_setting("disambiguate_duplicates", checked ? "true" : "false")
            }
        }
    }

    Connections {
        target: typeof engine !== "undefined" ? engine : null
        function onShow_hiddenChanged() {
            if (typeof window !== "undefined" && hiddenSwitch.checked !== window.showHidden)
                hiddenSwitch.checked = window.showHidden
        }
    }

    Connections {
        target: theme
        function onShowThumbnailsChanged() {
            if (thumbSwitch.checked !== theme.showThumbnails)
                thumbSwitch.checked = theme.showThumbnails
        }
    }
}
