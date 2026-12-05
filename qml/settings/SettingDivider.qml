import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// SettingDivider -- hairline between option rows, full width.
Rectangle {
    Layout.fillWidth: true
    Layout.topMargin: 0
    Layout.bottomMargin: 0
    Layout.leftMargin: 0
    implicitHeight: 1
    color: theme.outlineAlpha(theme.outlineVariant)
    opacity: 0.18
}
