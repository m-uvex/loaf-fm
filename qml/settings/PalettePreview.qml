import QtQuick
import QtQuick.Layouts
import app.loaf

// Mini Loaf window drawn from a palette's colours: sidebar, toolbar, a few
// file rows and the accent, with the palette name below.
ColumnLayout {
    id: root

    // Token colours keyed like a .loaf palette ("background", "primary", ...).
    property var colors: ({})
    property string name: ""
    property bool selected: false
    property bool showName: true

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    Layout.preferredWidth: 0
    implicitWidth: 0
    spacing: 7

    function token(key, fallback) {
        var value = colors ? colors[key] : "";
        return value && String(value).length > 0 ? value : fallback;
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: 96

        // Selection ring sits outside the mini window.
        Rectangle {
            anchors.fill: preview
            anchors.margins: -4
            radius: preview.radius + 4
            color: "transparent"
            border.width: 2
            border.color: theme.primary
            visible: root.selected
        }

        Rectangle {
            id: preview
            anchors.fill: parent
            anchors.margins: 4
            radius: theme.radiusM
            color: root.token("background", theme.surfaceContainer)
            border.width: 1
            border.color: theme.outlineAlpha(theme.outlineVariant)
            clip: true

            Rectangle {
                id: toolbar
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 20
                color: root.token("surface_container_high", theme.surfaceContainerHigh)

                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: 7
                    anchors.verticalCenter: parent.verticalCenter
                    width: 5
                    height: 5
                    radius: 3
                    color: root.token("primary", theme.primary)
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: 17
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.18
                    height: 4
                    radius: 2
                    color: root.token("on_surface_variant", theme.textMuted)
                    opacity: 0.55
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.28
                    height: 10
                    radius: 5
                    color: root.token("surface_container_lowest", theme.surfaceContainerLowest)
                    border.width: 1
                    border.color: root.token("outline_variant", theme.outlineVariant)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.leftMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width * 0.5
                        height: 3
                        radius: 2
                        color: root.token("on_surface_variant", theme.textMuted)
                        opacity: 0.45
                    }
                }
            }

            Rectangle {
                id: sidebar
                anchors.left: parent.left
                anchors.top: toolbar.bottom
                anchors.bottom: parent.bottom
                width: Math.max(36, parent.width * 0.3)
                color: root.token("surface_container_low", theme.surfaceContainerLow)

                Column {
                    anchors.fill: parent
                    anchors.margins: 6
                    spacing: 5

                    Rectangle {
                        width: parent.width
                        height: 9
                        radius: 5
                        color: root.token("secondary_container", theme.secondaryContainer)
                    }

                    Repeater {
                        model: [0.85, 0.65, 0.75]
                        delegate: Rectangle {
                            required property var modelData
                            width: parent.width * modelData
                            height: 4
                            radius: 2
                            color: root.token("on_surface_variant", theme.textMuted)
                            opacity: 0.6
                        }
                    }
                }
            }

            Column {
                id: fileColumn
                anchors.left: sidebar.right
                anchors.right: parent.right
                anchors.top: toolbar.bottom
                anchors.bottom: parent.bottom
                anchors.margins: 7
                spacing: 5

                Rectangle {
                    width: parent.width
                    height: 12
                    radius: theme.scaledRadius(5)
                    color: root.token("primary_container", theme.primaryContainer)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width * 0.45
                        height: 4
                        radius: 2
                        color: root.token("on_primary_container", theme.primaryContainerFg)
                        opacity: 0.85
                    }
                }

                Repeater {
                    model: ["primary", "tertiary_container", "primary"]
                    delegate: Row {
                        required property string modelData
                        spacing: 5
                        height: 9

                        Rectangle {
                            width: 9
                            height: 9
                            radius: 3
                            color: modelData === "primary"
                                ? root.token("primary", theme.primary)
                                : root.token(modelData, theme.tertiaryContainer)
                        }
                        Rectangle {
                            y: 2
                            width: Math.max(18, fileColumn.width * (modelData === "primary" ? 0.55 : 0.4))
                            height: 4
                            radius: 2
                            color: root.token("on_surface", theme.textMain)
                            opacity: 0.72
                        }
                    }
                }
            }
        }
    }

    Text {
        visible: root.showName && root.name.length > 0
        Layout.fillWidth: true
        text: root.name
        horizontalAlignment: Text.AlignHCenter
        color: root.selected ? theme.primary : theme.textMain
        font.family: theme.fontFamily
        font.pixelSize: theme.fs(12)
        font.bold: root.selected
        elide: Text.ElideRight
    }
}
