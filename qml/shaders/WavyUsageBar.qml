pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: root

    property real value: 0
    property color barColor: "#6750A4"
    property color trackColor: "#E7E0EC"
    property real thickness: 4
    property real amplitude: 3
    property real wavelength: 40
    property real phase: 0
    property bool lowPower: false

    readonly property bool useSoftwareFallback: root.lowPower || GraphicsInfo.api === GraphicsInfo.Software

    Loader {
        anchors.fill: parent
        active: !root.useSoftwareFallback
        sourceComponent: ShaderEffect {
            property real progress: root.value
            property real phase: root.phase
            property real widthPx: width
            property real heightPx: height
            property real strokeWidth: root.thickness
            property real waveAmplitude: root.amplitude
            property real waveLength: root.wavelength
            property color activeColor: root.barColor
            property color trackColor: root.trackColor
            property real dpr: Screen.devicePixelRatio || 1.0
            fragmentShader: "qrc:/qt/qml/Loaf/Shaders/shaders/wavy_usage_bar.frag.qsb"
        }
    }

    Loader {
        anchors.fill: parent
        active: root.useSoftwareFallback
        sourceComponent: Item {
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                height: root.thickness
                radius: height / 2
                color: root.trackColor
            }
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width * Math.max(0, Math.min(1, root.value))
                height: root.thickness
                radius: height / 2
                color: root.barColor
            }
        }
    }
}
