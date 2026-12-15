import QtQuick
import QtQuick.Layouts
import M3Shapes
import app.loaf

// DriveCard -- storage drive row for the PC dashboard, built on LoafListRow.
// drive: { name, label, device, mountpoint, is_external, mounted, fs_type,
//          icon, size_bytes, used_bytes, percent }
LoafListRow {
    id: root

    property var drive: ({})

    signal mountRequested()

    readonly property var d: root.drive || {}
    readonly property bool isMounted: root.d.mounted !== undefined ? root.d.mounted === true : root.d.is_mounted === true
    readonly property bool isPhone: root.d.provider === "kdeconnect" || root.d.provider === "nectarlink"
    readonly property bool isBrowsable: root.d.provider === "mtp" || root.isPhone
    readonly property bool showUsage: root.isMounted && !root.isPhone
    readonly property real usedBytes: Number(root.d.used_bytes) || 0
    readonly property real totalBytes: Number(root.d.size_bytes !== undefined ? root.d.size_bytes : root.d.total_bytes) || 0
    readonly property real usage: Math.max(0, Math.min(1, (root.d.percent || 0) / 100))
    readonly property bool almostFull: root.showUsage && root.usage >= 0.9

    function formatBytes(bytes) {
        var b = Number(bytes) || 0;
        var gb = 1024 * 1024 * 1024;
        var tb = 1024 * gb;
        var mb = 1024 * 1024;
        if (b >= tb)
            return (b / tb).toFixed(1) + " TB";
        if (b >= gb)
            return (b / gb).toFixed(1) + " GB";
        if (b >= mb)
            return (b / mb).toFixed(1) + " MB";
        if (b > 0)
            return (b / 1024).toFixed(0) + " KB";
        return "0 B";
    }

    icon: root.d.is_locked ? "lock-simple"
          : (root.d.icon && String(root.d.icon).length > 0 ? root.d.icon
          : (root.d.is_external === true ? "usb" : "hard-drive"))
    title: root.d.name ? theme.resolveRustMessage(root.d.name) : ""
    active: root.isMounted || root.isBrowsable
    danger: root.almostFull
    restingShape: root.d.is_external ? MaterialShape.Clover4Leaf : MaterialShape.Cookie9Sided
    hoveredShape: root.d.is_external ? MaterialShape.Clover8Leaf : MaterialShape.Cookie12Sided

    showMiddle: root.showUsage
    middle: UsageBar {
        visible: root.showUsage
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        value: root.usage
        thickness: 6
        barColor: root.almostFull ? theme.danger : theme.primary
    }

    Text {
        visible: root.showUsage
        text: qsTr("%1 free").arg(root.formatBytes(Math.max(0, root.totalBytes - root.usedBytes)))
        color: root.almostFull ? theme.danger : theme.textMuted
        font.pixelSize: theme.fs(13)
        font.weight: theme.fontWeight
        font.family: theme.fontFamily
    }

    LoafButton {
        visible: !root.isMounted
        text: root.d.provider === "mtp" ? qsTr("Browse") : qsTr("Mount")
        variant: "tonal"
        icon: "download-simple"
        onClicked: root.mountRequested()
    }
}
