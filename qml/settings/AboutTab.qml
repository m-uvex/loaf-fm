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
    property string contributorsError: ""

    // Refresh the live data at most once every five minutes.
    property double lastRefreshMs: 0
    // login -> { name, ts }: display names change rarely, so cache them longer.
    property var profileCache: ({})
    property var pendingList: []

    readonly property bool isCompact: (typeof settingsView !== "undefined" && settingsView.isCompact) || root.width < 560
    readonly property string repoUrl: "https://github.com/m-uvex/loaf-fm"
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
    readonly property bool matchContributors: matches("contributors people team authors credits github")
    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchAbout ? 1 : 0) + (matchUpdates ? 1 : 0) + (matchContributors ? 1 : 0))
        : 0

    Timer {
        id: requestTimeout
        interval: 9000
        repeat: false
        onTriggered: {
            if (!root.contributorsLoading)
                return;
            root.contributorsLoading = false;
            if (root.contributors.length === 0 && root.pendingList.length > 0)
                root.contributors = root.pendingList;
            root.contributorsError = qsTr("Could not reach GitHub. Check your connection.");
        }
    }

    // Called whenever the tab becomes visible; the data is only re-fetched
    // when it is missing or older than five minutes.
    function maybeRefresh() {
        if (root.contributorsLoading)
            return;
        if (root.contributors.length > 0 && Date.now() - root.lastRefreshMs < 5 * 60 * 1000)
            return;
        refreshRepository();
    }

    // Pulls the live repository description, the contributor list and each
    // contributor's GitHub display name.
    function refreshRepository() {
        if (root.contributorsLoading)
            return;
        root.contributorsLoading = true;
        root.contributorsError = "";
        root.lastRefreshMs = Date.now();
        requestTimeout.restart();

        var repo = new XMLHttpRequest();
        repo.onreadystatechange = function() {
            if (repo.readyState !== XMLHttpRequest.DONE)
                return;
            if (repo.status !== 200)
                return;
            try {
                var info = JSON.parse(repo.responseText);
                if (info && typeof info.description === "string" && info.description.length > 0)
                    root.repoDescription = info.description;
            } catch (e) { /* keep the bundled description */ }
        };
        repo.open("GET", "https://api.github.com/repos/m-uvex/loaf-fm");
        repo.setRequestHeader("Accept", "application/vnd.github+json");
        repo.send();

        var people = new XMLHttpRequest();
        people.onreadystatechange = function() {
            if (people.readyState !== XMLHttpRequest.DONE)
                return;
            if (people.status !== 200) {
                requestTimeout.stop();
                root.contributorsLoading = false;
                root.contributorsError = qsTr("Contributors need an internet connection.");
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
                requestTimeout.stop();
                root.contributorsLoading = false;
                root.contributorsError = qsTr("Could not read the contributor list.");
                return;
            }
            root.resolveNames(list);
        };
        people.open("GET", "https://api.github.com/repos/m-uvex/loaf-fm/contributors?per_page=100");
        people.setRequestHeader("Accept", "application/vnd.github+json");
        people.send();
    }

    // Looks up each contributor's profile to get their display name. Falls
    // back to the login when the profile has no name or the request fails.
    function resolveNames(list) {
        if (list.length === 0) {
            requestTimeout.stop();
            root.contributors = [];
            root.contributorsLoading = false;
            return;
        }
        root.pendingList = list;
        var remaining = list.length;
        var now = Date.now();

        function complete() {
            if (--remaining > 0)
                return;
            requestTimeout.stop();
            root.contributorsLoading = false;
            root.contributors = list;
            root.pendingList = [];
            root.lastRefreshMs = Date.now();
        }

        for (var i = 0; i < list.length; ++i) {
            (function(entry) {
                var cached = root.profileCache[entry.login];
                if (cached && now - cached.ts < 60 * 60 * 1000) {
                    entry.name = cached.name;
                    complete();
                    return;
                }
                var req = new XMLHttpRequest();
                req.onreadystatechange = function() {
                    if (req.readyState !== XMLHttpRequest.DONE)
                        return;
                    var display = entry.login;
                    if (req.status === 200) {
                        try {
                            var user = JSON.parse(req.responseText);
                            if (user && typeof user.name === "string" && user.name.trim().length > 0)
                                display = user.name.trim();
                        } catch (e) { /* keep the login */ }
                    }
                    entry.name = display;
                    root.profileCache[entry.login] = { name: display, ts: Date.now() };
                    complete();
                };
                req.open("GET", "https://api.github.com/users/" + encodeURIComponent(entry.login));
                req.setRequestHeader("Accept", "application/vnd.github+json");
                req.send();
            })(list[i]);
        }
    }

    // Only when the About tab is shown: no network requests just for opening Settings.
    Component.onCompleted: if (visible) maybeRefresh()
    onVisibleChanged: if (visible) maybeRefresh()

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
            : qsTr("Loaf checks GitHub for new builds and installs them for the next launch")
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
            title: qsTr("Update automatically")
            subtitle: qsTr("Download new builds in the background and use them on the next launch")

            LoafSwitch {
                checked: typeof core !== "undefined" && core ? core.get_setting("autoUpdate") !== "false" : true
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
        visible: root.matchContributors
        title: qsTr("Contributors")
        subtitle: qsTr("Everyone who has landed code in the repository, pulled live from GitHub")
        icon: "users"

        Text {
            Layout.fillWidth: true
            visible: root.contributorsLoading || root.contributors.length === 0
            text: root.contributorsLoading
                ? qsTr("Loading contributors…")
                : (root.contributorsError.length > 0 ? root.contributorsError : qsTr("No contributors listed yet."))
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }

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
