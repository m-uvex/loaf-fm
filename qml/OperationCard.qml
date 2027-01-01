import QtQuick
import QtQuick.Layouts
import app.loaf

// One running operation in the operations panel.
LoafSegmentBg {
    id: card

    property var op: ({ id: "", title: "", detail: "", current: "", progress: -1, speed: "", eta: "", paused: false })
    property string iconName: "files"

    implicitHeight: body.implicitHeight + 24
    height: implicitHeight
    color: theme.surfaceContainerHighest
    property bool first: true
    property bool last: true
    topRadius: first ? theme.radiusL : theme.scaledRadius(8)
    bottomRadius: last ? theme.radiusL : theme.scaledRadius(8)

    ColumnLayout {
        id: body
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 12
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            LoafIcon { name: card.iconName; size: 18; color: theme.primary }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1
                Text {
                    Layout.fillWidth: true
                    text: theme.resolveRustMessage(card.op.title)
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(13)
                    font.weight: Font.DemiBold
                    elide: Text.ElideMiddle
                }
                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: theme.resolveRustMessage(card.op.current)
                    color: theme.textMuted
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs(11)
                    elide: Text.ElideMiddle
                }
            }
            LoafButton {
                visible: !!card.op.can_reset
                icon: "arrow-counter-clockwise"
                variant: "text"
                accessibleName: qsTr("Reset")
                tooltipText: qsTr("Stop and Put Everything Back")
                onClicked: core.reset_operation(card.op.id)
            }
            LoafButton {
                visible: !card.op.resetting
                icon: card.op.paused ? "play" : "pause"
                variant: "tonal"
                checked: card.op.paused
                accessibleName: card.op.paused ? qsTr("Resume operation") : qsTr("Pause operation")
                tooltipText: card.op.paused ? qsTr("Resume") : qsTr("Pause")
                onClicked: card.op.paused ? core.resume_operation(card.op.id) : core.pause_operation(card.op.id)
            }
            LoafButton {
                visible: !card.op.resetting
                icon: "x"
                variant: "text"
                accessibleName: qsTr("Cancel operation")
                tooltipText: card.op.can_reset ? qsTr("Cancel and Keep What's Done") : qsTr("Cancel")
                onClicked: core.cancel_operation(card.op.id)
            }
        }

        UsageBar {
            Layout.fillWidth: true
            value: card.op.progress
            indeterminate: card.op.progress < 0 || !!card.op.resetting
            calm: card.op.paused
            barColor: card.op.paused ? theme.outline : theme.primary
            trackColor: theme.outlineVariant
            thickness: 4
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            Text {
                Layout.fillWidth: true
                text: card.op.resetting ? qsTr("Putting everything back") : card.op.paused ? qsTr("Paused") : theme.resolveRustMessage(card.op.detail)
                color: theme.textMuted
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(11)
                elide: Text.ElideRight
            }
            Text {
                visible: text.length > 0 && !card.op.paused && !card.op.resetting
                text: [card.op.speed, card.op.eta].filter(function(s) { return s && s.length > 0; }).join("  ·  ")
                color: theme.textMuted
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(11)
            }
            Text {
                visible: text.length > 0
                text: card.op.progress < 0 || card.op.resetting ? "" : Math.floor(Math.min(1, card.op.progress) * 100) + "%"
                color: theme.accentText
                font.family: theme.fontFamily
                font.pixelSize: theme.fs(12)
                font.weight: Font.Bold
            }
        }
    }
}
