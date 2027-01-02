import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf

// DiscCard -- one cover on a bookshelf shelf. Uses cover art when available,
// otherwise a tonal container with an M3 shape emblem.
Item {
    id: card
    width: coverWidth
    height: coverHeight + 46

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
    // "cover": SteamGridDB art when available; "icon": always the emblem.
    property string artMode: "cover"

    property int coverWidth: 140
    readonly property int coverHeight: Math.round(coverWidth * 1.5)

    signal clicked(var mouse)
    signal doubleClicked(var mouse)
    signal playClicked()

    readonly property bool hasCover: itemCover.length > 0
    readonly property bool coverReady: artMode === "cover" && hasCover && coverImage.status === Image.Ready
    readonly property bool hasLaunch: itemLaunch !== null && itemLaunch !== undefined
    // A title taken from metadata is not a file name and keeps its dots.
    readonly property string title: itemDisplayName && itemDisplayName !== itemName ? itemDisplayName
        : theme.displayName(itemName, itemIsDir)
    readonly property bool hovered: mouseArea.containsMouse || playMouse.containsMouse

    readonly property int seed: {
        var h = 0;
        for (var i = 0; i < title.length; i++)
            h = (h * 31 + title.charCodeAt(i)) % 100003;
        return h;
    }
    readonly property int tone: seed % 3
    readonly property color toneBg: tone === 0 ? theme.primaryContainer : (tone === 1 ? theme.secondaryContainer : theme.tertiaryContainer)
    readonly property color toneFg: tone === 0 ? theme.primaryContainerFg : (tone === 1 ? theme.secondaryContainerFg : theme.tertiaryContainerFg)

    readonly property var restingShapes: [MaterialShape.Cookie9Sided, MaterialShape.Clover4Leaf, MaterialShape.Flower, MaterialShape.Cookie6Sided, MaterialShape.SoftBurst]
    readonly property var hoveredShapes: [MaterialShape.Cookie12Sided, MaterialShape.Clover8Leaf, MaterialShape.Sunny, MaterialShape.Cookie9Sided, MaterialShape.Sunny]
    readonly property int shapeIndex: Math.floor(seed / 3) % restingShapes.length

    // Keyword -> icon, first match wins. Checked against the display name.
    readonly property var themedIcons: [
        [/stardew|farm|harvest|garden|slime rancher|plant/, "plant"],
        [/minecraft|terraria|craft|lego/, "cube"],
        [/forza|need for speed|racing|kart|drive|rally|truck|gran turismo|dirt|burnout/, "car"],
        [/flight|plane|ace combat|air/, "airplane"],
        [/space|starfield|star wars|star citizen|galax|planet|elite|no man|outer wilds|kerbal|stellar|mass effect|cosmo/, "planet"],
        [/rocket|launch/, "rocket"],
        [/souls|elden|knight|sword|blade|sekiro|witcher|zelda|lies of p|mount/, "sword"],
        [/doom|counter|call of duty|halo|battlefield|apex|valorant|overwatch|quake|wolfenstein|titanfall|shoot|borderlands|half-life|half life/, "crosshair"],
        [/resident evil|silent hill|dead space|outlast|amnesia|phasmo|horror|dead by/, "skull"],
        [/ghost|spirit|luigi/, "ghost"],
        [/factorio|satisfactory|automat|shapez|dyson|engineer|machin/, "gear"],
        [/fifa|fc 2|football manager|soccer|rocket league/, "soccer-ball"],
        [/nba|basket/, "basketball"],
        [/madden|nfl/, "football"],
        [/golf/, "golf"],
        [/chess|king|crown|crusader|royal/, "crown"],
        [/civilization|total war|age of|anno|strategy|stronghold|europa|hearts of iron|castle/, "castle-turret"],
        [/portal|puzzle|tetris|witness|baba|talos|sudoku/, "puzzle-piece"],
        [/beat saber|rhythm|guitar|osu|music|dance|hi-fi|sound/, "music-notes"],
        [/balatro|slay the spire|hearthstone|card|gwent|inscryption|poker|solitaire/, "cards"],
        [/dice|board|tabletop|baldur|d&d|dungeon/, "dice-five"],
        [/sea|ocean|subnautica|ship|boat|pirate|sail|sea of thieves/, "boat"],
        [/fish/, "fish"],
        [/horse|red dead|ranch/, "horse"],
        [/survival|forest|valheim|rust|ark|don't starve|dont starve|raft|green hell/, "tree"],
        [/mountain|climb|celeste|peak|snow/, "mountains"],
        [/robot|mech|nier|portal|automaton|titan/, "robot"],
        [/alien|xcom|invader/, "alien"],
        [/cat|stray|kitty/, "cat"],
        [/dog|doggo/, "dog"],
        [/hades|fire|inferno|dragon|diablo|hell/, "fire"],
        [/magic|wizard|witch|hogwarts|mage|spell|arcane/, "magic-wand"],
        [/lab|science|chem|alchemy|potion/, "flask"],
        [/sims|life|love|dating|heart/, "heart"],
        [/hollow|bug|insect|grounded|ant/, "bug"],
        [/lightning|thunder|storm|speed/, "lightning"],
        [/shield|defen|tower/, "shield"],
        [/emulat|dolphin|retroarch|pcsx|yuzu|ryujinx|cemu|ppsspp|duckstation|rpcs3|mame/, "joystick"]
    ]
    readonly property string emblemIcon: {
        var t = title.toLowerCase();
        if (hasLaunch || itemSource === "steam" || itemSource === "heroic" || itemIsDir) {
            for (var i = 0; i < themedIcons.length; i++) {
                if (themedIcons[i][0].test(t))
                    return themedIcons[i][1];
            }
        }
        if (hasLaunch || itemSource === "steam" || itemSource === "heroic")
            return "game-controller";
        return itemIcon || (itemIsDir ? "folder" : "file");
    }

    readonly property string sourceLabel: {
        var k = hasLaunch ? (itemLaunch.kind || "") : itemSource;
        if (k === "steam") return "Steam";
        if (k === "heroic") return "Heroic";
        return "";
    }

    Item {
        id: coverBox
        width: card.coverWidth
        height: card.coverHeight
        scale: mouseArea.pressed ? 0.96 : (card.hovered ? 1.03 : 1.0)
        Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

        Rectangle {
            id: cover
            anchors.fill: parent
            radius: card.hovered || card.selected ? theme.radiusXl : theme.radiusL
            color: card.toneBg
            clip: true
            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

            Item {
                anchors.fill: parent
                visible: !card.coverReady

                MaterialShape {
                    id: emblem
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -12
                    width: card.coverWidth * 0.62
                    height: width
                    shape: card.hovered ? card.hoveredShapes[card.shapeIndex] : card.restingShapes[card.shapeIndex]
                    animationDuration: theme.animate ? 350 : 0
                    rotation: card.hovered ? 30 : 0
                    color: Qt.alpha(card.toneFg, 0.12)
                    Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                }

                LoafIcon {
                    anchors.centerIn: emblem
                    name: card.emblemIcon
                    size: 34
                    color: card.toneFg
                }

                Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 14
                    text: card.itemIsDir || card.hasLaunch ? "" : (card.itemName.indexOf(".") > 0 ? card.itemName.split(".").pop().toUpperCase() : "")
                    color: card.toneFg
                    opacity: 0.7
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                    font.letterSpacing: 1.2
                    font.family: theme.fontFamily
                }
            }

            Item {
                id: coverMask
                anchors.fill: parent
                visible: false
                layer.enabled: true
                Rectangle { anchors.fill: parent; radius: cover.radius }
            }

            Image {
                id: coverImage
                anchors.fill: parent
                visible: card.coverReady
                layer.enabled: card.coverReady
                layer.effect: OpacityMask {
                    maskSource: coverMask
                }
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
                radius: cover.radius
                color: card.hovered ? theme.hoverOverlay : "transparent"
                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: 10
                visible: card.sourceLabel.length > 0
                height: 24
                width: sourceText.implicitWidth + 20
                radius: theme.radiusS
                color: theme.secondaryContainer

                Text {
                    id: sourceText
                    anchors.centerIn: parent
                    text: card.sourceLabel
                    color: theme.secondaryContainerFg
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                    font.family: theme.fontFamily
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

            Item {
                id: playFab
                visible: card.hasLaunch
                width: 48
                height: 48
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 8
                scale: playMouse.pressed ? 0.88 : (playMouse.containsMouse ? 1.1 : 1.0)
                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                MaterialShape {
                    anchors.fill: parent
                    shape: playMouse.containsMouse ? MaterialShape.Sunny : MaterialShape.Circle
                    animationDuration: theme.animate ? 350 : 0
                    rotation: playMouse.containsMouse ? 45 : 0
                    color: playMouse.containsMouse ? theme.primary : theme.primaryContainer
                    Behavior on rotation { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                }

                LoafIcon {
                    anchors.centerIn: parent
                    anchors.horizontalCenterOffset: 1
                    name: "play"
                    size: 18
                    color: playMouse.containsMouse ? theme.primaryFg : theme.primaryContainerFg
                }

                MouseArea {
                    id: playMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) { mouse.accepted = true; card.playClicked(); }
                }

                Accessible.role: Accessible.Button
                Accessible.name: (card.itemLaunch && card.itemLaunch.label) ? card.itemLaunch.label : qsTr("Play")
            }
        }

        Rectangle {
            anchors.fill: cover
            anchors.margins: -4
            radius: cover.radius + 4
            color: "transparent"
            border.width: 3
            border.color: theme.primary
            visible: card.selected
        }
    }

    ColumnLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 4
        anchors.rightMargin: 4
        height: 34
        spacing: 0

        Text {
            Layout.fillWidth: true
            text: card.title
            elide: Text.ElideRight
            maximumLineCount: 1
            color: card.selected ? theme.primary : theme.textMain
            font.pixelSize: theme.fs(13)
            font.bold: true
            font.family: theme.fontFamily
        }

        Text {
            Layout.fillWidth: true
            text: card.itemSubtitle
            visible: text.length > 0
            elide: Text.ElideRight
            maximumLineCount: 1
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
        }

        Item { Layout.fillHeight: true }
    }
}
