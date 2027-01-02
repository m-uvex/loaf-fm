import QtQuick
import QtQuick.Layouts
import QMLTermWidget 2.0
import app.loaf
import "components"

Rectangle {
    id: panel
    radius: theme.radiusXl
    color: theme.backdropSurface(theme.surfaceContainerLow)
    border.color: term.activeFocus ? theme.primary : theme.outlineAlpha(theme.borderSubtle)
    readonly property string folder: window.engine.location_kind === "dir" ? window.engine.current_path : ""
    property string pending: ""
    property string cwd: ""
    property string shellName: ""
    property bool canFollow: false
    property int waiting: 0
    property bool started: false
    readonly property alias session: shell
    readonly property alias typing: term.activeFocus

    readonly property var style: JSON.parse(core.terminal_style())
    function applyColors() {
        const scheme = theme.isDark
            ? nativeBridge.terminalScheme(style.colors, theme.surfaceContainerLow, theme.textMain) : "";
        term.colorScheme = scheme || (theme.isDark ? "BreezeModified" : "BlackOnWhite");
        term.setBackgroundColor(theme.surfaceContainerLow);
        term.setForegroundColor(theme.textMain);
    }
    Connections {
        target: theme
        function onSurfaceContainerLowChanged() { panel.applyColors(); }
        function onTextMainChanged() { panel.applyColors(); }
    }

    function follow() {
        pending = folder ? nativeBridge.canonicalPath(folder) : "";
        waiting = 0;
    }
    onFolderChanged: follow()
    onVisibleChanged: if (visible) follow()

    Component.onCompleted: {
        applyColors();
        follow();
        const shellPath = core.embedded_shell();
        const start = pending || core.user_dir("HOME");
        const file = nativeBridge.terminalTarget(start);
        if (!file || !shellPath) {
            window.toast("error", qsTr("Terminal requires a shell and a writable temporary folder."));
            Qt.callLater(window.closeTerminal);
            return;
        }
        const launch = nativeBridge.terminalLaunch(shellPath, file);
        if (!launch.program) {
            window.toast("error", qsTr("Terminal requires a shell and a writable temporary folder."));
            Qt.callLater(window.closeTerminal);
            return;
        }
        panel.shellName = launch.shellName;
        panel.canFollow = launch.canFollow;
        shell.initialWorkingDirectory = start;
        shell.shellProgram = launch.program;
        shell.shellProgramArgs = launch.args;
        shell.startShellProgram();
        started = true;
    }

    Timer {
        interval: 300
        running: panel.visible && panel.started && !!panel.folder
        repeat: true
        onTriggered: {
            if (shell.hasActiveProcess || (panel.shellName && shell.foregroundProcessName !== panel.shellName)) return;
            const dir = shell.currentDir;
            if (!dir || !dir.startsWith("/")) return;
            // A user cd can complete between sending the binding and the next poll.
            if (panel.pending && panel.waiting && dir !== panel.cwd && dir !== panel.pending)
                panel.pending = "";
            if (panel.pending) {
                if (!panel.canFollow) {
                    panel.pending = "";
                } else if (dir !== panel.pending) {
                    if (!panel.waiting && nativeBridge.terminalTarget(panel.pending)) {
                        panel.cwd = dir;
                        shell.sendText("\u0007\u0007");
                    }
                    if (++panel.waiting < 10) return;
                    window.toast("error", qsTr("Terminal could not follow this folder."));
                }
                panel.pending = "";
            } else if (panel.cwd && dir !== panel.cwd && nativeBridge.isDirectory(dir)) {
                window.engine.set_path(dir);
            }
            panel.cwd = dir;
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 8
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Text {
                Layout.fillWidth: true
                text: (panel.cwd || panel.pending).split("/").pop() || "/"
                textFormat: Text.PlainText
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(17)
                font.bold: true
                elide: Text.ElideMiddle
                color: theme.textMain
            }
            Rectangle {
                visible: panel.shellName !== ""
                Layout.preferredHeight: 28
                Layout.preferredWidth: shellLabel.implicitWidth + 18
                radius: theme.pillRadius(width, height)
                color: theme.surfaceContainerHigh
                Text {
                    id: shellLabel
                    anchors.centerIn: parent
                    text: panel.shellName
                    textFormat: Text.PlainText
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11)
                    font.bold: true
                }
            }
            LoafButton {
                icon: "minus"
                accessibleName: qsTr("Hide terminal (F4)")
                tooltipText: accessibleName
                onClicked: window.toggleTerminal()
            }
            LoafButton {
                icon: "x"
                accessibleName: qsTr("End terminal session")
                tooltipText: accessibleName
                onClicked: window.askConfirm(qsTr("End terminal session?"),
                    qsTr("This closes the shell and can stop running commands."), qsTr("End session"), window.closeTerminal)
            }
        }
        QMLTermWidget {
            id: term
            Layout.fillWidth: true
            Layout.fillHeight: true
            focus: true
            clip: true
            blinkingCursor: true
            smoothScroll: theme.animate
            fadeText: theme.animate
            layer.enabled: theme.effectivePanelOpacity < 1
            layer.effect: ShaderEffect {
                property color keyColor: theme.surfaceContainerLow
                fragmentShader: "qrc:/loaf/shaders/terminal.frag.qsb"
            }

            // kitty's cursor trail: a tail that catches up with the cursor after it jumps.
            Rectangle {
                id: trail
                property rect head
                property real tailX: head.x
                property real tailY: head.y
                readonly property real dx: head.x - tailX
                readonly property real dy: head.y - tailY
                readonly property real length: Math.hypot(dx, dy)
                readonly property real angle: Math.atan2(dy, dx)
                Behavior on tailX { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                Behavior on tailY { enabled: theme.animate; NumberAnimation { duration: theme.motionSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSize } }
                visible: theme.animate && term.activeFocus && length > 1
                width: length
                height: Math.abs(Math.cos(angle)) * head.height + Math.abs(Math.sin(angle)) * head.width
                x: tailX + head.width / 2
                y: tailY + head.height / 2 - height / 2
                transformOrigin: Item.Left
                rotation: angle * 180 / Math.PI
                radius: 2
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0; color: "transparent" }
                    GradientStop { position: 1; color: theme.primary }
                }
            }
            Timer {
                interval: 16
                repeat: true
                running: panel.visible && term.activeFocus && theme.animate
                onTriggered: {
                    const now = nativeBridge.cursorRect(term);
                    if (now !== trail.head) trail.head = now;
                }
            }
            // kitty sizes are in points.
            font: Qt.font({family: panel.style.fontFamily || theme.monoFontFamily || "Noto Sans Mono",
                           pixelSize: theme.fs(panel.style.fontSize ? Math.round(panel.style.fontSize * 4 / 3) : 13)})
            session: QMLTermSession {
                id: shell
                onFinished: if (panel.started) Qt.callLater(window.closeTerminal)
            }
            Keys.onShortcutOverride: event => {
                if (event.key !== Qt.Key_F4) event.accepted = true;
            }
            Keys.onPressed: event => {
                if (event.modifiers !== (Qt.ControlModifier | Qt.ShiftModifier)) return;
                if (event.key === Qt.Key_C) term.copyClipboard();
                else if (event.key === Qt.Key_V) term.pasteClipboard();
                else return;
                event.accepted = true;
            }
            TapHandler { onPressedChanged: if (pressed) term.forceActiveFocus() }
        }
    }
}
