import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

Item {
    id: settingsView

    property int activeTab: 0
    property string searchQuery: ""
    signal searchCleared()
    signal openNetworkEditorRequested(var profile)
    signal removeNetworkDriveRequested(string id, string label)

    readonly property bool isCompact: width < 660

    // Tab order in the rail. `index` is the stable tab id used by
    // window.settingsTab and the settings:// URL slugs in main.qml.
    readonly property int aboutIndex: 10
    readonly property var mainTabsModel: {
        var t = [
            { id: "appearance", index: 0, name: qsTr("Appearance"), iconName: "palette", subtitle: qsTr("Theme, surfaces, icons, top bar and sidebar") },
            { id: "text", index: 1, name: qsTr("Text & Language"), iconName: "text-aa", subtitle: qsTr("Fonts, text size and interface language") },
            { id: "files", index: 2, name: qsTr("Files & Views"), iconName: "squares-four", subtitle: qsTr("Density, icon size, thumbnails and what shows in folders") },
            { id: "behavior", index: 3, name: qsTr("Behavior"), iconName: "cursor-click", subtitle: qsTr("Opening, mouse and scrolling, and startup") },
            { id: "apps", index: 4, name: qsTr("Default Apps"), iconName: "app-window", subtitle: qsTr("Terminal, file type handlers and integrations") },
            { id: "accessibility", index: 5, name: qsTr("Accessibility"), iconName: "person-arms-spread", subtitle: qsTr("Contrast, tooltips, motion and performance") },
            { id: "network", index: 6, name: qsTr("Network"), iconName: "network", subtitle: qsTr("Saved network drives and auto discovery") }
        ];
        if (theme.shareViaLinkEnabled) {
            t.push({ id: "share", index: 7, name: qsTr("Share"), iconName: "share-network", subtitle: qsTr("Cloudflare tunnel file hosting and active streams") });
        }
        t.push({ id: "shortcuts", index: 8, name: qsTr("Shortcuts"), iconName: "keyboard", subtitle: qsTr("Customize keyboard shortcuts across Loaf") });
        t.push({ id: "experimental", index: 9, name: qsTr("Experimental"), iconName: "sparkle", subtitle: qsTr("Preview features that unlock extra settings") });
        return t;
    }

    readonly property var allTabsModel: {
        var all = [].concat(mainTabsModel);
        all.push({ id: "about", index: aboutIndex, name: qsTr("About Loaf"), iconName: "bread", subtitle: qsTr("Version info, credits, and links") });
        return all;
    }

    readonly property var currentTabInfo: {
        for (var i = 0; i < allTabsModel.length; ++i) {
            if (allTabsModel[i].index === activeTab) return allTabsModel[i];
        }
        return allTabsModel[0];
    }

    readonly property var tabItems: ({
        appearance: tabAppearance, text: tabText, files: tabFiles, behavior: tabBehavior,
        apps: tabApps, accessibility: tabAccessibility, network: tabNetwork,
        share: tabShare, shortcuts: tabShortcuts, experimental: tabExperimental, about: tabAbout
    })

    readonly property int totalMatches: tabAppearance.matchCount + tabText.matchCount
        + tabFiles.matchCount + tabBehavior.matchCount + tabApps.matchCount
        + tabAccessibility.matchCount + tabNetwork.matchCount
        + (theme.shareViaLinkEnabled ? tabShare.matchCount : 0)
        + tabShortcuts.matchCount + tabExperimental.matchCount + tabAbout.matchCount

    function getTabMatchCount(tabId) {
        var t = tabItems[tabId];
        return t ? t.matchCount : 0;
    }

    // A tab page is shown when it is the active tab, or when a search is
    // running and it has matches.
    function tabShown(index, matchCount) {
        return searchQuery.length > 0 ? matchCount > 0 : activeTab === index;
    }
    function tabRevealed(index) {
        return searchQuery.length > 0 || activeTab === index;
    }

    function updateHighlight() {
        if (settingsView.activeTab === settingsView.aboutIndex) {
            var ptAbout = aboutNavBtn.mapToItem(navRail, 0, 0);
            selectionHighlight.targetY = ptAbout.y;
            return;
        }
        var m = mainTabsModel || [];
        for (var i = 0; i < m.length; ++i) {
            if (m[i].index === settingsView.activeTab) {
                var it = tabNavList.itemAtIndex(i);
                if (it) {
                    var p = it.mapToItem(navRail, 0, 0);
                    selectionHighlight.targetY = p.y;
                    return;
                }
            }
        }
        selectionHighlight.targetY = -100;
    }

    onActiveTabChanged: Qt.callLater(updateHighlight)
    onIsCompactChanged: Qt.callLater(updateHighlight)

    RowLayout {
        anchors.fill: parent
        spacing: settingsView.isCompact ? 10 : 16

        // Left Navigation Rail (Matches main Sidebar architecture)
        Rectangle {
            id: navRail
            Layout.fillHeight: true
            Layout.preferredWidth: settingsView.isCompact ? 68 : Math.max(160, Math.min(220, parent.width * 0.28))
            radius: theme.radiusXl
            color: theme.backdropSurface(theme.surfaceContainer)
            clip: true

            Behavior on Layout.preferredWidth {
                enabled: theme.animate
                NumberAnimation { duration: 230; easing.type: Easing.OutCubic }
            }
            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }

            // Traveling selection highlight that smoothly glides with spring animation
            Rectangle {
                id: selectionHighlight
                z: 1
                x: 12
                width: settingsView.isCompact ? 44 : (navRail.width - 24)
                height: 44
                radius: 22
                color: theme.primaryContainer
                visible: opacity > 0.01
                opacity: targetY >= 0 ? 1.0 : 0.0
                property real targetY: -100
                y: targetY

                Behavior on y {
                    enabled: theme.animate
                    SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping }
                }
                Behavior on width {
                    enabled: theme.animate
                    SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping }
                }
                Behavior on opacity {
                    enabled: theme.animate
                    NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                }
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: 14
                anchors.bottomMargin: 14
                spacing: 8
                z: 2

                // Header block (Icon + Settings Title)
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    height: 44

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: settingsView.isCompact ? 12 : 16
                        spacing: 8

                        Item {
                            width: 44
                            height: 44

                            LoafIcon {
                                anchors.centerIn: parent
                                name: "gear"
                                size: 20
                                color: theme.primary
                            }
                        }

                        Text {
                            visible: !settingsView.isCompact
                            text: qsTr("Settings")
                            color: theme.textMain
                            font.pixelSize: theme.fs(14)
                            font.bold: true
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }
                }

                // Top Divider
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    Layout.leftMargin: 12
                    Layout.rightMargin: 12
                    color: theme.outlineAlpha(theme.separator)
                }

                // Scrollable Category Tabs List (matches Sidebar.qml ListView)
                ListView {
                    id: tabNavList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    boundsBehavior: Flickable.StopAtBounds
                    model: settingsView.mainTabsModel
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 4 }

                    onContentYChanged: settingsView.updateHighlight()
                    onCountChanged: Qt.callLater(settingsView.updateHighlight)
                    Component.onCompleted: Qt.callLater(settingsView.updateHighlight)

                    delegate: Item {
                        id: tabItem
                        width: tabNavList.width
                        height: 44

                        readonly property bool isCurrent: modelData.index === settingsView.activeTab
                        readonly property bool isHovered: tabMouse.containsMouse
                        readonly property int tabMatches: settingsView.getTabMatchCount(modelData.id)


                        Rectangle {
                            x: 12
                            width: settingsView.isCompact ? 44 : (tabItem.width - 24)
                            height: 44
                            radius: tabMouse.pressed ? 14 : 22
                            Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                            color: tabMouse.pressed ? theme.secondaryContainer
                                : ((tabItem.isHovered && !tabItem.isCurrent) ? theme.hoverOverlay : "transparent")
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            Behavior on width { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                        }

                        Item {
                            id: iconContainer
                            x: 12
                            width: 44
                            height: 44
                            scale: tabMouse.pressed ? 0.88 : (tabMouse.containsMouse ? 1.10 : 1.0)
                            Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: modelData.iconName
                                size: 20
                                color: tabItem.isCurrent ? theme.primaryContainerFg : (tabItem.isHovered ? theme.textMain : theme.textMuted)
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            }

                            // Compact search match indicator
                            Rectangle {
                                visible: settingsView.isCompact && settingsView.searchQuery.length > 0 && tabMatches > 0
                                anchors.top: parent.top
                                anchors.right: parent.right
                                anchors.topMargin: 4
                                anchors.rightMargin: 4
                                width: 8
                                height: 8
                                radius: 4
                                color: tabItem.isCurrent ? theme.textMain : theme.primary
                            }
                        }

                        Text {
                            anchors.left: iconContainer.right
                            anchors.leftMargin: 8
                            anchors.right: badgeContainer.visible ? badgeContainer.left : parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            visible: !settingsView.isCompact
                            text: modelData.name
                            color: tabItem.isCurrent ? theme.primaryContainerFg : (tabItem.isHovered ? theme.textMain : theme.textMuted)
                            font.pixelSize: theme.fs(13)
                            font.bold: tabItem.isCurrent
                            font.family: theme.fontFamily
                            elide: Text.ElideRight
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        }

                        Rectangle {
                            id: badgeContainer
                            visible: !settingsView.isCompact && settingsView.searchQuery.length > 0 && tabMatches > 0
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            radius: theme.radiusFull
                            color: isCurrent ? theme.surfaceContainerHighest : theme.primaryContainer
                            implicitHeight: 20
                            implicitWidth: badgeTxt.implicitWidth + 10

                            Text {
                                id: badgeTxt
                                anchors.centerIn: parent
                                text: tabMatches.toString()
                                color: isCurrent ? theme.textMain : theme.primaryContainerFg
                                font.pixelSize: theme.fs(10)
                                font.bold: true
                            }
                        }

                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (settingsView.isCompact) tooltip.show(tabMouse, modelData.name)
                            onExited: tooltip.hide(tabMouse)
                            onClicked: {
                                if (settingsView.searchQuery.length > 0) {
                                    settingsView.searchCleared();
                                    settingsView.searchQuery = "";
                                }
                                settingsView.activeTab = modelData.index;
                            }
                        }
                    }
                }

                // Bottom Divider
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    Layout.leftMargin: 12
                    Layout.rightMargin: 12
                    color: theme.outlineAlpha(theme.separator)
                }

                // Bottom Pinned: About Loaf Button (Matches main Sidebar Settings position)
                Item {
                    id: aboutNavBtn
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    height: 44

                    readonly property bool isCurrent: settingsView.activeTab === settingsView.aboutIndex
                    readonly property bool isHovered: aboutMouse.containsMouse
                    readonly property int aboutMatches: settingsView.getTabMatchCount("about")


                    Rectangle {
                        x: 12
                        width: settingsView.isCompact ? 44 : (aboutNavBtn.width - 24)
                        height: 44
                        radius: aboutMouse.pressed ? 14 : 22
                        Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                        color: (aboutNavBtn.isHovered && !aboutNavBtn.isCurrent) ? theme.hoverOverlay : "transparent"
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        Behavior on width { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                    }

                    Item {
                        id: aboutIconBox
                        x: 12
                        width: 44
                        height: 44
                        scale: aboutMouse.pressed ? 0.88 : (aboutMouse.containsMouse ? 1.10 : 1.0)
                        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "bread"
                            size: 20
                            color: aboutNavBtn.isCurrent ? theme.primaryContainerFg : (aboutMouse.containsMouse ? theme.textMain : theme.textMuted)
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        }

                        // Compact search indicator
                        Rectangle {
                            visible: settingsView.isCompact && settingsView.searchQuery.length > 0 && aboutNavBtn.aboutMatches > 0
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 4
                            anchors.rightMargin: 4
                            width: 8
                            height: 8
                            radius: 4
                            color: aboutNavBtn.isCurrent ? theme.textMain : theme.primary
                        }
                    }

                    Text {
                        anchors.left: aboutIconBox.right
                        anchors.leftMargin: 8
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !settingsView.isCompact
                        text: qsTr("About Loaf")
                        color: aboutNavBtn.isCurrent ? theme.primaryContainerFg : (aboutMouse.containsMouse ? theme.textMain : theme.textMuted)
                        font.pixelSize: theme.fs(13)
                        font.bold: aboutNavBtn.isCurrent
                        elide: Text.ElideRight
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    }

                    MouseArea {
                        id: aboutMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: if (settingsView.isCompact) tooltip.show(aboutMouse, qsTr("About Loaf"))
                        onExited: tooltip.hide(aboutMouse)
                        onClicked: {
                            if (settingsView.searchQuery.length > 0) {
                                settingsView.searchCleared();
                                settingsView.searchQuery = "";
                            }
                            settingsView.activeTab = settingsView.aboutIndex;
                        }
                    }
                }
            }
        }

        // Right Content View
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.backdropSurface(theme.surfaceContainerLow)
            clip: true

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }

            ScrollView {
                id: contentScroll
                anchors.fill: parent
                anchors.margins: settingsView.isCompact ? 14 : 22
                clip: true
                contentWidth: availableWidth

                ColumnLayout {
                    id: contentColumn
                    width: contentScroll.availableWidth
                    spacing: settingsView.isCompact ? 14 : 20

                    // Header Block
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: settingsView.isCompact ? 2 : 8
                        spacing: 4

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 12

                            LoafIcon {
                                visible: settingsView.searchQuery.length === 0 && currentTabInfo.iconName.length > 0
                                name: currentTabInfo.iconName
                                size: settingsView.isCompact ? 22 : 26
                                color: theme.primary
                            }

                            Text {
                                text: settingsView.searchQuery.length > 0
                                    ? qsTr("Settings search results")
                                    : currentTabInfo.name
                                color: theme.textMain
                                font.pixelSize: settingsView.isCompact ? theme.fs(20) : theme.fs(24)
                                font.bold: true
                                font.letterSpacing: -0.5
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }

                            Rectangle {
                                visible: settingsView.searchQuery.length > 0 && settingsView.totalMatches > 0
                                height: 26
                                radius: theme.radiusFull
                                color: theme.primaryContainer
                                implicitWidth: summaryCountTxt.implicitWidth + 16

                                Text {
                                    id: summaryCountTxt
                                    anchors.centerIn: parent
                                    text: qsTr("%1 found").arg(settingsView.totalMatches)
                                    color: theme.primaryContainerFg
                                    font.pixelSize: theme.fs(11)
                                    font.bold: true
                                }
                            }
                        }

                        Text {
                            visible: !settingsView.isCompact && settingsView.searchQuery.length === 0 && currentTabInfo.subtitle.length > 0
                            text: currentTabInfo.subtitle
                            color: theme.textMuted
                            font.pixelSize: theme.fs(12)
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                        }
                    }

                    // Empty Search Result State
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: 40
                        Layout.bottomMargin: 40
                        visible: settingsView.searchQuery.length > 0 && settingsView.totalMatches === 0
                        spacing: 14

                        LoafIcon {
                            Layout.alignment: Qt.AlignHCenter
                            name: "magnifying-glass"
                            size: 48
                            color: theme.textMuted
                        }

                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: qsTr("No settings found matching \"") + settingsView.searchQuery + "\""
                            color: theme.textMuted
                            font.pixelSize: theme.fs(14)
                            font.bold: true
                        }

                        LoafButton {
                            Layout.alignment: Qt.AlignHCenter
                            text: qsTr("Clear search")
                            icon: "x"
                            variant: "tonal"
                            onClicked: {
                                settingsView.searchCleared();
                                settingsView.searchQuery = "";
                            }
                        }
                    }

                    AppearanceTab {
                        id: tabAppearance
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(0, tabAppearance.matchCount)
                        opacity: settingsView.tabRevealed(0) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(0) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    TextTab {
                        id: tabText
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(1, tabText.matchCount)
                        opacity: settingsView.tabRevealed(1) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(1) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    FilesTab {
                        id: tabFiles
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(2, tabFiles.matchCount)
                        opacity: settingsView.tabRevealed(2) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(2) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    BehaviorTab {
                        id: tabBehavior
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(3, tabBehavior.matchCount)
                        opacity: settingsView.tabRevealed(3) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(3) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    DefaultAppsTab {
                        id: tabApps
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(4, tabApps.matchCount)
                        opacity: settingsView.tabRevealed(4) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(4) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    AccessibilityTab {
                        id: tabAccessibility
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(5, tabAccessibility.matchCount)
                        opacity: settingsView.tabRevealed(5) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(5) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    NetworkTab {
                        id: tabNetwork
                        searchQuery: settingsView.searchQuery
                        onOpenNetworkEditorRequested: function(p) { settingsView.openNetworkEditorRequested(p); }
                        onRemoveNetworkDriveRequested: function(id, l) { settingsView.removeNetworkDriveRequested(id, l); }
                        visible: settingsView.tabShown(6, tabNetwork.matchCount)
                        opacity: settingsView.tabRevealed(6) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(6) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    ShareTab {
                        id: tabShare
                        searchQuery: settingsView.searchQuery
                        visible: theme.shareViaLinkEnabled && settingsView.tabShown(7, tabShare.matchCount)
                        opacity: settingsView.tabRevealed(7) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(7) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    ShortcutsTab {
                        id: tabShortcuts
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(8, tabShortcuts.matchCount)
                        opacity: settingsView.tabRevealed(8) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(8) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    ExperimentalTab {
                        id: tabExperimental
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(9, tabExperimental.matchCount)
                        opacity: settingsView.tabRevealed(9) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(9) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }

                    AboutTab {
                        id: tabAbout
                        searchQuery: settingsView.searchQuery
                        visible: settingsView.tabShown(settingsView.aboutIndex, tabAbout.matchCount)
                        opacity: settingsView.tabRevealed(settingsView.aboutIndex) ? 1.0 : 0.0
                        transform: Translate {
                            y: settingsView.tabRevealed(settingsView.aboutIndex) ? 0 : 8
                            Behavior on y { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        }
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    }
                }
            }
        }
    }
}
