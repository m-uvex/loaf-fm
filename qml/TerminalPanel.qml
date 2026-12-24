import QtQuick
import QtQuick.Layouts
import QMLTermWidget 2.0
import app.loaf
import "components"

Rectangle {
    id: panel
    radius: theme.radiusXl
    color: theme.surfaceContainerLow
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

    function applyColors() {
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
        anchors.margins: 8
        spacing: 4
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 8
            spacing: 8
            LoafIcon { name: "terminal-window"; size: 18; color: theme.primary }
            Text {
                text: qsTr("Terminal")
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(13)
                font.weight: Font.DemiBold
                color: theme.textMain
            }
            Text {
                Layout.fillWidth: true
                text: panel.cwd || panel.pending
                textFormat: Text.PlainText
                font.family: theme.monoFont
                font.pixelSize: theme.fs(12)
                elide: Text.ElideMiddle
                color: theme.textMuted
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
            font: Qt.font({family: theme.monoFontFamily || "Noto Sans Mono", pixelSize: theme.fs(13)})
            colorScheme: theme.isDark ? "BreezeModified" : "BlackOnWhite"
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
