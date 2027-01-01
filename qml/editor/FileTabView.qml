import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// One open file in a Loaf tab (v0.6). Reads the file once and shows the
// matching view: text/code/Markdown editor, PDF reader or image viewer.
// Kept apart from Quick Look on purpose; Quick Look is unchanged.
Item {
    id: root

    property string filePath: ""
    property bool active: false
    property var file: ({})
    // Keybinding .loaf files open in the text editor from their Edit button.
    property bool textMode: false
    readonly property bool dirty: view.item ? !!view.item.dirty : false
    readonly property string title: file.name || filePath.split("/").pop()
    readonly property string kind: file.kind || "text"

    function open() {
        file = JSON.parse(core.editor_open(filePath));
        if (view.item && file.ok)
            view.item.load(file);
    }
    function save(force) { return view.item ? view.item.save(force) : true; }
    function navigateWithAltArrow(direction) {
        return view.item && view.item.navigateWithAltArrow
            ? view.item.navigateWithAltArrow(direction) : false;
    }
    // Throws away unsaved edits (reloads from disk).
    function discardChanges() { if (view.item && view.item.reload) view.item.reload(); }
    // F5. Slides start their show, as in other office apps. A file with
    // unsaved edits is left alone.
    function refresh() {
        if (view.item && view.item.play && view.item.canPlay) view.item.play();
        else if (!dirty) discardChanges();
    }
    function focusEditor() { if (view.item) view.item.focusEditor(); }

    Component.onCompleted: open()
    onActiveChanged: if (active) Qt.callLater(focusEditor)

    Loader {
        id: view
        anchors.fill: parent
        active: !!root.file.ok
        sourceComponent: root.kind === "loaf"
            ? (root.textMode ? textView : loafView)
            : (({ pdf: pdfView, image: imageView, video: videoView, audio: audioView,
                 font: fontView, epub: epubView, office: officeView,
                 binary: binaryView })[root.kind] || textView)
        onLoaded: {
            item.load(root.file);
            if (root.active)
                Qt.callLater(root.focusEditor);
        }
        Binding { target: view.item; property: "active"; value: root.active; when: view.item !== null }
    }

    Component { id: textView; TextEditorView {} }
    Component {
        id: loafView
        LoafFileView {
            onEditAsText: root.textMode = true
        }
    }
    Component { id: pdfView; PdfDocumentView {} }
    Component { id: imageView; ImageFileView {} }
    Component { id: videoView; VideoEditorView {} }
    Component { id: audioView; AudioPlayerView {} }
    Component { id: fontView; FontView {} }
    Component { id: epubView; EpubReaderView {} }
    Component { id: officeView; OfficeFileView {} }
    Component { id: binaryView; BinaryView {} }

    // Could not open (deleted, no permission, ...).
    ColumnLayout {
        anchors.centerIn: parent
        visible: !root.file.ok
        spacing: 10
        LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "warning"; size: 36; color: theme.textMuted }
        Text {
            Layout.alignment: Qt.AlignHCenter
            text: qsTr("Can't open %1").arg(root.title)
            color: theme.textMain
            font.pixelSize: theme.fs(16)
            font.bold: true
        }
        Text { Layout.alignment: Qt.AlignHCenter; text: root.file.error || ""; color: theme.textMuted; font.pixelSize: theme.fs(13) }
        LoafButton { Layout.alignment: Qt.AlignHCenter; text: qsTr("Try Again"); variant: "tonal"; onClicked: root.open() }
    }
}
