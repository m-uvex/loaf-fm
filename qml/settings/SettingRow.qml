import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// SettingRow -- one labelled option inside a SettingCard.
// Label block on the left, control on the right, with a consistent
// control column so switches, radios, sliders and segmented controls
// all line up on the same right edge.
RowLayout {
    id: root

    property string title: ""
    property string subtitle: ""
    // Unused (rows don't draw an icon); kept so existing callers still load.
    property string icon: ""

    readonly property bool isCompact: (typeof settingsView !== "undefined" && settingsView.isCompact) || root.width < 460

    default property alias control: controlSlot.data

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    Layout.topMargin: root.isCompact ? 9 : 12
    Layout.bottomMargin: root.isCompact ? 9 : 12
    spacing: 18

    RowLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        spacing: 12
        Layout.alignment: Qt.AlignVCenter

        ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: 3
            Layout.alignment: Qt.AlignVCenter

            Text {
                text: root.title
                color: theme.textMain
                font.pixelSize: theme.fs(13)
                font.bold: true
                font.weight: theme.fw(true)
                font.family: theme.fontFamily
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.minimumWidth: 0
            }

            // Subtitles are dropped on narrow layouts to keep rows calm.
            Text {
                visible: !root.isCompact && root.subtitle.length > 0
                text: root.subtitle
                color: theme.textMuted
                font.pixelSize: theme.fs(11)
                font.weight: theme.fontWeight
                font.family: theme.fontFamily
                lineHeight: 1.15
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.minimumWidth: 0
            }
        }
    }

    // No maximumWidth: controls hug the card's trailing edge.
    RowLayout {
        id: controlSlot
        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
        spacing: 10
    }
}
