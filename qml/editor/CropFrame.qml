import QtQuick
import app.loaf

// The part of a picture that is kept while cropping. CropPointer drags it.
Item {
    id: cropBox

    // [x, y, width, height] as fractions of this item.
    property var crop: null
    // Edges being held: 0 for left or top, 1 for right or bottom, -1 for none.
    property var side: ({ h: -1, v: -1 })
    readonly property var c: crop || [0, 0, 1, 1]
    readonly property real cx: c[0] * width
    readonly property real cy: c[1] * height
    readonly property real cw: c[2] * width
    readonly property real ch: c[3] * height

    component Shade: Rectangle { color: "black"; opacity: 0.55 }
    Shade { width: parent.width; height: cropBox.cy }
    Shade { y: cropBox.cy + cropBox.ch; width: parent.width; height: parent.height - y }
    Shade { y: cropBox.cy; width: cropBox.cx; height: cropBox.ch }
    Shade { x: cropBox.cx + cropBox.cw; y: cropBox.cy; width: parent.width - x; height: cropBox.ch }

    Rectangle {
        x: cropBox.cx
        y: cropBox.cy
        width: cropBox.cw
        height: cropBox.ch
        color: "transparent"
        border.width: 2
        border.color: theme.primary
        // Rule of thirds
        Repeater {
            model: 4
            delegate: Rectangle {
                required property int index
                readonly property bool vertical: index < 2
                x: vertical ? parent.width * (index + 1) / 3 : 0
                y: vertical ? 0 : parent.height * (index - 1) / 3
                width: vertical ? 1 : parent.width
                height: vertical ? parent.height : 1
                color: "white"
                opacity: 0.35
            }
        }
    }
    // Brackets on the corners, bars on the edges.
    Repeater {
        model: [
            { h: 0, v: 0 }, { h: 1, v: 0 }, { h: 0, v: 1 }, { h: 1, v: 1 },
            { h: 0, v: -1 }, { h: 1, v: -1 }, { h: -1, v: 0 }, { h: -1, v: 1 }
        ]
        delegate: Item {
            id: grip
            required property var modelData
            readonly property bool held: cropBox.side.h === modelData.h && cropBox.side.v === modelData.v
            readonly property real thick: held ? 8 : 6
            x: cropBox.cx + cropBox.cw * (modelData.h < 0 ? 0.5 : modelData.h)
            y: cropBox.cy + cropBox.ch * (modelData.v < 0 ? 0.5 : modelData.v)
            component Bar: Rectangle { radius: height < width ? height / 2 : width / 2; color: "white"; border.width: 1; border.color: "#80000000" }
            Bar {
                visible: grip.modelData.v >= 0
                width: 30
                height: grip.thick
                x: grip.modelData.h < 0 ? -15 : (grip.modelData.h === 0 ? -3 : -27)
                y: -height / 2
            }
            Bar {
                visible: grip.modelData.h >= 0
                width: grip.thick
                height: 30
                x: -width / 2
                y: grip.modelData.v < 0 ? -15 : (grip.modelData.v === 0 ? -3 : -27)
            }
        }
    }
}
