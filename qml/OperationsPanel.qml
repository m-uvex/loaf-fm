import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic as Basic
import M3Shapes
import app.loaf

// Bottom-right progress pill for running file operations; click to expand
// the list, each entry can be cancelled.
Item {
    id: panel

    readonly property var ops: {
        try {
            return JSON.parse(core.operations_json || "[]");
        } catch (e) {
            return [];
        }
    }
    property bool expanded: false
    // Don't flash the pill for operations that finish in a blink.
    property bool shown: false
    onOpsChanged: {
        if (ops.length > 0)
            showDelay.start();
        else {
            showDelay.stop();
            shown = false;
            expanded = false;
        }
    }
    Timer { id: showDelay; interval: 350; onTriggered: panel.shown = panel.ops.length > 0 }

    visible: shown
    width: expanded ? 340 : pill.implicitWidth + 32
    height: expanded ? Math.min(list.implicitHeight + 24, Math.max(160, window.height - 140)) : 44
    Accessible.role: Accessible.ProgressBar
    Accessible.name: ops.length > 0 ? theme.resolveRustMessage(ops[0].title) : ""

    Rectangle {
        anchors.fill: parent
        radius: panel.expanded ? theme.radiusL : theme.radiusFull
        color: theme.surfaceContainerHighest
        border.color: theme.outlineAlpha(theme.outlineVariant)
        border.width: 1
    }

    // Collapsed pill.
    RowLayout {
        id: pill
        visible: !panel.expanded
        anchors.centerIn: parent
        spacing: 12

        Item {
            width: 24; height: 24

            // M3 Expressive loading indicator: a small shape that keeps
            // morphing through the official sequence and turning while work
            // runs; the ring around it still shows real progress.
            MaterialShape {
                id: loadingShape
                anchors.centerIn: parent
                width: 12; height: 12
                readonly property var sequence: [MaterialShape.SoftBurst, MaterialShape.Cookie9Sided,
                    MaterialShape.Pentagon, MaterialShape.Pill, MaterialShape.Sunny,
                    MaterialShape.Cookie4Sided, MaterialShape.Oval]
                property int step: 0
                shape: sequence[step]
                color: theme.primary
                animationDuration: theme.animate ? 650 : 0
                Timer {
                    interval: 650; repeat: true
                    running: panel.visible && panel.ops.length > 0 && theme.animate
                    onTriggered: loadingShape.step = (loadingShape.step + 1) % loadingShape.sequence.length
                }
                RotationAnimator on rotation {
                    running: panel.visible && panel.ops.length > 0 && theme.animate
                    from: 0; to: 360; duration: 4550; loops: Animation.Infinite
                }
            }

            Canvas {
                id: ring
                anchors.fill: parent
                property real progress: panel.ops.length > 0 ? panel.ops[0].progress : 0
                property color trackColor: theme.outlineAlpha(theme.outlineVariant)
                property color progressColor: theme.primary
                onProgressChanged: requestPaint()
                onTrackColorChanged: requestPaint()
                onProgressColorChanged: requestPaint()
                onPaint: {
                    var ctx = getContext("2d");
                    ctx.reset();
                    ctx.lineWidth = 3;
                    ctx.strokeStyle = trackColor;
                    ctx.beginPath();
                    ctx.arc(12, 12, 9, 0, Math.PI * 2);
                    ctx.stroke();
                    ctx.strokeStyle = progressColor;
                    ctx.beginPath();
                    var p = progress < 0 ? 0.25 : progress;
                    ctx.arc(12, 12, 9, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * p);
                    ctx.stroke();
                }
                RotationAnimator on rotation {
                    running: panel.visible && ring.progress < 0 && theme.animate
                    from: 0; to: 360; duration: 1000; loops: Animation.Infinite
                }
            }
        }
        Text {
            text: panel.ops.length === 1 ? theme.resolveRustMessage(panel.ops[0].title) : qsTr("%n operation(s)", "", panel.ops.length)
            color: theme.textMain
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(12)
            elide: Text.ElideRight
            Layout.maximumWidth: 240
        }
        Text {
            text: panel.ops.length === 1 ? panel.ops[0].speed || "" : ""
            visible: text.length > 0
            color: theme.textMuted
            font.family: theme.fontFamily
            font.pixelSize: theme.fs(11)
        }
        LoafIcon {
            name: "caret-up"
            size: 14
            color: theme.textMuted
        }
    }

    MouseArea {
        anchors.fill: parent
        visible: !panel.expanded
        cursorShape: Qt.PointingHandCursor
        onClicked: panel.expanded = true
    }

    Flickable {
        id: listFlick
        visible: panel.expanded
        anchors.fill: parent
        anchors.margins: 12
        clip: true
        contentWidth: width
        contentHeight: list.implicitHeight
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: list
            width: listFlick.width
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                Text { text: qsTr("Operations"); color: theme.textMain; font.pixelSize: theme.fs(13); font.bold: true; Layout.fillWidth: true }
                LoafButton { icon: "caret-down"; variant: "text"; onClicked: panel.expanded = false; Accessible.name: qsTr("Collapse") }
            }

            Repeater {
                model: panel.ops
                delegate: ColumnLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 4
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: theme.resolveRustMessage(modelData.title)
                            color: theme.textMain
                            font.pixelSize: theme.fs(12)
                            elide: Text.ElideMiddle
                            Layout.fillWidth: true
                        }
                        LoafButton {
                            icon: modelData.paused ? "play" : "pause"
                            variant: "text"
                            Accessible.name: modelData.paused ? qsTr("Resume") : qsTr("Pause")
                            onClicked: {
                                if (modelData.paused)
                                    core.resume_operation(modelData.id);
                                else
                                    core.pause_operation(modelData.id);
                            }
                        }
                        LoafButton {
                            icon: "x"
                            variant: "text"
                            Accessible.name: qsTr("Cancel")
                            onClicked: core.cancel_operation(modelData.id)
                        }
                    }
                    Basic.ProgressBar {
                        Layout.fillWidth: true
                        palette.dark: theme.primary
                        palette.midlight: theme.outlineVariant
                        from: 0
                        to: 1
                        value: modelData.progress < 0 ? 0 : modelData.progress
                        indeterminate: modelData.progress < 0
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12
                        Text {
                            text: modelData.queued ? qsTr("Queued") : theme.resolveRustMessage(modelData.detail)
                            visible: text.length > 0
                            color: theme.textMuted
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(12)
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            text: [modelData.speed, modelData.eta].filter(function(s) { return s && s.length > 0; }).join("  ·  ")
                            visible: text.length > 0
                            color: theme.textMuted
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fs(12)
                            Layout.alignment: Qt.AlignRight
                        }
                    }
                    Text {
                        text: theme.resolveRustMessage(modelData.current)
                        visible: text.length > 0
                        color: theme.textMuted
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fs(12)
                        elide: Text.ElideMiddle
                        Layout.fillWidth: true
                    }
                }
            }
        }
    }
}
