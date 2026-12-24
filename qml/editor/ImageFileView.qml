import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Image tab: fit, zoom and pan. Edit crops, turns, flips and draws on the
// image. Edits are kept as steps and only written on save.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: history.dirty
    readonly property string path: file.path || ""
    property real zoom: 0 // 0 = fit
    property bool editing: false
    property var cropDraft: null // [x, y, w, h] while cropping
    readonly property bool cropping: cropDraft !== null
    // Shown first when the original can't be written (SVG, GIF, ...).
    readonly property bool copyOnly: !file.writable_format || !!file.read_only

    readonly property var edit: history.value
    readonly property var full: [0, 0, 1, 1]
    readonly property int turn: edit.rot || 0

    EditHistory { id: history }

    function load(f) {
        file = f;
        cropDraft = null;
        history.reset({ items: [], crop: full, rot: 0, fh: false, fv: false });
        img.source = "";
        img.source = "file://" + f.path.split("/").map(encodeURIComponent).join("/");
    }
    function focusEditor() { flick.forceActiveFocus(); }
    function reload() { load(JSON.parse(core.editor_open(path))); }

    // ---- saving ----
    function write(dest) {
        var error = nativeBridge.saveImage(path, dest, history.state);
        if (error.length > 0)
            window.toast("error", qsTr("Couldn't save: %1").arg(error));
        return error.length === 0;
    }
    function save() {
        layer.finishText();
        if (cropping) applyCrop();
        if (!dirty) return true;
        if (copyOnly) return saveCopy();
        if (core.editor_mtime(path) !== file.mtime_ns) {
            window.toast("error", qsTr("Another app changed this file. Save a copy instead."));
            return false;
        }
        if (!write(path)) return false;
        reload();
        return true;
    }
    function saveCopy() {
        layer.finishText();
        if (cropping) applyCrop();
        var ext = file.writable_format ? path.split(".").pop() : "png";
        var dest = core.edited_name(path, ext);
        if (!write(dest)) return false;
        history.markSaved();
        window.toast("success", qsTr("Saved %1").arg(dest.split("/").pop()));
        return true;
    }

    // ---- edits ----
    function change(key, value) {
        var v = history.edit();
        v[key] = value;
        history.push(v);
    }
    // Turning a mirrored image goes the other way underneath.
    function turnImage() {
        var v = history.edit();
        v.rot = (v.rot + (v.fh !== v.fv ? 3 : 1)) % 4;
        history.push(v);
    }
    function applyCrop() {
        var c = cropDraft;
        cropDraft = null;
        change("crop", c.map(function(v) { return Math.round(v * 100000) / 100000; }));
    }
    // The crop as seen after turning and flipping.
    function seen(c) {
        for (var i = 0; i < turn; ++i) c = [1 - c[1] - c[3], c[0], c[3], c[2]];
        return [edit.fh ? 1 - c[0] - c[2] : c[0], edit.fv ? 1 - c[1] - c[3] : c[1], c[2], c[3]];
    }
    readonly property var view: seen(cropping ? full : (edit.crop || full))

    // ---- zoom ----
    readonly property real fullW: turn % 2 ? img.implicitHeight : img.implicitWidth
    readonly property real fullH: turn % 2 ? img.implicitWidth : img.implicitHeight
    readonly property real fitScale: fullW > 0
        ? Math.min(1, (flick.width - (editing ? 24 : 0)) / (fullW * view[2]), (flick.height - (editing ? 96 : 0)) / (fullH * view[3])) : 1
    readonly property real shownScale: zoom === 0 ? fitScale : zoom
    function zoomTo(z, mx, my) {
        if (mx === undefined) { mx = flick.width / 2; my = flick.height / 2; }
        var fx = (flick.contentX + mx - stage.x) / Math.max(1, stage.width);
        var fy = (flick.contentY + my - stage.y) / Math.max(1, stage.height);
        zoom = Math.max(0.02, Math.min(16, z));
        flick.contentX = Math.max(0, Math.min(flick.contentWidth - flick.width, stage.x + fx * stage.width - mx));
        flick.contentY = Math.max(0, Math.min(flick.contentHeight - flick.height, stage.y + fy * stage.height - my));
    }

    Shortcut { enabled: root.active; sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: root.zoomTo(root.shownScale * 1.25) }
    Shortcut { enabled: root.active; sequence: StandardKey.ZoomOut; onActivated: root.zoomTo(root.shownScale / 1.25) }
    Shortcut { enabled: root.active; sequence: "Ctrl+0"; onActivated: root.zoom = 0 }
    Shortcut { enabled: root.active && root.dirty; sequence: StandardKey.Save; onActivated: root.save() }
    Shortcut { enabled: root.active && history.canUndo; sequence: StandardKey.Undo; onActivated: history.undo() }
    Shortcut { enabled: root.active && history.canRedo; sequences: [StandardKey.Redo, "Ctrl+Shift+Z"]; onActivated: history.redo() }
    Shortcut { enabled: root.active && layer.selected >= 0; sequences: [StandardKey.Delete, "Backspace"]; onActivated: layer.deleteSelected() }
    Shortcut { enabled: root.active && root.cropping; sequences: ["Return", "Enter"]; onActivated: root.applyCrop() }
    Shortcut { enabled: root.active && root.cropping; sequence: "Escape"; onActivated: root.cropDraft = null }
    Connections {
        target: nativeBridge
        enabled: root.active
        function onCtrlScroll(delta) {
            if (hover.hovered)
                root.zoomTo(root.shownScale * (delta > 0 ? 1.15 : 1 / 1.15), hover.point.position.x, hover.point.position.y);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12
        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "image"
            title: root.file.name || ""
            dirty: root.dirty
            subtitle: root.fullW > 0 ? Math.round(root.fullW * root.view[2]) + " × " + Math.round(root.fullH * root.view[3]) : ""
            ToolGroup {
                visible: root.editing || root.dirty
                TopIconButton { iconName: "arrow-counter-clockwise"; accessibleName: qsTr("Undo"); enabled: history.canUndo; onClicked: history.undo() }
                TopIconButton { iconName: "arrow-clockwise"; accessibleName: qsTr("Redo"); enabled: history.canRedo; onClicked: history.redo() }
            }
            LoafSegmented {
                segmentWidth: 72
                allowNone: true
                options: [
                    { value: "fit", label: qsTr("Fit"), shortLabel: qsTr("Fit") },
                    { value: "actual", label: "100%", shortLabel: "100%" }
                ]
                value: root.zoom === 0 ? "fit" : (root.zoom === 1 ? "actual" : "")
                onSelected: function(v) { if (v === "fit") root.zoom = 0; else root.zoomTo(1); }
            }
            ZoomGroup {
                zoom: root.shownScale
                onZoomOut: root.zoomTo(root.shownScale / 1.25)
                onZoomIn: root.zoomTo(root.shownScale * 1.25)
                onReset: root.zoom = 0
            }
            TopIconButton { iconName: "arrow-square-out"; accessibleName: qsTr("Open in Another App"); onClicked: core.open_outside(root.path) }
            LoafButton { visible: root.dirty && !root.copyOnly; text: qsTr("Save a Copy"); variant: "text"; onClicked: root.saveCopy() }
            LoafButton {
                visible: root.editing || root.dirty
                text: root.copyOnly ? qsTr("Save a Copy") : qsTr("Save")
                icon: "floppy-disk"
                variant: "filled"
                enabled: root.dirty
                onClicked: root.save()
            }
            LoafButton {
                visible: img.status === Image.Ready
                text: root.editing ? qsTr("Done") : qsTr("Edit")
                icon: root.editing ? "check" : "pencil-simple"
                variant: "tonal"
                onClicked: {
                    layer.finishText();
                    if (root.cropping) root.applyCrop();
                    root.editing = !root.editing;
                }
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainer
            clip: true
            Flickable {
                id: flick
                anchors.fill: parent
                contentWidth: Math.max(width, stage.width)
                contentHeight: Math.max(height, stage.height)
                boundsBehavior: Flickable.StopAtBounds
                interactive: !root.cropping && (!root.editing || bar.tool === "select")
                ScrollBar.vertical: ScrollBar {}
                ScrollBar.horizontal: ScrollBar {}

                // The visible (cropped) part; the whole image sits inside it.
                Item {
                    id: stage
                    width: root.fullW * root.shownScale * root.view[2]
                    height: root.fullH * root.shownScale * root.view[3]
                    x: Math.max(0, (flick.width - width) / 2)
                    y: Math.max(0, (flick.height - height - (root.editing && root.zoom === 0 ? 72 : 0)) / 2)
                    clip: !root.cropping
                    Item {
                        id: mirror
                        width: root.fullW * root.shownScale
                        height: root.fullH * root.shownScale
                        x: -root.view[0] * width
                        y: -root.view[1] * height
                        transform: Scale {
                            origin.x: mirror.width / 2
                            origin.y: mirror.height / 2
                            xScale: root.edit.fh ? -1 : 1
                            yScale: root.edit.fv ? -1 : 1
                        }
                        Item {
                            id: sheet
                            anchors.centerIn: parent
                            width: img.implicitWidth * root.shownScale
                            height: img.implicitHeight * root.shownScale
                            rotation: root.turn * 90
                            Image {
                                id: img
                                anchors.fill: parent
                                asynchronous: true
                                autoTransform: true
                                cache: false
                                smooth: root.shownScale < 4
                                mipmap: true
                            }
                            AnnotationLayer {
                                id: layer
                                anchors.fill: parent
                                items: root.edit.items || []
                                tool: root.editing && !root.cropping ? bar.tool : ""
                                inkColor: bar.inkColor
                                strokeWidth: bar.strokeWidth
                                fontSize: bar.fontSize
                                turn: root.turn
                                mirrorX: !!root.edit.fh
                                mirrorY: !!root.edit.fv
                                onEdited: function(items) { root.change("items", items); }
                            }
                            Item {
                                id: cropBox
                                anchors.fill: parent
                                visible: root.cropping
                                readonly property var c: root.cropDraft || root.full
                                readonly property real cx: c[0] * width
                                readonly property real cy: c[1] * height
                                readonly property real cw: c[2] * width
                                readonly property real ch: c[3] * height

                                component Shade: Rectangle { color: "black"; opacity: 0.55 }
                                Shade { width: parent.width; height: cropBox.cy }
                                Shade { y: cropBox.cy + cropBox.ch; width: parent.width; height: parent.height - y }
                                Shade { y: cropBox.cy; width: cropBox.cx; height: cropBox.ch }
                                Shade { x: cropBox.cx + cropBox.cw; y: cropBox.cy; width: parent.width - x; height: cropBox.ch }

                                Rectangle {
                                    x: cropBox.cx
                                    y: cropBox.cy
                                    width: cropBox.cw
                                    height: cropBox.ch
                                    color: "transparent"
                                    border.width: 2
                                    border.color: theme.primary
                                    // Rule of thirds
                                    Repeater {
                                        model: 4
                                        delegate: Rectangle {
                                            required property int index
                                            readonly property bool vertical: index < 2
                                            x: vertical ? parent.width * (index + 1) / 3 : 0
                                            y: vertical ? 0 : parent.height * (index - 1) / 3
                                            width: vertical ? 1 : parent.width
                                            height: vertical ? parent.height : 1
                                            color: "white"
                                            opacity: 0.35
                                        }
                                    }
                                }
                                // Brackets on the corners, bars on the edges.
                                // cropArea does the dragging.
                                Repeater {
                                    model: [
                                        { h: 0, v: 0 }, { h: 1, v: 0 }, { h: 0, v: 1 }, { h: 1, v: 1 },
                                        { h: 0, v: -1 }, { h: 1, v: -1 }, { h: -1, v: 0 }, { h: -1, v: 1 }
                                    ]
                                    delegate: Item {
                                        id: grip
                                        required property var modelData
                                        readonly property bool held: cropArea.side.h === modelData.h && cropArea.side.v === modelData.v
                                        readonly property real thick: held ? 8 : 6
                                        x: cropBox.cx + cropBox.cw * (modelData.h < 0 ? 0.5 : modelData.h)
                                        y: cropBox.cy + cropBox.ch * (modelData.v < 0 ? 0.5 : modelData.v)
                                        component Bar: Rectangle { radius: height < width ? height / 2 : width / 2; color: "white"; border.width: 1; border.color: "#80000000" }
                                        Bar {
                                            visible: grip.modelData.v >= 0
                                            width: 30
                                            height: grip.thick
                                            x: grip.modelData.h < 0 ? -15 : (grip.modelData.h === 0 ? -3 : -27)
                                            y: -height / 2
                                        }
                                        Bar {
                                            visible: grip.modelData.h >= 0
                                            width: grip.thick
                                            height: 30
                                            x: -width / 2
                                            y: grip.modelData.v < 0 ? -15 : (grip.modelData.v === 0 ? -3 : -27)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            // Covers the whole view, so a corner can be caught from outside the
            // image too: whichever edges are near the pointer move.
            MouseArea {
                id: cropArea
                anchors.fill: parent
                visible: root.cropping
                hoverEnabled: true
                preventStealing: true
                property var side: ({ h: -1, v: -1 })
                property bool inside: false
                property var start: null
                property point from
                cursorShape: side.h >= 0 && side.v >= 0 ? (((side.h === side.v) !== (root.turn % 2 === 1)) !== (!!root.edit.fh !== !!root.edit.fv) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                    : side.h >= 0 || side.v >= 0 ? ((side.h >= 0) === (root.turn % 2 === 0) ? Qt.SizeHorCursor : Qt.SizeVerCursor)
                    : inside ? Qt.SizeAllCursor : Qt.ArrowCursor
                function look(m) {
                    var p = mapToItem(cropBox, m.x, m.y);
                    var l = p.x - cropBox.cx, r = l - cropBox.cw, t = p.y - cropBox.cy, b = t - cropBox.ch;
                    // Small crops keep some room in the middle for moving.
                    var rx = Math.max(12, Math.min(32, cropBox.cw / 3)), ry = Math.max(12, Math.min(32, cropBox.ch / 3));
                    var near = l > -32 && r < 32 && t > -32 && b < 32;
                    var h = !near ? -1 : (Math.abs(l) < Math.abs(r) ? (l < rx ? 0 : -1) : (r > -rx ? 1 : -1));
                    var v = !near ? -1 : (Math.abs(t) < Math.abs(b) ? (t < ry ? 0 : -1) : (b > -ry ? 1 : -1));
                    side = { h: h, v: v };
                    inside = near;
                    return p;
                }
                onPressed: function(m) { from = look(m); start = inside ? root.cropDraft.slice() : null; }
                onReleased: start = null
                onCanceled: start = null
                onPositionChanged: function(m) {
                    if (!pressed) { look(m); return; }
                    if (!start) return;
                    var p = mapToItem(cropBox, m.x, m.y);
                    var dx = (p.x - from.x) / cropBox.width, dy = (p.y - from.y) / cropBox.height;
                    var c = start.slice(), min = 0.02;
                    function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }
                    if (side.h < 0 && side.v < 0) {
                        c[0] = clamp(start[0] + dx, 0, 1 - start[2]);
                        c[1] = clamp(start[1] + dy, 0, 1 - start[3]);
                    }
                    var right = start[0] + start[2], bottom = start[1] + start[3];
                    if (side.h === 0) { c[0] = clamp(start[0] + dx, 0, right - min); c[2] = right - c[0]; }
                    if (side.h === 1) c[2] = clamp(right + dx, start[0] + min, 1) - start[0];
                    if (side.v === 0) { c[1] = clamp(start[1] + dy, 0, bottom - min); c[3] = bottom - c[1]; }
                    if (side.v === 1) c[3] = clamp(bottom + dy, start[1] + min, 1) - start[1];
                    root.cropDraft = c;
                }
            }
            HoverHandler { id: hover }
            PinchHandler {
                target: null
                property real from: 1
                onActiveChanged: if (active) from = root.shownScale
                onActiveScaleChanged: if (active) root.zoomTo(from * activeScale, centroid.position.x, centroid.position.y)
            }
            Text {
                anchors.centerIn: parent
                visible: img.status === Image.Error
                text: qsTr("Could not render this image")
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
            }

            AnnotationBar {
                id: bar
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: root.editing && !root.cropping ? 16 : -80
                visible: anchors.bottomMargin > -80
                Behavior on anchors.bottomMargin { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                TopIconButton { iconName: "crop"; accessibleName: qsTr("Crop"); onClicked: { layer.finishText(); root.zoom = 0; root.cropDraft = root.edit.crop; } }
                TopIconButton { iconName: "arrows-clockwise"; accessibleName: qsTr("Rotate"); onClicked: { layer.finishText(); root.turnImage(); } }
                TopIconButton { iconName: "flip-horizontal"; accessibleName: qsTr("Flip Horizontally"); onClicked: { layer.finishText(); root.change("fh", !root.edit.fh); } }
                TopIconButton { iconName: "flip-vertical"; accessibleName: qsTr("Flip Vertically"); onClicked: { layer.finishText(); root.change("fv", !root.edit.fv); } }
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 20
                spacing: 8
                visible: root.cropping
                LoafButton { text: qsTr("Cancel"); variant: "tonal"; onClicked: root.cropDraft = null }
                LoafButton { text: qsTr("Crop"); icon: "crop"; variant: "filled"; onClicked: root.applyCrop() }
            }
        }
    }
}
