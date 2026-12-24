import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// EPUB reader for a Loaf tab: one chapter at a time, a chapter list, and
// text size. The book is unpacked by the backend; chapters render as rich text.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""
    property var book: ({ ok: false, chapters: [] })
    property int chapter: 0
    property real textScale: 1.0
    property bool loading: true

    function load(f) {
        file = f;
        loading = true;
        Qt.callLater(function() {
            root.book = JSON.parse(core.epub_open(root.path));
            root.loading = false;
            root.showChapter(0);
        });
    }
    function focusEditor() { scroller.forceActiveFocus(); }
    function save() { return true; }
    function reload() { load(file); }

    function showChapter(i) {
        if (!book.ok) return;
        chapter = Math.max(0, Math.min(book.chapters.length - 1, i));
        var c = book.chapters[chapter];
        body.text = core.epub_chapter(c.path);
        body.baseUrl = c.base;
        scroller.contentY = 0;
    }

    Shortcut { enabled: root.active; sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: root.textScale = Math.min(2, root.textScale + 0.1) }
    Shortcut { enabled: root.active; sequence: StandardKey.ZoomOut; onActivated: root.textScale = Math.max(0.7, root.textScale - 0.1) }
    Shortcut { enabled: root.active; sequences: ["Ctrl+Right", "Alt+Right"]; onActivated: root.showChapter(root.chapter + 1) }
    Shortcut { enabled: root.active; sequences: ["Ctrl+Left", "Alt+Left"]; onActivated: root.showChapter(root.chapter - 1) }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "book-open"
            title: root.book.title || root.file.name || ""
            subtitle: root.book.ok
                ? [root.book.author, qsTr("Chapter %1 of %2").arg(root.chapter + 1).arg(root.book.chapters.length)].filter(function(x) { return !!x; }).join(" · ")
                : ""

            LoafSelect {
                visible: root.book.ok && root.book.chapters.length > 1
                Layout.preferredWidth: 240
                accessibleName: qsTr("Chapter")
                options: (root.book.chapters || []).map(function(c, i) {
                    return { value: String(i), label: c.title || qsTr("Chapter %1").arg(i + 1) };
                })
                value: String(root.chapter)
                onSelected: function(v) { root.showChapter(parseInt(v)); }
            }
            ZoomGroup {
                zoom: root.textScale
                onZoomOut: root.textScale = Math.max(0.7, root.textScale - 0.1)
                onZoomIn: root.textScale = Math.min(2, root.textScale + 0.1)
                onReset: root.textScale = 1.0
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainerLow
            clip: true

            Flickable {
                id: scroller
                anchors.fill: parent
                anchors.margins: 4
                contentWidth: width
                contentHeight: body.implicitHeight + 120
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}
                focus: true
                Keys.onRightPressed: root.showChapter(root.chapter + 1)
                Keys.onLeftPressed: root.showChapter(root.chapter - 1)

                TextEdit {
                    id: body
                    readOnly: true
                    selectByMouse: true
                    textFormat: TextEdit.RichText
                    wrapMode: TextEdit.Wrap
                    // A comfortable reading measure, centered.
                    width: Math.min(scroller.width - 64, 720 * root.textScale)
                    x: (scroller.width - width) / 2
                    y: 40
                    color: theme.textMain
                    selectionColor: theme.primaryContainer
                    font.pixelSize: theme.fs(16) * root.textScale
                    font.family: theme.defaultFontFamily
                    onLinkActivated: function(link) { if (link.indexOf("://") > 0 && link.indexOf("file://") !== 0) Qt.openUrlExternally(link); }
                }
            }

            RowLayout {
                anchors.bottom: parent.bottom
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottomMargin: 16
                visible: root.book.ok && root.book.chapters.length > 1
                spacing: 8
                LoafButton {
                    text: qsTr("Previous")
                    icon: "caret-left"
                    variant: "tonal"
                    enabled: root.chapter > 0
                    onClicked: root.showChapter(root.chapter - 1)
                }
                LoafButton {
                    text: qsTr("Next")
                    icon: "caret-right"
                    variant: "filled"
                    enabled: root.chapter < root.book.chapters.length - 1
                    onClicked: root.showChapter(root.chapter + 1)
                }
            }

            LoafShapeLoader { anchors.centerIn: parent; visible: root.loading; running: visible }

            ColumnLayout {
                anchors.centerIn: parent
                visible: !root.loading && !root.book.ok
                spacing: 8
                LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "book-open"; size: 36; color: theme.textMuted }
                Text { Layout.alignment: Qt.AlignHCenter; text: qsTr("Can't read this book"); color: theme.textMain; font.pixelSize: theme.fs(16); font.weight: Font.DemiBold }
                Text { Layout.alignment: Qt.AlignHCenter; text: root.book.error || ""; color: theme.textMuted; font.pixelSize: theme.fs(13) }
            }
        }
    }
}
