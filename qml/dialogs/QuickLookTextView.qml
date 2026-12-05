pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Loaf.Theme
import Loaf.Components

// Lazy rich-text / highlighted-code / markdown / archive listing view for QuickLook.
Flickable {
    id: root

    required property string previewHtml
    required property bool nowrapCode

    clip: true
    contentWidth: Math.max(width, previewText.implicitWidth + 24)
    contentHeight: Math.max(height, previewText.implicitHeight + 24)
    boundsBehavior: Flickable.StopAtBounds

    ScrollBar.vertical: LoafScrollBar {
        policy: ScrollBar.AsNeeded
    }
    ScrollBar.horizontal: LoafScrollBar {
        policy: ScrollBar.AsNeeded
    }

    Text {
        id: previewText
        x: 12
        y: 12
        text: root.previewHtml
        textFormat: Text.RichText
        color: theme.textMain
        font.pixelSize: theme.fs(13)
        wrapMode: root.nowrapCode ? Text.NoWrap : Text.Wrap
        width: root.nowrapCode ? implicitWidth : root.width - 24
    }
}
