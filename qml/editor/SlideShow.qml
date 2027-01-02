import QtQuick
import QtQuick.Layouts
import app.loaf

// Plays a presentation over the dimmed window. The slide keeps its size and
// glides to the middle of the space the window makes for it; full screen is
// a button away. It runs by itself until someone goes through it by hand.
Item {
    id: root

    property var office: ({ slides: [] })
    // The file view: the show fills it.
    property Item area: null
    // Where the slide sits in the file view: function() -> rect in the area.
    property var home: null
    property int index: 0
    property bool playing: false
    property bool auto: true
    property bool closing: false
    signal ended(int index)

    readonly property var slides: office.slides || []
    readonly property real ratio: (office.slide_height || 9) / (office.slide_width || 16)
    property int front: 0
    readonly property var page: front === 0 ? pageA : pageB
    readonly property var lastPage: front === 0 ? pageB : pageA
    property var way: ({ kind: "none", dir: "l", dur: 0 })
    property real turn: 1
    // 0 to 1: how far the slide is from its place to the middle.
    property real grow: 0
    property bool fullscreen: false
    // 0 to 1: how far it is to filling the screen.
    property real fill: 0
    property int visibilityWas: Window.Windowed
    // How wide the slide is in the file view.
    property real ownWidth: 0
    property real floor: 0
    property rect full: Qt.rect(0, 0, 1, 1)
    property rect small: Qt.rect(0, 0, 1, 1)

    anchors.fill: parent
    visible: playing || grow > 0
    z: 900
    focus: playing

    function start(i) {
        index = i;
        closing = false;
        auto = true;
        turn = 1;
        lastPage.motion.slide = { items: [] };
        begin(page);
        var s = home ? home() : null;
        ownWidth = s ? s.width : area.width;
        place();
        playing = true;
        awake.restart();
        shrink.stop();
        growing.restart();
        forceActiveFocus();
    }
    function begin(p) {
        p.motion.slide = slides[index];
        p.motion.step = 0;
        p.motion.clock = 0;
        run(p);
    }
    // Plays the current step of a slide.
    function run(p) {
        ticker.stop();
        dwell.stop();
        ticker.target = p.motion;
        ticker.from = 0;
        ticker.to = p.motion.length;
        ticker.duration = Math.max(1, p.motion.length);
        ticker.restart();
    }
    function setFullscreen(on) {
        if (on === fullscreen || !playing) return;
        fullscreen = on;
        if (on) {
            visibilityWas = window.visibility;
            window.showFullScreen();
        } else if (visibilityWas === Window.Maximized) {
            window.showMaximized();
        } else if (visibilityWas !== Window.FullScreen) {
            window.showNormal();
        }
        filling.to = on ? 1 : 0;
        filling.restart();
    }
    function stop() {
        if (!playing || closing) return;
        setFullscreen(false);
        closing = true;
        ticker.stop();
        dwell.stop();
        root.ended(index);
        growing.stop();
        shrink.restart();
    }
    function next(byHand) {
        if (closing) return;
        if (byHand) auto = false;
        var m = page.motion;
        if (m.step < m.count - 1) {
            m.clock = 0;
            m.step++;
            run(page);
        } else if (index < slides.length - 1) {
            go(index + 1, false);
        } else {
            stop();
        }
    }
    // Back to how the slide ended before, as PowerPoint does.
    function back() {
        if (closing) return;
        auto = false;
        var m = page.motion;
        if (m.step > 0) {
            ticker.stop();
            dwell.stop();
            m.step--;
            m.clock = m.length;
        } else if (index > 0) {
            go(index - 1, true);
        }
    }
    function go(i, finished) {
        index = i;
        ticker.stop();
        turning.stop();
        front = 1 - front;
        way = finished ? { kind: "fade", dir: "l", dur: 200 } : (slides[i].transition || { kind: "none", dir: "l", dur: 0 });
        turn = 0;
        if (finished) {
            page.motion.slide = slides[i];
            page.motion.step = page.motion.count - 1;
            page.motion.clock = page.motion.length;
        } else {
            begin(page);
        }
        turning.duration = way.kind === "none" || !theme.animate ? 1 : way.dur;
        turning.restart();
    }
    // Follows the file view, which gets more room while the bars slide away.
    function place() {
        if (!area) return;
        var mid = area.mapToItem(root, area.width / 2, area.height / 2);
        var own = Math.min(ownWidth, area.width, area.height / ratio), most = Math.min(root.width, root.height / ratio);
        var w = own + (most - own) * fill, h = w * ratio;
        var x = mid.x + (root.width / 2 - mid.x) * fill, y = mid.y + (root.height / 2 - mid.y) * fill;
        full = Qt.rect(x - w / 2, y - h / 2, w, h);
        var bottom = mid.y + area.height / 2;
        floor = bottom + (root.height - bottom) * fill;
        var s = home ? home() : null;
        small = s ? area.mapToItem(root, s.x, s.y, s.width, s.height) : full;
    }
    Timer { interval: 16; repeat: true; triggeredOnStart: true; running: root.playing && (growing.running || shrink.running || filling.running); onTriggered: root.place() }
    Connections {
        target: root.area
        enabled: root.playing
        function onWidthChanged() { Qt.callLater(root.place); }
        function onHeightChanged() { Qt.callLater(root.place); }
    }

    onWidthChanged: if (playing) Qt.callLater(place)
    onHeightChanged: if (playing) Qt.callLater(place)
    NumberAnimation { id: filling; target: root; property: "fill"; onFinished: root.place(); duration: theme.animate ? 420 : 1; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
    NumberAnimation { id: growing; target: root; property: "grow"; to: 1; duration: theme.animate ? 520 : 1; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
    NumberAnimation {
        id: shrink
        target: root
        property: "grow"
        to: 0
        onFinished: { root.playing = false; root.closing = false; }
        duration: theme.animate ? 380 : 1
        easing.type: Easing.BezierSpline
        easing.bezierCurve: theme.curveSize
    }
    NumberAnimation { id: turning; target: root; property: "turn"; from: 0; to: 1; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
    NumberAnimation {
        id: ticker
        property: "clock"
        onFinished: if (root.auto) dwell.restart()
        duration: theme.motionSpatial
        easing.type: Easing.BezierSpline
        easing.bezierCurve: theme.curveSize
    }
    onAutoChanged: if (!auto) dwell.stop(); else if (playing && !ticker.running) dwell.restart()
    // How long a finished step stays: the slide's own time, or enough to read.
    Timer {
        id: dwell
        readonly property real own: root.page.motion.slide.transition ? root.page.motion.slide.transition.after : -1
        readonly property bool last: root.page.motion.step >= root.page.motion.count - 1
        interval: last ? (own >= 0 ? Math.max(200, own) : 4000) : (root.page.motion.step === 0 ? 900 : 1400)
        onTriggered: root.next(false)
    }

    Keys.onPressed: function(e) {
        if ([Qt.Key_Right, Qt.Key_Down, Qt.Key_PageDown, Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter].indexOf(e.key) >= 0) next(true);
        else if ([Qt.Key_Left, Qt.Key_Up, Qt.Key_PageUp, Qt.Key_Backspace].indexOf(e.key) >= 0) back();
        else if (e.key === Qt.Key_F || e.key === Qt.Key_F11) setFullscreen(!fullscreen);
        else if (e.key === Qt.Key_P) auto = !auto;
        else if (e.key === Qt.Key_Escape || e.key === Qt.Key_F5) stop();
        e.accepted = true;
    }
    // Loaf's own shortcuts would act on the files behind the show.
    Keys.onShortcutOverride: function(e) { e.accepted = true; }

    Rectangle { anchors.fill: parent; color: "black"; opacity: (0.86 + 0.14 * root.fill) * root.grow }
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: awake.running || controls.hovered ? Qt.ArrowCursor : Qt.BlankCursor
        onPositionChanged: awake.restart()
        onClicked: function(m) { if (m.button === Qt.RightButton) root.back(); else root.next(true); }
        onWheel: function(w) { w.accepted = true; }
    }
    Timer { id: awake; interval: 2200 }

    component Page: Item {
        id: pageItem
        readonly property bool isFront: root.page === pageItem
        property SlideMotion motion: SlideMotion {
            slideWidth: root.office.slide_width || 1280
            slideHeight: root.office.slide_height || 720
        }
        readonly property string kind: root.turn < 1 ? root.way.kind : "none"
        readonly property real t: root.turn
        readonly property real dx: root.way.dir === "r" ? -1 : (root.way.dir === "l" ? 1 : 0)
        readonly property real dy: root.way.dir === "d" ? -1 : (root.way.dir === "u" ? 1 : 0)
        readonly property real off: isFront ? (kind === "push" || kind === "cover" ? 1 - t : 0) : (kind === "push" || kind === "pull" ? -t : 0)
        readonly property bool wipes: isFront && kind === "wipe"
        // A pulled slide uncovers the new one; any other goes below it.
        z: isFront === (kind !== "pull") ? 1 : 0
        visible: isFront || t < 1
        width: wipes && dx !== 0 ? stage.width * t : stage.width
        height: wipes && dy !== 0 ? stage.height * t : stage.height
        x: wipes && dx > 0 ? stage.width - width : off * dx * stage.width
        y: wipes && dy > 0 ? stage.height - height : off * dy * stage.height
        clip: wipes
        opacity: isFront && (kind === "fade" || kind === "zoom") ? t : 1
        scale: isFront && kind === "zoom" ? 0.82 + 0.18 * t : 1
        OfficeSlide {
            x: pageItem.wipes ? -pageItem.x : 0
            y: pageItem.wipes ? -pageItem.y : 0
            width: stage.width
            height: stage.height
            slide: pageItem.motion.slide
            motion: pageItem.motion
            baseWidth: root.office.slide_width || 1280
        }
    }

    Item {
        id: stage
        x: root.small.x + (root.full.x - root.small.x) * root.grow
        y: root.small.y + (root.full.y - root.small.y) * root.grow
        width: root.small.width + (root.full.width - root.small.width) * root.grow
        height: root.small.height + (root.full.height - root.small.height) * root.grow
        clip: true
        Page { id: pageA }
        Page { id: pageB }
    }

    // Controls, out of the way until the mouse moves.
    Rectangle {
        id: controls
        readonly property bool hovered: controlsHover.hovered
        readonly property bool open: root.grow > 0.9 && (awake.running || hovered)
        anchors.horizontalCenter: stage.horizontalCenter
        // Below the slide when there is room, else over its bottom edge.
        y: Math.min(root.full.y + root.full.height + 14, root.floor - height - 14) + (open ? 0 : 24)
        opacity: open ? 1 : 0
        visible: opacity > 0
        width: buttons.implicitWidth + 16
        height: 52
        radius: 26
        color: theme.surfaceContainerHigh
        border.width: 1
        border.color: theme.outlineAlpha(theme.outlineVariant)
        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        Behavior on y { enabled: theme.animate && root.grow === 1; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
        HoverHandler { id: controlsHover }
        MouseArea { anchors.fill: parent }
        RowLayout {
            id: buttons
            anchors.centerIn: parent
            spacing: 2
            TopIconButton { iconName: "caret-left"; accessibleName: qsTr("Back"); enabled: root.index > 0 || root.page.motion.step > 0; onClicked: root.back() }
            TopIconButton { iconName: root.auto ? "pause" : "play"; accessibleName: root.auto ? qsTr("Go Through by Hand") : qsTr("Play by Itself"); onClicked: root.auto = !root.auto }
            TopIconButton { iconName: "caret-right"; accessibleName: qsTr("Next"); onClicked: root.next(true) }
            Text {
                Layout.leftMargin: 8
                Layout.rightMargin: 8
                text: (root.index + 1) + " / " + root.slides.length
                color: theme.textMain
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(13)
                font.weight: Font.DemiBold
            }
            TopIconButton {
                iconName: root.fullscreen ? "corners-in" : "corners-out"
                accessibleName: root.fullscreen ? qsTr("Leave Full Screen (F)") : qsTr("Full Screen (F)")
                onClicked: root.setFullscreen(!root.fullscreen)
            }
            TopIconButton { iconName: "x"; accessibleName: qsTr("Stop"); onClicked: root.stop() }
        }
    }
}
