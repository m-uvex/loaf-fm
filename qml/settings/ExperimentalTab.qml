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

    readonly property bool matchArchives: matches("experimental archives compress cpio tar 7z bz2 xz zst formats compression")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? (matchArchives ? 1 : 0)
        : 0

    Layout.fillWidth: true
    spacing: 16

    SettingCard {
        visible: root.matchArchives
        title: qsTr("Experimental Features")
        subtitle: qsTr("Cutting-edge capabilities, advanced formats, and preview tools")
        icon: "sparkle"

        SettingRow {
            visible: root.matchArchives
            icon: "archive"
            title: qsTr("Advanced archive formats")
            subtitle: qsTr(".7z, .tar.xz, .tar.zst and more in Compress")

            LoafSwitch {
                id: expArchSwitch
                checked: theme.showAdvancedArchives
                onToggled: function(checked) { theme.showAdvancedArchives = checked }
            }
        }
    }

    Connections {
        target: theme
        function onShowAdvancedArchivesChanged() {
            if (expArchSwitch.checked !== theme.showAdvancedArchives)
                expArchSwitch.checked = theme.showAdvancedArchives
        }
    }
}
