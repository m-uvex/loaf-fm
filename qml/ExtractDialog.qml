import QtQuick
import QtQuick.Layouts
import app.loaf
import "components"

LoafDialog {
    id: root

    property string archivePath: ""
    property string archiveName: ""
    property string baseName: ""
    property var validation: ({})
    property bool intoSubfolder: true
    property bool openDestination: false

    readonly property bool canAccept: !!(validation && validation.ok === true) && archivePath.length > 0

    title: qsTr("Extract Archive")
    dialogWidth: 820

    function openFor(path) {
        archivePath = path || "";
        var defaults = {};
        try { defaults = JSON.parse(core.archive_extract_defaults(archivePath) || "{}"); } catch (e) {}
        archiveName = String(defaults.archiveName || "");
        baseName = String(defaults.baseName || "");
        destField.text = String(defaults.defaultDestDir || "");
        intoSubfolder = true;
        openDestination = false;
        pwField.text = "";
        var showHidden = typeof window !== "undefined" && window && window.activePane && window.activePane.engine
            ? !!window.activePane.engine.show_hidden : false;
        tree.folders.initialize(core.user_dir("HOME"), core.drives_json || "[]", showHidden, false);
        revalidate(true);
        open();
    }

    function revalidate(revealTree) {
        var raw = core.validate_archive_destination(destField.text, "", "", false, "");
        try { validation = JSON.parse(raw || "{}"); } catch (e) { validation = {}; }
        if (revealTree && validation && validation.pickerStartDir)
            tree.folders.reveal(String(validation.pickerStartDir));
    }

    function previewText() {
        if (!validation || validation.ok !== true)
            return theme.resolveRustMessage(String((validation && validation.error) || ""));
        var target = String(validation.resolvedDir || "");
        if (intoSubfolder && baseName.length > 0)
            target += (target === "/" ? "" : "/") + baseName;
        return qsTr("Extracts into %1").arg(target)
            + (validation.willCreateDir === true ? qsTr(" · folder will be created") : "");
    }

    function submit() {
        revalidate(false);
        if (!canAccept)
            return;
        var arch = archivePath;
        var dst = String(validation.resolvedDir || destField.text.trim());
        var sub = intoSubfolder;
        var pw = pwField.text;
        var openAfter = openDestination;
        close();
        core.extract_to(arch, dst, sub, pw, openAfter);
    }

    onOpened: destField.forceActiveFocus()
    onAboutToHide: tree.folders.clear()

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 6

        Text {
            text: qsTr("Extract To")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            font.family: theme.fontFamily
        }

        LoafTextField {
            id: destField
            Layout.fillWidth: true
            placeholderText: "/home/user/folder"
            font.family: theme.monoFont
            onTextEdited: root.revalidate(true)
            onAccepted: root.submit()
            Keys.onTabPressed: function (e) {
                text = core.complete_path(text, true);
                root.revalidate(true);
                e.accepted = true;
            }
        }
    }

    GridLayout {
        Layout.fillWidth: true
        columns: width >= 540 ? 2 : 1
        columnSpacing: 14
        rowSpacing: 12

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 310
            implicitHeight: optionsCol.implicitHeight + 2 * optionsCol.anchors.margins
            color: theme.surfaceContainer
            radius: theme.radiusL
            border.color: theme.outlineAlpha(theme.borderSubtle)
            border.width: 1

            ColumnLayout {
                id: optionsCol
                anchors.fill: parent
                anchors.margins: 14
                spacing: 10

                Text {
                    Layout.fillWidth: true
                    text: root.archiveName
                    textFormat: Text.PlainText
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                    font.weight: theme.fw(true)
                    font.family: theme.fontFamily
                    elide: Text.ElideMiddle
                }

                LoafSwitch {
                    Layout.fillWidth: true
                    label: qsTr("Extract into subfolder")
                    checked: root.intoSubfolder
                    onToggled: function (checked) { root.intoSubfolder = checked; }
                }

                LoafSwitch {
                    Layout.fillWidth: true
                    label: qsTr("Open destination folder when done")
                    checked: root.openDestination
                    onToggled: function (checked) { root.openDestination = checked; }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 4

                    Text {
                        text: qsTr("Password (if encrypted)")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(12)
                        font.family: theme.fontFamily
                    }

                    LoafTextField {
                        id: pwField
                        Layout.fillWidth: true
                        echoMode: TextInput.Password
                        placeholderText: qsTr("Optional")
                        onAccepted: root.submit()
                    }
                }

                Item { Layout.fillHeight: true }
            }
        }

        ArchiveDirectoryTree {
            id: tree
            Layout.fillWidth: true
            Layout.preferredWidth: 430
            Layout.preferredHeight: Math.max(160, Math.min(300, (typeof window !== "undefined" && window ? window.height : 720) - 280))
            folders.onFolder_chosen: function (path) {
                destField.text = path;
                root.revalidate(false);
            }
        }
    }

    Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        font.pixelSize: theme.fs(12)
        font.family: theme.fontFamily
        color: (root.validation && root.validation.ok === true) ? theme.textMuted : theme.danger
        text: root.previewText()
    }

    footer: RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Item { Layout.fillWidth: true }

        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: root.close()
        }

        LoafButton {
            text: qsTr("Extract")
            icon: "archive"
            variant: "filled"
            enabled: root.canAccept
            onClicked: root.submit()
        }
    }
}
