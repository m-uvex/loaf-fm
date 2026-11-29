import QtQuick
import QtQuick.Layouts
import app.loaf

// LoafMenuItem -- a single Material 3 Expressive menu row.
// Self-contained: never references an external menu id.
Item {
    id: root

    Layout.fillWidth: true
    Layout.preferredHeight: 36
    implicitHeight: 36
    implicitWidth: 120

    transformOrigin: Item.Center

    property string icon: ""
    // Image icon (e.g. an application's icon); takes precedence over `icon`.
    property string iconUrl: ""
    property string text: ""
    property string shortcut: ""
    // Short explanation shown when a row is disabled (e.g. why Properties
    // cannot be opened for an archive). LoafMenu forwards `entry.reason`.
    property string reason: ""
    property bool danger: false
    property bool checkable: false
    property bool checked: false
    property bool hasSubmenu: false
    property bool highlighted: false

    signal triggered()
    signal submenuHovered()

    // Default visible even if popIn() is never called.
    scale: 1.0
    opacity: 1.0

    transform: Translate { id: itemTranslate; y: 0 }

    readonly property bool hovered: itemMouse.containsMouse
    readonly property bool showTrailingShortcut: !root.hasSubmenu
                                                && !(root.checkable && root.checked)
                                                && root.shortcut.length > 0

    ParallelAnimation {
        id: popAnim
        property int delayMs: 0

        SequentialAnimation {
            PauseAnimation { duration: popAnim.delayMs }
            ParallelAnimation {
                NumberAnimation {
                    target: itemTranslate
                    property: "y"
                    from: -10
                    to: 0
                    duration: 200
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: root
                    property: "scale"
                    from: 0.90
                    to: 1.0
                    duration: 220
                    easing.type: Easing.OutBack
                    easing.overshoot: 1.2
                }
                NumberAnimation {
                    target: root
                    property: "opacity"
                    from: 0.0
                    to: 1.0
                    duration: 160
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    ParallelAnimation {
        id: popOutAnim
        property int delayMs: 0

        SequentialAnimation {
            PauseAnimation { duration: popOutAnim.delayMs }
            ParallelAnimation {
                NumberAnimation {
                    target: itemTranslate
                    property: "y"
                    from: 0
                    to: -4
                    duration: 90
                    easing.type: Easing.InCubic
                }
                NumberAnimation {
                    target: root
                    property: "opacity"
                    from: 1.0
                    to: 0.0
                    duration: 90
                    easing.type: Easing.InCubic
                }
            }
        }
    }

    function popIn(delayMs) {
        popOutAnim.stop();
        popAnim.stop();
        itemTranslate.y = -10;
        root.scale = 0.90;
        root.opacity = 0.0;
        popAnim.delayMs = delayMs || 0;
        popAnim.start();
    }

    function popOut(delayMs) {
        popAnim.stop();
        popOutAnim.stop();
        itemTranslate.y = 0;
        root.scale = 1.0;
        root.opacity = 1.0;
        popOutAnim.delayMs = delayMs || 0;
        popOutAnim.start();
    }

    function playPop(delayMs) { popIn(delayMs); }
    function playOut(delayMs) { popOut(delayMs); }

    function reset() {
        popAnim.stop();
        popOutAnim.stop();
        itemTranslate.y = 0;
        root.scale = 1.0;
        root.opacity = 1.0;
    }

    Rectangle {
        id: itemBg
        anchors.fill: parent
        radius: itemMouse.pressed ? 8 : theme.radiusFull
        Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        color: root.enabled && (itemMouse.containsMouse || root.highlighted)
            ? (root.danger ? theme.dangerContainer : theme.menuItemHover)
            : "transparent"

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: 100 } }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        spacing: 10
        opacity: root.enabled ? 1.0 : 0.65

        LoafIcon {
            visible: root.icon.length > 0 && root.iconUrl.length === 0
            name: root.icon
            size: 16
            color: root.danger ? theme.danger : theme.textMain
            scale: root.enabled && itemMouse.containsMouse ? 1.12 : 1.0
            Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        }

        Image {
            visible: root.iconUrl.length > 0
            source: root.iconUrl
            Layout.preferredWidth: 16
            Layout.preferredHeight: 16
            sourceSize.width: 32
            sourceSize.height: 32
            fillMode: Image.PreserveAspectFit
            asynchronous: true
        }

        Text {
            text: root.text
            color: root.danger ? theme.danger : theme.textMain
            font.pixelSize: theme.fs(13)
            font.family: theme.fontFamily
            Layout.fillWidth: true
            elide: Text.ElideRight
        }

        LoafIcon {
            visible: root.hasSubmenu
            name: "caret-right"
            size: 12
            color: theme.outline
        }

        LoafIcon {
            visible: !root.hasSubmenu && root.checkable && root.checked
            name: "check"
            size: 14
            color: theme.primary
        }

        Text {
            visible: root.showTrailingShortcut
            text: root.shortcut
            color: theme.outline
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
            Layout.maximumWidth: 140
            elide: Text.ElideRight
        }
    }

    MouseArea {
        id: itemMouse
        anchors.fill: parent
        // Hover is needed even when disabled so the reason can be explained.
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor

        onEntered: {
            if (!root.enabled && root.reason.length > 0 && typeof tooltip !== "undefined")
                tooltip.show(itemBg, root.reason);
            else if (root.enabled && root.hasSubmenu)
                root.submenuHovered();
        }

        onExited: if (typeof tooltip !== "undefined") tooltip.hide(itemBg)

        onClicked: {
            if (!root.enabled)
                return;
            if (root.hasSubmenu)
                root.submenuHovered();
            else
                root.triggered();
        }
    }

    Accessible.role: root.checkable ? Accessible.RadioButton : Accessible.Button
    Accessible.name: root.text
    Accessible.description: {
        var parts = [];
        if (root.reason.length > 0)
            parts.push(root.reason);
        if (root.shortcut.length > 0)
            parts.push(qsTr("Shortcut: %1").arg(root.shortcut));
        return parts.join(" ");
    }
    Accessible.ignored: !root.enabled
    Accessible.checked: root.checkable && root.checked
}
