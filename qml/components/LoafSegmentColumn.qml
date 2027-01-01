import QtQuick
import QtQuick.Layouts
import app.loaf

// LoafSegmentColumn -- an M3 segmented list: every visible child sits on its
// own tile, the tiles are 2px apart, and only the outer corners of the group
// are large.
Item {
    id: root

    default property alias content: column.data
    property real verticalPadding: 0
    property real horizontalPadding: 0
    property color tileColor: theme.surfaceContainer
    readonly property real outerRadius: theme.scaledRadius(20)
    readonly property real innerRadius: theme.scaledRadius(8)
    // Zero-height items such as repeaters get no tile.
    readonly property var tiles: {
        var out = [];
        var items = column.visibleChildren;
        for (var i = 0; i < items.length; ++i) {
            if (items[i].height > 0.5)
                out.push(items[i]);
        }
        return out;
    }

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    implicitWidth: 200
    implicitHeight: column.implicitHeight > 0 ? column.implicitHeight + 2 * verticalPadding : 0

    Repeater {
        model: root.tiles.length

        LoafSegmentBg {
            required property int index
            readonly property Item target: root.tiles[index] ?? null

            visible: !(target && target.bare === true)
            y: target ? target.y : 0
            width: root.width
            height: target ? target.height + 2 * root.verticalPadding : 0
            topRadius: index === 0 ? root.outerRadius : root.innerRadius
            bottomRadius: index === root.tiles.length - 1 ? root.outerRadius : root.innerRadius
            color: root.tileColor

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        }
    }

    ColumnLayout {
        id: column
        x: root.horizontalPadding
        y: root.verticalPadding
        width: root.width - 2 * root.horizontalPadding
        spacing: 2 * root.verticalPadding + 2
    }
}
