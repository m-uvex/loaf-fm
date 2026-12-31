import QtQuick
import app.loaf

// LoafJoinedRect -- one part of a horizontal connected strip, with separate
// left and right corner radii. Qt older than 6.7 has no per-corner radii and
// rounds every corner with the smaller one.
Rectangle {
    id: root

    // True where the part is an end of its strip and takes the full round.
    property bool leftEnd: false
    property bool rightEnd: false
    readonly property real outerRadius: theme.pillRadius(width, height)
    readonly property real innerRadius: theme.scaledRadius(8)
    readonly property real leftRadius: leftEnd ? outerRadius : innerRadius
    readonly property real rightRadius: rightEnd ? outerRadius : innerRadius

    radius: Math.min(leftRadius, rightRadius)

    Component.onCompleted: {
        if (!("topLeftRadius" in root))
            return;
        root["topLeftRadius"] = Qt.binding(function() { return root.leftRadius; });
        root["bottomLeftRadius"] = Qt.binding(function() { return root.leftRadius; });
        root["topRightRadius"] = Qt.binding(function() { return root.rightRadius; });
        root["bottomRightRadius"] = Qt.binding(function() { return root.rightRadius; });
    }
}
