import QtQuick
import QtQuick.Layouts
import M3Shapes
import Loaf.Core
import Loaf.Theme
import Loaf.Shaders
import Loaf.Components

// GameLaunchCarousel -- M3 multi-browse carousel of a game folder's launch
// targets. One item is expanded (large) at a time; the rest stay compact.
// info: { title, cover, source, execs: [{ name, path, rel, platform, size, launch }] }
Rectangle {
    id: root

    property var info: ({})
    readonly property var execs: (info && info.execs) ? info.execs : []
    property int expandedIndex: 0

    signal launchRequested(var launch)

    implicitHeight: 16 + header.height + 12 + strip.height + 16
    radius: theme.radiusXl
    color: theme.backdropSurface(theme.surfaceContainer)

    onInfoChanged: expandedIndex = 0

    function platformIcon(p) {
        switch (p) {
        case "steam":
            return "steam-logo";
        case "heroic":
            return "rocket-launch";
        case "windows":
            return "windows-logo";
        case "desktop":
            return "app-window";
        case "script":
            return "terminal-window";
        default:
            return "linux-logo";
        }
    }

    function platformName(p) {
        switch (p) {
        case "steam":
            return qsTr("Steam");
        case "heroic":
            return qsTr("Heroic");
        case "windows":
            return qsTr("Windows");
        case "desktop":
            return qsTr("Desktop entry");
        case "script":
            return qsTr("Script");
        default:
            return qsTr("Linux");
        }
    }

    RowLayout {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 16
        anchors.rightMargin: 12
        height: 44
        spacing: 12

        Item {
            Layout.preferredWidth: 44
            Layout.preferredHeight: 44

            MaterialShape {
                anchors.fill: parent
                shape: headerHover.hovered ? MaterialShape.Cookie12Sided : MaterialShape.Cookie9Sided
                animationDuration: theme.animate ? 350 : 0
                rotation: headerHover.hovered ? 30 : 0
                color: theme.secondaryContainer
                Behavior on rotation {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springDefault
                        damping: theme.springDefaultDamping
                    }
                }
            }

            LoafIcon {
                anchors.centerIn: parent
                name: "game-controller"
                size: 20
                color: theme.secondaryContainerFg
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            Text {
                Layout.fillWidth: true
                text: (root.info && root.info.title) || ""
                font.pixelSize: theme.fs(17)
                font.bold: true
                font.family: theme.fontFamily
                color: theme.textMain
                elide: Text.ElideRight
            }

            Text {
                Layout.fillWidth: true
                text: theme.plural(root.execs.length, qsTr("1 way to launch"), qsTr("%1 ways to launch"))
                font.pixelSize: theme.fs(12)
                font.family: theme.fontFamily
                color: theme.textMuted
            }
        }

        LoafButton {
            visible: strip.contentWidth > strip.width + 4
            icon: "caret-left"
            variant: "tonal"
            enabled: !strip.atXBeginning
            accessibleName: qsTr("Scroll left")
            onClicked: strip.flick(1600, 0)
        }

        LoafButton {
            visible: strip.contentWidth > strip.width + 4
            icon: "caret-right"
            variant: "tonal"
            enabled: !strip.atXEnd
            accessibleName: qsTr("Scroll right")
            onClicked: strip.flick(-1600, 0)
        }
    }

    HoverHandler {
        id: headerHover
        target: header
    }

    ListView {
        id: strip
        anchors.top: header.bottom
        anchors.topMargin: 12
        anchors.left: parent.left
        anchors.right: parent.right
        height: 148
        orientation: ListView.Horizontal
        clip: true
        spacing: 8
        leftMargin: 16
        rightMargin: 16
        boundsBehavior: Flickable.StopAtBounds
        model: root.execs
        interactive: false

        WheelHandler {
            target: null
            onWheel: function (event) {
                if (strip.contentWidth <= strip.width + 4) {
                    event.accepted = false;
                    return;
                }
                var raw = Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y) ? event.angleDelta.x : event.angleDelta.y;
                var px = Math.abs(event.pixelDelta.x) > Math.abs(event.pixelDelta.y) ? event.pixelDelta.x : event.pixelDelta.y;
                var d = px !== 0 ? px : raw * theme.scrollStrength / 33;
                var minX = strip.originX - strip.leftMargin;
                var maxX = strip.originX + strip.contentWidth + strip.rightMargin - strip.width;
                strip.contentX = Math.max(minX, Math.min(maxX, strip.contentX - d));
                event.accepted = true;
            }
        }

        readonly property real largeWidth: Math.max(240, Math.min(380, (width - 32) * 0.55))
        readonly property real smallWidth: 88

        delegate: Item {
            id: tile
            required property int index
            required property var modelData
            readonly property bool expanded: root.expandedIndex === index || root.execs.length === 1
            readonly property bool hovered: tileMouse.containsMouse || runButton.hovered
            readonly property bool primaryTarget: index === 0

            width: expanded ? strip.largeWidth : strip.smallWidth
            height: strip.height
            Behavior on width {
                enabled: theme.animate
                SpringAnimation {
                    spring: theme.springDefault
                    damping: theme.springDefaultDamping
                }
            }

            Rectangle {
                id: body
                anchors.fill: parent
                radius: tile.expanded ? theme.radiusXl : theme.radiusL
                clip: true
                color: tile.expanded ? theme.primaryContainer : theme.backdropSurface(theme.surfaceContainerHigh)
                scale: tileMouse.pressed ? 0.97 : 1.0
                Behavior on radius {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springDefault
                        damping: theme.springDefaultDamping
                    }
                }
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationNormal
                    }
                }
                Behavior on scale {
                    enabled: theme.animate
                    SpringAnimation {
                        spring: theme.springFast
                        damping: theme.springFastDamping
                    }
                }

                RoundedImage {
                    anchors.fill: parent
                    visible: tile.primaryTarget && status === Image.Ready
                    cornerRadius: body.radius
                    lowPower: theme.lowPower || GraphicsInfo.api === GraphicsInfo.Software
                    source: tile.primaryTarget && root.info && root.info.cover ? ("file://" + root.info.cover) : ""
                    sourceSize.width: 256
                    sourceSize.height: 160
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    opacity: tile.expanded ? 0.22 : 0.5
                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: theme.durationNormal
                        }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: body.radius
                    color: tile.hovered && !tile.expanded ? theme.hoverOverlay : "transparent"
                }

                Item {
                    id: emblem
                    width: 48
                    height: 48
                    x: tile.expanded ? 16 : (tile.width - width) / 2
                    y: tile.expanded ? 16 : (tile.height - height) / 2 - 12
                    Behavior on x {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springDefault
                            damping: theme.springDefaultDamping
                        }
                    }
                    Behavior on y {
                        enabled: theme.animate
                        SpringAnimation {
                            spring: theme.springDefault
                            damping: theme.springDefaultDamping
                        }
                    }

                    MaterialShape {
                        anchors.fill: parent
                        shape: tile.expanded ? MaterialShape.Cookie9Sided : MaterialShape.Circle
                        animationDuration: theme.animate ? 350 : 0
                        rotation: tile.hovered ? 30 : 0
                        color: tile.expanded ? theme.primary : theme.secondaryContainer
                        Behavior on rotation {
                            enabled: theme.animate
                            SpringAnimation {
                                spring: theme.springDefault
                                damping: theme.springDefaultDamping
                            }
                        }
                        Behavior on color {
                            enabled: theme.animate
                            ColorAnimation {
                                duration: theme.durationNormal
                            }
                        }
                    }

                    LoafIcon {
                        anchors.centerIn: parent
                        name: root.platformIcon(tile.modelData.platform)
                        size: 22
                        color: tile.expanded ? theme.primaryFg : theme.secondaryContainerFg
                    }
                }

                Text {
                    visible: !tile.expanded
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 8
                    anchors.bottomMargin: 14
                    horizontalAlignment: Text.AlignHCenter
                    text: tile.modelData.name
                    elide: Text.ElideRight
                    color: theme.textMain
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                    font.family: theme.fontFamily
                }

                ColumnLayout {
                    visible: opacity > 0.01
                    opacity: tile.expanded && tile.width > strip.largeWidth * 0.8 ? 1.0 : 0.0
                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: theme.durationFast
                        }
                    }
                    anchors.left: emblem.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.top: parent.top
                    anchors.topMargin: 18
                    spacing: 2

                    Text {
                        Layout.fillWidth: true
                        text: tile.modelData.name
                        elide: Text.ElideRight
                        color: theme.primaryContainerFg
                        font.pixelSize: theme.fs(16)
                        font.bold: true
                        font.family: theme.fontFamily
                    }

                    Text {
                        Layout.fillWidth: true
                        text: tile.modelData.platform === "steam" || tile.modelData.platform === "heroic" ? qsTr("Launch through %1").arg(root.platformName(tile.modelData.platform)) : tile.modelData.rel
                        elide: Text.ElideMiddle
                        color: theme.primaryContainerFg
                        opacity: 0.75
                        font.pixelSize: theme.fs(11)
                        font.family: theme.fontFamily
                    }
                }

                RowLayout {
                    visible: opacity > 0.01
                    opacity: tile.expanded && tile.width > strip.largeWidth * 0.8 ? 1.0 : 0.0
                    Behavior on opacity {
                        enabled: theme.animate
                        NumberAnimation {
                            duration: theme.durationFast
                        }
                    }
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 14
                    spacing: 8

                    Rectangle {
                        Layout.preferredHeight: 26
                        Layout.preferredWidth: platText.implicitWidth + 20
                        radius: theme.radiusS
                        color: Qt.alpha(theme.primaryContainerFg, 0.12)
                        Text {
                            id: platText
                            anchors.centerIn: parent
                            text: root.platformName(tile.modelData.platform) + (tile.modelData.size > 0 ? "  ·  " + theme.formatBytes(tile.modelData.size) : "")
                            color: theme.primaryContainerFg
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                            font.family: theme.fontFamily
                        }
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    LoafButton {
                        id: runButton
                        text: tile.modelData.launch.label === "Play" ? qsTr("Play") : qsTr("Run")
                        icon: "play"
                        variant: "filled"
                        onClicked: root.launchRequested(tile.modelData.launch)
                    }
                }

                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    z: -1
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.expandedIndex = tile.index
                    onDoubleClicked: root.launchRequested(tile.modelData.launch)
                }
            }

            Accessible.role: Accessible.Button
            Accessible.name: tile.modelData.name
        }
    }
}
