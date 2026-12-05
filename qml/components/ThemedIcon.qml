import QtQuick
import Loaf.Core
import Loaf.Theme

// Renders either a Phosphor glyph via LoafIcon or a freedesktop system icon Image.
Item {
    id: root

    property string iconName: ""
    property string systemIconName: ""
    property int size: 18
    property color color: theme.textMain
    property string weight: ""

    readonly property bool useSystemIcon: theme.iconSource !== "phosphor" && systemIconName.length > 0
    readonly property string resolvedSystemUrl: useSystemIcon ? ThemePalette.systemIcon(theme.iconSource, theme.customIconTheme, systemIconName) : ""

    implicitWidth: size
    implicitHeight: size

    LoafIcon {
        anchors.centerIn: parent
        visible: !root.useSystemIcon || root.resolvedSystemUrl.length === 0
        name: root.iconName
        size: root.size
        color: root.color
        weight: root.weight
    }

    Image {
        anchors.centerIn: parent
        visible: root.useSystemIcon && root.resolvedSystemUrl.length > 0
        source: visible ? root.resolvedSystemUrl : ""
        width: root.size
        height: root.size
        sourceSize.width: root.size * 2
        sourceSize.height: root.size * 2
        fillMode: Image.PreserveAspectFit
        asynchronous: true
    }
}
