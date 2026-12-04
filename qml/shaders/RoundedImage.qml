pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: root

    property url source: ""
    property real cornerRadius: 0
    property int fillMode: Image.PreserveAspectCrop
    property size sourceSize: Qt.size(0, 0)
    property bool asynchronous: true
    property bool cache: true
    property bool mipmap: false
    property bool lowPower: false
    readonly property int status: img.status

    Image {
        id: img
        anchors.fill: parent
        source: root.source
        fillMode: root.fillMode
        sourceSize: root.sourceSize
        asynchronous: root.asynchronous
        cache: root.cache
        smooth: root.smooth
        mipmap: root.mipmap
        visible: root.lowPower || root.cornerRadius <= 0
    }

    Loader {
        anchors.fill: parent
        active: !root.lowPower && root.cornerRadius > 0 && img.status === Image.Ready
        sourceComponent: ShaderEffect {
            property variant source: ShaderEffectSource {
                sourceItem: img
                hideSource: true
                live: false
            }
            property size itemSize: Qt.size(width, height)
            property real cornerRadius: root.cornerRadius
            fragmentShader: "qrc:/qt/qml/Loaf/shaders/rounded_image.frag.qsb"
        }
    }
}
