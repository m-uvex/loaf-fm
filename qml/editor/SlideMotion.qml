import QtQuick

// Plays the animations of one slide. They are grouped into steps: step 0
// starts with the slide, every click starts the next one. `look` says how a
// shape is drawn at the current moment.
QtObject {
    id: root

    property var slide: ({ items: [] })
    property real slideWidth: 1280
    property real slideHeight: 720
    property int step: 0
    // Milliseconds into the step.
    property real clock: 0
    readonly property var steps: plan(slide.effects || [])
    readonly property int count: steps.length
    readonly property real length: (steps[step] || { length: 0 }).length

    // The first step may be empty; it is there so that every slide has one.
    function plan(effects) {
        var out = [{ effects: [], length: 0 }], base = 0;
        for (var i = 0; i < effects.length; ++i) {
            var e = effects[i], group = out[out.length - 1];
            if (e.start === "click") {
                group = { effects: [], length: 0 };
                out.push(group);
                base = 0;
            } else if (e.start === "after") {
                base = group.length;
            }
            var at = base + e.delay;
            group.effects.push(Object.assign({ at: at }, e));
            group.length = Math.max(group.length, at + e.dur * (e.back ? 2 : 1));
        }
        return out;
    }
    // How far along an effect is, or -1 before it starts.
    function progress(e, k) {
        if (k < step) return 1;
        if (k > step || clock < e.at) return -1;
        return Math.min(1, (clock - e.at) / (e.dur * (e.back ? 2 : 1)));
    }
    function moves(d) {
        var ids = d.ids || [];
        return (slide.effects || []).some(function(e) { return !e.lines && ids.indexOf(e.shape) >= 0; });
    }
    function builds(d) {
        var ids = d.ids || [];
        return (slide.effects || []).some(function(e) { return !!e.lines && ids.indexOf(e.shape) >= 0; });
    }

    function outCubic(t) { return 1 - Math.pow(1 - t, 3); }
    function outBack(t) { return 1 + 2.2 * Math.pow(t - 1, 3) + 1.2 * Math.pow(t - 1, 2); }
    function outBounce(t) {
        var n = 7.5625, d = 2.75;
        if (t < 1 / d) return n * t * t;
        if (t < 2 / d) return n * (t -= 1.5 / d) * t + 0.75;
        if (t < 2.5 / d) return n * (t -= 2.25 / d) * t + 0.9375;
        return n * (t -= 2.625 / d) * t + 0.984375;
    }

    // Adds an effect that is `p` along to the look `o` of a box.
    function apply(o, e, p, box) {
        if (e["class"] === "in" || e["class"] === "out") {
            var t = e["class"] === "in" ? p : 1 - p;
            o.o = 1; o.x = 0; o.y = 0; o.s = 1; o.r = 0; o.wipe = 1;
            if (t <= 0) { o.o = 0; return; }
            if (t >= 1) return;
            var q = outCubic(t), dirX = (e.from & 8 ? -1 : 0) + (e.from & 2 ? 1 : 0), dirY = (e.from & 1 ? -1 : 0) + (e.from & 4 ? 1 : 0);
            if (e.kind === "fly") {
                if (!dirX && !dirY) dirY = 1;
                o.x = (1 - q) * (dirX < 0 ? -(box.x + box.w) : (dirX > 0 ? slideWidth - box.x : 0));
                o.y = (1 - q) * (dirY < 0 ? -(box.y + box.h) : (dirY > 0 ? slideHeight - box.y : 0));
            } else if (e.kind === "float") {
                o.y = (1 - q) * dirY * slideHeight * 0.08;
                o.o = t;
            } else if (e.kind === "zoom") {
                o.s = Math.max(0.01, outBack(t));
                o.o = Math.min(1, t * 3);
            } else if (e.kind === "spin") {
                o.r = (1 - q) * -180;
                o.s = Math.max(0.01, q);
                o.o = Math.min(1, t * 2);
            } else if (e.kind === "bounce") {
                o.y = (outBounce(t) - 1) * (box.y + box.h);
            } else if (e.kind === "wipe") {
                o.wipe = q;
                o.from = e.from;
            } else if (e.kind === "fade") {
                o.o = t;
            }
            return;
        }
        // Coming back takes as long as going there.
        var there = e.back ? 1 - Math.abs(2 * p - 1) : p, ease = 0.5 - Math.cos(Math.PI * there) / 2;
        if (e["class"] === "move") {
            o.x += e.to[0] * slideWidth * ease;
            o.y += e.to[1] * slideHeight * ease;
        } else if (e.kind === "grow") {
            o.s *= 1 + (e.by - 1) * ease;
        } else if (e.kind === "spin") {
            o.r += e.by * ease;
        } else {
            o.s *= 1 + 0.08 * Math.sin(Math.PI * p);
        }
    }
    function look(d) {
        var o = { o: 1, x: 0, y: 0, s: 1, r: 0, wipe: 1, from: 8 }, ids = d.ids || [], met = false;
        for (var k = 0; k < steps.length; ++k) {
            for (var i = 0; i < steps[k].effects.length; ++i) {
                var e = steps[k].effects[i];
                if (e.lines || ids.indexOf(e.shape) < 0) continue;
                var p = progress(e, k);
                // Hidden until the effect that brings it in.
                if (!met && p < 0 && e["class"] === "in") o.o = 0;
                met = true;
                if (p >= 0) apply(o, e, p, { x: d.x, y: d.y, w: d.w, h: d.h });
            }
        }
        return o;
    }

    // ---- text that comes in paragraph by paragraph ----
    // Which paragraphs just stand there: "1" shown, "0" hidden or on the move.
    function standing(d) {
        var n = d.html.split("</p>").length - 1, ids = d.ids || [], out = [], met = {};
        for (var i = 0; i < n; ++i) out.push("1");
        steps.forEach(function(group, k) {
            group.effects.forEach(function(e) {
                if (!e.lines || ids.indexOf(e.shape) < 0) return;
                var p = progress(e, k);
                for (var i = e.lines[0]; i <= Math.min(n - 1, e.lines[1]); ++i) {
                    if (e["class"] === "in") { if (p >= 1) out[i] = "1"; else if (p >= 0 || !met[i]) out[i] = "0"; }
                    else if (e["class"] === "out" && p >= 0) out[i] = "0";
                    met[i] = true;
                }
            });
        });
        return out.join("");
    }
    // Effects of the running step that bring paragraphs of this text in or out.
    function building(d) {
        var ids = d.ids || [], now = steps[step];
        return now ? now.effects.filter(function(e) {
            return !!e.lines && ids.indexOf(e.shape) >= 0 && (e["class"] === "in" || e["class"] === "out");
        }) : [];
    }
    function lineLook(e, d) {
        var o = { o: 0, x: 0, y: 0, s: 1, r: 0, wipe: 1, from: 8 }, p = progress(e, step);
        // Once in, the paragraph is part of the standing text.
        if (p < 0 || p >= 1) return o;
        apply(o, e, p, { x: d.x, y: d.y, w: d.w, h: d.h });
        return o;
    }
    // The text with only some paragraphs visible. The others keep their room.
    function only(html, shown) {
        var i = -1;
        return html.split("</p>").map(function(part) {
            i++;
            if (shown(i)) return part;
            return part.replace(/([";])color:[^;"]*;?/g, "$1").replace(/background-color:[^;"]*;?/g, "")
                .replace(/<span style="/g, "<span style=\"color:transparent;");
        }).join("</p>");
    }
}
