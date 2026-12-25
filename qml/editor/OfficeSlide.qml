import QtQuick
import QtQuick.Shapes
import app.loaf

// One slide, drawn at its own size and scaled to fit.
Rectangle {
    id: root

    property var slide: ({ items: [] })
    property real baseWidth: 1280
    property real corner: 0
    // Thumbnails draw plain text, which is much lighter.
    property bool selectable: false
    // Plays the slide's animations; none outside of a slide show.
    property SlideMotion motion: null
    readonly property real k: width / Math.max(1, baseWidth)

    radius: corner
    color: slide.back || "white"
    clip: true
    gradient: slide.back2 ? backdrop : null
    Gradient {
        id: backdrop
        GradientStop { position: 0; color: root.slide.back || "white" }
        GradientStop { position: 1; color: root.slide.back2 || root.slide.back || "white" }
    }
    Image {
        anchors.fill: parent
        source: root.slide.picture || ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        sourceSize.width: root.selectable || root.motion ? 1920 : 320
    }

    Item {
        width: root.baseWidth
        height: root.height / Math.max(0.0001, root.k)
        scale: root.k
        transformOrigin: Item.TopLeft

        Repeater {
            model: root.slide.items || []
            delegate: Item {
                id: piece
                required property var modelData
                readonly property var d: modelData
                readonly property bool moves: !!root.motion && root.motion.moves(d)
                readonly property var at: moves ? root.motion.look(d) : null
                x: d.x + (at ? at.x : 0)
                y: d.y + (at ? at.y : 0)
                width: d.w
                height: d.h
                rotation: d.rot + (at ? at.r : 0)
                scale: at ? at.s : 1
                opacity: at ? at.o : 1
                visible: opacity > 0

                // Cut down to a part while it is wiped in.
                Item {
                    id: cut
                    readonly property real part: piece.at ? piece.at.wipe : 1
                    readonly property int from: piece.at ? piece.at.from : 8
                    readonly property bool upright: (from & 5) !== 0
                    width: upright ? piece.width : piece.width * part
                    height: upright ? piece.height * part : piece.height
                    x: from & 2 ? piece.width - width : 0
                    y: from & 4 ? piece.height - height : 0
                    clip: part < 1
                    Item {
                        x: -cut.x
                        y: -cut.y
                        width: piece.width
                        height: piece.height

                        Rectangle {
                            anchors.fill: parent
                            visible: piece.d.shape !== "path" && !!(piece.d.fill || piece.d.line)
                            radius: piece.d.shape === "ellipse" ? Math.min(width, height) / 2 : piece.d.radius
                            // A circle stretches into an ellipse below; this covers the rest.
                            opacity: piece.d.shape === "ellipse" && Math.abs(width - height) > 1 ? 0 : 1
                            color: piece.d.fill || "transparent"
                            gradient: piece.d.fill2 ? ramp : null
                            border.width: piece.d.line ? piece.d.line_w : 0
                            border.color: piece.d.line || "transparent"
                            Gradient {
                                id: ramp
                                orientation: piece.d.across ? Gradient.Horizontal : Gradient.Vertical
                                GradientStop { position: 0; color: piece.d.fill || "transparent" }
                                GradientStop { position: 1; color: piece.d.fill2 || piece.d.fill || "transparent" }
                            }
                        }
                        Loader {
                            anchors.fill: parent
                            active: piece.d.shape === "path" || (piece.d.shape === "ellipse" && Math.abs(piece.width - piece.height) > 1)
                            sourceComponent: Shape {
                                transform: Scale {
                                    origin.x: piece.width / 2
                                    origin.y: piece.height / 2
                                    xScale: piece.d.flip_h ? -1 : 1
                                    yScale: piece.d.flip_v ? -1 : 1
                                }
                                ShapePath {
                                    strokeColor: piece.d.line || "transparent"
                                    strokeWidth: piece.d.line ? piece.d.line_w : -1
                                    fillColor: piece.d.fill || "transparent"
                                    joinStyle: ShapePath.RoundJoin
                                    PathSvg {
                                        readonly property real rx: piece.width / 2
                                        readonly property real ry: piece.height / 2
                                        path: piece.d.shape === "path" ? piece.d.path
                                            : "M0 " + ry + " A" + rx + " " + ry + " 0 1 1 " + piece.width + " " + ry + " A" + rx + " " + ry + " 0 1 1 0 " + ry + " Z"
                                    }
                                }
                            }
                        }
                        Item {
                            anchors.fill: parent
                            visible: !!piece.d.picture
                            clip: piece.d.crop.some(function(c) { return c > 0; })
                            Image {
                                readonly property var c: piece.d.crop
                                width: parent.width / Math.max(0.05, 1 - c[0] - c[2])
                                height: parent.height / Math.max(0.05, 1 - c[1] - c[3])
                                x: -width * c[0]
                                y: -height * c[1]
                                source: piece.d.picture || ""
                                mirror: !!piece.d.flip_h
                                asynchronous: true
                                smooth: true
                                mipmap: true
                            }
                        }
                        // Text of a slide show that comes in line by line.
                        Loader {
                            active: !!root.motion && !!piece.d.html && root.motion.builds(piece.d)
                            anchors.fill: parent
                            sourceComponent: Item {
                                id: lines
                                readonly property string shown: root.motion.standing(piece.d)
                                SlideWords { shape: piece.d; text: root.motion.only(piece.d.html, function(i) { return lines.shown[i] === "1"; }) }
                                Repeater {
                                    model: root.motion.building(piece.d)
                                    delegate: Item {
                                        id: line
                                        required property var modelData
                                        readonly property var at: root.motion.lineLook(modelData, piece.d)
                                        width: piece.width
                                        height: piece.height
                                        x: at.x
                                        y: at.y
                                        scale: at.s
                                        opacity: at.o
                                        visible: opacity > 0
                                        Item {
                                            width: parent.width * line.at.wipe
                                            height: parent.height
                                            clip: line.at.wipe < 1
                                            SlideWords { shape: piece.d; text: root.motion.only(piece.d.html, function(i) { return i >= line.modelData.lines[0] && i <= line.modelData.lines[1]; }) }
                                        }
                                    }
                                }
                            }
                        }
                        Loader {
                            id: words
                            active: !!piece.d.html && !(root.motion && root.motion.builds(piece.d))
                            readonly property var pad: piece.d.inset
                            x: pad[0]
                            y: piece.d.anchor === "middle" ? pad[1] + (piece.height - pad[1] - pad[3] - height) / 2
                                : (piece.d.anchor === "bottom" ? piece.height - pad[3] - height : pad[1])
                            width: Math.max(1, piece.width - pad[0] - pad[2])
                            sourceComponent: root.selectable ? editable : plain
                        }
                    }
                }
                Component {
                    id: plain
                    Text { text: piece.d.html; textFormat: Text.RichText; wrapMode: piece.d.wrap ? Text.Wrap : Text.NoWrap; renderType: Text.QtRendering }
                }
                Component {
                    id: editable
                    TextEdit {
                        text: piece.d.html
                        textFormat: TextEdit.RichText
                        wrapMode: piece.d.wrap ? TextEdit.Wrap : TextEdit.NoWrap
                        readOnly: true
                        selectByMouse: true
                        selectionColor: "#b9d3ff"
                        selectedTextColor: "#1b1b1b"
                        renderType: Text.QtRendering
                        onLinkActivated: function(link) { if (/^(https?|mailto):/.test(link)) Qt.openUrlExternally(link); }
                    }
                }
            }
        }
    }
}
