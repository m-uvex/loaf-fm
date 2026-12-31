import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import app.loaf

ColumnLayout {
    id: root
    signal logoClicked()

    property string searchQuery: ""

    property string repoDescription: qsTr("A beautiful and fast Rust-based Material 3 Expressive file manager for Linux.")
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
            if (cached && typeof cached.description === "string" && cached.description.length > 0)
                root.repoDescription = cached.description;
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
            description: root.repoDescription,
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

    // Pulls the live repository description and contributor list.
    function refreshRepository() {
        if (root.contributorsLoading)
            return;
        root.contributorsLoading = true;
        requestTimeout.restart();

        var repo = new XMLHttpRequest();
        repo.onreadystatechange = function() {
            if (repo.readyState !== XMLHttpRequest.DONE)
                return;
            if (repo.status !== 200)
                return;
            try {
                var info = JSON.parse(repo.responseText);
                if (info && typeof info.description === "string" && info.description.length > 0) {
                    root.repoDescription = info.description;
                    root.saveCache();
                }
            } catch (e) { /* keep the bundled description */ }
        };
        repo.open("GET", "https://api.github.com/repos/m-uvex/loaf");
        repo.setRequestHeader("Accept", "application/vnd.github+json");
        repo.send();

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
        if (visible) {
            maybeRefresh();
            refreshCacheSize();
        }
    }
    onVisibleChanged: if (visible) { maybeRefresh(); refreshCacheSize(); }

    Layout.fillWidth: true
    spacing: 16

    Rectangle {
        visible: root.matchAbout
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        radius: theme.radiusXl
        color: theme.surfaceContainer
        border.width: 1
        border.color: theme.outlineAlpha(theme.borderSubtle)
        implicitHeight: heroCol.implicitHeight + (root.isCompact ? 36 : 56)

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationNormal } }

        ColumnLayout {
            id: heroCol
            anchors.fill: parent
            anchors.margins: root.isCompact ? 18 : 28
            spacing: root.isCompact ? 14 : 18

            // Icon + wordmark + version, all sharing one vertical band.
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: root.isCompact ? 14 : 18

                Rectangle {
                    id: logoBadge
                    Layout.alignment: Qt.AlignVCenter
                    Layout.preferredWidth: heroText.implicitHeight + 4
                    Layout.preferredHeight: heroText.implicitHeight + 4
                    radius: theme.scaledRadius(width * 0.28)
                    color: theme.primaryContainer
                    border.width: 2
                    border.color: theme.primary

                    LoafIcon {
                        anchors.centerIn: parent
                        name: "bread"
                        size: Math.round(parent.width * 0.52)
                        color: theme.primaryContainerFg
                    }

                    // Five quick clicks reveal Dev Options.
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.logoClicked()
                    }
                }

                ColumnLayout {
                    id: heroText
                    Layout.alignment: Qt.AlignVCenter
                    spacing: root.isCompact ? 5 : 8

                    Text {
                        Layout.alignment: Qt.AlignLeft
                        text: "Loaf"
                        color: theme.textMain
                        font.pixelSize: root.isCompact ? theme.fs(28) : theme.fs(34)
                        font.bold: true
                        font.letterSpacing: -0.8
                    }

                    Rectangle {
                        Layout.alignment: Qt.AlignLeft
                        radius: theme.pillRadius(width, height)
                        color: theme.secondaryContainer
                        implicitHeight: 25
                        implicitWidth: verTxt.implicitWidth + 18

                        Text {
                            id: verTxt
                            anchors.centerIn: parent
                            text: root.versionText
                            color: theme.secondaryContainerFg
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                        }
                    }
                }
            }

            // Repository description (mirrors the GitHub repo blurb).
            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                horizontalAlignment: Text.AlignHCenter
                text: root.repoDescription
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
                lineHeight: 1.2
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
            }

            // Actions: one connected, expressive button row.
            LoafButtonGroup {
                Layout.preferredWidth: Math.min(implicitWidth, parent.width)
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredHeight: implicitHeight
                buttons: [
                    { text: qsTr("Repository"), icon: "github-logo", variant: "filled" },
                    { text: qsTr("Website"), icon: "globe", variant: "filled" },
                    { text: qsTr("Discord"), icon: "discord-logo", variant: "filled" },
                    { text: qsTr("Report an issue"), icon: "bug", variant: "tonal" }
                ]
                onClicked: function(index) {
                    Qt.openUrlExternally([
                        root.repoUrl,
                        root.siteUrl,
                        root.discordUrl,
                        root.repoUrl + "/issues/new?template=bug_report.md"
                    ][index]);
                }
            }

            LoafButton {
                Layout.alignment: Qt.AlignHCenter
                text: qsTr("What's new")
                icon: "sparkle"
                variant: "text"
                onClicked: window.openLazy(updateNotesLoader, "showCurrent", [])
            }
        }
    }

    SettingCard {
        visible: root.matchUpdates
        title: qsTr("Updates")
        subtitle: root.updateUnsupported
            ? qsTr("Updated outside Loaf")
            : qsTr("Loaf checks GitHub and lets you review release notes before updating")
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

        ColumnLayout {
            visible: !root.updateUnsupported
            Layout.fillWidth: true
            spacing: 0

        SettingRow {
            icon: "download-simple"
            title: root.versionText
            subtitle: root.updateStatus.message || qsTr("Not checked yet")

            LoafButton {
                visible: root.updateStatus.state !== "ready"
                enabled: !root.updateBusy && root.updateStatus.state !== "managed"
                variant: root.updateStatus.state === "available" ? "filled" : "tonal"
                icon: root.updateStatus.state === "available" ? "download-simple" : "arrow-clockwise"
                text: root.updateStatus.state === "available" ? qsTr("Install update") : (root.updateBusy ? qsTr("Checking…") : qsTr("Check for updates"))
                onClicked: root.checkForUpdates(root.updateStatus.state === "available")
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "arrow-circle-down"
            title: qsTr("Download updates automatically")
            subtitle: qsTr("Download new builds in the background without asking")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("autoUpdate") === "true" : false
                onToggled: function(checked) { if (typeof core !== "undefined" && core) core.set_setting("autoUpdate", checked ? "true" : "false") }
            }
        }

        SettingDivider { }

        SettingRow {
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

    SettingCard {
        visible: root.matchContributors
        title: qsTr("Contributors")
        subtitle: qsTr("Everyone who has landed code in the repository, pulled live from GitHub")
        icon: "users"

        Flow {
            Layout.fillWidth: true
            spacing: 10

            Repeater {
                model: root.contributors

                delegate: Rectangle {
                    required property var modelData

                    readonly property bool hovered: chipMouse.containsMouse
                    readonly property string displayName: (modelData.name && modelData.name.length > 0)
                        ? modelData.name : modelData.login

                    width: chipRow.implicitWidth + 24
                    height: 46
                    radius: theme.radiusM
                    color: hovered ? theme.primaryContainer : theme.surfaceContainerHigh
                    border.width: 1
                    border.color: hovered ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                    scale: chipMouse.pressed ? 0.97 : (hovered ? 1.03 : 1.0)

                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                    Accessible.role: Accessible.Link
                    Accessible.name: displayName

                    Row {
                        id: chipRow
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 9

                        Item {
                            width: 28
                            height: 28

                            // Letter avatar: always available, even offline.
                            Rectangle {
                                anchors.fill: parent
                                radius: theme.pillRadius(width, height)
                                color: theme.surfaceContainerHighest

                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.login ? modelData.login.charAt(0).toUpperCase() : "?"
                                    color: theme.textMuted
                                    font.pixelSize: theme.fs(11)
                                    font.bold: true
                                }
                            }

                            // Circular GitHub avatar: an async image masked to a
                            // circle (a Canvas per chip stalled the first open).
                            Item {
                                id: avatarMask
                                anchors.fill: parent
                                visible: false
                                layer.enabled: true
                                Rectangle { anchors.fill: parent; radius: width / 2 }
                            }
                            Image {
                                anchors.fill: parent
                                visible: status === Image.Ready
                                source: modelData.avatar ? modelData.avatar + (modelData.avatar.indexOf("?") >= 0 ? "&" : "?") + "s=56" : ""
                                asynchronous: true
                                cache: true
                                smooth: true
                                fillMode: Image.PreserveAspectCrop
                                sourceSize.width: 56
                                sourceSize.height: 56
                                layer.enabled: status === Image.Ready
                                layer.effect: OpacityMask { maskSource: avatarMask }
                            }
                        }

                        Text {
                            text: displayName
                            anchors.verticalCenter: parent.verticalCenter
                            color: hovered ? theme.primaryContainerFg : theme.textMain
                            font.pixelSize: theme.fs(12)
                            font.bold: hovered

                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        }
                    }

                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: tooltip.show(chipMouse, "@" + modelData.login)
                        onExited: tooltip.hide(chipMouse)
                        onClicked: Qt.openUrlExternally(root.repoUrl + "/graphs/contributors")
                    }
                }
            }
        }
    }
}
