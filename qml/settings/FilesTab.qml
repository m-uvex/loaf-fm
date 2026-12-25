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
    readonly property bool matchThumbShape: matches("thumbnail shape square crop original aspect ratio preview image photo")
    readonly property bool matchSearch: matches("search file contents text inside")
    readonly property bool matchDots: matches("status dots circles git changed new sync badges indicators")

    readonly property bool matchSgdb: matches("bookshelf games covers steamgriddb steam grid db api key artwork")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchDensity ? 1 : 0) + (matchThumbShape ? 1 : 0) + (matchSearch ? 1 : 0) + (matchDots ? 1 : 0) + (matchSgdb ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    // Layout: how items are sized and spaced
    SettingCard {
        visible: root.matchDensity || root.matchThumbShape
        title: qsTr("Layout")
        subtitle: qsTr("Row density and thumbnail shape")
        icon: "squares-four"

        SettingRow {
            visible: root.matchDensity
            icon: "rows"
            title: qsTr("Layout density")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "compact", label: qsTr("Compact"), shortLabel: qsTr("Compact") },
                    { value: "comfortable", label: qsTr("Comfortable"), shortLabel: qsTr("Normal") },
                    { value: "spacious", label: qsTr("Spacious"), shortLabel: qsTr("Spacious") }
                ]
                value: theme.density
                onSelected: function(v) { theme.density = v; }
            }
        }


        SettingDivider { visible: root.matchDensity && root.matchThumbShape }

        SettingRow {
            visible: root.matchThumbShape
            icon: "crop"
            title: qsTr("Thumbnail shape")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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
        visible: root.matchSearch || root.matchDots
        title: qsTr("Content")
        subtitle: qsTr("Search and status dots")
        icon: "folder-notch-open"

        SettingRow {
            visible: root.matchDots
            icon: "circle"
            title: qsTr("Status dots")
            subtitle: qsTr("Dots on files that changed in a git repository")

            LoafSwitch {
                checked: theme.showStatusDots
                onToggled: function(c) { theme.showStatusDots = c; }
            }
        }

        SettingDivider { visible: root.matchDots && root.matchSearch }

        SettingRow {
            visible: root.matchSearch
            icon: "file-text"
            title: qsTr("Search inside file contents")
            subtitle: qsTr("Searches text and code files too; slightly slower")

            LoafSwitch {
                checked: theme.searchContents
                onToggled: function(c) { theme.searchContents = c; }
            }
        }

    }

    SettingCard {
        visible: root.matchSgdb
        title: qsTr("Bookshelf")
        subtitle: qsTr("Game covers from SteamGridDB")
        icon: "game-controller"

        SettingRow {
            icon: "key"
            title: qsTr("SteamGridDB API key")
            subtitle: {
                switch (core.sgdb_status) {
                case "ok": return qsTr("The key works. Covers can be turned on in Bookshelf view.");
                case "bad": return qsTr("SteamGridDB doesn't accept this key. Copy it again from your account page.");
                case "offline": return qsTr("Couldn't reach SteamGridDB to check the key.");
                case "checking": return qsTr("Checking the key…");
                }
                return qsTr("Free with a SteamGridDB account. Without it, games show as shapes.");
            }

            RowLayout {
                spacing: 8
                LoafButton {
                    text: qsTr("Get a Key")
                    icon: "arrow-square-out"
                    variant: "text"
                    visible: core.sgdb_status !== "ok"
                    onClicked: Qt.openUrlExternally("https://www.steamgriddb.com/profile/preferences/api")
                }
                LoafTextField {
                    id: keyField
                    Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 160 : 260
                    placeholderText: qsTr("Paste API key")
                    text: core.get_setting("sgdbApiKey")
                    echoMode: TextInput.Password
                    function store() {
                        checkSoon.stop();
                        if (text.trim() === core.get_setting("sgdbApiKey"))
                            return;
                        core.set_setting("sgdbApiKey", text.trim());
                        core.check_sgdb_key(true);
                    }
                    onTextEdited: checkSoon.restart()
                    onEditingFinished: store()
                    Timer { id: checkSoon; interval: 600; onTriggered: keyField.store() }
                }
                LoafIcon {
                    visible: core.sgdb_status === "ok" || core.sgdb_status === "bad"
                    name: core.sgdb_status === "ok" ? "check-circle" : "warning-circle"
                    size: 20
                    color: core.sgdb_status === "ok" ? theme.accentText : theme.danger
                }
                LoafButton {
                    visible: core.sgdb_status === "offline"
                    text: qsTr("Check Again")
                    variant: "tonal"
                    onClicked: core.check_sgdb_key(true)
                }
            }
        }
    }
}
