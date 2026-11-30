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

    readonly property bool matchIcons: matches("experimental icon styles adwaita desktop system theme vector")
    readonly property bool matchArchives: matches("experimental archives compress cpio tar 7z bz2 xz zst formats compression")
    readonly property bool matchShareLink: matches("experimental share via link cloudflare tunnel p2p host local send")
    readonly property bool matchMainUpdate: matches("experimental update updates main branch unstable unfinished changes source rebuild upgrade")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchIcons ? 1 : 0) + (matchArchives ? 1 : 0) + (matchShareLink ? 1 : 0) + (matchMainUpdate ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    SettingCard {
        visible: root.matchIcons || root.matchArchives || root.matchShareLink
        title: qsTr("Experimental Features")
        subtitle: qsTr("Cutting-edge capabilities, advanced formats, and preview tools")
        icon: "sparkle"

        SettingRow {
            visible: root.matchIcons
            icon: "shapes"
            title: qsTr("Extended icon styles")
            subtitle: qsTr("Adds the icon set picker to Appearance")

            LoafSwitch {
                id: expIconSwitch
                checked: theme.showExperimentalIcons
                onToggled: theme.showExperimentalIcons = checked
            }
        }

        SettingDivider { visible: root.matchIcons && (root.matchArchives || root.matchShareLink) }

        SettingRow {
            visible: root.matchArchives
            icon: "archive"
            title: qsTr("Advanced archive formats")
            subtitle: qsTr(".7z, .tar.xz, .tar.zst and more in Compress")

            LoafSwitch {
                id: expArchSwitch
                checked: theme.showAdvancedArchives
                onToggled: theme.showAdvancedArchives = checked
            }
        }

        SettingDivider { visible: root.matchArchives && root.matchShareLink }

        SettingRow {
            visible: root.matchShareLink
            icon: "broadcast"
            title: qsTr("P2P share via link")
            subtitle: qsTr("Share files from your machine over a Cloudflare tunnel")

            LoafSwitch {
                id: shareViaLinkSwitch
                checked: theme.shareViaLinkEnabled
                onToggled: {
                    theme.shareViaLinkEnabled = checked;
                    if (checked && typeof core !== "undefined" && core) {
                        if (!core.is_cloudflared_installed()) {
                            core.install_cloudflared();
                        }
                    }
                }
            }
        }
    }

    SettingCard {
        visible: root.matchMainUpdate
        title: qsTr("Upstream Main Updates")
        subtitle: qsTr("Track upstream main while preserving local source edits")
        icon: "warning"

        Rectangle {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.bottomMargin: 6
            radius: theme.radiusM
            color: theme.backdropSurface(theme.surfaceContainerHigh)
            border.width: 1
            border.color: theme.outlineAlpha(theme.borderSubtle)
            implicitHeight: mainWarnRow.implicitHeight + 16

            RowLayout {
                id: mainWarnRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 8
                spacing: 8

                LoafIcon {
                    name: "warning"
                    size: 16
                    color: theme.primary
                    Layout.alignment: Qt.AlignTop
                }

                Text {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: qsTr("Warning: upstream main can contain unfinished changes or regressions.")
                    textFormat: Text.PlainText
                    color: theme.textMain
                    font.pixelSize: theme.fs(11)
                    wrapMode: Text.Wrap
                    Accessible.role: Accessible.StaticText
                    Accessible.name: text
                }
            }
        }

        SettingRow {
            title: qsTr("Development branch")
            subtitle: qsTr("Merges latest upstream main into your preserved local source and rebuilds")

            LoafButton {
                id: mainUpdateButton
                text: qsTr("Update from main")
                icon: "download"
                variant: "tonal"
                enabled: typeof core !== "undefined" && core && core.update_supported && !core.update_busy
                Accessible.role: Accessible.Button
                activeFocusOnTab: true
                Keys.onReturnPressed: if (enabled) clicked()
                Keys.onSpacePressed: if (enabled) clicked()
                onClicked: core.start_source_update("main")
            }
        }

        SourceUpdateStatus {}
    }

    Connections {
        target: theme
        function onShowExperimentalIconsChanged() {
            if (expIconSwitch.checked !== theme.showExperimentalIcons)
                expIconSwitch.checked = theme.showExperimentalIcons
        }
        function onShowAdvancedArchivesChanged() {
            if (expArchSwitch.checked !== theme.showAdvancedArchives)
                expArchSwitch.checked = theme.showAdvancedArchives
        }
        function onShareViaLinkEnabledChanged() {
            if (shareViaLinkSwitch.checked !== theme.shareViaLinkEnabled)
                shareViaLinkSwitch.checked = theme.shareViaLinkEnabled
        }
    }
}
