import QtQuick

Item {
    id: iconRoot
    property string name: "file"
    property real size: 20
    property color color: (typeof theme !== "undefined" && theme && theme.textMain) ? theme.textMain : "currentColor"
    // Phosphor weight for this icon only; empty follows the theme setting.
    property string weight: ""

    // A freedesktop name to use in place of the one mapped from `name`.
    property string systemName: ""
    // For glyphs the user picked themselves: never swap in the icon theme.
    property bool keepGlyph: false

    readonly property string themeSource: {
        if (keepGlyph || typeof theme === "undefined" || !theme || theme.glyphIcons)
            return "";
        var wanted = systemName || (theme.systemGlyphNames[name] || "");
        if (!wanted)
            return "";
        var url = String(theme.systemIcon(wanted.replace(/-symbolic$/, "") + "-symbolic"));
        // Only symbolic art can be tinted like a glyph.
        return url.indexOf("-symbolic") > 0 ? url : "";
    }
    readonly property bool themed: themeSource.length > 0

    width: size
    height: size

    // Codepoints verified against Phosphor web 2.1.1 (matches assets/fonts/Phosphor.ttf).
    // Each icon is a single PUA glyph; duotone renders base (codepoint) + overlay (codepoint+1).

    // Names without a Material equivalent, and glyphs the user picked, stay Phosphor.
    readonly property bool material: !keepGlyph && typeof theme !== "undefined" && theme.iconSource === "material"
        && theme.materialFontFamily.length > 0 && !!theme.materialGlyphs[name]
    readonly property string primaryGlyph: material ? theme.materialGlyphs[name]
        : (typeof theme !== "undefined" && theme.glyphs[name]) || "\ue230"
    readonly property bool isDuotone: !material && (typeof theme !== "undefined" && theme.iconWeightFor(weight) === "duotone")
    // The shaded half of these is only a square, which reads as a grey box.
    readonly property bool plain: ["plus", "minus", "x"].indexOf(name) >= 0
    readonly property string fontFamily: material ? theme.materialFontFamily
        : (typeof theme !== "undefined" && theme.iconFontFor) ? theme.iconFontFor(weight) : "Phosphor"

    Text {
        anchors.centerIn: parent
        text: iconRoot.primaryGlyph
        font.family: iconRoot.fontFamily
        font.pixelSize: iconRoot.size
        color: iconRoot.color
        visible: !iconRoot.themed && !(iconRoot.isDuotone && iconRoot.plain)
        opacity: iconRoot.isDuotone ? 0.32 : 1.0
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }

    Loader {
        active: iconRoot.isDuotone && !iconRoot.themed
        anchors.centerIn: parent
        sourceComponent: duotoneOverlay
    }

    Loader {
        active: iconRoot.themed
        anchors.centerIn: parent
        sourceComponent: Component {
            Image {
                width: iconRoot.size
                height: iconRoot.size
                source: "image://tint/" + String(iconRoot.color).slice(1) + "/"
                    + encodeURIComponent(decodeURIComponent(iconRoot.themeSource.replace("file://", "")))
                sourceSize: Qt.size(Math.ceil(iconRoot.size * 2), Math.ceil(iconRoot.size * 2))
                fillMode: Image.PreserveAspectFit
            }
        }
    }

    Component {
        id: duotoneOverlay
        Text {
            text: String.fromCharCode(iconRoot.primaryGlyph.charCodeAt(0) + 1)
            font.family: iconRoot.fontFamily
            font.pixelSize: iconRoot.size
            color: iconRoot.color
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
    }
}
