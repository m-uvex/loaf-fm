import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf
import LoafEditor

// Editor for text, code and Markdown in a Loaf tab (v0.6).
// Separate from Quick Look: this one loads the whole file and can save it.
Item {
    id: root

    // Set by FileTabView from core.editor_open().
    property var file: ({})
    property bool active: false

    readonly property string path: file.path || ""
    readonly property bool readOnly: !!file.read_only
    readonly property bool isMarkdown: (file.language || "") === "markdown"
    property string savedText: ""
    property string mtime: file.mtime_ns || "0"
    property string lineEnding: file.line_ending || "\n"
    readonly property bool dirty: !readOnly && area.text !== savedText
    // "edit" | "split" | "preview" (Markdown only)
    property string mode: isMarkdown ? "split" : "edit"
    property bool wrap: isMarkdown || (file.language || "text") === "text"
    // Set when the file changed on disk while we have unsaved edits.
    property bool externalChange: false
    property string errorText: ""

    signal saved()

    function openLink(link) {
        if (/^(https?|mailto):/.test(link)) {
            Qt.openUrlExternally(link);
            return;
        }
        var target = decodeURIComponent(link.replace(/^obsidian:\/\//, "").replace(/^file:\/\//, "").split("#")[0]);
        if (target.length === 0)
            return;
        var dir = path.substring(0, path.lastIndexOf("/") + 1);
        var tries = target.charAt(0) === "/" ? [target] : [dir + target, dir + target + ".md"];
        for (var i = 0; i < tries.length; ++i) {
            if (!nativeBridge.fileExists(tries[i]))
                continue;
            if (core.editor_kind(tries[i]) !== "")
                window.openFileInTab(tries[i]);
            else
                core.open_item(tries[i]);
            return;
        }
    }
    function load(f) {
        file = f;
        area.text = f.text || "";
        if (isMarkdown)
            preview.text = area.text;
        savedText = area.text;
        mtime = f.mtime_ns || "0";
        lineEnding = f.line_ending || "\n";
        externalChange = false;
        errorText = "";
        area.cursorPosition = 0;
    }

    function focusEditor() {
        if (mode !== "preview")
            area.forceActiveFocus();
    }

    // Returns true on success. `force` overwrites a file changed elsewhere.
    function save(force) {
        if (readOnly)
            return false;
        var r = JSON.parse(core.editor_save(path, area.text, lineEnding, mtime, !!force));
        if (r.conflict) {
            externalChange = true;
            errorText = qsTr("The file changed on disk since you opened it.");
            return false;
        }
        if (!r.ok) {
            errorText = qsTr("Could not save: %1").arg(r.error);
            return false;
        }
        savedText = area.text;
        mtime = r.mtime_ns;
        externalChange = false;
        errorText = "";
        saved();
        return true;
    }

    function reload() {
        var f = JSON.parse(core.editor_open(path));
        if (!f.ok) {
            errorText = qsTr("Could not open: %1").arg(f.error);
            return;
        }
        var pos = area.cursorPosition;
        load(f);
        area.cursorPosition = Math.min(pos, area.length);
    }

    // Picks up edits made by other apps. Clean buffers reload quietly,
    // dirty ones get a banner instead.
    Timer {
        interval: 2000
        repeat: true
        running: root.active && root.path.length > 0 && !root.externalChange
        onTriggered: {
            var now = core.editor_mtime(root.path);
            if (now === "0" || now === root.mtime)
                return;
            if (root.dirty)
                root.externalChange = true;
            else
                root.reload();
        }
    }

    Shortcut {
        enabled: root.active && !root.readOnly
        sequence: StandardKey.Save
        onActivated: root.save(false)
    }
    Shortcut {
        enabled: root.active
        sequence: StandardKey.Find
        onActivated: { findBar.visible = true; findField.forceActiveFocus(); findField.selectAll(); }
    }
    Shortcut {
        enabled: root.active && root.isMarkdown
        sequence: "Ctrl+Shift+M"
        onActivated: root.mode = root.mode === "edit" ? "split" : (root.mode === "split" ? "preview" : "edit")
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: root.isMarkdown ? "file-text" : ((root.file.language || "text") === "text" ? "file-text" : "file-code")
            title: root.file.name || ""
            dirty: root.dirty
            badge: root.readOnly ? (root.file.binary ? qsTr("Binary, read only")
                : (root.file.too_large ? qsTr("Too large, showing the first 1 MB") : qsTr("Read only"))) : ""
            subtitle: root.path

            LoafSegmented {
                visible: root.isMarkdown
                segmentWidth: 92
                options: [
                    { value: "edit", label: qsTr("Edit"), shortLabel: qsTr("Edit"), icon: "pencil-simple" },
                    { value: "split", label: qsTr("Split"), shortLabel: qsTr("Split"), icon: "columns" },
                    { value: "preview", label: qsTr("Preview"), shortLabel: qsTr("View"), icon: "eye" }
                ]
                value: root.mode
                onSelected: function(v) { root.mode = v; }
            }
            ToolGroup {
                TopIconButton {
                    iconName: "text-align-left"
                    accessibleName: root.wrap ? qsTr("Don't Wrap Lines") : qsTr("Wrap Lines")
                    opacity: root.wrap ? 1.0 : 0.55
                    onClicked: root.wrap = !root.wrap
                }
                TopIconButton {
                    iconName: "magnifying-glass"
                    accessibleName: qsTr("Find")
                    onClicked: { findBar.visible = !findBar.visible; if (findBar.visible) findField.forceActiveFocus(); }
                }
                TopIconButton {
                    iconName: "arrow-counter-clockwise"
                    accessibleName: qsTr("Undo")
                    enabled: area.canUndo
                    onClicked: area.undo()
                }
                TopIconButton {
                    iconName: "arrow-clockwise"
                    accessibleName: qsTr("Redo")
                    enabled: area.canRedo
                    onClicked: area.redo()
                }
            }
            LoafButton {
                visible: !root.readOnly
                text: qsTr("Save")
                icon: "floppy-disk"
                variant: root.dirty ? "filled" : "tonal"
                enabled: root.dirty
                onClicked: root.save(false)
            }
        }

        // Changed on disk / save errors
        Rectangle {
            visible: root.externalChange || root.errorText.length > 0
            Layout.fillWidth: true
            implicitHeight: bannerRow.implicitHeight + 16
            radius: theme.radiusM
            color: theme.dangerContainer
            RowLayout {
                id: bannerRow
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8
                LoafIcon { name: "warning"; size: 18; color: theme.danger }
                Text {
                    Layout.fillWidth: true
                    text: root.externalChange ? qsTr("This file was changed by another app.") : root.errorText
                    color: theme.textMain
                    wrapMode: Text.Wrap
                    font.pixelSize: theme.fs(13)
                }
                LoafButton {
                    visible: root.externalChange
                    text: qsTr("Reload")
                    variant: "text"
                    onClicked: root.reload()
                }
                LoafButton {
                    visible: root.externalChange && !root.readOnly
                    text: qsTr("Keep Mine")
                    variant: "tonal"
                    onClicked: root.save(true)
                }
                LoafButton {
                    visible: !root.externalChange
                    text: qsTr("Dismiss")
                    variant: "text"
                    onClicked: root.errorText = ""
                }
            }
        }

        // Find bar
        RowLayout {
            id: findBar
            visible: false
            Layout.fillWidth: true
            spacing: 6

            function find(backwards) {
                var needle = findField.text;
                if (!needle.length)
                    return;
                var hay = area.text.toLowerCase();
                var n = needle.toLowerCase();
                var i;
                if (backwards) {
                    i = hay.lastIndexOf(n, Math.max(0, area.selectionStart - 1));
                    if (i < 0) i = hay.lastIndexOf(n);
                } else {
                    i = hay.indexOf(n, area.selectionEnd);
                    if (i < 0) i = hay.indexOf(n);
                }
                findStatus.text = i < 0 ? qsTr("No matches") : "";
                if (i >= 0)
                    area.select(i, i + n.length);
            }

            LoafTextField {
                id: findField
                Layout.fillWidth: true
                placeholderText: qsTr("Find in file")
                onAccepted: findBar.find(false)
                Keys.onEscapePressed: { findBar.visible = false; root.focusEditor(); }
                Keys.onPressed: function(e) {
                    if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && (e.modifiers & Qt.ShiftModifier)) {
                        findBar.find(true);
                        e.accepted = true;
                    }
                }
            }
            Text { id: findStatus; color: theme.textMuted; font.pixelSize: theme.fs(12) }
            TopIconButton { iconName: "caret-up"; small: true; accessibleName: qsTr("Previous"); onClicked: findBar.find(true) }
            TopIconButton { iconName: "caret-down"; small: true; accessibleName: qsTr("Next"); onClicked: findBar.find(false) }
            TopIconButton { iconName: "x"; small: true; accessibleName: qsTr("Close"); onClicked: { findBar.visible = false; root.focusEditor(); } }
        }

        // Editor and Markdown preview. The edge between them slides when the
        // mode changes; each pane's content is laid out once for its final
        // width, so text doesn't re-wrap on every frame.
        Item {
            id: panes
            Layout.fillWidth: true
            Layout.fillHeight: true

            readonly property real gap: 10
            readonly property real half: Math.round((width - gap) / 2)
            readonly property real editorTarget: root.mode === "split" ? half : width
            readonly property real previewTarget: root.mode === "split" ? width - half - gap : width
            // 1 shows only the editor, 0 only the preview.
            property real share: root.mode === "edit" ? 1 : (root.mode === "preview" ? 0 : 0.5)
            Behavior on share { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
            readonly property real edge: (width + gap) * share

            Rectangle {
                visible: panes.share > 0.001
                width: Math.max(0, panes.edge - panes.gap)
                height: parent.height
                opacity: Math.min(1, panes.share * 4)
                radius: theme.radiusL
                color: theme.surfaceContainer
                clip: true

                ScrollView {
                    id: scroller
                    x: 4
                    y: 4
                    width: panes.editorTarget - 8
                    height: parent.height - 8

                    TextArea {
                        id: area
                        readOnly: root.readOnly
                        selectByMouse: true
                        persistentSelection: true
                        wrapMode: root.wrap ? TextEdit.Wrap : TextEdit.NoWrap
                        textFormat: TextEdit.PlainText
                        font.family: root.isMarkdown || (root.file.language || "text") === "text" ? theme.fontFamily : theme.monoFont
                        font.pixelSize: theme.fs(13)
                        color: theme.textMain
                        selectionColor: theme.selectionBox
                        selectedTextColor: theme.textMain
                        tabStopDistance: fontMetrics.averageCharacterWidth * 4
                        leftPadding: gutter.visible ? gutter.width + 10 : 12
                        topPadding: 10
                        bottomPadding: 10
                        rightPadding: 12
                        background: null
                        Keys.onPressed: function(e) {
                            // Keep indentation on Enter.
                            if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && !e.modifiers && !readOnly) {
                                var t = area.text;
                                var ls = t.lastIndexOf("\n", area.cursorPosition - 1) + 1;
                                var m = t.substring(ls, area.cursorPosition).match(/^[ \t]*/);
                                area.remove(area.selectionStart, area.selectionEnd);
                                area.insert(area.cursorPosition, "\n" + (m ? m[0] : ""));
                                e.accepted = true;
                            }
                        }

                        FontMetrics { id: fontMetrics; font: area.font }

                        // Line numbers (only without wrapping, where visual
                        // lines are file lines).
                        Text {
                            id: gutter
                            visible: !root.wrap
                            x: 0
                            y: area.topPadding
                            width: Math.max(3, String(area.lineCount).length) * fontMetrics.averageCharacterWidth + 16
                            horizontalAlignment: Text.AlignRight
                            rightPadding: 8
                            font: area.font
                            color: theme.textMuted
                            opacity: 0.7
                            text: {
                                var out = [];
                                for (var i = 1; i <= area.lineCount; ++i) out.push(i);
                                return out.join("\n");
                            }
                        }
                    }
                }

                SyntaxHighlighter {
                    document: area.textDocument
                    language: root.file.language || "text"
                    keywordColor: theme.syntaxKeyword
                    stringColor: theme.syntaxString
                    numberColor: theme.syntaxNumber
                    commentColor: theme.textMuted
                    typeColor: theme.isDark ? theme.secondaryContainerFg : theme.primaryContainerFg
                }
            }

            Rectangle {
                visible: root.isMarkdown && panes.share < 0.999
                x: panes.edge
                width: parent.width - x
                height: parent.height
                opacity: Math.min(1, (1 - panes.share) * 4)
                radius: theme.radiusL
                color: theme.surfaceContainer
                clip: true

                Flickable {
                    id: previewFlick
                    x: 4
                    y: 4
                    width: panes.previewTarget - 8
                    height: parent.height - 8
                    contentHeight: preview.implicitHeight + 40
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height
                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    // A comfortable line length, centred when there's room.
                    MarkdownView {
                        id: preview
                        width: Math.min(parent.width - 40, theme.fs(860))
                        x: Math.round((parent.width - width) / 2)
                        y: 20
                        basePath: root.path
                        flick: previewFlick
                        onLinkActivated: function(link) { root.openLink(link); }
                    }
                }
                // Re-render a moment after typing stops, not on every key.
                Timer {
                    id: previewTimer
                    interval: 250
                    onTriggered: preview.text = area.text
                }
                Connections {
                    target: area
                    enabled: root.isMarkdown
                    function onTextChanged() { previewTimer.restart(); }
                }
                Component.onCompleted: if (root.isMarkdown) preview.text = area.text
            }
        }

        // Status line
        RowLayout {
            Layout.fillWidth: true
            spacing: 2
            readonly property var lc: {
                var t = area.text.substring(0, area.cursorPosition);
                var line = t.split("\n").length;
                return { line: line, col: area.cursorPosition - t.lastIndexOf("\n") };
            }
            Repeater {
                model: [qsTr("Ln %1, Col %2").arg(parent.lc.line).arg(parent.lc.col),
                        root.lineEnding.length === 2 ? "CRLF" : "LF", "UTF-8", root.file.language || "text"]
                delegate: LoafJoinedRect {
                    id: chip
                    required property string modelData
                    required property int index
                    leftEnd: index === 0
                    rightEnd: index === 3
                    implicitWidth: chipText.implicitWidth + 18
                    implicitHeight: 24
                    color: theme.surfaceContainer
                    Text {
                        id: chipText
                        anchors.centerIn: parent
                        text: chip.modelData
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(11)
                        font.weight: Font.Medium
                    }
                }
            }
            Item { Layout.fillWidth: true }
        }
    }
}
