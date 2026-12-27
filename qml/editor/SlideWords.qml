import QtQuick

// Text of a shape on a slide, placed the way the shape says.
Text {
    required property var shape
    readonly property var pad: shape.inset
    x: pad[0]
    y: shape.anchor === "middle" ? pad[1] + (shape.h - pad[1] - pad[3] - height) / 2
        : (shape.anchor === "bottom" ? shape.h - pad[3] - height : pad[1])
    width: Math.max(1, shape.w - pad[0] - pad[2])
    textFormat: Text.RichText
    wrapMode: shape.wrap ? Text.Wrap : Text.NoWrap
    renderType: Text.QtRendering
}
