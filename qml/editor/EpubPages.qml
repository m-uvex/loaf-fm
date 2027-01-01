import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// The pages of an EPUB book, one chapter at a time. Shared by the reader tab
// and Quick Look. The backend unpacks the book; chapters render as rich text.
FocusScope {
    id: root

    property string path: ""
    // Quick Look: smaller margins.
    property bool compact: false
    property real textScale: 1.0
    property var book: ({ ok: false, chapters: [] })
    property int chapter: 0
    property bool loading: true
    readonly property int count: (book.chapters || []).length

    onPathChanged: load()
    Component.onCompleted: load()
    function load() {
        turning.stop();
        body.text = "";
        loading = true;
        if (path.length === 0) return;
        // The loader gets on screen before the book is unpacked.
        opening.restart();
    }
    Timer {
        id: opening
        interval: 30
        onTriggered: {
            root.book = JSON.parse(core.epub_open(root.path));
            root.loading = false;
            root.chapter = 0;
            root.fill();
            sheet.side = 0;
            appear.restart();
        }
    }
    function fill() {
        if (!book.ok || count === 0) return;
        var c = book.chapters[chapter];
        body.baseUrl = c.base;
        fitted = body.width;
        body.text = core.epub_chapter(c.path, Math.floor(fitted));
        scroller.contentY = 0;
    }
    // Pictures are sized for one width, so another one needs them again.
    property real fitted: 0
    Timer {
        id: refit
        interval: 160
        onTriggered: {
            if (Math.abs(body.width - root.fitted) < 2 || root.loading) return;
            var at = scroller.contentY / Math.max(1, scroller.contentHeight);
            root.fill();
            scroller.contentY = at * scroller.contentHeight;
        }
    }
    function showChapter(i) {
        i = Math.max(0, Math.min(count - 1, i));
        if (!book.ok || i === chapter) return;
        var forward = i > chapter;
        turning.complete();
        chapter = i;
        if (!theme.animate) { fill(); return; }
        turning.way = forward ? 1 : -1;
        turning.restart();
    }
    function zoomBy(f) { textScale = Math.max(0.7, Math.min(2, textScale * f)); }

    PinchHandler {
        target: null
        enabled: !root.compact && theme.gesturePinch === "zoom"
        property real from: 1
        onActiveChanged: if (active) from = root.textScale
        onActiveScaleChanged: {
            if (active)
                root.textScale = Math.max(0.7, Math.min(2, from * activeScale));
        }
    }

    ParallelAnimation {
        id: appear
        NumberAnimation { target: sheet; property: "opacity"; from: 0; to: 1; duration: theme.animate ? 260 : 1; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        NumberAnimation { target: sheet; property: "rise"; from: 24; to: 0; duration: theme.animate ? 420 : 1; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
    }
    // The old chapter leaves to one side and the new one comes from the other.
    SequentialAnimation {
        id: turning
        property int way: 1
        ParallelAnimation {
            NumberAnimation { target: sheet; property: "side"; to: -70 * turning.way; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
            NumberAnimation { target: sheet; property: "opacity"; to: 0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
        ScriptAction { script: { root.fill(); sheet.side = 90 * turning.way; } }
        ParallelAnimation {
            NumberAnimation { target: sheet; property: "side"; to: 0; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
            NumberAnimation { target: sheet; property: "opacity"; to: 1; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
    }

    Item {
        id: sheet
        property real side: 0
        property real rise: 0
        anchors.fill: parent
        transform: Translate { x: sheet.side; y: sheet.rise }

        Flickable {
            id: scroller
            anchors.fill: parent
            anchors.margins: 4
            contentWidth: width
            contentHeight: body.implicitHeight + body.y + 100
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            focus: true
            ScrollBar.vertical: ScrollBar {}
            // Quick Look moves to the next file with the arrow keys.
            Keys.onRightPressed: function(e) { if (root.compact) e.accepted = false; else root.showChapter(root.chapter + 1); }
            Keys.onLeftPressed: function(e) { if (root.compact) e.accepted = false; else root.showChapter(root.chapter - 1); }

            TextEdit {
                id: body
                readOnly: true
                selectByMouse: true
                textFormat: TextEdit.RichText
                wrapMode: TextEdit.Wrap
                // A comfortable reading measure, centered.
                width: Math.min(scroller.width - (root.compact ? 40 : 64), 720 * root.textScale)
                onWidthChanged: refit.restart()
                x: (scroller.width - width) / 2
                y: root.compact ? 20 : 40
                color: theme.textMain
                selectionColor: theme.primaryContainer
                selectedTextColor: theme.primaryContainerFg
                font.pixelSize: theme.fs(root.compact ? 14 : 16) * root.textScale
                font.family: theme.defaultFontFamily
                onLinkActivated: function(link) { if (link.indexOf("://") > 0 && link.indexOf("file://") !== 0) Qt.openUrlExternally(link); }
            }
        }
    }

    // Where you are in the book, and the way through it.
    Rectangle {
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottomMargin: 14
        visible: root.book.ok && root.count > 1
        width: nav.implicitWidth + 12
        height: 48
        radius: 24
        color: theme.secondaryContainer
        RowLayout {
            id: nav
            anchors.centerIn: parent
            spacing: 6
            TopIconButton { tonal: true; iconName: "caret-left"; accessibleName: qsTr("Previous Chapter"); enabled: root.chapter > 0; onClicked: root.showChapter(root.chapter - 1) }
            Rectangle {
                implicitWidth: 120
                implicitHeight: 6
                radius: 3
                color: Qt.rgba(theme.secondaryContainerFg.r, theme.secondaryContainerFg.g, theme.secondaryContainerFg.b, 0.22)
                Rectangle {
                    height: parent.height
                    radius: 3
                    color: theme.accentText
                    width: parent.width * (root.chapter + 1) / Math.max(1, root.count)
                    Behavior on width { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                }
            }
            Text {
                Layout.leftMargin: 4
                text: (root.chapter + 1) + " / " + root.count
                color: theme.secondaryContainerFg
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                font.weight: Font.DemiBold
            }
            TopIconButton { tonal: true; iconName: "caret-right"; accessibleName: qsTr("Next Chapter"); enabled: root.chapter < root.count - 1; onClicked: root.showChapter(root.chapter + 1) }
        }
    }

    LoafShapeLoader { anchors.centerIn: parent; visible: root.loading; running: visible }

    ColumnLayout {
        anchors.centerIn: parent
        visible: !root.loading && !root.book.ok
        spacing: 8
        LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "book-open"; size: 36; color: theme.textMuted }
        Text { Layout.alignment: Qt.AlignHCenter; text: qsTr("Can't read this book"); color: theme.textMain; font.family: theme.fontFamily; font.pixelSize: theme.fs(16); font.weight: Font.DemiBold }
        Text { Layout.alignment: Qt.AlignHCenter; text: root.book.error || ""; color: theme.textMuted; font.family: theme.fontFamily; font.pixelSize: theme.fs(13) }
    }
}
