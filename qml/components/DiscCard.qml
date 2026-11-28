import QtQuick
import QtQuick.Layouts
import app.loaf

Item {
    id: card
    width: 156
    height: 248

    property string itemName: ""
    property string itemPath: ""
    property bool itemIsDir: false
    property string itemIcon: "file"
    property string itemSystemIcon: ""
    property string itemCover: ""
    property string itemDisplayName: ""
    property string itemSubtitle: ""
    property var itemLaunch: null
    property bool selected: false

    signal clicked(var mouse)
    signal doubleClicked(var mouse)
    signal playClicked()

    readonly property bool hasCover: itemCover.length > 0
    readonly property bool hasLaunch: itemLaunch !== null && itemLaunch !== undefined
    readonly property string title: itemDisplayName || itemName
    readonly property color coverBg: theme.backdropSurface(theme.surfaceContainer)

    scale: mouseArea.pressed ? 0.97 : (mouseArea.containsMouse ? 1.02 : 1.0)
    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

    ColumnLayout {
        anchors.fill: parent
        spacing: 8

        Rectangle {
            id: coverFrame
            Layout.fillWidth: true
            Layout.preferredHeight: 196
            radius: theme.radiusL
            color: card.coverBg
            border.width: card.selected ? 2 : 1
            border.color: card.selected ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
            clip: true

            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                visible: !coverImage.visible
                color: theme.backdropSurface(theme.surfaceContainerHigh)

                LoafIcon {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -10
                    name: card.itemIcon || (card.itemIsDir ? "folder" : "file")
                    size: 44
                    color: card.selected ? theme.primary : theme.iconColorValue
                    opacity: 0.95
                }

                Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.bottomMargin: 14
                    text: card.title
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    color: theme.textMain
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                    font.family: theme.fontFamily
                }
            }

            Image {
                id: coverImage
                anchors.fill: parent
                visible: card.hasCover && status === Image.Ready
                source: card.hasCover ? ("file://" + card.itemCover) : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                cache: true
                smooth: true
                mipmap: true
                sourceSize.width: 312
                sourceSize.height: 392
            }

            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: theme.hoverOverlay
                visible: mouseArea.containsMouse && !card.selected
                opacity: 0.55
            }

            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: card.selected ? 2 : 0
                border.color: theme.primary
            }

            Rectangle {
                id: playBadge
                visible: card.hasLaunch
                width: 32
                height: 32
                radius: 16
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 10
                color: playMouse.containsMouse ? theme.primary : theme.backdropSurface(theme.inverseSurface)
                border.width: playMouse.containsMouse ? 0 : 1
                border.color: theme.outlineAlpha(theme.outlineVariant)

                LoafIcon {
                    anchors.centerIn: parent
                    name: "play"
                    size: 14
                    color: playMouse.containsMouse ? theme.primaryFg : theme.inverseOnSurface
                }

                MouseArea {
                    id: playMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) { mouse.accepted = true; card.playClicked(); }
                }
            }

            MouseArea {
                id: mouseArea
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                onClicked: function(mouse) { card.clicked(mouse); }
                onDoubleClicked: function(mouse) { card.doubleClicked(mouse); }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 2
            Layout.rightMargin: 2
            spacing: 1

            Text {
                Layout.fillWidth: true
                text: card.title
                elide: Text.ElideRight
                maximumLineCount: 1
                color: card.selected ? theme.primary : theme.textMain
                font.pixelSize: theme.fs(12)
                font.bold: true
                font.family: theme.fontFamily
            }

            Text {
                Layout.fillWidth: true
                text: card.itemSubtitle
                elide: Text.ElideRight
                maximumLineCount: 1
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
                font.family: theme.fontFamily
            }
        }

        Item { Layout.fillHeight: true }
    }
}
