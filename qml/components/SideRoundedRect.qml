import QtQuick

// SideRoundedRect -- a rectangle whose left and right corners have
// different radii.
//
// Always painted as one shape: overlapping pieces show through each other
// as a second highlight once the colour is translucent or the radii are
// large. Qt 6.7 has per-corner radii; older versions get two clipped halves
// that meet without overlapping.
Item {
    id: root

    property real leftRadius: 0
    property real rightRadius: 0
    property color color: "transparent"

    readonly property bool uneven: leftRadius !== rightRadius
    readonly property bool perCorner: "topLeftRadius" in whole

    Rectangle {
        id: whole
        visible: root.perCorner || !root.uneven
        anchors.fill: parent
        radius: root.leftRadius
        color: root.color

        Component.onCompleted: {
            if (!root.perCorner)
                return;
            whole["topLeftRadius"] = Qt.binding(function() { return root.leftRadius; });
            whole["bottomLeftRadius"] = Qt.binding(function() { return root.leftRadius; });
            whole["topRightRadius"] = Qt.binding(function() { return root.rightRadius; });
            whole["bottomRightRadius"] = Qt.binding(function() { return root.rightRadius; });
        }
    }

    Item {
        visible: !whole.visible
        width: Math.floor(root.width / 2)
        height: root.height
        clip: true
        Rectangle { width: root.width; height: root.height; radius: root.leftRadius; color: root.color }
    }

    Item {
        visible: !whole.visible
        x: Math.floor(root.width / 2)
        width: root.width - x
        height: root.height
        clip: true
        Rectangle { x: -parent.x; width: root.width; height: root.height; radius: root.rightRadius; color: root.color }
    }
}
