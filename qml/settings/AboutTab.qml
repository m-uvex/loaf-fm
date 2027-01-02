import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf

ColumnLayout {
    id: root
    signal logoClicked()

    property string searchQuery: ""

    property var contributors: []
    property bool contributorsLoading: false

    // When the cached About data was fetched; older than a day is refetched.
    property double lastRefreshMs: 0
    // Failed refreshes pause until this time so switching tabs does not retry at once.
    property double retryAfterMs: 0

    readonly property bool isCompact: (typeof settingsView !== "undefined" && settingsView.isCompact) || root.width < 560
    readonly property string repoUrl: "https://github.com/m-uvex/loaf"
    readonly property string siteUrl: "https://loaf.muvex.dev"
    readonly property string discordUrl: "https://discord.gg/VCZf2AqCAG"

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

    // Update status is written by the updater to a file, so it is re-read on a
    // timer and reflects checks started from any window.
    property var updateStatus: ({ state: "idle", message: "", label: "", channel: "" })
    readonly property bool updateBusy: updateStatus.state === "checking" || updateStatus.state === "downloading"
    // Packaged (Nix, pacman, apt, Flatpak...) and source installs are updated elsewhere.
    readonly property bool updateUnsupported: updateStatus.state === "managed" || updateStatus.state === "source"

    function refreshUpdateStatus() {
        if (typeof core === "undefined" || !core)
            return;
        try {
            updateStatus = JSON.parse(core.update_status_json());
        } catch (e) {
            // Keep the last known status if the reply is unreadable.
        }
    }

    function checkForUpdates(apply) {
        core.start_update(apply);
        refreshUpdateStatus();
    }

    readonly property string versionText: {
        var s = updateStatus;
        var version = s.version || Qt.application.version;
        if (s.build_kind === "nightly")
            return s.label;
        if (s.build_kind === "debug")
            return s.commit ? qsTr("Debug build %1 (%2)").arg(version).arg(s.commit) : qsTr("Debug build %1").arg(version);
        if (s.build_kind === "local")
            return s.commit ? qsTr("Local build %1 (%2)").arg(version).arg(s.commit) : qsTr("Local build %1").arg(version);
        return qsTr("Version %1").arg(version);
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.visible
        triggeredOnStart: true
        onTriggered: root.refreshUpdateStatus()
    }

    property int filesOpened: 0
    property int daysWithLoaf: 1
    property int devicesPaired: 0
    function refreshStats() {
        if (typeof core === "undefined" || !core)
            return;
        filesOpened = Number(core.get_setting("statsFilesOpened") || "0");
        var first = Number(core.get_setting("statsFirstRun") || "0");
        daysWithLoaf = first > 0 ? Math.floor((Date.now() - first) / 86400000) + 1 : 1;
        var drives = [];
        try { drives = JSON.parse(core.drives_json || "[]"); } catch (e) {}
        devicesPaired = drives.filter(function(d) {
            return d.provider === "mtp" || d.provider === "kdeconnect" || d.provider === "nectarlink";
        }).length;
    }
    function compact(n) {
        return n < 1000 ? String(n) : (n < 10000 ? (Math.floor(n / 100) / 10) + "k" : Math.floor(n / 1000) + "k");
    }
    readonly property string versionChip: updateStatus.build_kind === "nightly"
        ? updateStatus.label : "v" + (updateStatus.version || Qt.application.version)

    readonly property bool matchAbout: matches("about loaf version credits github contributors license repo description website discord community issue bug report")
    readonly property bool matchUpdates: matches("update updates version nightly channel automatic auto release build")
    readonly property bool matchContributors: contributors.length > 0 && matches("contributors people team authors credits github")
    readonly property bool matchCache: matches("cache storage clear space disk previews size clean")
    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchAbout ? 1 : 0) + (matchUpdates ? 1 : 0) + (matchContributors ? 1 : 0) + (matchCache ? 1 : 0))
        : 0

    property string cacheSize: ""
    property bool cacheJustCleared: false

    function refreshCacheSize() {
        if (typeof core !== "undefined" && core)
            cacheSize = core.cache_size_text();
    }

    Timer {
        id: clearedReset
        interval: 2500
        onTriggered: root.cacheJustCleared = false
    }

    Timer {
        id: requestTimeout
        interval: 9000
        repeat: false
        onTriggered: {
            if (!root.contributorsLoading)
                return;
            root.contributorsLoading = false;
            root.retryAfterMs = Date.now() + 15 * 60 * 1000;
        }
    }

    function refreshFailed(status) {
        requestTimeout.stop();
        root.contributorsLoading = false;
        // A rate-limited reply lifts when the hourly window resets; anything
        // else gets a shorter pause before the next attempt.
        var wait = (status === 403 || status === 429) ? 60 * 60 * 1000 : 15 * 60 * 1000;
        root.retryAfterMs = Date.now() + wait;
        if ((status === 403 || status === 429) && typeof core !== "undefined" && core)
            core.set_setting("aboutBlockedUntil", String(root.retryAfterMs));
    }

    function loadCache() {
        if (typeof core === "undefined" || !core)
            return;
        root.retryAfterMs = Number(core.get_setting("aboutBlockedUntil") || "0");
        try {
            var cached = JSON.parse(core.get_setting("aboutCache") || "{}");
            if (cached && Array.isArray(cached.contributors))
                root.contributors = cached.contributors;
            if (cached && typeof cached.fetchedAt === "number" && cached.fetchedAt > root.lastRefreshMs)
                root.lastRefreshMs = cached.fetchedAt;
        } catch (e) { /* keep the bundled data */ }
    }

    function saveCache() {
        if (typeof core === "undefined" || !core)
            return;
        core.set_setting("aboutCache", JSON.stringify({
            contributors: root.contributors,
            fetchedAt: root.lastRefreshMs
        }));
    }

    // Asks GitHub again only when the cache is stale and no failure pause is active.
    function maybeRefresh() {
        if (root.contributorsLoading)
            return;
        var now = Date.now();
        if (now < root.retryAfterMs)
            return;
        if (root.contributors.length > 0 && now - root.lastRefreshMs < 24 * 60 * 60 * 1000)
            return;
        refreshRepository();
    }

    // Pulls the live contributor list.
    function refreshRepository() {
        if (root.contributorsLoading)
            return;
        root.contributorsLoading = true;
        requestTimeout.restart();

        var people = new XMLHttpRequest();
        people.onreadystatechange = function() {
            if (people.readyState !== XMLHttpRequest.DONE)
                return;
            if (people.status !== 200) {
                root.refreshFailed(people.status);
                return;
            }
            var list = [];
            try {
                var raw = JSON.parse(people.responseText);
                if (Array.isArray(raw)) {
                    for (var i = 0; i < raw.length; ++i) {
                        var c = raw[i];
                        if (!c || !c.login || /\[bot\]$/.test(c.login))
                            continue;
                        list.push({
                            login: c.login,
                            name: c.login,
                            avatar: c.avatar_url || "",
                            contributions: c.contributions || 0
                        });
                    }
                }
            } catch (e) {
                root.refreshFailed(0);
                return;
            }
            requestTimeout.stop();
            root.contributors = list;
            root.lastRefreshMs = Date.now();
            root.contributorsLoading = false;
            root.saveCache();
        };
        people.open("GET", "https://api.github.com/repos/m-uvex/loaf/contributors?per_page=100");
        people.setRequestHeader("Accept", "application/vnd.github+json");
        people.send();
    }

    // Only when the About tab is shown: no network requests just for opening Settings.
    Component.onCompleted: {
        root.loadCache();
        root.refreshStats();
        if (visible) {
            maybeRefresh();
            refreshCacheSize();
        }
    }
    onVisibleChanged: if (visible) { refreshStats(); maybeRefresh(); refreshCacheSize(); }

    Layout.fillWidth: true
    spacing: 16

    Rectangle {
        visible: root.matchAbout
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        radius: theme.scaledRadius(36)
        color: theme.primaryContainer
        implicitHeight: heroRow.implicitHeight + (root.isCompact ? 36 : 44)

        GridLayout {
            id: heroRow
            anchors.fill: parent
            anchors.margins: root.isCompact ? 18 : 22
            columns: root.isCompact ? 1 : 2
            columnSpacing: 30
            rowSpacing: 16

            MaterialShape {
                implicitWidth: root.isCompact ? 96 : 144
                implicitHeight: implicitWidth
                Layout.alignment: Qt.AlignCenter
                shape: badgeMouse.containsMouse ? MaterialShape.Sunny : MaterialShape.Cookie9Sided
                color: theme.primary
                animationDuration: theme.animate ? 450 : 0
                NumberAnimation on rotation {
                    from: 0
                    to: 360
                    duration: 18000
                    loops: Animation.Infinite
                    running: theme.animate && root.visible
                }

                LoafIcon {
                    anchors.centerIn: parent
                    rotation: -parent.rotation
                    name: "bread"
                    size: Math.round(parent.width * 0.46)
                    color: theme.primaryFg
                }

                // Five quick clicks reveal Dev Options.
                MouseArea {
                    id: badgeMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.logoClicked()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 4

                Text {
                    text: "Loaf"
                    color: theme.primaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(52)
                    font.bold: true
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("A file manager that feels warm.")
                    color: theme.primaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(14)
                    wrapMode: Text.Wrap
                }
                Flow {
                    Layout.fillWidth: true
                    Layout.topMargin: 12
                    spacing: 8

                    LoafButton {
                        visible: !root.updateUnsupported && root.updateStatus.state !== "ready"
                        enabled: !root.updateBusy
                        variant: "filled"
                        icon: root.updateStatus.state === "available" ? "download-simple" : "arrow-clockwise"
                        text: root.updateStatus.state === "available" ? qsTr("Install update") : (root.updateBusy ? qsTr("Checking…") : qsTr("Check for updates"))
                        onClicked: root.checkForUpdates(root.updateStatus.state === "available")
                    }
                    LoafButton {
                        text: qsTr("What's new")
                        icon: "article"
                        variant: "tonal"
                        onClicked: window.openLazy(updateNotesLoader, "showCurrent", [])
                    }
                }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 22
            width: Math.min(chipText.implicitWidth + 28, parent.width / 2)
            height: 36
            radius: theme.pillRadius(width, height)
            color: theme.secondaryContainer
            Text {
                id: chipText
                anchors.centerIn: parent
                width: Math.min(implicitWidth, parent.width - 16)
                elide: Text.ElideRight
                text: root.versionChip
                color: theme.secondaryContainerFg
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
            }
        }
    }

    RowLayout {
        visible: root.matchAbout
        Layout.fillWidth: true
        spacing: 12

        Repeater {
            model: [
                { value: root.compact(root.filesOpened), label: qsTr("files opened") },
                { value: String(root.daysWithLoaf), label: qsTr("days with Loaf") },
                { value: String(root.devicesPaired), label: qsTr("devices paired") }
            ]
            delegate: Rectangle {
                id: stat
                required property var modelData
                required property int index
                readonly property bool middle: index === 1
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.preferredHeight: 100
                radius: middle ? theme.pillRadius(width, height) : theme.scaledRadius(28)
                color: middle ? theme.secondaryContainer : theme.surfaceContainer

                Column {
                    anchors.left: stat.middle ? undefined : parent.left
                    anchors.leftMargin: 24
                    anchors.horizontalCenter: stat.middle ? parent.horizontalCenter : undefined
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.horizontalCenter: stat.middle ? parent.horizontalCenter : undefined
                        text: stat.modelData.value
                        color: stat.middle ? theme.secondaryContainerFg : theme.textMain
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(34)
                        font.bold: true
                    }
                    Text {
                        anchors.horizontalCenter: stat.middle ? parent.horizontalCenter : undefined
                        text: stat.modelData.label
                        color: stat.middle ? theme.secondaryContainerFg : theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(13)
                    }
                }
            }
        }
    }

    GridLayout {
        visible: root.matchAbout || root.matchContributors
        Layout.fillWidth: true
        columns: root.isCompact ? 1 : 2
        columnSpacing: 12
        rowSpacing: 12

        ColumnLayout {
            visible: root.matchAbout
            Layout.fillWidth: true
            spacing: 2

            Repeater {
                id: links
                model: [
                    { title: "GitHub", icon: "github-logo", url: root.repoUrl },
                    { title: qsTr("Website"), icon: "globe", url: root.siteUrl },
                    { title: "Discord", icon: "discord-logo", url: root.discordUrl },
                    { title: qsTr("Report a bug"), icon: "bug", url: root.repoUrl + "/issues/new?template=bug_report.md" },
                    { title: qsTr("Translate"), icon: "translate", url: "https://hosted.weblate.org/projects/loaf-fm/" },
                    { title: qsTr("Licenses"), icon: "gavel", url: root.repoUrl + "/blob/main/THIRD-PARTY-LICENSES.md" }
                ]
                delegate: LoafJoinedRect {
                    id: link
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    Layout.preferredHeight: 52
                    readonly property real big: theme.scaledRadius(24)
                    readonly property real small: theme.scaledRadius(8)
                    radius: small
                    color: linkMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
                    Component.onCompleted: {
                        if (!("topLeftRadius" in link))
                            return;
                        link["topLeftRadius"] = Qt.binding(function() { return link.index === 0 ? link.big : link.small; });
                        link["topRightRadius"] = Qt.binding(function() { return link.index === 0 ? link.big : link.small; });
                        link["bottomLeftRadius"] = Qt.binding(function() { return link.index === links.count - 1 ? link.big : link.small; });
                        link["bottomRightRadius"] = Qt.binding(function() { return link.index === links.count - 1 ? link.big : link.small; });
                    }
                    Accessible.role: Accessible.Link
                    Accessible.name: modelData.title
                    activeFocusOnTab: true
                    Keys.onReturnPressed: Qt.openUrlExternally(modelData.url)
                    border.width: nativeBridge.keyboardNav && activeFocus ? 2 : 0
                    border.color: theme.secondary

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 22
                        anchors.rightMargin: 22
                        spacing: 16
                        LoafIcon { name: link.modelData.icon; size: 18; color: theme.textMain }
                        Text {
                            Layout.fillWidth: true
                            text: link.modelData.title
                            color: theme.textMain
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(13)
                        }
                        LoafIcon { name: "arrow-up-right"; size: 16; color: theme.textMain }
                    }
                    MouseArea {
                        id: linkMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Qt.openUrlExternally(link.modelData.url)
                    }
                }
            }
        }

        Rectangle {
            visible: root.matchContributors
            Layout.fillWidth: root.isCompact
            Layout.preferredWidth: 300
            Layout.fillHeight: true
            implicitHeight: baked.implicitHeight + 44
            radius: theme.scaledRadius(28)
            color: theme.secondaryContainer

            ColumnLayout {
                id: baked
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 22
                spacing: 14

                Text {
                    text: qsTr("Baked by")
                    color: theme.secondaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(14)
                    font.bold: true
                }
                Flow {
                    Layout.fillWidth: true
                    spacing: 6

                    Repeater {
                        model: root.contributors.slice(0, 10)

                        delegate: Item {
                            id: face
                            required property var modelData
                            required property int index
                            readonly property int shape: [MaterialShape.Cookie9Sided, MaterialShape.Clover4Leaf,
                                MaterialShape.Sunny, MaterialShape.Pentagon, MaterialShape.Cookie6Sided,
                                MaterialShape.Flower, MaterialShape.Circle, MaterialShape.Cookie4Sided,
                                MaterialShape.SoftBurst, MaterialShape.Clover8Leaf][index % 10]
                            width: 46
                            height: 46
                            z: chipMouse.containsMouse ? 1 : 0

                            MaterialShape {
                                anchors.fill: parent
                                shape: face.shape
                                color: [theme.primary, theme.tertiaryContainer, theme.primaryContainer][face.index % 3]
                                animationDuration: 0
                                Text {
                                    anchors.centerIn: parent
                                    text: face.modelData.login ? face.modelData.login.charAt(0).toUpperCase() : "?"
                                    color: face.index % 3 === 0 ? theme.primaryFg : theme.textMain
                                    font.pixelSize: theme.fs(13)
                                    font.bold: true
                                }
                            }
                            Item {
                                id: avatarMask
                                anchors.fill: parent
                                visible: false
                                layer.enabled: true
                                MaterialShape {
                                    anchors.fill: parent
                                    shape: face.shape
                                    color: "white"
                                    animationDuration: 0
                                }
                            }
                            Image {
                                anchors.fill: parent
                                visible: status === Image.Ready
                                source: face.modelData.avatar ? face.modelData.avatar + (face.modelData.avatar.indexOf("?") >= 0 ? "&" : "?") + "s=80" : ""
                                asynchronous: true
                                sourceSize.width: 80
                                sourceSize.height: 80
                                fillMode: Image.PreserveAspectCrop
                                layer.enabled: status === Image.Ready
                                layer.effect: OpacityMask { maskSource: avatarMask }
                            }
                            MouseArea {
                                id: chipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: tooltip.show(chipMouse, "@" + face.modelData.login)
                                onExited: tooltip.hide(chipMouse)
                                onClicked: Qt.openUrlExternally(root.repoUrl + "/graphs/contributors")
                            }
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Contributors, thank you.")
                    color: theme.secondaryContainerFg
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                    wrapMode: Text.Wrap
                }
            }
        }
    }

    SettingCard {
        visible: root.matchUpdates
        title: qsTr("Updates")
        subtitle: root.updateUnsupported
            ? qsTr("Updated outside Loaf")
            : (root.updateStatus.message || qsTr("Loaf checks GitHub and lets you review release notes before updating"))
        icon: "arrow-clockwise"

        // Shown instead of the controls when another tool owns this install.
        ColumnLayout {
            visible: root.updateUnsupported
            Layout.fillWidth: true
            spacing: 10

            LoafIcon {
                Layout.alignment: Qt.AlignHCenter
                name: "info"
                size: 28
                color: theme.primary
            }
            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: root.updateStatus.message
                color: theme.textMain
                font.pixelSize: theme.fs(14)
            }
        }

        SettingRow {
            visible: !root.updateUnsupported
            icon: "arrow-circle-down"
            title: qsTr("Download updates automatically")
            subtitle: qsTr("Download new builds in the background without asking")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("autoUpdate") === "true" : false
                onToggled: function(checked) { if (typeof core !== "undefined" && core) core.set_setting("autoUpdate", checked ? "true" : "false") }
            }
        }

        SettingRow {
            visible: !root.updateUnsupported
            icon: "git-branch"
            title: qsTr("Follow nightly builds")
            subtitle: qsTr("Use the rolling nightly instead of tagged releases")

            LoafSwitch {
                checked: root.updateStatus.channel === "nightly"
                onToggled: function(checked) {
                    core.set_setting("updateChannel", checked ? "nightly" : "stable");
                    root.checkForUpdates(false);
                }
            }
        }
    }

    SettingCard {
        visible: root.matchCache
        title: qsTr("Storage")
        subtitle: qsTr("Previews and cover art Loaf keeps so they open instantly")
        icon: "hard-drives"

        SettingRow {
            icon: "broom"
            title: qsTr("Cache")
            subtitle: qsTr("Old files are removed on their own once the cache passes 512 MB")

            RowLayout {
                spacing: 10

                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    radius: theme.pillRadius(width, height)
                    color: theme.secondaryContainer
                    implicitHeight: 28
                    implicitWidth: cacheSizeText.implicitWidth + 22

                    Text {
                        id: cacheSizeText
                        anchors.centerIn: parent
                        text: root.cacheSize || "…"
                        color: theme.secondaryContainerFg
                        font.pixelSize: theme.fs(12)
                        font.bold: true
                        font.family: theme.fontFamily
                    }
                }

                LoafButton {
                    variant: "tonal"
                    icon: root.cacheJustCleared ? "check" : "broom"
                    text: root.cacheJustCleared ? qsTr("Cleared") : qsTr("Clear cache")
                    enabled: !root.cacheJustCleared && root.cacheSize !== "0 B"
                    onClicked: {
                        root.cacheSize = core.clear_cache();
                        root.cacheJustCleared = true;
                        clearedReset.restart();
                    }
                }
            }
        }
    }
}
