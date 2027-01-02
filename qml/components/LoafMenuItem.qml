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
    // Short explanation shown when a row is disabled. LoafMenu forwards `entry.reason`.
    property string reason: ""
    property bool danger: false
    property bool checkable: false
    property bool checked: false
    property bool hasSubmenu: false
    property bool highlighted: false
    // Ends of a group of rows, which take the larger corner.
    property bool firstInGroup: false
    property bool lastInGroup: false
    // Room kept free on the right for a control placed over the row.
    property real trailingSpace: 0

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
                    duration: theme.motionFast
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: theme.curveSpatialFast
                }
                NumberAnimation {
                    target: root
                    property: "scale"
                    from: 0.90
                    to: 1.0
                    duration: theme.motionFast
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: theme.curveSpatialFast
                }
                NumberAnimation {
                    target: root
                    property: "opacity"
                    from: 0.0
                    to: 1.0
                    duration: theme.motionEffects
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: theme.curveEffects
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
                    duration: theme.motionFast
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: theme.curveSpatialFast
                }
                NumberAnimation {
                    target: root
                    property: "opacity"
                    from: 1.0
                    to: 0.0
                    duration: theme.motionEffects
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: theme.curveEffects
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

    LoafSegmentBg {
        id: itemBg
        anchors.fill: parent
        topRadius: theme.scaledRadius(root.firstInGroup ? 12 : 4)
        bottomRadius: theme.scaledRadius(root.lastInGroup ? 12 : 4)
        color: (itemMouse.containsMouse || root.highlighted)
            ? (root.danger ? theme.dangerContainer : theme.menuItemHover)
            : "transparent"

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12 + root.trailingSpace
        spacing: 10
        opacity: root.enabled ? 1.0 : 0.38

        LoafIcon {
            visible: root.icon.length > 0 && root.iconUrl.length === 0
            name: root.icon
            size: 16
            color: root.danger ? (itemMouse.containsMouse || root.highlighted ? theme.dangerContainerFg : theme.danger) : theme.textMuted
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
            color: root.danger ? (itemMouse.containsMouse || root.highlighted ? theme.dangerContainerFg : theme.danger) : theme.textMain
            font.pixelSize: theme.fs(13)
            font.family: theme.fontFamily
            Layout.fillWidth: true
            elide: Text.ElideRight
        }

        LoafIcon {
            visible: root.hasSubmenu
            name: "caret-right"
            size: 12
            color: theme.textMuted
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
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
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
