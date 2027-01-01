import QtQuick
import QtQuick.Layouts
import app.loaf
import "components"

LoafDialog {
    id: root

    property var sourcePaths: []
    property var defaults: ({})
    property var validation: ({})
    property string formatValue: "zip"
    property bool encryptArchive: false
    property bool openDestination: false

    readonly property bool encryptionAvailable: (formatValue === "zip" || formatValue === "7z")
        && defaults.supportsEncryption === true
    readonly property bool passwordMismatch: encryptArchive && pwRepeat.text.length > 0 && pwRepeat.text !== pwField.text
    readonly property bool passwordValid: !encryptionAvailable || !encryptArchive
        || (pwField.text.length > 0 && pwField.text === pwRepeat.text)
    readonly property bool canAccept: !!(validation && validation.ok === true) && passwordValid

    title: qsTr("Compress Files")
    dialogWidth: 820

    function openFor(paths) {
        sourcePaths = paths || [];
        var raw = core.archive_compress_defaults(JSON.stringify(sourcePaths), theme.showAdvancedArchives);
        try { defaults = JSON.parse(raw || "{}"); } catch (e) { defaults = {}; }
        formatValue = String(defaults.defaultFormat || "zip");
        nameField.text = String(defaults.defaultName || "Archive");
        destField.text = String(defaults.defaultDestDir || "");
        encryptArchive = false;
        pwField.text = "";
        pwRepeat.text = "";
        openDestination = false;
        var showHidden = typeof window !== "undefined" && window && window.activePane && window.activePane.engine
            ? !!window.activePane.engine.show_hidden : false;
        tree.folders.initialize(core.user_dir("HOME"), core.drives_json || "[]", showHidden, true);
        revalidate(true);
        open();
    }

    function effectiveFormat() {
        return (formatValue === "zip" && encryptionAvailable && encryptArchive) ? "zip_encrypted" : formatValue;
    }

    function revalidate(revealTree) {
        var raw = core.validate_archive_destination(
            destField.text,
            nameField.text,
            effectiveFormat(),
            true,
            JSON.stringify(sourcePaths)
        );
        try { validation = JSON.parse(raw || "{}"); } catch (e) { validation = {}; }
        if (revealTree && validation && validation.pickerStartDir)
            tree.folders.reveal(String(validation.pickerStartDir));
    }

    function summaryText() {
        var count = Number((defaults && defaults.itemCount) || 0);
        if (count === 1)
            return String((defaults && defaults.firstName) || "");
        var parentName = String((defaults && defaults.parentName) || "");
        return parentName.length > 0
            ? qsTr("%n item(s) from %1", "", count).arg(parentName)
            : qsTr("%n item(s)", "", count);
    }

    function previewText() {
        if (!validation || validation.ok !== true)
            return theme.resolveRustMessage(String((validation && validation.error) || ""));
        var text = qsTr("Will create %1").arg(String(validation.resolvedPath || ""));
        if (validation.willCreateDir === true)
            text += qsTr(" · folder will be created");
        else if (validation.renamed === true)
            text += qsTr(" · name adjusted to avoid overwrite");
        return text;
    }

    function submit() {
        revalidate(false);
        if (!canAccept)
            return;
        var pathsJson = JSON.stringify(sourcePaths);
        var dst = String(validation.resolvedDir || destField.text.trim());
        var name = nameField.text.trim();
        var fmt = effectiveFormat();
        var pw = (encryptionAvailable && encryptArchive) ? pwField.text : "";
        var openAfter = openDestination;
        close();
        core.compress_to(pathsJson, dst, name, fmt, pw, openAfter);
    }

    onOpened: {
        nameField.forceActiveFocus();
        nameField.selectAll();
    }
    onAboutToHide: tree.folders.clear()

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 6

        Text {
            text: qsTr("Save In")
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
                if (text.indexOf("mtp:") !== 0)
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
            Layout.preferredWidth: 320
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
                    text: root.summaryText()
                    textFormat: Text.PlainText
                    color: theme.textMuted
                    font.pixelSize: theme.fs(12)
                    font.family: theme.fontFamily
                    elide: Text.ElideMiddle
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    LoafTextField {
                        id: nameField
                        Layout.fillWidth: true
                        placeholderText: qsTr("Archive name")
                        onTextEdited: root.revalidate(false)
                        onAccepted: root.submit()
                    }

                    LoafSelect {
                        Layout.preferredWidth: 132
                        options: (root.defaults && root.defaults.formats) || []
                        value: root.formatValue
                        accessibleName: qsTr("Archive format")
                        onSelected: function (value) {
                            root.formatValue = value;
                            if (value !== "zip" && value !== "7z") {
                                root.encryptArchive = false;
                                pwField.text = "";
                                pwRepeat.text = "";
                            }
                            root.revalidate(false);
                        }
                    }
                }

                LoafSwitch {
                    visible: root.encryptionAvailable
                    Layout.fillWidth: true
                    label: qsTr("Protect with password")
                    checked: root.encryptArchive
                    onToggled: function (checked) {
                        root.encryptArchive = checked;
                        if (!checked) {
                            pwField.text = "";
                            pwRepeat.text = "";
                        }
                        root.revalidate(false);
                    }
                }

                ColumnLayout {
                    visible: root.encryptionAvailable && root.encryptArchive
                    Layout.fillWidth: true
                    spacing: 6

                    LoafTextField {
                        id: pwField
                        Layout.fillWidth: true
                        echoMode: TextInput.Password
                        placeholderText: qsTr("Password")
                        onAccepted: pwRepeat.forceActiveFocus()
                    }

                    LoafTextField {
                        id: pwRepeat
                        Layout.fillWidth: true
                        echoMode: TextInput.Password
                        placeholderText: qsTr("Repeat password")
                        onAccepted: root.submit()
                    }

                    Text {
                        visible: root.passwordMismatch
                        text: qsTr("The passwords don't match")
                        color: theme.danger
                        font.pixelSize: theme.fs(11)
                        font.family: theme.fontFamily
                    }
                }

                LoafSwitch {
                    Layout.fillWidth: true
                    label: qsTr("Open destination folder when done")
                    checked: root.openDestination
                    onToggled: function (checked) { root.openDestination = checked; }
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
            text: qsTr("Compress")
            icon: "file-archive"
            variant: "filled"
            enabled: root.canAccept
            onClicked: root.submit()
        }
    }
}
