import QtQuick
import Loaf.Core
import Loaf.Theme

// LoafQrCode -- draws a QR matrix using the native QSGGeometryNode QrCodeView (no Canvas).
Rectangle {
    id: root

    // { size: n, bits: "0101..." } row-major, 1 = dark module.
    property var matrix: ({
            size: 0,
            bits: ""
        })
    property int quietModules: 2

    readonly property color moduleColor: theme.isDark ? theme.primaryFg : theme.primaryContainerFg
    readonly property color cardColor: theme.isDark ? theme.primaryContainerFg : theme.surfaceContainerLowest

    implicitWidth: 240
    implicitHeight: 240
    radius: theme.radiusXl
    color: cardColor

    Behavior on color {
        enabled: theme.animate
        ColorAnimation {
            duration: theme.durationNormal
        }
    }

    QrCodeView {
        anchors.fill: parent
        anchors.margins: 14
        matrix: root.matrix
        quietModules: root.quietModules
        moduleColor: root.moduleColor
        cardColor: root.cardColor
    }
}
