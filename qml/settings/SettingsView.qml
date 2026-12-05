import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

Item {
    id: settingsView

    property int activeTab: 0
    property string searchQuery: ""
    signal searchCleared
    signal openNetworkEditorRequested(var profile)
    signal removeNetworkDriveRequested(string id, string label)

    readonly property bool isCompact: width < 660
    // Width of one segmented-control button across every settings page.
    readonly property real segmentWidth: isCompact ? 64 : 92

    // Tab order in the rail. `index` is the stable tab id used by
    // window.settingsTab and the settings:// URL slugs in main.qml.
    readonly property int aboutIndex: 10
    readonly property var mainTabsModel: {
        var t = [
            {
                id: "appearance",
                index: 0,
                name: qsTr("Appearance"),
                iconName: "palette",
                subtitle: qsTr("Theme, surfaces, icons, top bar and sidebar")
            },
            {
                id: "text",
                index: 1,
                name: qsTr("Text & Language"),
                iconName: "text-aa",
                subtitle: qsTr("Fonts, text size and interface language")
            },
            {
                id: "files",
                index: 2,
                name: qsTr("Files & Views"),
                iconName: "squares-four",
                subtitle: qsTr("Density, thumbnails and search")
            },
            {
                id: "behavior",
                index: 3,
                name: qsTr("Behavior"),
                iconName: "cursor-click",
                subtitle: qsTr("Opening, mouse and scrolling, and startup")
            },
            {
                id: "apps",
                index: 4,
                name: qsTr("Default Apps"),
                iconName: "app-window",
                subtitle: qsTr("Terminal, file type handlers and integrations")
            },
            {
                id: "accessibility",
                index: 5,
                name: qsTr("Accessibility"),
                iconName: "person-arms-spread",
                subtitle: qsTr("Contrast, tooltips, motion and performance")
            },
            {
                id: "network",
                index: 6,
                name: qsTr("Network"),
                iconName: "network",
                subtitle: qsTr("Saved network drives and auto discovery")
            }
        ];
        if (theme.shareViaLinkEnabled) {
            t.push({
                id: "share",
                index: 7,
                name: qsTr("Share"),
                iconName: "share-network",
                subtitle: qsTr("Cloudflare tunnel file hosting and active streams")
            });
        }
        t.push({
            id: "shortcuts",
            index: 8,
            name: qsTr("Shortcuts"),
            iconName: "keyboard",
            subtitle: qsTr("Customize keyboard shortcuts across Loaf")
        });
        t.push({
            id: "experimental",
            index: 9,
            name: qsTr("Experimental"),
            iconName: "sparkle",
            subtitle: qsTr("Preview features that unlock extra settings")
        });
        return t;
    }

    readonly property var allTabsModel: {
        var all = [].concat(mainTabsModel);
        all.push({
            id: "about",
            index: aboutIndex,
            name: qsTr("About Loaf"),
            iconName: "bread",
            subtitle: qsTr("Version info, credits, and links")
        });
        return all;
    }

    readonly property var currentTabInfo: {
        for (var i = 0; i < allTabsModel.length; ++i) {
            if (allTabsModel[i].index === activeTab)
                return allTabsModel[i];
        }
        return allTabsModel[0];
    }

    // Tabs are built the first time they are opened (or when a search needs
    // their match counts), not all at once when Settings opens.
    property var loadedTabs: ({})
    // Only one rail item shows hover at a time; a late exit event from the
    // previous item can't leave a second pill behind.
    property string hoveredTab: ""
    function ensureLoaded(index) {
        if (loadedTabs[index])
            return;
        var t = Object.assign({}, loadedTabs);
        t[index] = true;
        loadedTabs = t;
    }
    function wantTab(index) {
        return !!loadedTabs[index] || searchQuery.length > 0;
    }
    Component.onCompleted: ensureLoaded(activeTab)

    function countOf(loader) {
        return loader.item ? loader.item.matchCount : 0;
    }
    readonly property var tabLoaders: ({
            appearance: tabAppearance,
            text: tabText,
            files: tabFiles,
            behavior: tabBehavior,
            apps: tabApps,
            accessibility: tabAccessibility,
            network: tabNetwork,
            share: tabShare,
            shortcuts: tabShortcuts,
            experimental: tabExperimental,
            about: tabAbout
        })

    readonly property int totalMatches: countOf(tabAppearance) + countOf(tabText) + countOf(tabFiles) + countOf(tabBehavior) + countOf(tabApps) + countOf(tabAccessibility) + countOf(tabNetwork) + (theme.shareViaLinkEnabled ? countOf(tabShare) : 0) + countOf(tabShortcuts) + countOf(tabExperimental) + countOf(tabAbout)

    function getTabMatchCount(tabId) {
        var l = tabLoaders[tabId];
        return l ? countOf(l) : 0;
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

    onActiveTabChanged: {
        ensureLoaded(activeTab);
        Qt.callLater(updateHighlight);
    }
    onIsCompactChanged: Qt.callLater(updateHighlight)

    RowLayout {
        anchors.fill: parent
        spacing: settingsView.isCompact ? 10 : 16

        // Navigation rail, laid out like the main sidebar.
        Rectangle {
            id: navRail
            Layout.fillHeight: true
            Layout.preferredWidth: settingsView.isCompact ? 68 : Math.max(160, Math.min(220, parent.width * 0.28))
            radius: theme.radiusXl
            color: theme.backdropSurface(theme.surfaceContainer)
            clip: true

            Behavior on Layout.preferredWidth {
                enabled: theme.animate
                NumberAnimation {
                    duration: 230
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on color {
                enabled: theme.animate
                ColorAnimation {
                    duration: theme.durationNormal
                }
            }

            // Selection highlight that springs to the current tab.
            Rectangle {
                id: selectionHighlight
                z: 1
                x: 12
                width: settingsView.isCompact ? 44 : (navRail.width - 24)
                height: 44
                radius: theme.scaledRadius(22)
                color: theme.primaryContainer
                visible: opacity > 0.01
                opacity: targetY >= 0 ? 1.0 : 0.0
                property real targetY: -100
                y: targetY

                Behavior on y {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
                Behavior on width {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }
                Behavior on opacity {
                    enabled: theme.animate
                    NumberAnimation {
                        duration: 150
                        easing.type: Easing.OutCubic
                    }
                }
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: 14
                anchors.bottomMargin: 14
                spacing: 8
                z: 2

                // Icon and title.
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

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    Layout.leftMargin: 12
                    Layout.rightMargin: 12
                    color: theme.outlineAlpha(theme.separator)
                }

                // Tab list (same structure as the sidebar's ListView).
                ListView {
                    id: tabNavList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    boundsBehavior: Flickable.StopAtBounds
                    model: settingsView.mainTabsModel
                    ScrollBar.vertical: LoafScrollBar {
                        policy: ScrollBar.AsNeeded
                    }

                    onContentYChanged: settingsView.updateHighlight()
                    onCountChanged: Qt.callLater(settingsView.updateHighlight)
                    Component.onCompleted: Qt.callLater(settingsView.updateHighlight)

                    delegate: SettingsNavButton {
                        id: tabItem
                        required property var modelData
                        width: tabNavList.width
                        tabId: modelData.id
                        iconName: modelData.iconName
                        label: modelData.name
                        isCurrent: modelData.index === settingsView.activeTab
                        compact: settingsView.isCompact
                        hovered: settingsView.hoveredTab === modelData.id
                        matchCount: settingsView.getTabMatchCount(modelData.id)
                        showSearchMatches: settingsView.searchQuery.length > 0
                        onHoverChanged: function (isHov, anchorItem) {
                            if (isHov) {
                                settingsView.hoveredTab = modelData.id;
                                if (settingsView.isCompact)
                                    tooltip.show(anchorItem, modelData.name);
                            } else {
                                if (settingsView.hoveredTab === modelData.id)
                                    settingsView.hoveredTab = "";
                                tooltip.hide(anchorItem);
                            }
                        }
                        onClicked: {
                            if (settingsView.searchQuery.length > 0) {
                                settingsView.searchCleared();
                                settingsView.searchQuery = "";
                            }
                            settingsView.activeTab = modelData.index;
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    Layout.leftMargin: 12
                    Layout.rightMargin: 12
                    color: theme.outlineAlpha(theme.separator)
                }

                // About Loaf, pinned to the bottom like Settings in the sidebar.
                SettingsNavButton {
                    id: aboutNavBtn
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44
                    tabId: "about"
                    iconName: "bread"
                    label: qsTr("About Loaf")
                    isCurrent: settingsView.activeTab === settingsView.aboutIndex
                    compact: settingsView.isCompact
                    hovered: settingsView.hoveredTab === "about"
                    matchCount: settingsView.getTabMatchCount("about")
                    showSearchMatches: settingsView.searchQuery.length > 0
                    showPressedTint: false
                    onHoverChanged: function (isHov, anchorItem) {
                        if (isHov) {
                            settingsView.hoveredTab = "about";
                            if (settingsView.isCompact)
                                tooltip.show(anchorItem, qsTr("About Loaf"));
                        } else {
                            if (settingsView.hoveredTab === "about")
                                settingsView.hoveredTab = "";
                            tooltip.hide(anchorItem);
                        }
                    }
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

        // Page content.
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.backdropSurface(theme.surfaceContainerLow)
            clip: true

            Behavior on color {
                enabled: theme.animate
                ColorAnimation {
                    duration: theme.durationNormal
                }
            }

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
                                text: settingsView.searchQuery.length > 0 ? qsTr("Settings search results") : currentTabInfo.name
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
                                radius: theme.pillRadius(width, height)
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

                    // No search results.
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

                    Loader {
                        id: tabAppearance
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(0)
                        visible: settingsView.tabShown(0, settingsView.countOf(tabAppearance))
                        sourceComponent: Component {
                            AppearanceTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(0) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabText
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(1)
                        visible: settingsView.tabShown(1, settingsView.countOf(tabText))
                        sourceComponent: Component {
                            TextTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(1) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabFiles
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(2)
                        visible: settingsView.tabShown(2, settingsView.countOf(tabFiles))
                        sourceComponent: Component {
                            FilesTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(2) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabBehavior
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(3)
                        visible: settingsView.tabShown(3, settingsView.countOf(tabBehavior))
                        sourceComponent: Component {
                            BehaviorTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(3) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabApps
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(4)
                        visible: settingsView.tabShown(4, settingsView.countOf(tabApps))
                        sourceComponent: Component {
                            DefaultAppsTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(4) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabAccessibility
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(5)
                        visible: settingsView.tabShown(5, settingsView.countOf(tabAccessibility))
                        sourceComponent: Component {
                            AccessibilityTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(5) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabNetwork
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(6)
                        visible: settingsView.tabShown(6, settingsView.countOf(tabNetwork))
                        sourceComponent: Component {
                            NetworkTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(6) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                        Connections {
                            target: tabNetwork.item
                            ignoreUnknownSignals: true
                            function onOpenNetworkEditorRequested(p) {
                                settingsView.openNetworkEditorRequested(p);
                            }
                            function onRemoveNetworkDriveRequested(id, l) {
                                settingsView.removeNetworkDriveRequested(id, l);
                            }
                        }
                    }

                    Loader {
                        id: tabShare
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(7)
                        visible: theme.shareViaLinkEnabled && settingsView.tabShown(7, settingsView.countOf(tabShare))
                        sourceComponent: Component {
                            ShareTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(7) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabShortcuts
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(8)
                        visible: settingsView.tabShown(8, settingsView.countOf(tabShortcuts))
                        sourceComponent: Component {
                            ShortcutsTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(8) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabExperimental
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(9)
                        visible: settingsView.tabShown(9, settingsView.countOf(tabExperimental))
                        sourceComponent: Component {
                            ExperimentalTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(9) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Loader {
                        id: tabAbout
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(settingsView.aboutIndex)
                        visible: settingsView.tabShown(settingsView.aboutIndex, settingsView.countOf(tabAbout))
                        sourceComponent: Component {
                            AboutTab {
                                searchQuery: settingsView.searchQuery
                            }
                        }
                        opacity: settingsView.tabRevealed(settingsView.aboutIndex) ? 1.0 : 0.0
                        Behavior on opacity {
                            enabled: theme.animate
                            NumberAnimation {
                                duration: 140
                                easing.type: Easing.OutCubic
                            }
                        }
                    }
                }
            }
        }
    }
}
