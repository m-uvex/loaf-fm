import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Binary inspector for a Loaf tab: the ELF header at a glance and a
// searchable, paginated view of the symbol tables, with Rust and C++
// names demangled. A binary is never edited, so this view is read-only.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""

    property var overview: ({})
    property var page: ({})
    property string table: "symtab"
    property string filter: "all"
    property string order: "address"
    property string query: ""
    property int offset: 0
    readonly property int pageSize: 500

    readonly property bool hasSymtab: (overview.symtab_count || 0) > 0
    readonly property var rows: page.rows || []
    readonly property int firstShown: page.total > 0 ? offset + 1 : 0
    readonly property int lastShown: Math.min(offset + pageSize, page.total || 0)

    function load(f) {
        file = f;
        overview = JSON.parse(core.binary_open(root.path));
        table = hasSymtab ? "symtab" : "dynsym";
        filter = "all";
        order = "address";
        query = "";
        searchField.text = "";
        offset = 0;
        refresh();
    }
    function focusEditor() { searchField.forceActiveFocus(); }
    function save() { return true; }
    function reload() { load(file); }

    function refresh() {
        page = JSON.parse(core.binary_symbols(root.path, table, filter, order, query, offset, pageSize));
    }
    // Any control change restarts from the first page.
    function restart() { offset = 0; refresh(); }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            icon: "binary"
            title: root.overview.ok ? (root.overview.elf_type || "") : root.file.name
            subtitle: root.overview.ok
                ? (root.overview.class + " · " + root.overview.machine)
                : (root.file.name || "")
        }

        // Controls: table, filter, sort, search. Wraps on narrow panes.
        Flow {
            Layout.fillWidth: true
            spacing: 10

            LoafSegmented {
                options: [
                    { value: "symtab", label: hasSymtab ? qsTr("Symbols") : qsTr("Symbols (none)") },
                    { value: "dynsym", label: qsTr("Imports/Exports") }
                ]
                value: root.table
                onSelected: (v) => { if (v !== root.table) { root.table = v; root.restart(); } }
            }
            LoafSegmented {
                options: [
                    { value: "all", label: qsTr("All") },
                    { value: "func", label: qsTr("Functions") },
                    { value: "object", label: qsTr("Objects") },
                    { value: "import", label: qsTr("Imports") },
                    { value: "export", label: qsTr("Exports") }
                ]
                value: root.filter
                onSelected: (v) => { if (v !== root.filter) { root.filter = v; root.restart(); } }
            }
            LoafSegmented {
                options: [
                    { value: "address", label: qsTr("Address") },
                    { value: "name", label: qsTr("Name") },
                    { value: "size", label: qsTr("Size") }
                ]
                value: root.order
                onSelected: (v) => { if (v !== root.order) { root.order = v; root.restart(); } }
            }
            LoafTextField {
                id: searchField
                // Flow ignores Layout members, so size it directly.
                width: 220
                placeholderText: qsTr("Search symbols")
                onTextChanged: searchDelay.restart()
            }
        }

        // Could not read the file at all.
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: !root.overview.ok
            spacing: 8
            LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "warning"; size: 36; color: theme.textMuted }
            Text {
                Layout.alignment: Qt.AlignHCenter
                text: root.overview.error || qsTr("Not an ELF binary")
                color: theme.textMuted
                font.pixelSize: theme.fs(13)
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainerLow
            clip: true
            visible: root.overview.ok

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                // The ELF header, as a row of facts.
                GridLayout {
                    Layout.margins: 14
                    Layout.fillWidth: true
                    columns: Math.max(1, Math.floor(width / 240))
                    columnSpacing: 18
                    rowSpacing: 6

                    Repeater {
                        model: {
                            var o = root.overview;
                            var facts = [];
                            if (o.elf_type) facts.push([qsTr("Type"), o.elf_type]);
                            if (o.machine) facts.push([qsTr("Machine"), o.machine]);
                            if (o.endianness) facts.push([qsTr("Format"), o.class + ", " + o.endianness]);
                            if (o.entry && o.entry !== "0x0") facts.push([qsTr("Entry point"), o.entry]);
                            if (o.interpreter) facts.push([qsTr("Interpreter"), o.interpreter]);
                            if (o.build_id) facts.push([qsTr("Build ID"), o.build_id]);
                            if (o.abi) facts.push([qsTr("ABI"), o.abi]);
                            facts.push([qsTr("Size"), formatBytes(o.size)]);
                            facts.push([qsTr("Symbols"), (o.symtab_count || 0) + " + " + (o.dynsym_count || 0) + " " + qsTr("dynamic")]);
                            facts.push([qsTr("Sections"), o.section_count || 0]);
                            facts.push([qsTr("Program headers"), o.program_headers || 0]);
                            return facts;
                        }
                        delegate: RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 8
                            Text {
                                text: modelData[0]
                                color: theme.textMuted
                                font.pixelSize: theme.fs(12)
                            }
                            Text {
                                Layout.fillWidth: true
                                text: modelData[1]
                                color: theme.textMain
                                font.pixelSize: theme.fs(12)
                                elide: Text.ElideMiddle
                                font.family: theme.monoFont
                                textFormat: Text.PlainText
                            }
                        }
                    }
                }

                // Column headings for the symbol table.
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 32
                    color: theme.surfaceContainerHigh

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        spacing: 0

                        Text {
                            width: 106
                            height: parent.height
                            verticalAlignment: Text.AlignVCenter
                            text: qsTr("Address")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                        }
                        Text {
                            width: parent.width - 106 - 84 - 120
                            height: parent.height
                            verticalAlignment: Text.AlignVCenter
                            text: qsTr("Symbol")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                        }
                        Text {
                            width: 84
                            height: parent.height
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignRight
                            text: qsTr("Size")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                        }
                        Text {
                            width: 120
                            height: parent.height
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignRight
                            text: qsTr("Kind")
                            color: theme.textMuted
                            font.pixelSize: theme.fs(11)
                            font.bold: true
                        }
                    }
                }

                ListView {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {}
                    model: root.rows

                    // Nothing to show: stripped binary or no search match.
                    ColumnLayout {
                        anchors.centerIn: parent
                        visible: list.count === 0
                        spacing: 8
                        LoafIcon { Layout.alignment: Qt.AlignHCenter; name: "binary"; size: 36; color: theme.textMuted }
                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: root.query.length > 0
                                ? qsTr("No symbols match “%1”").arg(root.query)
                                : (table === "symtab" && !hasSymtab
                                   ? qsTr("No symbol table — this binary is stripped; try Imports/Exports")
                                   : qsTr("No symbols"))
                            color: theme.textMuted
                            font.pixelSize: theme.fs(13)
                        }
                    }

                    delegate: ColumnLayout {
                        readonly property var sym: modelData
                        width: ListView.view.width
                        spacing: 0

                        Row {
                            Layout.fillWidth: true
                            Layout.leftMargin: 14
                            Layout.rightMargin: 14
                            Layout.topMargin: 7
                            spacing: 0

                            Text {
                                width: 106
                                text: sym.address
                                color: theme.textMuted
                                font.family: theme.monoFont
                                font.pixelSize: theme.fs(12)
                            }
                            Item {
                                width: parent.width - 106 - 84 - 120
                                height: symText.implicitHeight

                                Text {
                                    id: symText
                                    width: parent.width
                                    text: sym.demangled || sym.name
                                    color: theme.textMain
                                    font.family: theme.monoFont
                                    font.pixelSize: theme.fs(12)
                                    elide: Text.ElideMiddle
                                    textFormat: Text.PlainText
                                    ToolTip.visible: sym.demangled ? symArea.containsMouse : false
                                    ToolTip.delay: 400
                                    ToolTip.text: sym.demangled ? sym.name : ""
                                }
                                MouseArea {
                                    id: symArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    // Click copies the raw symbol, which is
                                    // what greps and debuggers want.
                                    onClicked: {
                                        nativeBridge.setClipboardText(sym.name);
                                        window.toast("info", qsTr("Copied symbol"));
                                    }
                                }
                            }
                            Text {
                                width: 84
                                horizontalAlignment: Text.AlignRight
                                text: sym.size > 0 ? formatBytes(sym.size) : ""
                                color: theme.textMuted
                                font.family: theme.monoFont
                                font.pixelSize: theme.fs(12)
                            }
                            Text {
                                width: 120
                                horizontalAlignment: Text.AlignRight
                                text: sym.kind + (sym.bind === "GLOBAL" ? "" : " " + sym.bind)
                                color: sym.kind === "FUNC" ? theme.primary : theme.textMuted
                                font.pixelSize: theme.fs(11)
                                elide: Text.ElideRight
                            }
                        }

                        Text {
                            visible: sym.demangled
                            Layout.leftMargin: 14 + 106
                            Layout.rightMargin: 14
                            Layout.bottomMargin: 6
                            Layout.fillWidth: true
                            text: sym.demangled ? sym.name : ""
                            color: theme.textMuted
                            opacity: 0.7
                            font.family: theme.monoFont
                            font.pixelSize: theme.fs(10)
                            elide: Text.ElideMiddle
                            textFormat: Text.PlainText
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.leftMargin: 14
                            Layout.rightMargin: 14
                            Layout.preferredHeight: 1
                            color: theme.outline
                            opacity: 0.4
                        }
                    }
                }

                // Pagination footer.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.margins: 10
                    spacing: 10

                    Text {
                        Layout.fillWidth: true
                        text: (page.total || 0) > 0
                            ? qsTr("Showing %1–%2 of %3").arg(firstShown).arg(lastShown).arg(page.total)
                            : ""
                        color: theme.textMuted
                        font.pixelSize: theme.fs(12)
                    }
                    LoafButton {
                        text: qsTr("Previous")
                        variant: "tonal"
                        enabled: root.offset > 0
                        onClicked: { root.offset = Math.max(0, root.offset - root.pageSize); root.refresh(); }
                    }
                    LoafButton {
                        text: qsTr("Next")
                        variant: "tonal"
                        enabled: root.lastShown < (page.total || 0)
                        onClicked: { root.offset += root.pageSize; root.refresh(); }
                    }
                }
            }
        }
    }

    Timer {
        id: searchDelay
        interval: 250
        onTriggered: {
            var text = searchField.text.trim();
            if (text !== root.query) {
                root.query = text;
                root.restart();
            }
        }
    }

    function formatBytes(n) {
        if (n >= 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MB";
        if (n >= 1024) return (n / 1024).toFixed(1) + " KB";
        return "" + n + " B";
    }
}
