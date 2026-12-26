import QtQuick
import QtQuick.Layouts
import app.loaf
import M3Shapes

ColumnLayout {
    id: root

    property string searchQuery: ""

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var parts = q.split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1) {
                return false;
            }
        }
        return true;
    }

    readonly property bool matchDensity: matches("layout density compact comfortable spacious row height spacing")
    readonly property bool matchThumbShape: matches("thumbnail shape square crop original aspect ratio preview image photo circle arch cookie sunny clover random")
    readonly property bool matchExtensions: matches("file extensions names suffix type show hide")
    readonly property bool matchSearch: matches("search file contents text inside")
    readonly property bool matchDots: matches("status dots circles git changed new sync badges indicators")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchDensity ? 1 : 0) + (matchThumbShape ? 1 : 0) + (matchSearch ? 1 : 0) + (matchDots ? 1 : 0) + (matchExtensions ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    // Layout: how items are sized and spaced
    SettingCard {
        visible: root.matchDensity || root.matchThumbShape
        title: qsTr("Layout")
        subtitle: qsTr("Row density and thumbnail shape")
        icon: "squares-four"

        SettingRow {
            visible: root.matchDensity
            icon: "rows"
            title: qsTr("Layout density")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "compact", label: qsTr("Compact"), shortLabel: qsTr("Compact") },
                    { value: "comfortable", label: qsTr("Comfortable"), shortLabel: qsTr("Normal") },
                    { value: "spacious", label: qsTr("Spacious"), shortLabel: qsTr("Spacious") }
                ]
                value: theme.density
                onSelected: function(v) { theme.density = v; }
            }
        }


        SettingDivider { visible: root.matchDensity && root.matchThumbShape }

        SettingRow {
            visible: root.matchThumbShape
            icon: "crop"
            title: qsTr("Thumbnail shape")
        }

        Flow {
            visible: root.matchThumbShape
            enabled: theme.showThumbnails
            opacity: enabled ? 1.0 : 0.45
            Layout.fillWidth: true
            Layout.bottomMargin: 12
            spacing: 6

            Repeater {
                model: [
                    { value: "square", label: qsTr("Square") },
                    { value: "original", label: qsTr("Original"), icon: "image" },
                    { value: "circle", label: qsTr("Circle") },
                    { value: "arch", label: qsTr("Arch") },
                    { value: "cookie", label: qsTr("Cookie") },
                    { value: "sunny", label: qsTr("Sunny") },
                    { value: "clover", label: qsTr("Clover") },
                    { value: "random", label: qsTr("Random"), icon: "shuffle" }
                ]
                delegate: Rectangle {
                    id: shapeTile
                    required property var modelData
                    readonly property bool chosen: theme.thumbnailShape === modelData.value
                    readonly property color ink: chosen ? theme.primaryContainerFg : theme.textMuted
                    width: 72
                    height: 68
                    radius: theme.radiusM
                    color: chosen ? theme.primaryContainer : (tileMouse.containsMouse ? theme.hoverOverlay : "transparent")
                    border.width: activeFocus ? 2 : 0
                    border.color: theme.primary
                    activeFocusOnTab: true
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: chosen
                    Accessible.onPressAction: theme.thumbnailShape = modelData.value
                    Keys.onSpacePressed: theme.thumbnailShape = modelData.value
                    Keys.onReturnPressed: theme.thumbnailShape = modelData.value

                    Item {
                        width: 32
                        height: 32
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 8
                        LoafIcon {
                            visible: !!shapeTile.modelData.icon
                            anchors.centerIn: parent
                            name: shapeTile.modelData.icon || ""
                            size: 26
                            color: shapeTile.ink
                        }
                        Rectangle {
                            visible: shapeTile.modelData.value === "square"
                            anchors.fill: parent
                            anchors.margins: 2
                            radius: theme.scaledRadius(width / 6)
                            color: shapeTile.ink
                        }
                        MaterialShape {
                            readonly property var mask: theme.thumbnailMasks[shapeTile.modelData.value]
                            visible: mask !== undefined
                            anchors.fill: parent
                            shape: mask === undefined ? MaterialShape.Circle : mask
                            color: shapeTile.ink
                        }
                    }
                    Text {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 6
                        text: shapeTile.modelData.label
                        color: shapeTile.ink
                        font.pixelSize: theme.fs(11)
                        font.family: theme.fontFamily
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                    }
                    MouseArea {
                        id: tileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: theme.thumbnailShape = shapeTile.modelData.value
                    }
                }
            }
        }
    }

    // Content: what shows up in folders and searches
    SettingCard {
        visible: root.matchSearch || root.matchDots || root.matchExtensions
        title: qsTr("Content")
        subtitle: qsTr("Search and status dots")
        icon: "folder-notch-open"

        SettingRow {
            visible: root.matchExtensions
            icon: "file"
            title: qsTr("File extensions")
            subtitle: qsTr("Show .txt, .jpg and the like after file names")

            LoafSwitch {
                checked: theme.showExtensions
                onToggled: function(c) { theme.showExtensions = c; }
            }
        }

        SettingDivider { visible: root.matchExtensions && (root.matchDots || root.matchSearch) }

        SettingRow {
            visible: root.matchDots
            icon: "circle"
            title: qsTr("Status dots")
            subtitle: qsTr("Dots on files that changed in a git repository")

            LoafSwitch {
                checked: theme.showStatusDots
                onToggled: function(c) { theme.showStatusDots = c; }
            }
        }

        SettingDivider { visible: root.matchDots && root.matchSearch }

        SettingRow {
            visible: root.matchSearch
            icon: "file-text"
            title: qsTr("Search inside file contents")
            subtitle: qsTr("Searches text and code files too; slightly slower")

            LoafSwitch {
                checked: theme.searchContents
                onToggled: function(c) { theme.searchContents = c; }
            }
        }

    }
}
