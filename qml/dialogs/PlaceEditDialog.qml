import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

// Edit a custom sidebar bookmark's display name and target directory.
LoafDialog {
    id: placeEdit
    title: qsTr("Edit Sidebar Entry")
    dialogWidth: 440

    property var place: ({})

    function openFor(p) {
        place = p;
        nameField.text = theme.resolveRustMessage(p.name || "");
        pathField.text = p.path;
        open();
    }

    onOpened: {
        nameField.forceActiveFocus();
        nameField.selectAll();
    }

    Text {
        text: qsTr("Name")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }
    LoafTextField {
        id: nameField
        Layout.fillWidth: true
        color: theme.textMain
    }
    Text {
        text: qsTr("Folder")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }
    LoafTextField {
        id: pathField
        Layout.fillWidth: true
        color: theme.textMain
        font.family: theme.monoFont
        Keys.onTabPressed: function (e) {
            text = core.complete_path(text, true);
            e.accepted = true;
        }
    }
    RowLayout {
        Layout.fillWidth: true
        Item {
            Layout.fillWidth: true
        }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: placeEdit.close()
        }
        LoafButton {
            text: qsTr("Save")
            variant: "filled"
            onClicked: {
                core.edit_place(placeEdit.place.id, nameField.text.trim() || theme.resolveRustMessage(placeEdit.place.name || ""), pathField.text.trim());
                placeEdit.close();
            }
        }
    }
}
