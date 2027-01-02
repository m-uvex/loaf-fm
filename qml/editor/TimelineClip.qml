import QtQuick
import app.loaf

// What a clip on the timeline looks like: its frames, its sound and what was
// changed about it.
Rectangle {
    id: body

    property var editor: null
    // Address of every frame that is loaded already.
    property var frames: []
    // Pixels per millisecond of the source.
    property real px: 0.05
    // Piece of the source shown, in milliseconds.
    property real from: 0
    property real to: 0
    property real volume: 1
    property real speed: 1
    property bool cropped: false
    property bool trimming: false
    // How far this clip starts left of the view, and how wide the view is.
    property real hiddenLeft: 0
    property real viewWidth: width

    radius: Math.min(12, width / 2)
    color: theme.primaryContainer
    clip: true

    // Frames sit at fixed points of the source, so trimming uncovers them
    // instead of sliding them. Only the ones on screen exist.
    readonly property real tile: 72
    readonly property real sourceX: from * px
    readonly property int firstTile: Math.floor((sourceX + hiddenLeft) / tile)
    readonly property real frameHeight: editor.waveform ? height - 24 : height

    Repeater {
        model: Math.min(Math.ceil(body.width / body.tile) + 1, Math.ceil(body.viewWidth / body.tile) + 2)
        delegate: Image {
            id: frame
            required property int index
            readonly property int slot: body.firstTile + index
            readonly property int k: Math.max(0, Math.min(body.editor.thumbCount - 1,
                Math.floor((slot + 0.5) * body.tile / body.px / Math.max(1, body.editor.duration) * body.editor.thumbCount)))
            x: slot * body.tile - body.sourceX
            width: body.tile
            height: body.frameHeight
            fillMode: Image.PreserveAspectCrop
            // Loaded already, so this doesn't wait for the disk.
            asynchronous: false
            source: body.frames[k] || ""
        }
    }
    Image {
        id: wave
        property int rev: 0
        visible: status === Image.Ready
        x: -body.sourceX
        y: body.frameHeight
        width: body.editor.duration * body.px
        height: parent.height - y
        asynchronous: true
        opacity: body.volume === 0 ? 0.2 : Math.min(1, 0.4 + body.volume * 0.6)
        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        source: body.editor.waveform ? "file://" + body.editor.waveform + "?" + rev : ""
        Connections {
            target: body.editor
            enabled: wave.status !== Image.Ready
            function onThumbRevChanged() { wave.rev = body.editor.thumbRev; }
        }
    }
    Rectangle {
        readonly property string label: body.trimming ? body.editor.fmt((body.to - body.from) / body.speed)
            : [body.volume === 0 ? qsTr("Muted") : (body.volume !== 1 ? Math.round(body.volume * 100) + "%" : ""),
               body.speed !== 1 ? body.editor.speedText(body.speed) : "",
               body.cropped ? qsTr("Cropped") : ""].filter(function(s) { return s.length > 0; }).join(" · ")
        visible: label.length > 0 && body.width > tag.implicitWidth + 40
        x: 18
        y: 6
        width: tag.implicitWidth + 14
        height: 20
        radius: 10
        color: theme.surfaceContainerHighest
        Text {
            id: tag
            anchors.centerIn: parent
            text: parent.label
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(10)
            font.weight: Font.DemiBold
        }
    }
}
