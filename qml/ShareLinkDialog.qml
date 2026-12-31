import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Shown from "Share via Link": opens with every address tab straight away.
// Local links are ready at once, while the internet tab shows its loading
// state until the public tunnel resolves (or explains why it couldn't).
LoafDialog {
    id: dialog

    property string phase: "loading" // "loading" (share not set up yet), "ready", "error"
    property string errorText: ""
    property string shareId: ""
    property var links: []
    property string tunnelError: ""
    property int tabIndex: 0
    property bool copied: false

    // Internet always comes first, as a loading/error tab until it has a link.
    readonly property var tabs: {
        var out = [];
        var internet = null;
        var locals = [];
        for (var i = 0; i < links.length; ++i) {
            var l = links[i];
            if (l.kind === "internet")
                internet = l;
            else
                locals.push(l);
        }
        var internetState = internet ? "ready" : (tunnelError !== "" ? "error" : "loading");
        out.push({
            key: "internet",
            kind: "internet",
            label: qsTr("Internet"),
            url: internet ? internet.url : "",
            qr: internet ? internet.qr : { size: 0, bits: "" },
            state: internetState
        });
        for (var j = 0; j < locals.length; ++j) {
            var link = locals[j];
            out.push({
                key: link.kind + ":" + link.label,
                kind: link.kind,
                label: link.label,
                url: link.url,
                qr: link.qr,
                state: "ready"
            });
        }
        return out;
    }

    readonly property var currentTab: tabs.length > 0
        ? tabs[Math.min(Math.max(tabIndex, 0), tabs.length - 1)] : null

    title: phase === "loading" ? qsTr("Preparing link")
        : phase === "error" ? qsTr("Couldn't share")
        : currentTab && currentTab.state === "loading" ? qsTr("Opening internet link")
        : currentTab && currentTab.state === "error" ? qsTr("No internet link")
        : qsTr("Link ready")
    dialogWidth: 400
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function showLoading() {
        phase = "loading";
        shareId = "";
        links = [];
        tunnelError = "";
        errorText = "";
        tabIndex = 0;
        copied = false;
        open();
    }

    function reloadLinks() {
        try {
            links = JSON.parse(core.share_links_json(shareId) || "[]");
        } catch (e) {
            links = [];
        }
        tunnelError = theme.resolveRustMessage(core.share_error(shareId) || "");
    }

    function showShare(shareId) {
        dialog.shareId = shareId;
        reloadLinks();
        phase = "ready";
        var hasInternet = links.some(function (l) { return l.kind === "internet"; });
        var localCount = links.filter(function (l) { return l.kind !== "internet"; }).length;
        if (hasInternet)
            tabIndex = 0;
        else
            tabIndex = localCount > 0 ? 1 : 0;
        copied = false;
        if (!visible)
            open();
    }

    function showReady(shareId) {
        showShare(shareId);
        copyCurrent();
    }

    function refreshLinks(shareId) {
        if (dialog.shareId !== shareId || dialog.phase !== "ready")
            return;
        reloadLinks();
        var localCount = links.filter(function (l) { return l.kind !== "internet"; }).length;
        if (tabIndex < 0 || tabIndex > localCount)
            tabIndex = 0;
    }

    function showError(message) {
        errorText = message;
        phase = "error";
        if (!visible)
            open();
    }

    function copyCurrent() {
        if (!currentTab || currentTab.state !== "ready" || !currentTab.url)
            return;
        nativeBridge.setClipboardText(currentTab.url);
        copied = true;
        copiedReset.restart();
    }

    function kindIcon(kind) {
        switch (kind) {
        case "internet": return "globe-hemisphere-west";
        case "lan": return "wifi-high";
        case "tailscale":
        case "zerotier":
        case "netbird":
        case "nebula":
        case "hamachi": return "network";
        case "vpn": return "shield-check";
        default: return "plugs-connected";
        }
    }

    function shortLabelFor(kind, label) {
        if (kind === "lan")
            return qsTr("Local");
        return label;
    }

    function hintFor(kind) {
        switch (kind) {
        case "internet": return qsTr("Anyone with the link can open it.");
        case "lan": return qsTr("Works for devices on the same Wi-Fi or network.");
        case "tailscale": return qsTr("Works for devices signed in to your tailnet.");
        case "public": return qsTr("Reachable from the internet if your firewall allows it.");
        default:
            return qsTr("Works for devices connected to the same %1.").arg(currentTab ? currentTab.label : "");
        }
    }

    Timer { id: copiedReset; interval: 1800; onTriggered: dialog.copied = false }

    // Share setup (compression, port binding) before the tabs can appear.
    ColumnLayout {
        visible: dialog.phase === "loading"
        Layout.fillWidth: true
        Layout.topMargin: 8
        Layout.bottomMargin: 8
        spacing: 18

        Item {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 72
            Layout.preferredHeight: 72

            MaterialShape {
                id: loadingShape
                anchors.centerIn: parent
                width: 56
                height: 56
                readonly property var sequence: [MaterialShape.SoftBurst, MaterialShape.Cookie9Sided,
                    MaterialShape.Pentagon, MaterialShape.Pill, MaterialShape.Sunny,
                    MaterialShape.Cookie4Sided, MaterialShape.Oval]
                property int step: 0
                shape: sequence[step]
                color: theme.primary
                animationDuration: theme.animate ? 650 : 0
                Timer {
                    interval: 650; repeat: true
                    running: dialog.visible && dialog.phase === "loading" && theme.animate
                    onTriggered: loadingShape.step = (loadingShape.step + 1) % loadingShape.sequence.length
                }
                RotationAnimator on rotation {
                    running: dialog.visible && dialog.phase === "loading" && theme.animate
                    from: 0; to: 360; duration: 4550; loops: Animation.Infinite
                }
            }
        }

        Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            color: theme.textMuted
            font.pixelSize: theme.fs(14)
            text: qsTr("Preparing the share…")
        }

        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Hide")
                variant: "text"
                onClicked: dialog.close()
            }
        }
    }

    // Tabs and the selected address state.
    ColumnLayout {
        visible: dialog.phase === "ready"
        Layout.fillWidth: true
        spacing: 16

        LoafSegmented {
            visible: dialog.tabs.length > 1
            Layout.fillWidth: true
            options: dialog.tabs.map(function(t, i) {
                return {
                    value: i,
                    label: t.label,
                    shortLabel: dialog.shortLabelFor(t.kind, t.label),
                    icon: dialog.kindIcon(t.kind)
                };
            })
            value: dialog.tabIndex
            onSelected: function(v) {
                dialog.tabIndex = v;
                dialog.copied = false;
            }
        }

        // Ready address: QR code, hint, link and copy action.
        ColumnLayout {
            visible: dialog.currentTab && dialog.currentTab.state === "ready"
            Layout.fillWidth: true
            spacing: 16

            LoafQrCode {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 244
                Layout.preferredHeight: 244
                matrix: dialog.currentTab ? dialog.currentTab.qr : ({ size: 0, bits: "" })
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: 6

                LoafIcon {
                    name: dialog.currentTab ? dialog.kindIcon(dialog.currentTab.kind) : "link"
                    size: 16
                    color: theme.textMuted
                }
                Text {
                    text: dialog.currentTab ? dialog.hintFor(dialog.currentTab.kind) : ""
                    color: theme.textMuted
                    font.pixelSize: theme.fs(14)
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 52
                radius: height / 2
                color: theme.surfaceContainerHighest

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 18
                    anchors.rightMargin: 6
                    spacing: 8

                    Text {
                        Layout.fillWidth: true
                        text: dialog.currentTab ? dialog.currentTab.url : ""
                        color: theme.textMain
                        font.pixelSize: theme.fs(14)
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                    }
                    LoafButton {
                        text: dialog.copied ? qsTr("Copied") : qsTr("Copy")
                        icon: dialog.copied ? "check" : "copy-simple"
                        variant: "tonal"
                        onClicked: dialog.copyCurrent()
                    }
                }
            }
        }

        // Internet tab while the tunnel is opening.
        ColumnLayout {
            visible: dialog.currentTab && dialog.currentTab.state === "loading"
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 8
            spacing: 18

            Item {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 72
                Layout.preferredHeight: 72

                MaterialShape {
                    id: tunnelShape
                    anchors.centerIn: parent
                    width: 56
                    height: 56
                    readonly property var sequence: [MaterialShape.SoftBurst, MaterialShape.Cookie9Sided,
                        MaterialShape.Pentagon, MaterialShape.Pill, MaterialShape.Sunny,
                        MaterialShape.Cookie4Sided, MaterialShape.Oval]
                    property int step: 0
                    shape: sequence[step]
                    color: theme.primary
                    animationDuration: theme.animate ? 650 : 0
                    Timer {
                        interval: 650; repeat: true
                        running: dialog.visible && dialog.currentTab
                            && dialog.currentTab.state === "loading" && theme.animate
                        onTriggered: tunnelShape.step = (tunnelShape.step + 1) % tunnelShape.sequence.length
                    }
                    RotationAnimator on rotation {
                        running: dialog.visible && dialog.currentTab
                            && dialog.currentTab.state === "loading" && theme.animate
                        from: 0; to: 360; duration: 4550; loops: Animation.Infinite
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                color: theme.textMuted
                font.pixelSize: theme.fs(14)
                text: qsTr("Opening a public tunnel. This usually takes under half a minute; the other tabs work right away.")
            }
        }

        // Internet tab when no tunnel could be opened.
        ColumnLayout {
            visible: dialog.currentTab && dialog.currentTab.state === "error"
            Layout.fillWidth: true
            spacing: 12

            RowLayout {
                Layout.fillWidth: true
                spacing: 14

                Rectangle {
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    radius: 14
                    color: theme.dangerContainer
                    LoafIcon {
                        anchors.centerIn: parent
                        name: "warning-circle"
                        size: 22
                        color: theme.danger
                    }
                }
                Text {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    color: theme.textMain
                    font.pixelSize: theme.fs(14)
                    text: qsTr("No internet link: %1").arg(dialog.tunnelError)
                }
            }

            Text {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: theme.textMuted
                font.pixelSize: theme.fs(14)
                text: qsTr("Only devices on the same network or VPN can open this share.")
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            visible: dialog.currentTab && dialog.currentTab.state === "ready"

            LoafButton {
                text: qsTr("Open")
                icon: "arrow-square-out"
                variant: "text"
                onClicked: if (dialog.currentTab && dialog.currentTab.url)
                    Qt.openUrlExternally(dialog.currentTab.url)
            }
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Done")
                variant: "filled"
                onClicked: dialog.close()
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: !dialog.currentTab || dialog.currentTab.state !== "ready"

            Item { Layout.fillWidth: true }
            LoafButton {
                text: dialog.currentTab && dialog.currentTab.state === "loading" ? qsTr("Hide") : qsTr("Done")
                variant: dialog.currentTab && dialog.currentTab.state === "loading" ? "text" : "filled"
                onClicked: dialog.close()
            }
        }
    }

    // Fatal error before any link exists.
    ColumnLayout {
        visible: dialog.phase === "error"
        Layout.fillWidth: true
        spacing: 16

        RowLayout {
            Layout.fillWidth: true
            spacing: 14
            Rectangle {
                Layout.preferredWidth: 44
                Layout.preferredHeight: 44
                radius: 14
                color: theme.dangerContainer
                LoafIcon {
                    anchors.centerIn: parent
                    name: "warning-circle"
                    size: 22
                    color: theme.danger
                }
            }
            Text {
                Layout.fillWidth: true
                text: dialog.errorText
                color: theme.textMain
                wrapMode: Text.WordWrap
                font.pixelSize: theme.fs(14)
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Close")
                variant: "filled"
                onClicked: dialog.close()
            }
        }
    }
}
