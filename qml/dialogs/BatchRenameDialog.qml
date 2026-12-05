import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Rename several items at once: find & replace, numbered pattern, or case.
LoafDialog {
    id: dlg
    title: qsTr("Rename %n item(s)", "", itemCount)
    dialogWidth: Math.min((Window.window ? Window.window.width : 900) - 80, 620)

    property int itemCount: 0
    property int mode: 0
    property string findText: ""
    property string replaceText: ""
    property bool useRegex: false
    property bool matchCase: false
    property string pattern: qsTr("[name] ###")
    property int startNumber: 1
    property string caseMode: "lower"

    BatchRenameModel {
        id: renameModel
    }

    function refreshPreview() {
        renameModel.updatePreview(dlg.mode, dlg.findText, dlg.replaceText, dlg.useRegex, dlg.matchCase, dlg.pattern, dlg.startNumber, dlg.caseMode);
    }

    onModeChanged: refreshPreview()
    onFindTextChanged: refreshPreview()
    onReplaceTextChanged: refreshPreview()
    onUseRegexChanged: refreshPreview()
    onMatchCaseChanged: refreshPreview()
    onPatternChanged: refreshPreview()
    onStartNumberChanged: refreshPreview()
    onCaseModeChanged: refreshPreview()

    function showFor(list) {
        var arr = list || [];
        itemCount = arr.length;
        renameModel.setItems(arr);
        refreshPreview();
        open();
    }

    LoafSegmented {
        options: [
            {
                value: 0,
                label: qsTr("Find & Replace")
            },
            {
                value: 1,
                label: qsTr("Pattern")
            },
            {
                value: 2,
                label: qsTr("Case")
            }
        ]
        value: dlg.mode
        onSelected: function (v) {
            dlg.mode = v;
        }
    }

    GridLayout {
        visible: dlg.mode === 0
        Layout.fillWidth: true
        columns: 2
        Text {
            text: qsTr("Find")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        LoafTextField {
            Layout.fillWidth: true
            text: dlg.findText
            onTextChanged: dlg.findText = text
            selectByMouse: true
        }
        Text {
            text: qsTr("Replace with")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        LoafTextField {
            Layout.fillWidth: true
            text: dlg.replaceText
            onTextChanged: dlg.replaceText = text
            selectByMouse: true
        }
        Item {
            width: 1
            height: 1
        }
        RowLayout {
            LoafCheckBox {
                text: qsTr("Regular expression")
                checked: dlg.useRegex
                onToggled: dlg.useRegex = checked
            }
            LoafCheckBox {
                text: qsTr("Match case")
                checked: dlg.matchCase
                onToggled: dlg.matchCase = checked
            }
        }
    }

    GridLayout {
        visible: dlg.mode === 1
        Layout.fillWidth: true
        columns: 2
        Text {
            text: qsTr("Pattern")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        LoafTextField {
            Layout.fillWidth: true
            text: dlg.pattern
            onTextChanged: dlg.pattern = text
            selectByMouse: true
        }
        Text {
            text: qsTr("Start at")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
        }
        LoafTextField {
            Layout.preferredWidth: 120
            text: String(dlg.startNumber)
            validator: IntValidator {
                bottom: 0
                top: 999999
            }
            onTextChanged: if (acceptableInput)
                dlg.startNumber = parseInt(text)
        }
        Item {
            width: 1
            height: 1
        }
        Text {
            text: qsTr("### = number, [name] = original name, [ext] = extension")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
        }
    }

    LoafSegmented {
        visible: dlg.mode === 2
        options: [
            {
                value: "lower",
                label: qsTr("lowercase")
            },
            {
                value: "upper",
                label: qsTr("UPPERCASE")
            },
            {
                value: "title",
                label: qsTr("Title Case")
            }
        ]
        value: dlg.caseMode
        onSelected: function (v) {
            dlg.caseMode = v;
        }
    }

    ListView {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(240, Math.max(60, contentHeight))
        clip: true
        model: renameModel
        ScrollBar.vertical: LoafScrollBar {}
        delegate: RowLayout {
            required property string originalName
            required property string newName
            required property bool changed
            required property bool conflict
            width: ListView.view.width
            spacing: 8
            Text {
                Layout.preferredWidth: parent.width * 0.45
                text: originalName
                color: theme.textMuted
                font.pixelSize: theme.fs(12)
                elide: Text.ElideMiddle
            }
            LoafIcon {
                name: "arrow-right"
                size: 12
                color: theme.outline
            }
            Text {
                Layout.fillWidth: true
                text: newName
                color: conflict ? theme.danger : (changed ? theme.primary : theme.textMain)
                font.pixelSize: theme.fs(12)
                font.bold: changed
                elide: Text.ElideMiddle
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Text {
            visible: renameModel.hasConflict
            text: renameModel.regexError.length > 0 ? renameModel.regexError : qsTr("Some new names are empty, invalid or duplicated")
            color: theme.danger
            font.pixelSize: theme.fs(11)
        }
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: dlg.close()
        }
        LoafButton {
            text: qsTr("Rename")
            variant: "filled"
            enabled: renameModel.valid
            onClicked: {
                var err = core.batch_rename(renameModel.pairsJson());
                if (err.length > 0) {
                    window.toast("error", err);
                } else {
                    dlg.close();
                }
            }
        }
    }
}
