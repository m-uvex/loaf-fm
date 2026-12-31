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
    property int previewHeight: 96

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
        Layout.preferredHeight: root.previewHeight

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

        // Floating panels inset from the frame, so no square corner meets a
        // rounded one.
        Rectangle {
            id: preview
            anchors.fill: parent
            anchors.margins: 4
            radius: theme.scaledRadius(20)
            color: root.token("background", theme.surfaceContainer)
            border.width: 1
            border.color: theme.outlineAlpha(theme.outlineVariant)

            readonly property real gap: Math.max(5, height * 0.05)
            readonly property real unit: Math.max(3, height * 0.035)

            component Line: Rectangle {
                height: preview.unit
                radius: height / 2
                color: root.token("on_surface", theme.textMain)
                opacity: 0.6
            }

            Rectangle {
                id: rail
                x: preview.gap
                y: preview.gap
                width: preview.width * 0.26
                height: preview.height - 2 * preview.gap
                radius: preview.radius - preview.gap
                color: root.token("surface_container_low", theme.surfaceContainerLow)

                Column {
                    anchors.fill: parent
                    anchors.margins: preview.gap
                    spacing: preview.unit * 1.6

                    Rectangle {
                        width: parent.width
                        height: preview.unit * 3.4
                        radius: height / 2
                        color: root.token("secondary_container", theme.secondaryContainer)
                        Line {
                            anchors.centerIn: parent
                            width: parent.width * 0.55
                            color: root.token("on_secondary_container", theme.secondaryContainerFg)
                        }
                    }
                    Repeater {
                        model: [0.6, 0.45, 0.55]
                        delegate: Line {
                            required property var modelData
                            x: preview.gap
                            width: parent.width * modelData
                        }
                    }
                }
            }

            Rectangle {
                id: bar
                anchors.left: rail.right
                anchors.leftMargin: preview.gap
                anchors.right: parent.right
                anchors.rightMargin: preview.gap
                y: preview.gap
                height: preview.height * 0.17
                radius: height / 2
                color: root.token("surface_container_high", theme.surfaceContainerHigh)

                Line { x: parent.height / 2; anchors.verticalCenter: parent.verticalCenter; width: parent.width * 0.3 }
                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 3
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.height - 6
                    height: width
                    radius: width / 2
                    color: root.token("primary", theme.primary)
                }
            }

            Rectangle {
                anchors.left: bar.left
                anchors.right: bar.right
                anchors.top: bar.bottom
                anchors.topMargin: preview.gap
                anchors.bottom: rail.bottom
                radius: preview.radius - preview.gap
                color: root.token("surface_container", theme.surfaceContainer)

                Column {
                    id: files
                    anchors.fill: parent
                    anchors.margins: preview.gap
                    spacing: preview.gap * 0.6

                    Repeater {
                        model: [0.5, 0.38, 0.62]
                        delegate: Rectangle {
                            required property var modelData
                            required property int index
                            width: files.width
                            height: (files.height - 2 * files.spacing) / 3
                            radius: height / 2
                            color: index === 0 ? root.token("primary_container", theme.primaryContainer) : "transparent"

                            Rectangle {
                                x: 3
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.height - 6
                                height: width
                                radius: width * 0.35
                                color: index === 2 ? root.token("tertiary_container", theme.tertiaryContainer)
                                    : root.token("primary", theme.primary)
                            }
                            Line {
                                x: parent.height + 4
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width * modelData
                                color: index === 0 ? root.token("on_primary_container", theme.primaryContainerFg)
                                    : root.token("on_surface", theme.textMain)
                            }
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
