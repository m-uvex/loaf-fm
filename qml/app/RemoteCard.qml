import QtQuick
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// RemoteCard -- saved remote (SMB, WebDAV, URL bookmark) row for the PC
// dashboard, built on LoafListRow.
LoafListRow {
    id: root

    property var remote: ({})

    signal actionRequested

    readonly property var r: root.remote || {}
    readonly property bool connected: root.r.connected === true
    readonly property bool bookmark: root.r.kind === "bookmark"
    readonly property real totalBytes: Number(root.r.total_bytes) || 0
    readonly property real usedBytes: Number(root.r.used_bytes) || 0
    readonly property bool hasUsage: root.connected && root.r.protocol === "smb" && root.totalBytes > 0
    readonly property real usage: Math.max(0, Math.min(1, (root.r.percent || 0) / 100))
    readonly property bool almostFull: root.hasUsage && root.usage >= 0.9

    icon: root.r.icon && String(root.r.icon).length > 0 ? root.r.icon : (root.r.protocol === "webdav" || root.bookmark ? "globe" : "network")
    title: root.r.name ? root.r.name : (root.r.server ? root.r.server : qsTr("Remote"))
    active: root.connected || root.bookmark
    danger: root.almostFull
    restingShape: root.bookmark ? MaterialShape.Flower : MaterialShape.Cookie9Sided
    hoveredShape: root.bookmark ? MaterialShape.Sunny : MaterialShape.Cookie12Sided

    showMiddle: root.hasUsage
    middle: UsageBar {
        visible: root.hasUsage
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        value: root.usage
        thickness: 6
        barColor: root.almostFull ? theme.danger : theme.primary
    }

    Text {
        visible: root.hasUsage
        text: qsTr("%1 free").arg(LoafFormat.formatBytes(Math.max(0, root.totalBytes - root.usedBytes)))
        color: root.almostFull ? theme.danger : theme.textMuted
        font.pixelSize: theme.fs(13)
        font.weight: theme.fontWeight
        font.family: theme.fontFamily
    }

    // Only unconnected shares need a button; everything else opens on click.
    LoafButton {
        visible: !root.active
        text: qsTr("Connect")
        variant: "tonal"
        icon: "plug"
        onClicked: root.actionRequested()
    }
}
