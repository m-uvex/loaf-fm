import QtQuick
import app.loaf

// Rendered Markdown, shared by the editor's preview and Quick Look. Text can
// be selected across blocks and copied, never edited.
Item {
    id: root

    property string text: ""
    property string basePath: ""
    property real zoom: 1
    // The Flickable around this view, scrolled while a selection is dragged
    // past its edge.
    property Flickable flick: null

    signal linkActivated(string link)

    implicitHeight: column.implicitHeight

    function px(n) { return Math.max(1, Math.round(theme.fs(n) * zoom)); }
    function resolve(src) {
        if (src.indexOf("file://") === 0)
            return src;
        var name = src.split(/[?#]/)[0];
        try { name = decodeURIComponent(name); } catch (e) {}
        var dir = basePath.substring(0, basePath.lastIndexOf("/"));
        return "file://" + (name.charAt(0) === "/" ? name : dir + "/" + name).split("/").map(encodeURIComponent).join("/");
    }
    function languageFor(name) {
        var n = String(name || "").toLowerCase();
        return ({ rs: "rust", py: "python", js: "javascript", jsx: "javascript", ts: "javascript", tsx: "javascript",
                  typescript: "javascript", qml: "javascript", sh: "shell", bash: "shell", zsh: "shell", fish: "shell",
                  console: "shell", yml: "yaml", toml: "yaml", ini: "yaml", html: "markup", xml: "markup", svg: "markup",
                  "c++": "cpp", h: "cpp", md: "markdown", patch: "diff", txt: "text", "": "text" })[n] || n;
    }

    readonly property string options: JSON.stringify({
        muted: String(theme.textMuted), accent: String(theme.accentText), code_bg: String(theme.secondaryContainer),
        code_fg: String(theme.secondaryContainerFg), mark_bg: String(theme.primaryContainer), mono: theme.monoFont
    })
    onOptionsChanged: refresh()
    onTextChanged: refresh()

    ListModel { id: rows }

    // Only the blocks that changed are rebuilt, so typing in the editor
    // doesn't flash the page or lose the scroll position.
    function refresh() {
        var fresh = [], order = 0, hero = false;
        JSON.parse(core.markdown_blocks(text, options)).forEach(function(b) {
            var last = fresh[fresh.length - 1];
            if (b.t === "image") {
                if (last && last.t === "images")
                    last.items.push(b);
                else
                    fresh.push({ t: "images", items: [b] });
                return;
            }
            if (b.t === "heading") {
                b.order = order++;
                if (b.level === 1 && !hero)
                    hero = b.hero = true;
            }
            fresh.push(b);
        });
        fresh = fresh.map(function(b) { return JSON.stringify(b); });
        var head = 0;
        while (head < rows.count && head < fresh.length && rows.get(head).json === fresh[head])
            ++head;
        var tail = 0;
        while (tail < rows.count - head && tail < fresh.length - head
               && rows.get(rows.count - 1 - tail).json === fresh[fresh.length - 1 - tail])
            ++tail;
        var before = rows.count - head - tail, after = fresh.length - head - tail;
        for (var i = 0; i < Math.min(before, after); ++i)
            rows.setProperty(head + i, "json", fresh[head + i]);
        if (before > after)
            rows.remove(head + after, before - after);
        for (var j = before; j < after; ++j)
            rows.insert(head + j, { json: fresh[head + j] });
    }

    property var texts: []
    function addText(t) { texts.push(t); }
    function removeText(t) { texts = texts.filter(function(x) { return x !== t; }); }

    // The text at a point, or the nearest one above it.
    function hit(x, y, list) {
        var best = null, bestY = -1;
        for (var i = 0; i < list.length; ++i) {
            var t = list[i], p = t.mapFromItem(root, x, y);
            if (p.x >= 0 && p.y >= 0 && p.x < t.width && p.y < t.height)
                return { item: t, index: i, inside: true, x: p.x, y: p.y, pos: t.positionAt(p.x, p.y) };
            var top = t.mapToItem(root, 0, 0).y;
            if (top <= y && top >= bestY) {
                bestY = top;
                best = { item: t, index: i, inside: false, pos: t.positionAt(p.x, Math.min(p.y, t.height - 1)) };
            }
        }
        return best || (list.length > 0 ? { item: list[0], index: 0, inside: false, pos: 0 } : null);
    }
    function clearSelection() { texts.forEach(function(t) { t.deselect(); }); }
    readonly property bool hasSelection: selectionRev >= 0 && texts.some(function(t) { return t.selectionStart !== t.selectionEnd; })
    property int selectionRev: 0

    function ordered() {
        return texts.map(function(t) { return { t: t, p: t.mapToItem(root, 0, 0) }; })
            .sort(function(a, b) { return Math.abs(a.p.y - b.p.y) > 2 ? a.p.y - b.p.y : a.p.x - b.p.x; })
            .map(function(e) { return e.t; });
    }
    function selectAll() { texts.forEach(function(t) { t.selectAll(); }); selectionRev++; }
    function selectedText() {
        return ordered().filter(function(t) { return t.selectionStart !== t.selectionEnd; })
            .map(function(t) {
                return t.getText(t.selectionStart, t.selectionEnd)
                    .replace(/[\u2028\u2029]/g, "\n").replace(/\u00a0/g, " ").replace(/\u2009/g, "");
            }).join("\n");
    }
    function copy() { if (hasSelection) nativeBridge.setClipboardText(selectedText()); }

    // Claimed before the window's own Copy and Select All shortcuts see them.
    Keys.onShortcutOverride: function(e) { e.accepted = (e.matches(StandardKey.Copy) && root.hasSelection) || e.matches(StandardKey.SelectAll); }
    Keys.onPressed: function(e) {
        if (e.matches(StandardKey.Copy) && root.hasSelection) {
            root.copy();
            e.accepted = true;
        } else if (e.matches(StandardKey.SelectAll)) {
            root.selectAll();
            e.accepted = true;
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        property var list: []
        property var from: null
        property string link: ""
        property bool moved: false
        cursorShape: link.length > 0 ? Qt.PointingHandCursor : Qt.IBeamCursor

        function linkAt(x, y) {
            var h = root.hit(x, y, root.texts);
            return h && h.inside && h.item.textFormat === TextEdit.RichText ? h.item.linkAt(h.x, h.y) : "";
        }
        function extend(x, y) {
            var to = root.hit(x, y, list);
            if (!from || !to)
                return;
            var forward = to.index > from.index || (to.index === from.index && to.pos >= from.pos);
            var a = forward ? from : to, b = forward ? to : from;
            for (var i = 0; i < list.length; ++i) {
                var t = list[i];
                if (i < a.index || i > b.index)
                    t.deselect();
                else
                    t.select(i === a.index ? a.pos : 0, i === b.index ? b.pos : t.length);
            }
            root.selectionRev++;
        }
        onPressed: function(m) {
            root.forceActiveFocus();
            list = root.ordered();
            root.clearSelection();
            root.selectionRev++;
            from = root.hit(m.x, m.y, list);
            moved = false;
        }
        onPositionChanged: function(m) {
            if (!pressed) {
                link = linkAt(m.x, m.y);
                return;
            }
            moved = true;
            extend(m.x, m.y);
        }
        onDoubleClicked: function(m) {
            var h = root.hit(m.x, m.y, root.ordered());
            if (h && h.inside) {
                h.item.cursorPosition = h.pos;
                h.item.selectWord();
                moved = true;
                root.selectionRev++;
            }
        }
        onReleased: function(m) {
            var l = root.hasSelection ? "" : linkAt(m.x, m.y);
            if (l.length > 0)
                root.linkActivated(l);
        }
        Timer {
            interval: 16
            repeat: true
            running: mouse.pressed && mouse.moved && root.flick !== null
            onTriggered: {
                var f = root.flick, y = mouse.mapToItem(f, 0, mouse.mouseY).y;
                var step = y < 0 ? Math.max(-24, y / 3) : (y > f.height ? Math.min(24, (y - f.height) / 3) : 0);
                if (step === 0)
                    return;
                f.contentY = Math.max(0, Math.min(Math.max(0, f.contentHeight - f.height), f.contentY + step));
                mouse.extend(mouse.mouseX, mouse.mouseY);
            }
        }
    }

    Column {
        id: column
        width: root.width
        spacing: root.px(12)
        Repeater {
            model: rows
            MarkdownBlock {
                required property string json
                width: column.width
                block: JSON.parse(json)
                view: root
            }
        }
    }
}
