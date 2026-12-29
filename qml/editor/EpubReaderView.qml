import QtQuick
import QtQuick.Layouts
import app.loaf

// EPUB reader for a Loaf tab: the book, a chapter list, and text size.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""

    function load(f) { file = f; }
    function focusEditor() { pages.forceActiveFocus(); }
    function save() { return true; }
    function reload() { pages.load(); }
    function navigateWithAltArrow(direction) {
        pages.showChapter(pages.chapter + direction);
        return true;
    }

    Shortcut { enabled: root.active; sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: pages.zoomBy(1.1) }
    Shortcut { enabled: root.active; sequence: StandardKey.ZoomOut; onActivated: pages.zoomBy(1 / 1.1) }
    Shortcut { enabled: root.active; sequences: ["Ctrl+Right", "Alt+Right"]; onActivated: root.navigateWithAltArrow(1) }
    Shortcut { enabled: root.active; sequences: ["Ctrl+Left", "Alt+Left"]; onActivated: root.navigateWithAltArrow(-1) }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "book-open"
            title: pages.book.title || root.file.name || ""
            subtitle: pages.book.ok
                ? [pages.book.author, qsTr("Chapter %1 of %2").arg(pages.chapter + 1).arg(pages.count)].filter(function(x) { return !!x; }).join(" · ")
                : ""

            LoafSelect {
                visible: pages.book.ok && pages.count > 1
                Layout.preferredWidth: 240
                accessibleName: qsTr("Chapter")
                options: (pages.book.chapters || []).map(function(c, i) {
                    return { value: String(i), label: c.title || qsTr("Chapter %1").arg(i + 1) };
                })
                value: String(pages.chapter)
                onSelected: function(v) { pages.showChapter(parseInt(v)); }
            }
            ZoomGroup {
                zoom: pages.textScale
                onZoomOut: pages.zoomBy(1 / 1.1)
                onZoomIn: pages.zoomBy(1.1)
                onReset: pages.textScale = 1.0
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainerLow
            clip: true
            EpubPages { id: pages; anchors.fill: parent; path: root.path }
        }
    }
}
