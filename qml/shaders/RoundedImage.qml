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
    readonly property bool useSoftwareFallback: root.lowPower || GraphicsInfo.api === GraphicsInfo.Software
    readonly property int status: img.status
    signal textureRefreshRequested

    function refreshTexture() {
        textureRefreshRequested();
    }

    onWidthChanged: refreshTexture()
    onHeightChanged: refreshTexture()
    onSourceChanged: refreshTexture()
    onFillModeChanged: refreshTexture()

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
        visible: root.useSoftwareFallback || root.cornerRadius <= 0
        onStatusChanged: if (status === Image.Ready)
            root.refreshTexture()
    }

    Loader {
        id: shaderLoader
        anchors.fill: parent
        active: !root.useSoftwareFallback && root.cornerRadius > 0 && img.status === Image.Ready
        sourceComponent: ShaderEffect {
            Connections {
                target: root
                function onTextureRefreshRequested() {
                    texSrc.scheduleUpdate();
                }
            }
            property variant source: ShaderEffectSource {
                id: texSrc
                sourceItem: img
                hideSource: true
                live: false
            }
            property size itemSize: Qt.size(width, height)
            property real cornerRadius: root.cornerRadius
            property real dpr: Screen.devicePixelRatio || 1.0
            fragmentShader: "qrc:/qt/qml/Loaf/Shaders/shaders/rounded_image.frag.qsb"
        }
    }
}
