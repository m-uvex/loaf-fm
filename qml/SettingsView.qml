import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

Item {
    id: settingsView

    property int activeTab: 0
    // Follows the search box. Clear it with searchCleared(): assigning it here
    // would break the binding and later searches would do nothing.
    property string searchQuery: ""
    signal searchCleared()
    signal openNetworkEditorRequested(var profile)
    signal removeNetworkDriveRequested(string id, string label)

    readonly property bool isCompact: width < 660
    // Width of one segmented-control button across every settings page.
    readonly property real segmentWidth: isCompact ? 64 : 92

    // Tab order in the rail. `index` is the stable tab id used by
    // window.settingsTab and the settings:// URL slugs in main.qml.
    readonly property int aboutIndex: 10
    // Dev Options is appended after About and Sync, only while unlocked.
    readonly property int devOptionsIndex: 12
    readonly property bool devOptionsAvailable: theme.devOptionsUnlocked === true
    // Five quick clicks on the About entry reveal Dev Options.
    readonly property int aboutUnlockClicksNeeded: 5
    readonly property int aboutUnlockClickGapMs: 1200
    property int aboutUnlockClicks: 0
    property double aboutUnlockLastMs: 0
    function registerAboutClick() {
        if (theme.devOptionsUnlocked)
            return false;
        var now = Date.now();
        if (now - aboutUnlockLastMs > aboutUnlockClickGapMs)
            aboutUnlockClicks = 0;
        aboutUnlockLastMs = now;
        aboutUnlockClicks += 1;
        if (aboutUnlockClicks < aboutUnlockClicksNeeded)
            return false;
        aboutUnlockClicks = 0;
        aboutUnlockLastMs = 0;
        theme.devOptionsUnlocked = true;
        if (typeof window !== "undefined" && window && typeof window.toast === "function")
            window.toast("info", qsTr("Dev Options unlocked"));
        activeTab = devOptionsIndex;
        return true;
    }
    readonly property var mainTabsModel: {
        var t = [
            { id: "appearance", index: 0, name: qsTr("Appearance"), iconName: "palette", subtitle: qsTr("Theme, surfaces, icons, top bar and sidebar") },
            { id: "text", index: 1, name: qsTr("Text & Language"), iconName: "text-aa", subtitle: qsTr("Fonts, text size and interface language") },
            { id: "files", index: 2, name: qsTr("Files & Views"), iconName: "squares-four", subtitle: qsTr("Density, thumbnails and search") },
            { id: "behavior", index: 3, name: qsTr("Behavior"), iconName: "cursor-click", subtitle: qsTr("Opening, mouse and scrolling, and startup") },
            { id: "apps", index: 4, name: qsTr("Default Apps"), iconName: "app-window", subtitle: qsTr("Terminal, file type handlers and integrations") },
            { id: "accessibility", index: 5, name: qsTr("Accessibility"), iconName: "person-arms-spread", subtitle: qsTr("Contrast, tooltips, motion and performance") },
            { id: "network", index: 6, name: qsTr("Network"), iconName: "network", subtitle: qsTr("Cloud accounts, saved network drives and auto discovery") },
            { id: "sync", index: 11, name: qsTr("Sync"), iconName: "arrows-clockwise", subtitle: qsTr("Folders Syncthing keeps the same on your devices") }
        ];
        t.push({ id: "share", index: 7, name: qsTr("Share"), iconName: "share-network", subtitle: qsTr("Cloudflare tunnel file hosting and active streams") });
        t.push({ id: "shortcuts", index: 8, name: qsTr("Shortcuts"), iconName: "keyboard", subtitle: qsTr("Customize keyboard shortcuts across Loaf") });
        t.push({ id: "experimental", index: 9, name: qsTr("Experimental"), iconName: "sparkle", subtitle: qsTr("Preview features that unlock extra settings") });
        return t;
    }

    readonly property var allTabsModel: {
        var all = [].concat(mainTabsModel);
        all.push({ id: "about", index: aboutIndex, name: qsTr("About Loaf"), iconName: "bread", subtitle: qsTr("Version info, credits, and links") });
        if (devOptionsAvailable)
            all.push({ id: "devoptions", index: devOptionsIndex, name: qsTr("Dev Options"), iconName: "terminal-window", subtitle: qsTr("Build details, diagnostics and the component gallery") });
        return all;
    }

    readonly property var currentTabInfo: {
        for (var i = 0; i < allTabsModel.length; ++i) {
            if (allTabsModel[i].index === activeTab) return allTabsModel[i];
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
        if (loadedTabs[index]) return;
        var t = Object.assign({}, loadedTabs);
        t[index] = true;
        loadedTabs = t;
    }
    function wantTab(index) {
        return !!loadedTabs[index] || searchQuery.length > 0;
    }
    Component.onCompleted: { ensureLoaded(activeTab); warmTimer.start(); }

    // Build the remaining tabs in the background, one at a time, so later
    // clicks switch instantly.
    Timer {
        id: warmTimer
        interval: 250
        repeat: true
        property int next: 0
        onTriggered: {
            while (next <= settingsView.aboutIndex && settingsView.loadedTabs[next]) next++;
            if (next > settingsView.aboutIndex) { stop(); return; }
            settingsView.ensureLoaded(next);
        }
    }

    function countOf(loader) {
        return loader.item ? loader.item.matchCount : 0;
    }
    readonly property var tabLoaders: ({
        appearance: tabAppearance, text: tabText, files: tabFiles, behavior: tabBehavior,
        apps: tabApps, accessibility: tabAccessibility, network: tabNetwork, sync: tabSync,
        share: tabShare, shortcuts: tabShortcuts, experimental: tabExperimental, about: tabAbout,
        devoptions: tabDevOptions
    })

    readonly property int totalMatches: countOf(tabAppearance) + countOf(tabText)
        + countOf(tabFiles) + countOf(tabBehavior) + countOf(tabApps)
        + countOf(tabAccessibility) + countOf(tabNetwork) + countOf(tabSync)
        + countOf(tabShare)
        + countOf(tabShortcuts) + countOf(tabExperimental) + countOf(tabAbout)
        + countOf(tabDevOptions)

    // Pages still being built have not been counted yet.
    readonly property bool allCounted: {
        for (var id in tabLoaders) {
            if (tabLoaders[id].active && tabLoaders[id].status !== Loader.Ready)
                return false;
        }
        return true;
    }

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
        if (settingsView.activeTab === settingsView.devOptionsIndex) {
            selectionHighlight.targetY = devNavBtn.mapToItem(navRail, 0, 0).y;
            return;
        }
        var m = mainTabsModel || [];
        for (var i = 0; i < m.length; ++i) {
            if (m[i].index === settingsView.activeTab) {
                // A short window can leave the current tab scrolled out.
                tabNavList.positionViewAtIndex(i, ListView.Contain);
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
        if (activeTab === devOptionsIndex && !devOptionsAvailable) {
            activeTab = aboutIndex;
            return;
        }
        ensureLoaded(activeTab);
        Qt.callLater(updateHighlight);
    }
    onDevOptionsAvailableChanged: {
        if (!devOptionsAvailable && activeTab === devOptionsIndex)
            activeTab = aboutIndex;
        Qt.callLater(updateHighlight);
    }
    onIsCompactChanged: Qt.callLater(updateHighlight)

    Connections {
        target: window
        function onSettingsTabChanged() {
            if (settingsView.activeTab !== window.settingsTab)
                settingsView.activeTab = window.settingsTab;
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 8

        // Navigation rail, laid out like the main sidebar.
        Rectangle {
            id: navRail
            Layout.fillHeight: true
            Layout.preferredWidth: settingsView.isCompact ? 68 : 220
            // Tabs are 56 tall with a label beside the icon, 44 in the icon-only rail.
            readonly property real itemHeight: 44
            color: "transparent"
            clip: true

            Behavior on Layout.preferredWidth {
                enabled: theme.animate
                NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
            }
            // Selection highlight that springs to the current tab.
            Rectangle {
                id: selectionHighlight
                z: 1
                x: 12
                width: settingsView.isCompact ? 44 : (navRail.width - 24)
                height: navRail.itemHeight
                radius: theme.scaledRadius(height / 2)
                color: theme.secondaryContainer
                visible: opacity > 0.01
                opacity: targetY >= 0 ? 1.0 : 0.0
                property real targetY: -100
                y: targetY

                Behavior on y {
                    enabled: theme.animate
                    NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
                }
                Behavior on width {
                    enabled: theme.animate
                    NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
                }
                Behavior on opacity {
                    enabled: theme.animate
                    NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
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
                    Layout.preferredHeight: navRail.itemHeight
                    height: navRail.itemHeight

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
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 4 }

                    onContentYChanged: settingsView.updateHighlight()
                    onCountChanged: Qt.callLater(settingsView.updateHighlight)
                    Component.onCompleted: Qt.callLater(settingsView.updateHighlight)

                    delegate: Item {
                        id: tabItem
                        width: tabNavList.width
                        height: navRail.itemHeight

                        readonly property bool isCurrent: modelData.index === settingsView.activeTab
                        readonly property bool isHovered: tabMouse.containsMouse && settingsView.hoveredTab === modelData.id
                        readonly property int tabMatches: settingsView.getTabMatchCount(modelData.id)
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData.name
                        Accessible.onPressAction: settingsView.activeTab = modelData.index
                        Keys.onReturnPressed: settingsView.activeTab = modelData.index
                        Keys.onEnterPressed: settingsView.activeTab = modelData.index
                        Keys.onSpacePressed: settingsView.activeTab = modelData.index


                        Rectangle {
                            x: 12
                            width: settingsView.isCompact ? 44 : (tabItem.width - 24)
                            height: navRail.itemHeight
                            radius: theme.scaledRadius(tabMouse.pressed ? 14 : height / 2)
                            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                            color: tabItem.isHovered && !tabItem.isCurrent ? theme.hoverOverlay : "transparent"
                            // Fade in only; drop instantly so it never overlaps the travelling highlight.
                            Behavior on color { enabled: theme.animate && tabItem.isHovered && !tabItem.isCurrent; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                        }

                        Item {
                            id: iconContainer
                            x: 12
                            width: 44
                            height: navRail.itemHeight
                            scale: tabMouse.pressed ? 0.88 : (tabItem.isHovered ? 1.08 : 1.0)
                            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                            LoafIcon {
                                anchors.centerIn: parent
                                name: modelData.iconName
                                size: 20
                                color: tabItem.isCurrent ? theme.secondaryContainerFg : (tabItem.isHovered ? theme.textMain : theme.textMuted)
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            }

                            // Search match count.
                            Rectangle {
                                visible: settingsView.isCompact && settingsView.searchQuery.length > 0 && tabMatches > 0
                                anchors.top: parent.top
                                anchors.right: parent.right
                                anchors.topMargin: 4
                                anchors.rightMargin: 4
                                width: 8
                                height: 8
                                radius: theme.scaledRadius(4)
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
                            color: tabItem.isCurrent ? theme.secondaryContainerFg : (tabItem.isHovered ? theme.textMain : theme.textMuted)
                            font.pixelSize: theme.fs(13)
                            font.bold: tabItem.isCurrent
                            font.family: theme.fontFamily
                            elide: Text.ElideRight
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        }

                        Rectangle {
                            id: badgeContainer
                            visible: !settingsView.isCompact && settingsView.searchQuery.length > 0 && tabMatches > 0
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            radius: theme.pillRadius(width, height)
                            color: isCurrent ? theme.surfaceContainerHighest : theme.primaryContainer
                            implicitHeight: 20
                            implicitWidth: Math.max(16, badgeTxt.implicitWidth + 8)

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
                            onEntered: { settingsView.hoveredTab = modelData.id; if (settingsView.isCompact) tooltip.show(tabMouse, modelData.name); }
                            onExited: { if (settingsView.hoveredTab === modelData.id) settingsView.hoveredTab = ""; tooltip.hide(tabMouse); }
                            onClicked: {
                                if (settingsView.searchQuery.length > 0) {
                                    settingsView.searchCleared();
                                }
                                settingsView.activeTab = modelData.index;
                            }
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

                // Dev Options, once unlocked, sits right above About.
                Item {
                    id: devNavBtn
                    visible: settingsView.devOptionsAvailable
                    Layout.fillWidth: true
                    Layout.preferredHeight: navRail.itemHeight
                    height: navRail.itemHeight

                    readonly property bool isCurrent: settingsView.activeTab === settingsView.devOptionsIndex
                    readonly property bool isHovered: devMouse.containsMouse && settingsView.hoveredTab === "devoptions"
                    readonly property int devMatches: settingsView.getTabMatchCount("devoptions")
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Dev Options")
                    Accessible.onPressAction: settingsView.activeTab = settingsView.devOptionsIndex
                    Keys.onReturnPressed: settingsView.activeTab = settingsView.devOptionsIndex
                    Keys.onEnterPressed: settingsView.activeTab = settingsView.devOptionsIndex
                    Keys.onSpacePressed: settingsView.activeTab = settingsView.devOptionsIndex


                    Rectangle {
                        x: 12
                        width: settingsView.isCompact ? 44 : (devNavBtn.width - 24)
                        height: navRail.itemHeight
                        radius: theme.scaledRadius(devMouse.pressed ? 14 : height / 2)
                        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                        color: (devNavBtn.isHovered && !devNavBtn.isCurrent) ? theme.hoverOverlay : "transparent"
                        Behavior on color { enabled: theme.animate && devNavBtn.isHovered && !devNavBtn.isCurrent; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                    }

                    Item {
                        id: devIconBox
                        x: 12
                        width: 44
                        height: navRail.itemHeight
                        scale: devMouse.pressed ? 0.88 : (devNavBtn.isHovered ? 1.08 : 1.0)
                        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "terminal-window"
                            size: 20
                            color: devNavBtn.isCurrent ? theme.secondaryContainerFg : (devMouse.containsMouse ? theme.textMain : theme.textMuted)
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        }

                        // Search match count.
                        Rectangle {
                            visible: settingsView.isCompact && settingsView.searchQuery.length > 0 && devNavBtn.devMatches > 0
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 4
                            anchors.rightMargin: 4
                            width: 8
                            height: 8
                            radius: theme.scaledRadius(4)
                            color: devNavBtn.isCurrent ? theme.textMain : theme.primary
                        }
                    }

                    Text {
                        anchors.left: devIconBox.right
                        anchors.leftMargin: 8
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !settingsView.isCompact
                        text: qsTr("Dev Options")
                        color: devNavBtn.isCurrent ? theme.secondaryContainerFg : (devMouse.containsMouse ? theme.textMain : theme.textMuted)
                        font.pixelSize: theme.fs(13)
                        font.bold: devNavBtn.isCurrent
                        elide: Text.ElideRight
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    MouseArea {
                        id: devMouse
                        objectName: "devNavMouse"
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: { settingsView.hoveredTab = "devoptions"; if (settingsView.isCompact) tooltip.show(devMouse, qsTr("Dev Options")); }
                        onExited: { if (settingsView.hoveredTab === "devoptions") settingsView.hoveredTab = ""; tooltip.hide(devMouse); }
                        onClicked: {
                            if (settingsView.searchQuery.length > 0) {
                                settingsView.searchCleared();
                            }
                            settingsView.activeTab = settingsView.devOptionsIndex;
                        }
                    }
                }

                // About Loaf, pinned to the bottom like Settings in the sidebar.
                Item {
                    id: aboutNavBtn
                    Layout.fillWidth: true
                    Layout.preferredHeight: navRail.itemHeight
                    height: navRail.itemHeight

                    readonly property bool isCurrent: settingsView.activeTab === settingsView.aboutIndex
                    readonly property bool isHovered: aboutMouse.containsMouse && settingsView.hoveredTab === "about"
                    readonly property int aboutMatches: settingsView.getTabMatchCount("about")
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("About Loaf")
                    Accessible.onPressAction: settingsView.activeTab = settingsView.aboutIndex
                    Keys.onReturnPressed: settingsView.activeTab = settingsView.aboutIndex
                    Keys.onEnterPressed: settingsView.activeTab = settingsView.aboutIndex
                    Keys.onSpacePressed: settingsView.activeTab = settingsView.aboutIndex


                    Rectangle {
                        x: 12
                        width: settingsView.isCompact ? 44 : (aboutNavBtn.width - 24)
                        height: navRail.itemHeight
                        radius: theme.scaledRadius(aboutMouse.pressed ? 14 : height / 2)
                        Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                        color: (aboutNavBtn.isHovered && !aboutNavBtn.isCurrent) ? theme.hoverOverlay : "transparent"
                        Behavior on color { enabled: theme.animate && aboutNavBtn.isHovered && !aboutNavBtn.isCurrent; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                    }

                    Item {
                        id: aboutIconBox
                        x: 12
                        width: 44
                        height: navRail.itemHeight
                        scale: aboutMouse.pressed ? 0.88 : (aboutNavBtn.isHovered ? 1.08 : 1.0)
                        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "bread"
                            size: 20
                            color: aboutNavBtn.isCurrent ? theme.secondaryContainerFg : (aboutMouse.containsMouse ? theme.textMain : theme.textMuted)
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        }

                        // Search match count.
                        Rectangle {
                            visible: settingsView.isCompact && settingsView.searchQuery.length > 0 && aboutNavBtn.aboutMatches > 0
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 4
                            anchors.rightMargin: 4
                            width: 8
                            height: 8
                            radius: theme.scaledRadius(4)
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
                        color: aboutNavBtn.isCurrent ? theme.secondaryContainerFg : (aboutMouse.containsMouse ? theme.textMain : theme.textMuted)
                        font.pixelSize: theme.fs(13)
                        font.bold: aboutNavBtn.isCurrent
                        elide: Text.ElideRight
                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    MouseArea {
                        id: aboutMouse
                        objectName: "aboutNavMouse"
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: { settingsView.hoveredTab = "about"; if (settingsView.isCompact) tooltip.show(aboutMouse, qsTr("About Loaf")); }
                        onExited: { if (settingsView.hoveredTab === "about") settingsView.hoveredTab = ""; tooltip.hide(aboutMouse); }
                        onClicked: {
                            if (settingsView.searchQuery.length > 0) {
                                settingsView.searchCleared();
                            }
                            if (!settingsView.registerAboutClick())
                                settingsView.activeTab = settingsView.aboutIndex;
                        }
                    }
                }
            }
        }

        Rectangle {
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            color: theme.outlineAlpha(theme.separator)
        }

        // Page content.
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            color: "transparent"
            clip: true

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

                    Loader {
                        id: tabAppearance
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(0)
                        visible: settingsView.tabShown(0, settingsView.countOf(tabAppearance))
                        sourceComponent: Component { AppearanceTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(0) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabText
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(1)
                        visible: settingsView.tabShown(1, settingsView.countOf(tabText))
                        sourceComponent: Component { TextTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(1) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabFiles
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(2)
                        visible: settingsView.tabShown(2, settingsView.countOf(tabFiles))
                        sourceComponent: Component { FilesTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(2) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabBehavior
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(3)
                        visible: settingsView.tabShown(3, settingsView.countOf(tabBehavior))
                        sourceComponent: Component { BehaviorTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(3) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabApps
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(4)
                        visible: settingsView.tabShown(4, settingsView.countOf(tabApps))
                        sourceComponent: Component { DefaultAppsTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(4) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabAccessibility
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(5)
                        visible: settingsView.tabShown(5, settingsView.countOf(tabAccessibility))
                        sourceComponent: Component { AccessibilityTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(5) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabNetwork
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(6)
                        visible: settingsView.tabShown(6, settingsView.countOf(tabNetwork))
                        sourceComponent: Component { NetworkTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(6) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        Connections {
                            target: tabNetwork.item
                            ignoreUnknownSignals: true
                            function onOpenNetworkEditorRequested(p) { settingsView.openNetworkEditorRequested(p); }
                            function onRemoveNetworkDriveRequested(id, l) { settingsView.removeNetworkDriveRequested(id, l); }
                        }
                    }

                    Loader {
                        id: tabSync
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(11)
                        visible: settingsView.tabShown(11, settingsView.countOf(tabSync))
                        sourceComponent: Component { SyncTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(11) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabShare
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(7)
                        visible: settingsView.tabShown(7, settingsView.countOf(tabShare))
                        sourceComponent: Component { ShareTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(7) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabShortcuts
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(8)
                        visible: settingsView.tabShown(8, settingsView.countOf(tabShortcuts))
                        sourceComponent: Component { ShortcutsTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(8) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabExperimental
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(9)
                        visible: settingsView.tabShown(9, settingsView.countOf(tabExperimental))
                        sourceComponent: Component { ExperimentalTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(9) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }

                    Loader {
                        id: tabAbout
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.wantTab(settingsView.aboutIndex)
                        visible: settingsView.tabShown(settingsView.aboutIndex, settingsView.countOf(tabAbout))
                        sourceComponent: Component { AboutTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.tabRevealed(settingsView.aboutIndex) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        Connections {
                            target: tabAbout.item
                            ignoreUnknownSignals: true
                            function onLogoClicked() { settingsView.registerAboutClick(); }
                        }
                    }

                    Loader {
                        id: tabDevOptions
                        Layout.fillWidth: true
                        asynchronous: true
                        active: settingsView.devOptionsAvailable && settingsView.wantTab(settingsView.devOptionsIndex)
                        visible: settingsView.devOptionsAvailable && settingsView.tabShown(settingsView.devOptionsIndex, settingsView.countOf(tabDevOptions))
                        sourceComponent: Component { DevOptionsTab { searchQuery: settingsView.searchQuery } }
                        opacity: settingsView.devOptionsAvailable && settingsView.tabRevealed(settingsView.devOptionsIndex) ? 1.0 : 0.0
                        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    }
                }
            }

            // No search results. Outside the scrolled column, which is only as
            // tall as what it holds, so this can sit in the middle of the page.
            ColumnLayout {
                id: noResults
                objectName: "settingsNoResults"
                anchors.centerIn: parent
                width: Math.min(parent.width - 2 * contentScroll.anchors.margins, 420)
                spacing: 10
                visible: settingsView.searchQuery.length > 0 && settingsView.allCounted
                    && settingsView.totalMatches === 0

                LoafIcon {
                    Layout.alignment: Qt.AlignHCenter
                    name: "magnifying-glass"
                    size: 44
                    color: theme.textMuted
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("No settings found matching \"") + settingsView.searchQuery + "\""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    color: theme.textMuted
                    font.pixelSize: theme.fs(14)
                    font.family: theme.headerFontFamily
                    font.weight: theme.hfw()
                }
                LoafButton {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("Clear search")
                    icon: "x"
                    variant: "tonal"
                    onClicked: settingsView.searchCleared()
                }
            }
        }
    }
}
