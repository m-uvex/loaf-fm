import QtQuick
import app.loaf

// The icon a file has in the file list, for tabs, the path bar and headers:
// custom icons, the chosen icon theme and thumbnails included.
Item {
    id: root

    property string path: ""
    property real size: 16
    property color color: theme.textMain

    readonly property var spec: path.length > 0 ? JSON.parse(core.file_icon(path) || "{}") : ({})
    readonly property string customText: spec.custom_icon || spec.type_icon || ""
    readonly property var custom: customText.charAt(0) === "{" ? JSON.parse(customText) : null
    readonly property bool customGlyph: !!custom && custom.kind === "glyph"
    readonly property bool customTheme: !!custom && custom.kind === "theme"
    readonly property bool hasThumb: thumb.status === Image.Ready && thumb.implicitWidth > 1

    implicitWidth: size
    implicitHeight: size

    LoafIcon {
        anchors.centerIn: parent
        visible: !root.hasThumb && !themed.visible
        name: root.customGlyph ? root.custom.name : (root.spec.icon || "file")
        keepGlyph: root.customGlyph
        weight: root.customGlyph ? (root.custom.weight || "") : ""
        size: root.size
        color: root.customGlyph && root.custom.color ? root.custom.color : root.color
    }
    Image {
        id: themed
        anchors.fill: parent
        visible: !root.hasThumb && !root.customGlyph && (root.customTheme || theme.iconSource !== "phosphor")
        source: !visible ? "" : window.systemIcon(root.customTheme ? root.custom.name : (root.spec.system_icon || "text-x-generic"))
        sourceSize.width: 64
        sourceSize.height: 64
        fillMode: Image.PreserveAspectFit
        asynchronous: true
    }
    Image {
        id: thumb
        anchors.fill: parent
        visible: root.hasThumb
        source: theme.showThumbnails && root.spec.thumb_id ? "image://thumb/" + root.spec.thumb_id + "/cover/round" : ""
        sourceSize.width: 64
        sourceSize.height: 64
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        mipmap: true
    }
}
