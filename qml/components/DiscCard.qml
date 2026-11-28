import QtQuick
import QtQuick.Layouts
import app.loaf

Item {
    id: card
    width: 148
    height: 236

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

    Rectangle {
        id: coverFrame
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 188
        radius: theme.radiusL
        color: theme.backdropSurface(theme.surfaceContainer)
        border.width: card.selected ? 2 : 1
        border.color: card.selected ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
        clip: true

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: card.hasCover ? "transparent" : theme.backdropSurface(theme.surfaceContainerHigh)
        }

        Image {
            id: coverImage
            anchors.fill: parent
            visible: card.hasCover && status === Image.Ready
            source: card.hasCover ? ("file://" + card.itemCover) : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: true
            sourceSize.width: 296
            sourceSize.height: 376
        }

        // Generated cover fallback
        Item {
            anchors.fill: parent
            visible: !coverImage.visible
            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.rgba(theme.primary.r, theme.primary.g, theme.primary.b, 0.18) }
                    GradientStop { position: 1.0; color: Qt.rgba(theme.tertiary.r, theme.tertiary.g, theme.tertiary.b, 0.22) }
                }
            }
            LoafIcon {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: -12
                name: card.itemIcon || (card.itemIsDir ? "folder" : "file")
                size: 44
                color: theme.primary
                opacity: 0.9
            }
            Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 12
                anchors.bottomMargin: 16
                text: card.itemDisplayName || card.itemName
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignHCenter
                font.pixelSize: theme.fs(12)
                font.bold: true
                color: theme.text
            }
        }

        // Play/Run overlay
        Rectangle {
            visible: card.hasLaunch && (hoverArea.containsMouse || playArea.containsMouse || card.selected)
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 10
            width: 34
            height: 34
            radius: 17
            color: playArea.containsMouse ? theme.primary : theme.backdropSurface(theme.inverseSurface)
            opacity: playArea.containsMouse ? 1.0 : 0.92

            LoafIcon {
                anchors.centerIn: parent
                name: "play"
                size: 16
                color: playArea.containsMouse ? theme.primaryFg : theme.inverseOnSurface
            }

            MouseArea {
                id: playArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: function(mouse) { mouse.accepted = true; card.playClicked(); }
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: hoverArea.containsMouse ? theme.text : "transparent"
            opacity: hoverArea.containsMouse ? 0.06 : 0
        }

        MouseArea {
            id: hoverArea
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            onClicked: function(mouse) { card.clicked(mouse); }
            onDoubleClicked: function(mouse) { card.doubleClicked(mouse); }
        }
    }

    Text {
        anchors.top: coverFrame.bottom
        anchors.topMargin: 8
        anchors.left: parent.left
        anchors.right: parent.right
        text: card.itemDisplayName || card.itemName
        elide: Text.ElideRight
        maximumLineCount: 1
        font.pixelSize: theme.fs(12)
        font.bold: true
        color: theme.text
    }

    Text {
        anchors.top: coverFrame.bottom
        anchors.topMargin: 26
        anchors.left: parent.left
        anchors.right: parent.right
        text: card.itemSubtitle
        elide: Text.ElideRight
        maximumLineCount: 1
        font.pixelSize: theme.fs(11)
        color: theme.textMuted
    }
}
