import QtQuick
import QtQuick.Layouts
import app.loaf

Item {
    id: card
    width: coverWidth
    height: coverHeight + 52

    property string itemName: ""
    property string itemPath: ""
    property bool itemIsDir: false
    property string itemIcon: "file"
    property string itemSystemIcon: ""
    property string itemCover: ""
    property string itemDisplayName: ""
    property string itemSubtitle: ""
    property string itemSource: ""
    property var itemLaunch: null
    property bool selected: false

    property int coverWidth: 140
    readonly property int coverHeight: Math.round(coverWidth * 1.5)

    signal clicked(var mouse)
    signal doubleClicked(var mouse)
    signal playClicked()

    readonly property bool hasCover: itemCover.length > 0
    readonly property bool coverReady: hasCover && coverImage.status === Image.Ready
    readonly property bool hasLaunch: itemLaunch !== null && itemLaunch !== undefined
    readonly property string title: itemDisplayName || itemName
    readonly property bool hovered: mouseArea.containsMouse || playMouse.containsMouse
    readonly property bool isFile: !itemIsDir && !hasLaunch

    readonly property real hue: {
        var h = 0;
        for (var i = 0; i < title.length; i++)
            h = (h * 31 + title.charCodeAt(i)) % 3600;
        return h / 3600;
    }
    readonly property color artTop: Qt.hsla(hue, theme.isDark ? 0.42 : 0.50, theme.isDark ? 0.34 : 0.62, 1.0)
    readonly property color artBottom: Qt.hsla((hue + 0.08) % 1.0, theme.isDark ? 0.48 : 0.45, theme.isDark ? 0.14 : 0.42, 1.0)

    readonly property string monogram: {
        var words = title.replace(/[^A-Za-z0-9 ]/g, " ").trim().split(/\s+/).filter(function (w) { return w.length > 0; });
        if (words.length === 0)
            return "?";
        if (words.length === 1)
            return words[0].substring(0, 2).toUpperCase();
        return (words[0][0] + words[1][0]).toUpperCase();
    }

    readonly property string sourceLabel: {
        var k = hasLaunch ? (itemLaunch.kind || "") : itemSource;
        if (k === "steam") return "Steam";
        if (k === "heroic") return "Heroic";
        return "";
    }

    Item {
        id: lift
        width: card.coverWidth
        height: card.coverHeight
        y: card.hovered && !mouseArea.pressed ? -6 : 0
        Behavior on y { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

        Rectangle {
            id: shadow
            anchors.fill: cover
            anchors.topMargin: card.hovered ? 14 : 6
            anchors.bottomMargin: card.hovered ? -14 : -4
            anchors.leftMargin: card.hovered ? 6 : 4
            anchors.rightMargin: card.hovered ? 6 : 4
            radius: cover.radius
            color: theme.shadow
            opacity: card.hovered ? 0.9 : 0.55
            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 180 } }
            Behavior on anchors.bottomMargin { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on anchors.topMargin { enabled: theme.animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
        }

        Rectangle {
            id: cover
            anchors.fill: parent
            radius: theme.radiusM
            clip: true
            color: card.isFile ? theme.backdropSurface(theme.surfaceContainerHigh) : card.artBottom

            Rectangle {
                id: generatedArt
                anchors.fill: parent
                visible: !card.coverReady && !card.isFile
                gradient: Gradient {
                    GradientStop { position: 0.0; color: card.artTop }
                    GradientStop { position: 1.0; color: card.artBottom }
                }

                Text {
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.rightMargin: 10
                    anchors.topMargin: 2
                    text: card.monogram
                    font.pixelSize: card.coverWidth * 0.42
                    font.weight: Font.Black
                    font.family: theme.fontFamily
                    color: Qt.rgba(1, 1, 1, 0.14)
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: parent.height * 0.55
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "transparent" }
                        GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.45) }
                    }
                }

                Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 12
                    anchors.bottomMargin: card.hasLaunch ? 50 : 14
                    text: card.title
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    color: "white"
                    font.pixelSize: theme.fs(17)
                    font.weight: Font.Black
                    font.family: theme.fontFamily
                }
            }

            Item {
                anchors.fill: parent
                visible: card.isFile && !card.coverReady

                LoafIcon {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -8
                    name: card.itemIcon || "file"
                    size: 40
                    color: card.selected ? theme.primary : theme.iconColorValue
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 14
                    text: card.itemName.indexOf(".") > 0 ? card.itemName.split(".").pop().toUpperCase() : ""
                    color: theme.textMuted
                    font.pixelSize: theme.fs(10)
                    font.bold: true
                    font.letterSpacing: 1.2
                    font.family: theme.fontFamily
                }
            }

            Image {
                id: coverImage
                anchors.fill: parent
                visible: card.coverReady
                source: card.hasCover ? ("file://" + card.itemCover) : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                cache: true
                smooth: true
                mipmap: true
                sourceSize.width: card.coverWidth * 2
                sourceSize.height: card.coverHeight * 2
            }

            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.14) }
                    GradientStop { position: 0.35; color: "transparent" }
                }
                visible: !card.isFile
            }

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: 8
                visible: card.sourceLabel.length > 0
                height: 20
                width: sourceText.implicitWidth + 14
                radius: 10
                color: Qt.rgba(0, 0, 0, 0.55)

                Text {
                    id: sourceText
                    anchors.centerIn: parent
                    text: card.sourceLabel
                    color: "white"
                    font.pixelSize: theme.fs(10)
                    font.bold: true
                    font.family: theme.fontFamily
                }
            }

            Rectangle {
                anchors.fill: parent
                color: theme.hoverOverlay
                visible: card.hovered && card.isFile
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

            Rectangle {
                id: playButton
                visible: card.hasLaunch
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 8
                height: 34
                radius: 17
                color: playMouse.pressed ? Qt.darker(theme.primary, 1.15) : theme.primary
                opacity: card.hovered || card.selected ? 1.0 : 0.0
                anchors.bottomMargin: card.hovered || card.selected ? 8 : 0
                Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: 160 } }
                Behavior on anchors.bottomMargin { enabled: theme.animate; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                RowLayout {
                    anchors.centerIn: parent
                    spacing: 6

                    LoafIcon {
                        name: "play"
                        size: 14
                        color: theme.primaryFg
                    }

                    Text {
                        text: (card.itemLaunch && card.itemLaunch.label) ? card.itemLaunch.label : "Play"
                        color: theme.primaryFg
                        font.pixelSize: theme.fs(12)
                        font.bold: true
                        font.family: theme.fontFamily
                    }
                }

                MouseArea {
                    id: playMouse
                    anchors.fill: parent
                    enabled: playButton.opacity > 0.5
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) { mouse.accepted = true; card.playClicked(); }
                }
            }

            Rectangle {
                visible: card.hasLaunch && !(card.hovered || card.selected)
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 10
                width: 26
                height: 26
                radius: 13
                color: Qt.rgba(0, 0, 0, 0.5)

                LoafIcon {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: 1
                    name: "play"
                    size: 12
                    color: "white"
                }
            }
        }

        Rectangle {
            anchors.fill: cover
            anchors.margins: -3
            radius: cover.radius + 3
            color: "transparent"
            border.width: 2
            border.color: theme.primary
            visible: card.selected
        }

        Rectangle {
            anchors.fill: cover
            radius: cover.radius
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, theme.isDark ? 0.08 : 0.0)
            visible: !card.selected
        }
    }

    ColumnLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 38
        spacing: 1

        Text {
            Layout.fillWidth: true
            visible: card.coverReady || card.isFile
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
            visible: text.length > 0 && (card.coverReady || card.isFile)
            elide: Text.ElideRight
            maximumLineCount: 1
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
        }

        Item { Layout.fillHeight: true }
    }
}
