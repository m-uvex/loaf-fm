pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Loaf.Theme
import Loaf.Components

// Lazy fallback metadata view for non-previewable QuickLook items.
ColumnLayout {
    id: root

    required property string iconName
    required property string noteText

    spacing: 8

    Item {
        Layout.fillHeight: true
    }

    LoafIcon {
        Layout.alignment: Qt.AlignHCenter
        name: root.iconName
        size: 46
        color: theme.textMuted
    }

    Text {
        Layout.alignment: Qt.AlignHCenter
        Layout.fillWidth: true
        text: theme.resolveRustMessage(root.noteText)
        color: theme.textMuted
        font.pixelSize: theme.fs(13)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
    }

    Item {
        Layout.fillHeight: true
    }
}
