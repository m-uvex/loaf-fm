import QtQuick
import app.loaf

// LoafCornerRect -- one cell of a connected grid: a corner is large where it
// is also a corner of the whole group. Qt older than 6.7 has no per-corner
// radii and rounds every corner with the small one.
Rectangle {
    id: root

    property bool atTop: false
    property bool atBottom: false
    property bool atLeft: false
    property bool atRight: false
    property real outerRadius: theme.radiusL
    property real innerRadius: theme.scaledRadius(4)

    radius: innerRadius

    Component.onCompleted: {
        if (!("topLeftRadius" in root))
            return;
        root["topLeftRadius"] = Qt.binding(function() { return root.atTop && root.atLeft ? root.outerRadius : root.innerRadius; });
        root["topRightRadius"] = Qt.binding(function() { return root.atTop && root.atRight ? root.outerRadius : root.innerRadius; });
        root["bottomLeftRadius"] = Qt.binding(function() { return root.atBottom && root.atLeft ? root.outerRadius : root.innerRadius; });
        root["bottomRightRadius"] = Qt.binding(function() { return root.atBottom && root.atRight ? root.outerRadius : root.innerRadius; });
    }
}
