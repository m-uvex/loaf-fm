import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Component gallery: every Loaf component in its states, opened from Dev
// Options. Read-only reference; nothing here changes a setting.
LoafDialog {
    id: gallery

    property string sampleSelectValue: "list"

    title: qsTr("Component gallery")
    dialogWidth: Math.min(window.width - 80, 720)

    // One labeled control; used inside the sections below. The body keeps
    // each control's own layout (Flow, RowLayout, ColumnLayout).
    component Sample: ColumnLayout {
        id: sample
        property string label: ""
        spacing: 6
        default property alias body: bodyCol.data

        Layout.alignment: Qt.AlignTop
        Layout.topMargin: 6

        ColumnLayout {
            id: bodyCol
            Layout.minimumWidth: implicitWidth
        }

        Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: sample.label
            color: theme.textMuted
            font.pixelSize: theme.fs(10)
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 20

        SectionHeader {
            title: qsTr("Buttons")
            subtitle: qsTr("All variants, plus icon-only, checked and disabled states")
        }

        Flow {
            Layout.fillWidth: true
            spacing: 12

            Sample {
                label: "filled"
                LoafButton { text: qsTr("Filled"); icon: "check"; variant: "filled" }
            }
            Sample {
                label: "tonal"
                LoafButton { text: qsTr("Tonal"); icon: "folder-open"; variant: "tonal" }
            }
            Sample {
                label: "outlined"
                LoafButton { text: qsTr("Outlined"); icon: "download-simple"; variant: "outlined" }
            }
            Sample {
                label: "elevated"
                LoafButton { text: qsTr("Elevated"); icon: "arrow-clockwise"; variant: "elevated" }
            }
            Sample {
                label: "danger"
                LoafButton { text: qsTr("Danger"); icon: "trash"; variant: "danger" }
            }
            Sample {
                label: qsTr("Text")
                LoafButton { text: qsTr("Text"); icon: "link" }
            }
            Sample {
                label: qsTr("Checked")
                LoafButton { text: qsTr("Checked"); icon: "star"; variant: "tonal"; checked: true }
            }
            Sample {
                label: qsTr("Disabled")
                LoafButton { text: qsTr("Disabled"); icon: "ban"; variant: "tonal"; enabled: false }
            }
            Sample {
                label: qsTr("Tooltip")
                LoafButton { text: qsTr("Hover me"); icon: "info"; variant: "tonal"; tooltipText: qsTr("Tooltips use one shared style") }
            }
            Sample {
                label: qsTr("Icon only")
                LoafButton { icon: "gear-six"; accessibleName: qsTr("Settings"); iconOnly; variant: "filled" }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Sample {
                label: qsTr("Icon buttons")
                RowLayout {
                    spacing: 6
                    TopIconButton { iconName: "gear-six"; accessibleName: qsTr("Settings") }
                    TopIconButton { iconName: "trash"; accessibleName: qsTr("Delete"); enabled: false }
                    TopIconButton { iconName: "star"; accessibleName: qsTr("Favorite"); small: true }
                }
            }

            Sample {
                label: qsTr("Button group")
                LoafButtonGroup {
                    Layout.preferredHeight: 36
                    buttons: [
                        { text: qsTr("Copy"), icon: "copy-simple", variant: "filled" },
                        { text: qsTr("Cut"), icon: "scissors", variant: "tonal" },
                        { text: qsTr("Paste"), icon: "clipboard-text", variant: "tonal" }
                    ]
                }
            }
        }

        SectionHeader {
            title: qsTr("Switches, checkboxes and radios")
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 24

            Sample {
                label: qsTr("Switch on")
                LoafSwitch { checked: true }
            }
            Sample {
                label: qsTr("Switch off")
                LoafSwitch { checked: false }
            }
            Sample {
                label: qsTr("Switch disabled")
                LoafSwitch { checked: true; enabled: false }
            }
            Sample {
                label: qsTr("Checkbox")
                LoafCheckBox { checked: true; text: qsTr("Show hidden files") }
            }
            Sample {
                label: qsTr("Partial")
                LoafCheckBox { checkState: Qt.PartiallyChecked; text: qsTr("Mixed") }
            }
            Sample {
                label: qsTr("Radio")
                ColumnLayout {
                    spacing: 4
                    LoafRadio { checked: true; text: qsTr("List") }
                    LoafRadio { checked: false; text: qsTr("Grid") }
                }
            }
        }

        SectionHeader {
            title: qsTr("Inputs")
            subtitle: qsTr("Slider, segmented control, text field and select")
        }

        Flow {
            Layout.fillWidth: true
            spacing: 24

            Sample {
                label: qsTr("Slider")
                LoafSlider {
                    from: 0.0; to: 1.0
                    value: 0.62
                    formatPercent: true
                    accessibleName: qsTr("Volume")
                }
            }

            Sample {
                label: qsTr("Segmented")
                LoafSegmented {
                    segmentWidth: 92
                    options: [
                        { value: "list", label: qsTr("List"), icon: "list" },
                        { value: "grid", label: qsTr("Grid"), icon: "squares-four" },
                        { value: "columns", label: qsTr("Columns"), icon: "columns" }
                    ]
                    value: gallery.sampleSelectValue
                }
            }

            Sample {
                label: qsTr("Text field")
                LoafTextField {
                    Layout.preferredWidth: 220
                    placeholderText: qsTr("Search in folder")
                }
            }

            Sample {
                label: qsTr("Select")
                LoafSelect {
                    Layout.preferredWidth: 220
                    accessibleName: qsTr("View mode")
                    options: [
                        { value: "list", label: qsTr("List"), icon: "list" },
                        { value: "grid", label: qsTr("Grid"), icon: "squares-four" },
                        { value: "columns", label: qsTr("Columns"), icon: "columns" }
                    ]
                    value: gallery.sampleSelectValue
                    onSelected: function(v) { gallery.sampleSelectValue = v; }
                }
            }
        }

        SectionHeader {
            title: qsTr("Cards, lists and progress")
        }

        Flow {
            Layout.fillWidth: true
            spacing: 20

            Sample {
                label: qsTr("Card")
                LoafCard {
                    implicitWidth: 220
                    ColumnLayout {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 12
                        spacing: 4
                        Text {
                            text: qsTr("Downloads")
                            color: theme.textMain
                            font.pixelSize: theme.fs(13)
                            font.bold: true
                        }
                        Text {
                            text: qsTr("24 items, 1.4 GB")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                        }
                    }
                }
            }

            Sample {
                label: qsTr("Progress")
                ColumnLayout {
                    Layout.preferredWidth: 220
                    spacing: 10
                    UsageBar {
                        Layout.fillWidth: true
                        value: 0.62
                    }
                    UsageBar {
                        Layout.fillWidth: true
                        value: 0.28
                        barColor: theme.tertiaryContainer
                        wavy: false
                    }
                }
            }

            Sample {
                label: qsTr("Badge")
                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    radius: theme.pillRadius(width, height)
                    color: theme.secondaryContainer
                    implicitHeight: 25
                    implicitWidth: badgeTxt.implicitWidth + 18
                    Text {
                        id: badgeTxt
                        anchors.centerIn: parent
                        text: qsTr("New")
                        color: theme.secondaryContainerFg
                        font.pixelSize: theme.fs(11)
                        font.bold: true
                    }
                }
            }
        }

        Sample {
            label: qsTr("List rows")
            LoafListGroup {
                Layout.preferredWidth: 320

                LoafListRow {
                    icon: "folder"
                    title: qsTr("Project files")
                    subtitle: qsTr("128 items")
                    trailing: LoafButton { icon: "trash"; accessibleName: qsTr("Delete"); variant: "danger" }
                }
                LoafListRow {
                    icon: "archive"
                    title: qsTr("Backup archive")
                    subtitle: qsTr("4.2 GB")
                    active: false
                }
            }
        }

        SectionHeader {
            title: qsTr("Overlays")
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Sample {
                label: qsTr("Dialog")
                LoafButton {
                    text: qsTr("Open a dialog")
                    icon: "chat-circle-dots"
                    variant: "tonal"
                    onClicked: sampleDialog.open()
                }
            }

            Sample {
                label: qsTr("Spinner")
                LoafShapeLoader {
                    Layout.preferredWidth: 48
                    Layout.preferredHeight: 48
                    size: 48
                    running: theme.animate
                }
            }
        }
    }

    LoafDialog {
        id: sampleDialog
        title: qsTr("Sample dialog")
        dialogWidth: 340

        Text {
            Layout.fillWidth: true
            text: qsTr("Dialogs are modals with a scrim, an M3E surface and a scrolling body. This one is a plain example.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }

        RowLayout {
            Layout.alignment: Qt.AlignRight
            spacing: 8

            LoafButton { text: qsTr("Cancel"); variant: "text"; onClicked: sampleDialog.close() }
            LoafButton { text: qsTr("OK"); icon: "check"; variant: "filled"; onClicked: sampleDialog.close() }
        }
    }
}