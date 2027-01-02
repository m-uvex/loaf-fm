import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Every usable app, for when the Open With submenu does not have the one wanted.
LoafDialog {
    id: dialog

    property var paths: []
    // Rows: { name, icon, iconUrl, run: function(asDefault) {} }
    property var apps: []
    property var shown: []
    property bool asDefault: false

    signal customCommand(string path)

    title: qsTr("Open With")
    dialogWidth: 420

    function showFor(files, rows, useDefault) {
        paths = files;
        apps = rows;
        asDefault = useDefault;
        search.text = "";
        filter();
        open();
    }

    function filter() {
        var needle = search.text.trim().toLowerCase();
        shown = needle.length === 0 ? apps : apps.filter(function(a) {
            return a.name.toLowerCase().indexOf(needle) !== -1;
        });
        list.currentIndex = 0;
    }

    function choose(row) {
        if (!row)
            return;
        var useDefault = asDefault;
        close();
        row.run(useDefault);
    }

    onOpened: search.forceActiveFocus()

    LoafTextField {
        id: search
        Layout.fillWidth: true
        placeholderText: qsTr("Search apps")
        onTextChanged: dialog.filter()
        onAccepted: dialog.choose(dialog.shown[list.currentIndex])
        Keys.onDownPressed: list.incrementCurrentIndex()
        Keys.onUpPressed: list.decrementCurrentIndex()
    }

    ListView {
        id: list
        Layout.fillWidth: true
        Layout.preferredHeight: 320
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: dialog.shown
        ScrollBar.vertical: ScrollBar {}

        delegate: ItemDelegate {
            id: appDelegate
            required property var modelData
            required property int index
            width: list.width
            height: 44
            Accessible.name: modelData.name
            onClicked: dialog.choose(modelData)

            background: Rectangle {
                radius: theme.radiusL
                color: list.currentIndex === appDelegate.index ? theme.secondaryContainer
                    : (appDelegate.hovered ? theme.hoverOverlay : "transparent")
            }
            contentItem: RowLayout {
                spacing: 12
                Image {
                    visible: !!appDelegate.modelData.iconUrl
                    source: appDelegate.modelData.iconUrl || ""
                    sourceSize: Qt.size(48, 48)
                    Layout.preferredWidth: 24
                    Layout.preferredHeight: 24
                    asynchronous: true
                }
                LoafIcon {
                    visible: !appDelegate.modelData.iconUrl
                    name: appDelegate.modelData.icon || "app-window"
                    size: 20
                    color: theme.textMain
                    Layout.preferredWidth: 24
                    Layout.preferredHeight: 24
                }
                Text {
                    Layout.fillWidth: true
                    text: appDelegate.modelData.name
                    color: list.currentIndex === appDelegate.index ? theme.secondaryContainerFg : theme.textMain
                    font.pixelSize: theme.fs(13)
                    elide: Text.ElideRight
                }
            }
        }
    }

    Text {
        visible: dialog.shown.length === 0
        text: qsTr("No app matches")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
    }

    LoafCheckBox {
        text: qsTr("Use as default")
        checked: dialog.asDefault
        onToggled: dialog.asDefault = checked
    }

    RowLayout {
        Layout.fillWidth: true
        LoafButton {
            text: qsTr("Run Custom Command…")
            variant: "text"
            onClicked: {
                var path = dialog.paths[0];
                dialog.close();
                dialog.customCommand(path);
            }
        }
        Item { Layout.fillWidth: true }
        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: dialog.close()
        }
    }
}
