import QtQuick
import QtQuick.Controls
import app.loaf
TextField {
    id: field
    // Names the field from inside it: it sits where the value goes while the
    // field is empty and idle, and moves to the top otherwise.
    property string label: ""
    readonly property bool floating: activeFocus || text.length > 0 || preeditText.length > 0

    color: theme.textMain
    placeholderTextColor: label.length > 0 && !activeFocus ? "transparent" : theme.textMuted
    selectionColor: theme.primary
    selectedTextColor: theme.primaryFg
    font.pixelSize: theme.fs(16)
    implicitHeight: 56
    verticalAlignment: TextInput.AlignVCenter
    selectByMouse: true
    leftPadding: 16
    rightPadding: 16
    topPadding: label.length > 0 ? 22 : 8
    bottomPadding: label.length > 0 ? 4 : 8
    Accessible.name: label.length > 0 ? label : placeholderText

    background: Rectangle {
        radius: theme.scaledRadius(4)
        color: theme.surfaceContainerHighest
        border.width: field.activeFocus ? 2 : 1
        border.color: field.activeFocus ? theme.primary : theme.outline

        Text {
            visible: field.label.length > 0
            x: field.leftPadding
            width: parent.width - field.leftPadding - field.rightPadding
            y: field.floating ? 7 : (parent.height - height) / 2
            text: field.label
            elide: Text.ElideRight
            color: field.activeFocus ? theme.accentText : theme.textMuted
            font.pixelSize: field.floating ? theme.fs(12) : theme.fs(16)
            font.family: theme.fontFamily
            Behavior on y { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
        }
    }
}
