import QtQuick
import app.loaf

// A piece of text inside MarkdownView. It takes no input itself: the view
// owns the selection, so it can run across blocks.
TextEdit {
    id: root
    property var view: null

    enabled: false
    readOnly: true
    persistentSelection: true
    textFormat: TextEdit.RichText
    wrapMode: TextEdit.Wrap
    color: theme.textMain
    selectionColor: theme.primaryContainer
    selectedTextColor: theme.primaryContainerFg
    font.family: theme.fontFamily
    font.pixelSize: view ? view.px(14) : theme.fs(14)

    Component.onCompleted: if (view) view.addText(root)
    Component.onDestruction: if (view) view.removeText(root)
}
