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

    // ---- motion ----
    // Every change is made at once; the picture then moves from how it looked
    // before to how it looks now.
    readonly property int seenTurn: edit.fh !== edit.fv ? (4 - turn) % 4 : turn
    function rectOf(c) {
        var v = cropping ? seen(c) : full;
        return { x: stage.x - flick.contentX + v[0] * stage.width, y: stage.y - flick.contentY + v[1] * stage.height,
                 w: v[2] * stage.width, h: v[3] * stage.height };
    }
    function animated(fn, crop) {
        if (!theme.animate || img.status !== Image.Ready) { fn(); return; }
        moving.stop();
        var was = rectOf(crop || edit.crop || full), turned = seenTurn, h = !!edit.fh, v = !!edit.fv;
        fn();
        var now = rectOf(edit.crop || full), by = (seenTurn - turned + 5) % 4 - 1;
        if (now.w <= 0 || now.h <= 0) return;
        motion.size = by % 2 ? was.w / now.h : was.w / now.w;
        motion.spin = -90 * by;
        motion.flipX = h !== !!edit.fh ? -1 : 1;
        motion.flipY = v !== !!edit.fv ? -1 : 1;
        // From the middle of the stage, which everything turns and grows around.
        var midX = stage.x - flick.contentX + stage.width / 2, midY = stage.y - flick.contentY + stage.height / 2;
        motion.dx = was.x + was.w / 2 - midX - (now.x + now.w / 2 - midX) * motion.size;
        motion.dy = was.y + was.h / 2 - midY - (now.y + now.h / 2 - midY) * motion.size;
        moving.restart();
    }
    QtObject {
        id: motion
        property real left: 0 // 1 = as before, 0 = done
        property real size: 1
        property real spin: 0
        property real flipX: 1
        property real flipY: 1
        property real dx: 0
        property real dy: 0
        function at(from, to) { return to + (from - to) * left; }
    }
    NumberAnimation { id: moving; target: motion; property: "left"; from: 1; to: 0; duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize }
    function undo() { layer.finishText(); animated(history.undo); }
    function redo() { layer.finishText(); animated(history.redo); }
    function beginCrop() {
        layer.finishText();
        animated(function() { zoom = 0; cropDraft = (edit.crop || full).slice(); });
    }
    function cancelCrop() { animated(function() { cropDraft = null; }); }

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
        animated(function() { history.push(v); });
    }
    function applyCrop() {
        var c = cropDraft;
        animated(function() {
            cropDraft = null;
            change("crop", c.map(function(v) { return Math.round(v * 100000) / 100000; }));
        }, c);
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
    Shortcut { enabled: root.active && history.canUndo; sequence: StandardKey.Undo; onActivated: root.undo() }
    Shortcut { enabled: root.active && history.canRedo; sequences: ["Ctrl+Shift+Z", "Ctrl+Y"]; onActivated: root.redo() }
    Shortcut { enabled: root.active && layer.selected >= 0; sequences: [StandardKey.Delete, "Backspace"]; onActivated: layer.deleteSelected() }
    Shortcut { enabled: root.active && root.cropping; sequences: ["Return", "Enter"]; onActivated: root.applyCrop() }
    Shortcut { enabled: root.active && root.cropping; sequence: "Escape"; onActivated: root.cancelCrop() }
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
                TopIconButton { iconName: "arrow-counter-clockwise"; accessibleName: qsTr("Undo"); enabled: history.canUndo; onClicked: root.undo() }
                TopIconButton { iconName: "arrow-clockwise"; accessibleName: qsTr("Redo"); enabled: history.canRedo; onClicked: root.redo() }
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
            ToolGroup { TopIconButton { iconName: "arrow-square-out"; accessibleName: qsTr("Open in Another App"); onClicked: core.open_outside(root.path) } }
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
                    transform: [
                        Scale {
                            origin.x: stage.width / 2
                            origin.y: stage.height / 2
                            xScale: motion.at(motion.size, 1) * motion.at(motion.flipX, 1)
                            yScale: motion.at(motion.size, 1) * motion.at(motion.flipY, 1)
                        },
                        Rotation { origin.x: stage.width / 2; origin.y: stage.height / 2; angle: motion.at(motion.spin, 0) },
                        Translate { x: motion.at(motion.dx, 0); y: motion.at(motion.dy, 0) }
                    ]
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
                            CropFrame {
                                id: cropBox
                                anchors.fill: parent
                                opacity: root.cropping ? 1 : 0
                                visible: opacity > 0
                                crop: root.cropDraft
                                Behavior on opacity { enabled: theme.animate && root.cropping; NumberAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                            }
                        }
                    }
                }
            }
            CropPointer {
                anchors.fill: parent
                visible: root.cropping
                box: cropBox
                turn: root.turn
                mirrored: !!root.edit.fh !== !!root.edit.fv
                onMoved: function(crop) { root.cropDraft = crop; }
            }
            HoverHandler { id: hover }
            PinchHandler {
                target: null
                enabled: root.active && theme.gesturePinch === "zoom"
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
                shown: root.editing && !root.cropping
                TopIconButton { iconName: "crop"; accessibleName: qsTr("Crop"); onClicked: root.beginCrop() }
                TopIconButton { iconName: "arrows-clockwise"; accessibleName: qsTr("Rotate"); onClicked: { layer.finishText(); root.turnImage(); } }
                TopIconButton { iconName: "flip-horizontal"; accessibleName: qsTr("Flip Horizontally"); onClicked: { layer.finishText(); root.animated(function() { root.change("fh", !root.edit.fh); }); } }
                TopIconButton { iconName: "flip-vertical"; accessibleName: qsTr("Flip Vertically"); onClicked: { layer.finishText(); root.animated(function() { root.change("fv", !root.edit.fv); }); } }
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: root.cropping ? 20 : -60
                spacing: 8
                visible: anchors.bottomMargin > -60
                enabled: root.cropping
                Behavior on anchors.bottomMargin { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: root.cancelCrop() }
                LoafButton { text: qsTr("Crop"); icon: "crop"; variant: "filled"; onClicked: root.applyCrop() }
            }
        }
    }
}
