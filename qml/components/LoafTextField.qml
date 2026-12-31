import QtQuick
import QtQuick.Controls
import app.loaf
TextField {
    id: field
    color: theme.textMain
    placeholderTextColor: theme.textMuted
    selectionColor: theme.primary
    selectedTextColor: theme.primaryFg
    font.pixelSize: theme.fs(16)
    implicitHeight: 56
    verticalAlignment: TextInput.AlignVCenter
    selectByMouse: true
    leftPadding: 16
    rightPadding: 16
    topPadding: 8
    bottomPadding: 8
    Accessible.name: placeholderText

    background: Rectangle {
        radius: theme.scaledRadius(4)
        color: theme.surfaceContainerHighest
        border.width: field.activeFocus ? 2 : 1
        border.color: field.activeFocus ? theme.primary : theme.outline
    }
}
