import QtQuick
import QtQuick.Controls
import app.loaf

// An office file: pages of a document, a workbook or slides. Shared by the
// file tab and Quick Look. The backend reads the file in the background.
Item {
    id: root

    property string path: ""
    // Quick Look: no thumbnails, no cell bar.
    property bool compact: false
    // Shortcuts only work in the front tab.
    property bool active: true
    property real zoom: 1
    property var office: ({})
    property bool loading: false
    readonly property string kind: office.kind || ""
    // The page or slide in view, from 1, and how many there are.
    readonly property int current: kind === "slides" && view.item ? view.item.current + 1 : 1
    readonly property int count: kind === "slides" ? office.slides.length : (kind === "sheet" ? office.sheets.length : (office.pages || []).length)

    onPathChanged: load()
    Component.onCompleted: load()
    function load() {
        office = {};
        loading = path.length > 0;
        zoom = 1;
        poll();
    }
    function poll() {
        if (!loading)
            return;
        var json = core.office_open(path);
        if (json.length === 0)
            return;
        loading = false;
        office = JSON.parse(json);
    }
    Timer { interval: 60; repeat: true; running: root.loading; onTriggered: root.poll() }

    function zoomBy(factor, mx, my) {
        var next = Math.max(0.4, Math.min(6, zoom * factor));
        if (Math.abs(next - 1) < 0.04) next = 1;
        var v = view.item ? view.item.flick : null;
        if (!v || next === zoom) { zoom = next; return; }
        if (mx === undefined) { mx = v.width / 2; my = v.height / 2; }
        var k = next / zoom;
        var x = (v.contentX + mx) * k - mx, y = (v.contentY - v.originY + my) * k - my;
        zoom = next;
        v.forceLayout();
        v.contentX = Math.max(0, Math.min(v.contentWidth - v.width, x));
        v.contentY = v.originY + Math.max(0, Math.min(v.contentHeight - v.height, y));
    }
    function focusView() { if (view.item) view.item.forceActiveFocus(); }

    Loader {
        id: view
        anchors.fill: parent
        active: root.office.ok === true
        sourceComponent: root.kind === "sheet" ? sheetView : (root.kind === "slides" ? slidesView : pagesView)
    }

    Component {
        id: sheetView
        OfficeSheet { sheets: root.office.sheets; zoom: root.zoom; compact: root.compact; active: root.active }
    }

    Component {
        id: pagesView
        FocusScope {
            readonly property alias flick: pages
            ListView {
                id: pages
                anchors.fill: parent
                focus: true
                clip: true
                spacing: 16
                topMargin: root.compact ? 0 : 16
                bottomMargin: topMargin
                boundsBehavior: Flickable.StopAtBounds
                cacheBuffer: Math.max(0, height)
                model: root.office.pages
                readonly property real pageScale: Math.min(1.35, (width - (root.compact ? 0 : 48)) / root.office.page_width) * root.zoom
                contentWidth: Math.max(width, root.office.page_width * pageScale)
                flickableDirection: Flickable.AutoFlickIfNeeded
                ScrollBar.vertical: ScrollBar {}
                ScrollBar.horizontal: ScrollBar { policy: pages.contentWidth > pages.width + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }

                delegate: Item {
                    id: page
                    required property string modelData
                    width: pages.contentWidth
                    height: paper.height * pages.pageScale
                    // Paper stays white: documents pick their colors for it.
                    Rectangle {
                        id: paper
                        x: (page.width - width * scale) / 2
                        width: root.office.page_width
                        height: Math.max(width * 1.2, body.implicitHeight + root.office.margin * 1.6)
                        scale: pages.pageScale
                        transformOrigin: Item.TopLeft
                        radius: theme.radiusM / Math.max(0.1, scale)
                        color: "white"
                        TextEdit {
                            id: body
                            x: root.office.margin
                            y: root.office.margin * 0.8
                            width: parent.width - 2 * x
                            text: page.modelData
                            textFormat: TextEdit.RichText
                            wrapMode: TextEdit.Wrap
                            readOnly: true
                            selectByMouse: true
                            color: "#1b1b1b"
                            selectionColor: "#b9d3ff"
                            selectedTextColor: "#1b1b1b"
                            // Stays sharp while the page is scaled.
                            renderType: Text.QtRendering
                            onLinkActivated: function(link) { if (/^(https?|mailto):/.test(link)) Qt.openUrlExternally(link); }
                            HoverHandler { cursorShape: body.hoveredLink ? Qt.PointingHandCursor : Qt.IBeamCursor }
                        }
                    }
                }
            }
        }
    }

    Component {
        id: slidesView
        FocusScope {
            id: deck
            readonly property alias flick: slides
            readonly property int current: {
                var _ = slides.contentHeight;
                var i = slides.indexAt(slides.contentWidth / 2, slides.contentY + slides.height / 2);
                return i >= 0 ? i : Math.max(0, slides.indexAt(slides.contentWidth / 2, slides.contentY + slides.height / 2 - slides.spacing - 1));
            }
            readonly property real ratio: root.office.slide_height / root.office.slide_width
            readonly property bool strip: !root.compact && width > 820 && slides.count > 1
            function show(i) {
                i = Math.max(0, Math.min(slides.count - 1, i));
                slides.positionViewAtIndex(i, ListView.Center);
            }
            onCurrentChanged: thumbs.positionViewAtIndex(current, ListView.Contain)

            ListView {
                id: thumbs
                visible: deck.strip
                width: 172
                height: parent.height
                clip: true
                spacing: 10
                topMargin: 14
                bottomMargin: 14
                boundsBehavior: Flickable.StopAtBounds
                model: deck.strip ? root.office.slides : []
                ScrollBar.vertical: ScrollBar {}
                delegate: Item {
                    id: thumb
                    required property var modelData
                    required property int index
                    readonly property bool here: deck.current === index
                    width: thumbs.width
                    height: 136 * deck.ratio + 8
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 26
                        horizontalAlignment: Text.AlignRight
                        text: thumb.index + 1
                        color: thumb.here ? theme.accentText : theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(11)
                        font.weight: thumb.here ? Font.Bold : Font.Normal
                    }
                    Rectangle {
                        x: 32
                        width: 136 + 4
                        height: parent.height
                        radius: 10
                        color: "transparent"
                        border.width: thumb.here ? 2 : (thumbMouse.containsMouse ? 1 : 0)
                        border.color: thumb.here ? theme.primary : theme.outline
                        OfficeSlide {
                            anchors.centerIn: parent
                            width: 132
                            height: width * deck.ratio
                            slide: thumb.modelData
                            baseWidth: root.office.slide_width
                            corner: 7
                        }
                    }
                    MouseArea { id: thumbMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: deck.show(thumb.index) }
                }
            }

            ListView {
                id: slides
                anchors.fill: parent
                anchors.leftMargin: deck.strip ? 184 : 0
                focus: true
                clip: true
                spacing: 16
                topMargin: root.compact ? 0 : 14
                bottomMargin: topMargin
                boundsBehavior: Flickable.StopAtBounds
                cacheBuffer: Math.max(0, height)
                model: root.office.slides
                // One whole slide fits the view.
                readonly property real slideWidth: Math.min(width - (root.compact ? 0 : 28), (height - 2 * topMargin) / deck.ratio) * root.zoom
                contentWidth: Math.max(width, slideWidth)
                flickableDirection: Flickable.AutoFlickIfNeeded
                ScrollBar.vertical: ScrollBar {}
                ScrollBar.horizontal: ScrollBar { policy: slides.contentWidth > slides.width + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
                Keys.onPressed: function(e) {
                    if ([Qt.Key_Right, Qt.Key_Down, Qt.Key_PageDown, Qt.Key_Space].indexOf(e.key) >= 0) deck.show(deck.current + 1);
                    else if ([Qt.Key_Left, Qt.Key_Up, Qt.Key_PageUp].indexOf(e.key) >= 0) deck.show(deck.current - 1);
                    else if (e.key === Qt.Key_Home) deck.show(0);
                    else if (e.key === Qt.Key_End) deck.show(slides.count - 1);
                    else return;
                    // Quick Look moves to the next file with the arrow keys.
                    e.accepted = !root.compact;
                }
                delegate: Item {
                    id: slideRow
                    required property var modelData
                    width: slides.contentWidth
                    height: slides.slideWidth * deck.ratio
                    OfficeSlide {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: slides.slideWidth
                        height: parent.height
                        slide: slideRow.modelData
                        baseWidth: root.office.slide_width
                        selectable: true
                        corner: theme.radiusM
                    }
                }
            }
        }
    }

    LoafShapeLoader { anchors.centerIn: parent; visible: root.loading; running: visible }

    Column {
        anchors.centerIn: parent
        width: Math.min(parent.width - 40, 420)
        visible: !root.loading && root.office.ok === false
        spacing: 8
        LoafIcon { anchors.horizontalCenter: parent.horizontalCenter; name: "file-x"; size: 40; color: theme.textMuted }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: qsTr("Can't show this file")
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(16)
            font.weight: Font.DemiBold
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: root.office.error || ""
            color: theme.textMuted
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(13)
        }
    }
}
