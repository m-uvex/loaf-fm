import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// A palette shown in its own colours: a sample window and one large tile per
// role. Used read-only by Quick Look and as the editor in a file tab.
Flickable {
    id: root

    // As returned by core.loaf_file().
    property var palette: ({})
    property var dark: null
    property var light: null
    property bool editable: false
    property bool showDark: theme.isDark ? !!dark : !light
    readonly property var colors: (showDark ? dark : light) || (showDark ? light : dark) || ({})

    signal picked(string key, string current)

    function token(key, fallback) {
        return colors[key] || fallback;
    }

    readonly property var groups: [
        { title: qsTr("Accent"), tiles: [
            { key: "primary", on: "on_primary", label: qsTr("Accent"), big: true },
            { key: "primary_container", on: "on_primary_container", label: qsTr("Accent container"), big: true },
            { key: "secondary_container", on: "on_secondary_container", label: qsTr("Secondary container") },
            { key: "tertiary_container", on: "on_surface", label: qsTr("Tertiary container") },
            { key: "on_primary", on: "primary", label: qsTr("Text on accent") },
            { key: "on_primary_container", on: "primary_container", label: qsTr("Text on accent container") },
            { key: "on_secondary_container", on: "secondary_container", label: qsTr("Text on secondary container") } ] },
        { title: qsTr("Surfaces"), tiles: [
            { key: "background", on: "on_surface", label: qsTr("Background") },
            { key: "surface_container_lowest", on: "on_surface", label: qsTr("Surface, lowest") },
            { key: "surface_container_low", on: "on_surface", label: qsTr("Surface, low") },
            { key: "surface_container", on: "on_surface", label: qsTr("Surface") },
            { key: "surface_container_high", on: "on_surface", label: qsTr("Surface, high") },
            { key: "surface_container_highest", on: "on_surface", label: qsTr("Surface, highest") } ] },
        { title: qsTr("Text and outlines"), tiles: [
            { key: "on_surface", on: "background", label: qsTr("Text") },
            { key: "on_surface_variant", on: "background", label: qsTr("Muted text") },
            { key: "outline", on: "background", label: qsTr("Outline") },
            { key: "outline_variant", on: "on_surface", label: qsTr("Faint outline") } ] },
        { title: qsTr("Error"), tiles: [
            { key: "error", on: "on_error", label: qsTr("Error") },
            { key: "error_container", on: "on_error_container", label: qsTr("Error container") },
            { key: "on_error", on: "error", label: qsTr("Text on error") },
            { key: "on_error_container", on: "error_container", label: qsTr("Text on error container") } ] }
    ]

    clip: true
    contentWidth: width
    contentHeight: canvas.height
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    Rectangle {
        id: canvas
        width: root.width
        height: Math.max(root.height, column.implicitHeight + 48)
        radius: theme.scaledRadius(28)
        color: root.token("background", theme.surfaceContainer)
        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

        ColumnLayout {
            id: column
            x: 24
            y: 24
            width: parent.width - 48
            spacing: 20

            RowLayout {
                Layout.fillWidth: true
                spacing: 16

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 2
                    Text {
                        Layout.fillWidth: true
                        text: root.palette.name || ""
                        color: root.token("on_surface", theme.textMain)
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(34)
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: [root.palette.description, root.palette.author].filter(function(x) { return !!x; }).join(" · ")
                        color: root.token("on_surface_variant", theme.textMuted)
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(13)
                        wrapMode: Text.Wrap
                    }
                }

                LoafSegmented {
                    visible: !!root.dark && !!root.light
                    Layout.fillWidth: false
                    segmentWidth: 92
                    options: [
                        { value: true, label: qsTr("Dark"), icon: "moon" },
                        { value: false, label: qsTr("Light"), icon: "sun" }
                    ]
                    value: root.showDark
                    onSelected: function(v) { root.showDark = v; }
                }
            }

            PalettePreview {
                Layout.fillWidth: true
                Layout.preferredWidth: -1
                Layout.maximumWidth: 560
                Layout.alignment: Qt.AlignHCenter
                previewHeight: 190
                showName: false
                colors: root.colors
            }

            Repeater {
                model: root.groups
                delegate: ColumnLayout {
                    id: group
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8

                    Text {
                        text: group.modelData.title
                        color: root.token("on_surface", theme.textMain)
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(15)
                        font.weight: Font.DemiBold
                    }

                    Flow {
                        id: flow
                        Layout.fillWidth: true
                        spacing: 6
                        readonly property int perRow: Math.max(2, Math.floor((width + 6) / 156))
                        readonly property real cell: Math.floor((width - 6 * (perRow - 1)) / perRow)

                        Repeater {
                            model: group.modelData.tiles
                            delegate: Rectangle {
                                id: tile
                                required property var modelData
                                readonly property color ink: root.token(modelData.on, theme.textMain)
                                width: modelData.big ? flow.cell * 2 + 6 : flow.cell
                                height: modelData.big ? 108 : 76
                                color: root.token(modelData.key, "transparent")
                                radius: tileMouse.pressed ? 10 : (tileMouse.containsMouse && root.editable ? 36 : 22)
                                border.width: 1
                                border.color: root.token("outline_variant", theme.outlineVariant)
                                activeFocusOnTab: root.editable
                                Accessible.role: Accessible.Button
                                Accessible.name: modelData.label
                                Accessible.onPressAction: tile.pick()
                                Keys.onReturnPressed: tile.pick()
                                Keys.onSpacePressed: tile.pick()
                                Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                                function pick() {
                                    if (root.editable)
                                        root.picked(modelData.key, root.colors[modelData.key] || "");
                                }

                                Column {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.margins: 14
                                    Text {
                                        width: parent.width
                                        text: tile.modelData.label
                                        color: tile.ink
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fs(tile.modelData.big ? 15 : 12)
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: root.colors[tile.modelData.key] || qsTr("Automatic")
                                        color: tile.ink
                                        opacity: 0.75
                                        font.family: theme.monoFont
                                        font.pixelSize: theme.fs(11)
                                    }
                                }

                                LoafIcon {
                                    anchors.top: parent.top
                                    anchors.right: parent.right
                                    anchors.margins: 12
                                    visible: root.editable && (tileMouse.containsMouse || tile.activeFocus)
                                    name: "pencil-simple"
                                    size: 16
                                    color: tile.ink
                                }

                                MouseArea {
                                    id: tileMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: root.editable ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    onClicked: tile.pick()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
