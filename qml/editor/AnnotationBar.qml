import QtQuick
import QtQuick.Layouts
import app.loaf

// Floating toolbar for the image and PDF tabs: drawing tools, colors and
// sizes. The view adds its own buttons after them (default property).
Rectangle {
    id: root

    property string tool: "select"
    property int size: 1
    property color ink: "#e5343d"
    property color marker: "#ffd60a"
    readonly property color inkColor: tool === "hl" ? marker : ink
    readonly property real strokeWidth: (tool === "hl" ? [0.012, 0.022, 0.036] : [0.002, 0.004, 0.008])[size]
    readonly property real fontSize: [0.018, 0.028, 0.046][size]
    default property alias extras: extraRow.data

    readonly property var tools: [
        { id: "select", icon: "cursor", name: qsTr("Select and Move") },
        { id: "pen", icon: "pen", name: qsTr("Pen") },
        { id: "hl", icon: "highlighter", name: qsTr("Highlighter") },
        { id: "text", icon: "text-t", name: qsTr("Text") },
        { id: "arrow", icon: "arrow-up-right", name: qsTr("Arrow") },
        { id: "line", icon: "line-segment", name: qsTr("Line") },
        { id: "rect", icon: "rectangle", name: qsTr("Rectangle") },
        { id: "ellipse", icon: "circle", name: qsTr("Ellipse") },
        { id: "eraser", icon: "eraser", name: qsTr("Eraser") }
    ]
    // Ink is part of the document, not of Loaf's theme.
    readonly property var colors: [
        { value: "#e5343d", name: qsTr("Red") },
        { value: "#ff8a00", name: qsTr("Orange") },
        { value: "#ffd60a", name: qsTr("Yellow") },
        { value: "#2fb344", name: qsTr("Green") },
        { value: "#2f7df6", name: qsTr("Blue") },
        { value: "#111111", name: qsTr("Black") },
        { value: "#ffffff", name: qsTr("White") }
    ]

    implicitWidth: row.implicitWidth + 20
    implicitHeight: 56
    radius: height / 2
    color: theme.surfaceContainerHigh
    border.width: 1
    border.color: theme.outlineAlpha(theme.outlineVariant)
    transformOrigin: Item.Bottom
    scale: parent ? Math.min(1, (parent.width - 24) / Math.max(1, implicitWidth)) : 1

    // Clicks between the buttons must not draw on the page below.
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    component Choice: Item {
        id: choice
        property bool on: false
        property string name: ""
        default property alias content: face.data
        signal picked()
        implicitWidth: 40
        implicitHeight: 40
        activeFocusOnTab: true
        Accessible.role: Accessible.RadioButton
        Accessible.name: name
        Accessible.checked: on
        Accessible.onPressAction: picked()
        Keys.onSpacePressed: picked()
        Keys.onReturnPressed: picked()
        Rectangle {
            id: face
            anchors.fill: parent
            radius: choice.on ? 12 : 20
            color: choice.on ? theme.primary : (choiceArea.containsMouse ? theme.hoverOverlay : "transparent")
            border.width: nativeBridge.keyboardNav && choice.activeFocus ? 2 : 0
            border.color: theme.primary
            Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
        }
        MouseArea {
            id: choiceArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: if (typeof tooltip !== "undefined") tooltip.show(choice, choice.name)
            onExited: if (typeof tooltip !== "undefined") tooltip.hide(choice)
            onClicked: choice.picked()
        }
    }
    component Divider: Rectangle {
        implicitWidth: 1
        implicitHeight: 24
        Layout.leftMargin: 4
        Layout.rightMargin: 4
        color: theme.outlineAlpha(theme.outlineVariant)
    }

    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 2

        Repeater {
            model: root.tools
            delegate: Choice {
                id: toolChoice
                required property var modelData
                on: root.tool === modelData.id
                name: modelData.name
                onPicked: root.tool = modelData.id
                LoafIcon {
                    anchors.centerIn: parent
                    name: toolChoice.modelData.icon
                    size: 18
                    color: toolChoice.on ? theme.primaryFg : theme.textMain
                }
            }
        }
        Divider {}
        Repeater {
            model: root.colors
            delegate: Item {
                id: swatch
                required property var modelData
                readonly property bool on: Qt.colorEqual(root.inkColor, modelData.value)
                implicitWidth: 28
                implicitHeight: 40
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.name
                Accessible.checked: on
                Accessible.onPressAction: pick()
                function pick() {
                    if (root.tool === "hl") root.marker = modelData.value;
                    else root.ink = modelData.value;
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 28
                    height: 28
                    radius: 14
                    visible: swatch.on
                    color: "transparent"
                    border.width: 2
                    border.color: theme.primary
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: swatch.on ? 7 : 10
                    color: swatch.modelData.value
                    border.width: 1
                    border.color: theme.outlineAlpha(theme.outlineVariant)
                    Behavior on radius { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                }
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: if (typeof tooltip !== "undefined") tooltip.show(swatch, swatch.modelData.name)
                    onExited: if (typeof tooltip !== "undefined") tooltip.hide(swatch)
                    onClicked: swatch.pick()
                }
            }
        }
        Divider {}
        Repeater {
            model: [qsTr("Small"), qsTr("Medium"), qsTr("Large")]
            delegate: Choice {
                id: sizeChoice
                required property int index
                required property string modelData
                implicitWidth: 32
                implicitHeight: 32
                on: root.size === index
                name: modelData
                onPicked: root.size = index
                Rectangle {
                    anchors.centerIn: parent
                    width: 5 + sizeChoice.index * 5
                    height: width
                    radius: width / 2
                    color: sizeChoice.on ? theme.primaryFg : theme.textMain
                }
            }
        }
        Divider { visible: extraRow.children.length > 0 }
        RowLayout { id: extraRow; spacing: 2 }
    }
}
