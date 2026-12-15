import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Shown from "Share via Link": a loading state while the share starts, then
// every address it can be opened at, each with its own QR code.
LoafDialog {
    id: dialog

    property string phase: "loading" // "loading", "ready", "error"
    property string errorText: ""
    property var links: []
    property string tunnelNote: ""
    property int linkIndex: 0
    property bool copied: false

    readonly property var currentLink: links.length > 0 ? links[Math.min(linkIndex, links.length - 1)] : null

    title: phase === "loading" ? qsTr("Preparing link")
        : phase === "error" ? qsTr("Couldn't share")
        : qsTr("Link ready")
    dialogWidth: 400
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    function showLoading() {
        phase = "loading";
        links = [];
        linkIndex = 0;
        copied = false;
        open();
    }

    function showReady(shareId) {
        try {
            links = JSON.parse(core.share_links_json(shareId) || "[]");
        } catch (e) {
            links = [];
        }
        linkIndex = 0;
        var hasInternet = links.some(function (l) { return l.kind === "internet"; });
        tunnelNote = hasInternet ? "" : theme.resolveRustMessage(core.share_error(shareId) || "");
        phase = links.length > 0 ? "ready" : "error";
        if (phase === "ready") {
            copyCurrent();
        } else {
            errorText = qsTr("The share started but has no address.");
        }
        if (!visible)
            open();
    }

    function showError(message) {
        errorText = message;
        phase = "error";
        if (!visible)
            open();
    }

    function copyCurrent() {
        if (!currentLink)
            return;
        nativeBridge.setClipboardText(currentLink.url);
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

    function hintFor(kind) {
        switch (kind) {
        case "internet": return qsTr("Anyone with the link can open it.");
        case "lan": return qsTr("Works for devices on the same Wi-Fi or network.");
        case "tailscale": return qsTr("Works for devices signed in to your tailnet.");
        case "public": return qsTr("Reachable from the internet if your firewall allows it.");
        default: return qsTr("Works for devices connected to the same %1.").arg(currentLink ? currentLink.label : "");
        }
    }

    Timer { id: copiedReset; interval: 1800; onTriggered: dialog.copied = false }

    // Loading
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
            text: qsTr("Starting the share and opening a public tunnel. This usually takes under half a minute…")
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

    // Ready
    ColumnLayout {
        visible: dialog.phase === "ready"
        Layout.fillWidth: true
        spacing: 16

        LoafSegmented {
            visible: dialog.links.length > 1
            Layout.fillWidth: true
            options: dialog.links.map(function(l, i) {
                return { value: i, label: l.label, shortLabel: l.label, icon: dialog.kindIcon(l.kind) };
            })
            value: dialog.linkIndex
            onSelected: function(v) { dialog.linkIndex = v; dialog.copied = false; }
        }

        LoafQrCode {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 244
            Layout.preferredHeight: 244
            matrix: dialog.currentLink ? dialog.currentLink.qr : ({ size: 0, bits: "" })
        }

        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            spacing: 6

            LoafIcon {
                name: dialog.currentLink ? dialog.kindIcon(dialog.currentLink.kind) : "link"
                size: 16
                color: theme.textMuted
            }
            Text {
                text: dialog.currentLink ? dialog.hintFor(dialog.currentLink.kind) : ""
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
            }
        }

        Text {
            Layout.fillWidth: true
            visible: dialog.phase === "ready" && dialog.tunnelNote !== ""
            wrapMode: Text.WordWrap
            color: theme.textMuted
            font.pixelSize: theme.fs(13)
            text: qsTr("No internet link: %1. Only devices on the same network or VPN can open this share.").arg(dialog.tunnelNote)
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
                    text: dialog.currentLink ? dialog.currentLink.url : ""
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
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

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            LoafButton {
                text: qsTr("Open")
                icon: "arrow-square-out"
                variant: "text"
                onClicked: if (dialog.currentLink) Qt.openUrlExternally(dialog.currentLink.url)
            }
            Item { Layout.fillWidth: true }
            LoafButton {
                text: qsTr("Done")
                variant: "filled"
                onClicked: dialog.close()
            }
        }
    }

    // Error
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
