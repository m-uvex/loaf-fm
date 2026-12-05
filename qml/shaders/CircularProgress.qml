pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: root

    property real progress: 0
    property color activeColor: "#6750A4"
    property color trackColor: "#E7E0EC"
    property real thickness: 3
    property real startAngle: 0
    property bool lowPower: false

    readonly property bool useSoftwareFallback: root.lowPower || GraphicsInfo.api === GraphicsInfo.Software

    Loader {
        anchors.fill: parent
        active: !root.useSoftwareFallback
        sourceComponent: ShaderEffect {
            property color activeColor: root.activeColor
            property color trackColor: root.trackColor
            property size itemSize: Qt.size(width, height)
            property real progress: root.progress < 0 ? 0.25 : root.progress
            property real thickness: root.thickness
            property real startAngle: root.startAngle
            property real dpr: Screen.devicePixelRatio || 1.0
            fragmentShader: "qrc:/qt/qml/Loaf/Shaders/shaders/circular_progress.frag.qsb"
        }
    }

    Loader {
        anchors.fill: parent
        active: root.useSoftwareFallback
        sourceComponent: Rectangle {
            radius: width / 2
            color: "transparent"
            border.width: root.thickness
            border.color: root.progress > 0 ? root.activeColor : root.trackColor
        }
    }
}
