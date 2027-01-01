import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Errors and undo offers that already left the screen, newest first. Hangs
// off the bell in the top bar.
LoafPopup {
    id: popup

    // ListModel of { kind, text, when }.
    property var entries: null
    readonly property int count: entries ? entries.count : 0
    // A click on the bell closes the popup before the bell sees it.
    property double closedAt: 0
    onAboutToHide: closedAt = Date.now()
    function toggle(anchorItem) {
        if (!opened && Date.now() - closedAt > 250)
            openBelowRight(anchorItem, anchorItem);
    }

    width: Math.min(400, winWidth() - 20)
    contentPadding: 12
    // Solid: this is text to read, not a menu.
    surfaceColor: theme.menuSurface
    transformOrigin: Item.TopRight

    RowLayout {
        Layout.fillWidth: true
        Layout.leftMargin: 6
        spacing: 10
        Text {
            text: qsTr("Notifications")
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(16)
            font.weight: Font.DemiBold
        }
        Rectangle {
            visible: popup.count > 0
            implicitWidth: Math.max(24, number.implicitWidth + 14)
            implicitHeight: 24
            radius: 12
            color: theme.secondaryContainer
            Text {
                id: number
                anchors.centerIn: parent
                text: popup.count
                color: theme.secondaryContainerFg
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(11)
                font.weight: Font.Bold
            }
        }
        Item { Layout.fillWidth: true }
        LoafButton {
            visible: popup.count > 0
            text: qsTr("Clear all")
            variant: "tonal"
            onClicked: { popup.entries.clear(); popup.close(); }
        }
    }

    // The bell can be set to always show, so the list can be opened empty.
    Text {
        visible: popup.count === 0
        Layout.alignment: Qt.AlignHCenter
        Layout.topMargin: 16
        Layout.bottomMargin: 12
        text: qsTr("No notifications")
        color: theme.textMuted
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(12)
    }

    ListView {
        id: list
        visible: popup.count > 0
        Layout.fillWidth: true
        Layout.topMargin: 8
        Layout.preferredHeight: Math.min(contentHeight, 420, popup.winHeight() - 180)
        clip: true
        spacing: 2
        boundsBehavior: Flickable.StopAtBounds
        model: popup.entries
        ScrollBar.vertical: ScrollBar {}
        remove: Transition {
            enabled: theme.animate
            NumberAnimation { property: "x"; to: list.width; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
            NumberAnimation { property: "opacity"; to: 0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
        displaced: Transition { enabled: theme.animate; NumberAnimation { property: "y"; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

        delegate: LoafSegmentBg {
            id: card
            required property int index
            required property string kind
            required property string text
            required property string when
            readonly property bool failed: kind === "error"
            width: ListView.view.width
            height: Math.max(60, words.implicitHeight + 24)
            topRadius: index === 0 ? theme.radiusL : theme.scaledRadius(8)
            bottomRadius: index === popup.count - 1 ? theme.radiusL : theme.scaledRadius(8)
            color: theme.surfaceContainerHighest
            Accessible.role: Accessible.ListItem
            Accessible.name: text

            HoverHandler { id: cardHover }

            MaterialShape {
                id: badge
                x: 12
                y: 12
                width: 36
                height: 36
                shape: card.failed ? MaterialShape.Cookie9Sided : MaterialShape.Circle
                color: card.failed ? theme.dangerContainer : theme.primaryContainer
                LoafIcon {
                    anchors.centerIn: parent
                    name: card.failed ? "warning-circle" : "check-circle"
                    size: 18
                    color: card.failed ? theme.danger : theme.primaryContainerFg
                }
            }
            Column {
                id: words
                anchors.left: badge.right
                anchors.right: actions.left
                anchors.leftMargin: 12
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Text {
                    width: parent.width
                    text: card.text
                    color: theme.textMain
                    wrapMode: Text.Wrap
                    maximumLineCount: 6
                    elide: Text.ElideRight
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                }
                Text {
                    text: card.when
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11)
                }
            }
            Row {
                id: actions
                anchors.right: parent.right
                anchors.rightMargin: 8
                y: 14
                opacity: cardHover.hovered || nativeBridge.keyboardNav ? 1 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                LoafButton {
                    visible: card.failed
                    icon: "copy"
                    accessibleName: qsTr("Copy")
                    tooltipText: accessibleName
                    onClicked: nativeBridge.setClipboardText(card.text)
                }
                LoafButton {
                    icon: "x"
                    accessibleName: qsTr("Dismiss")
                    tooltipText: accessibleName
                    onClicked: {
                        if (popup.count === 1)
                            popup.close();
                        popup.entries.remove(card.index);
                    }
                }
            }
        }
    }
}
