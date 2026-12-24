import QtQuick
import app.loaf

// What a PDF page already has (lines of text, pictures, other apps' markup):
// outlines what is under the pointer, and moves, retypes or deletes it.
// The page itself is redrawn by the backend, so this only shows a stand-in
// until the new picture arrives.
Item {
    id: root

    property var elements: []
    property var edits: ({})      // element number -> { dx, dy, text, gone }
    property Item picture: null    // the page as drawn, for the stand-in
    property bool active: false
    property bool current: true
    property int selected: -1
    property int hovered: -1
    property bool waiting: false   // moved, but the page isn't redrawn yet
    readonly property bool typing: box.visible
    signal changed(int number, var edit)
    signal touched()

    onActiveChanged: if (!active) { finishText(); selected = hovered = -1; }
    onCurrentChanged: if (!current) { finishText(); selected = -1; }
    onElementsChanged: selected = hovered = -1

    function editOf(i) { return edits[elements[i].i] || {}; }
    function textOf(i) { var t = editOf(i).text; return t === undefined || t === null ? elements[i].text : t; }
    function boxOf(i) {
        var el = elements[i], e = editOf(i);
        var grow = el.text.length > 0 ? textOf(i).length / el.text.length : 1;
        return Qt.rect((el.x + (e.dx || 0)) * width, (el.y + (e.dy || 0)) * height, el.w * grow * width, el.h * height);
    }
    // A scan or a background is one picture as big as the page. Grabbing it by
    // accident would be worse than not being able to.
    function usable(i) {
        var el = elements[i];
        return !editOf(i).gone && !(el.kind !== "text" && el.w > 0.85 && el.h > 0.85);
    }
    // The smallest thing under the point: text sits on pictures.
    function hit(x, y) {
        var best = -1, area = 1e18;
        for (var i = 0; i < elements.length; ++i) {
            if (!usable(i)) continue;
            var b = boxOf(i);
            if (x < b.x - 3 || y < b.y - 3 || x > b.x + b.width + 3 || y > b.y + b.height + 3) continue;
            if (b.width * b.height < area) { area = b.width * b.height; best = i; }
        }
        return best;
    }
    function hover(x, y) { hovered = active && x >= 0 ? hit(x, y) : -1; }
    function put(i, change) {
        var e = Object.assign({ i: elements[i].i, dx: 0, dy: 0 }, editOf(i), change);
        changed(elements[i].i, e);
    }
    function deleteSelected() {
        if (selected < 0) return;
        var i = selected;
        selected = hovered = -1;
        put(i, { gone: true });
    }
    function startText(i) {
        if (elements[i].kind !== "text" || !elements[i].upright) return;
        selected = i;
        input.text = textOf(i);
        box.at = boxOf(i);
        box.visible = true;
        input.forceActiveFocus();
        input.selectAll();
    }
    // A hidden field keeps the focus, and with it the Delete key.
    function closeBox() {
        box.visible = false;
        if (input.activeFocus) root.forceActiveFocus();
    }
    function finishText() {
        if (!box.visible) return;
        closeBox();
        var text = input.text;
        if (selected < 0 || text === textOf(selected)) return;
        if (text.trim().length > 0) put(selected, { text: text });
        else deleteSelected();
    }

    component Outline: Rectangle {
        property int number: -1
        readonly property rect at: number >= 0 && number < root.elements.length ? root.boxOf(number) : Qt.rect(0, 0, 0, 0)
        visible: number >= 0
        x: at.x - 4
        y: at.y - 4
        width: at.width + 8
        height: at.height + 8
        radius: 6
        color: "transparent"
        border.color: theme.primary
    }
    Outline { number: root.hovered !== root.selected && !area.pressed ? root.hovered : -1; border.width: 1 }
    Outline {
        id: chosen
        number: box.visible ? -1 : root.selected
        border.width: 2
        transform: Translate { x: area.moveX; y: area.moveY }
    }

    // The piece of page being moved.
    ShaderEffectSource {
        id: ghost
        property rect from: Qt.rect(0, 0, 0, 0)
        visible: (area.moving || root.waiting) && from.width > 0
        x: from.x + area.moveX
        y: from.y + area.moveY
        width: from.width
        height: from.height
        sourceItem: visible ? root.picture : null
        sourceRect: from
        opacity: 0.85
    }

    MouseArea {
        id: area
        anchors.fill: parent
        enabled: root.active
        preventStealing: root.selected >= 0
        property real startX: 0
        property real startY: 0
        property real moveX: 0
        property real moveY: 0
        property bool moving: false

        onPressed: function(m) {
            root.finishText();
            var i = root.hit(m.x, m.y);
            root.selected = i;
            m.accepted = i >= 0;
            if (i < 0) return;
            root.touched();
            root.waiting = false;
            startX = m.x;
            startY = m.y;
            moveX = moveY = 0;
            ghost.from = root.boxOf(i);
        }
        onPositionChanged: function(m) {
            if (!pressed || root.selected < 0) return;
            if (!moving && Math.hypot(m.x - startX, m.y - startY) < 4) return;
            moving = true;
            moveX = m.x - startX;
            moveY = m.y - startY;
        }
        onReleased: {
            if (!moving) return;
            moving = false;
            var e = root.editOf(root.selected), dx = moveX / width, dy = moveY / height;
            ghost.from = Qt.rect(ghost.from.x, ghost.from.y, ghost.from.width, ghost.from.height);
            moveX = moveY = 0;
            root.put(root.selected, { dx: (e.dx || 0) + dx, dy: (e.dy || 0) + dy });
        }
        onCanceled: { moving = false; moveX = moveY = 0; }
        onDoubleClicked: function(m) {
            var i = root.hit(m.x, m.y);
            if (i >= 0) root.startText(i);
        }
    }

    Rectangle {
        id: box
        property rect at: Qt.rect(0, 0, 0, 0)
        visible: false
        x: at.x - 6
        y: at.y + at.height / 2 - height / 2
        width: Math.max(at.width, input.implicitWidth) + 20
        height: input.implicitHeight + 8
        radius: 8
        color: theme.surfaceContainerHigh
        border.width: 2
        border.color: theme.primary
        TextInput {
            id: input
            x: 6
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - 12
            color: theme.textMain
            selectionColor: theme.primary
            selectedTextColor: theme.primaryFg
            font.family: "sans-serif"
            font.pixelSize: root.selected >= 0 && root.selected < root.elements.length ? Math.max(10, root.elements[root.selected].fs * root.width) : 14
            selectByMouse: true
            onAccepted: root.finishText()
            onActiveFocusChanged: if (!activeFocus) root.finishText()
            Keys.onEscapePressed: root.closeBox()
        }
    }
}
