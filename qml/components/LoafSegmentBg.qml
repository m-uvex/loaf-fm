import QtQuick

// LoafSegmentBg -- the background of one item in a segmented group, with
// separate top and bottom corner radii. Qt older than 6.7 has no per-corner
// radii and rounds every corner with the smaller one.
Rectangle {
    id: root

    property real topRadius: 0
    property real bottomRadius: 0

    radius: Math.min(topRadius, bottomRadius)

    Component.onCompleted: {
        if (!("topLeftRadius" in root))
            return;
        root["topLeftRadius"] = Qt.binding(function() { return root.topRadius; });
        root["topRightRadius"] = Qt.binding(function() { return root.topRadius; });
        root["bottomLeftRadius"] = Qt.binding(function() { return root.bottomRadius; });
        root["bottomRightRadius"] = Qt.binding(function() { return root.bottomRadius; });
    }
}
