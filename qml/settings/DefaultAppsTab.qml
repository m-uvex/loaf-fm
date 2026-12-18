import QtQuick
import QtQuick.Layouts
import app.loaf

ColumnLayout {
    id: root

    property string searchQuery: ""

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var parts = q.split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1) {
                return false;
            }
        }
        return true;
    }

    readonly property bool matchDefaultApps: matches("default apps applications folders directories text txt plain text png images image file type mime formats")
    readonly property bool matchTerminal: matches("terminal emulator console shell kitty ghostty foot alacritty wezterm konsole default apps")
    readonly property bool matchFolder: matches("folder folders directories directory open with default app file manager editor zed code")
    readonly property bool matchSgdb: matches("steamgriddb steam grid api key game covers bookshelf integrations")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchTerminal ? 1 : 0) + (matchFolder ? 1 : 0) + (matchDefaultApps ? 1 : 0) + (matchSgdb ? 1 : 0))
        : 0

    property var mimeTypeOptions: []
    // App lists per MIME type, filled one per frame by appFiller so the tab
    // opens instantly instead of scanning every type up front.
    property var appOptionsByMime: ({})
    property int fillIndex: 0
    property var folderAppOptions: []
    property string selectedFolderApp: ""
    property var terminalEmulatorOptions: []
    property string selectedTerminalEmulator: ""

    function loadAppOptions(mime) {
        var apps = [];
        try {
            apps = JSON.parse(core.apps_for_mime(mime) || "[]");
        } catch (e) {
            console.warn("Could not load default applications for " + mime + ": " + e);
        }
        var options = [{ value: "", label: qsTr("System default") }];
        var loaf = apps.filter(function(app) { return app.id === "loaf" || app.id.indexOf("loaf.") === 0; });
        var others = apps.filter(function(app) { return loaf.indexOf(app) < 0; });
        return options.concat(loaf.concat(others).map(function(app) {
            return { value: app.id, label: app.name, iconUrl: app.icon };
        }));
    }

    function loadDefaultAppSettings() {
        if (typeof core === "undefined" || !core)
            return;
        loadTerminalEmulatorSettings();
        loadFolderDefaultSettings();
        try {
            var types = JSON.parse(core.used_mime_types() || "[]");
            mimeTypeOptions = types.map(function(type) {
                return { mime: type.mime, label: type.label, icon: type.icon || "file", archive: !!type.archive };
            });
            fillIndex = 0;
            appFiller.start();
        } catch (e) {
            console.warn("Could not load supported file types: " + e);
            mimeTypeOptions = [];
        }
    }

    function loadFolderDefaultSettings() {
        folderAppOptions = loadAppOptions("inode/directory");
        selectedFolderApp = core.user_default_app_for_mime("inode/directory");
    }

    function saveFolderDefault(id) {
        if (id === "") {
            if (core.clear_default_mime_app("inode/directory"))
                selectedFolderApp = "";
        } else if (core.set_default_mime_app("inode/directory", id)) {
            selectedFolderApp = core.user_default_app_for_mime("inode/directory");
        }
    }

    function loadTerminalEmulatorSettings() {
        var options = [{ value: "", label: qsTr("System default") }];
        try {
            var installed = JSON.parse(core.available_terminal_options_json() || "[]");
            options = options.concat(installed);
        } catch (e) {
            console.warn("Could not load installed terminal emulators: " + e);
        }
        selectedTerminalEmulator = core.get_setting("preferredTerminal");
        if (selectedTerminalEmulator.length > 0
                && !options.some(function(option) { return option.value === selectedTerminalEmulator; })) {
            options.push({
                value: selectedTerminalEmulator,
                label: qsTr("%1 (not installed)").arg(selectedTerminalEmulator)
            });
        }
        terminalEmulatorOptions = options;
    }

    function saveTerminalEmulator(name) {
        core.set_setting("preferredTerminal", name);
        selectedTerminalEmulator = name;
    }

    Component.onCompleted: Qt.callLater(loadDefaultAppSettings)

    Timer {
        id: appFiller
        interval: 1
        repeat: true
        onTriggered: {
            if (root.fillIndex >= root.mimeTypeOptions.length) { stop(); return; }
            var mime = root.mimeTypeOptions[root.fillIndex].mime;
            var next = Object.assign({}, root.appOptionsByMime);
            next[mime] = root.loadAppOptions(mime);
            root.appOptionsByMime = next;
            root.fillIndex++;
        }
    }

    Layout.fillWidth: true
    spacing: 16

    // Folders
    SettingCard {
        visible: root.matchFolder
        title: qsTr("Folders")
        subtitle: qsTr("Which app opens folders (for example, a code editor)")
        icon: "folder-open"

        SettingRow {
            visible: root.matchFolder
            icon: "folder-open"
            title: qsTr("Open folders with")
            subtitle: qsTr("Used when opening a folder with an app")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 320
                options: root.folderAppOptions
                value: root.selectedFolderApp
                placeholder: qsTr("System default")
                onSelected: function(id) { root.saveFolderDefault(id); }
            }
        }

        Text {
            visible: root.matchFolder
            Layout.fillWidth: true
            Layout.topMargin: 10
            wrapMode: Text.Wrap
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            text: qsTr("You can also right-click a folder and use Open With or Run Custom Command…")
        }
    }

    // Terminal
    SettingCard {
        visible: root.matchTerminal
        title: qsTr("Terminal")
        subtitle: qsTr("Used by Open in Terminal")
        icon: "terminal"

        SettingRow {
            visible: root.matchTerminal
            icon: "terminal"
            title: qsTr("Terminal emulator")
            subtitle: qsTr("Used by Open in Terminal")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 320
                options: root.terminalEmulatorOptions
                value: root.selectedTerminalEmulator
                placeholder: qsTr("System default")
                onSelected: function(name) { root.saveTerminalEmulator(name); }
            }
        }
    }

    // File types
    SettingCard {
        visible: root.matchDefaultApps
        title: qsTr("File Types")
        collapsible: true
        subtitle: qsTr("Which app opens each kind of file")
        icon: "app-window"

        Repeater {
            model: root.mimeTypeOptions

            SettingRow {
                id: mimeRow
                required property var modelData
                property var appOptions: root.appOptionsByMime[modelData.mime] || [{ value: "", label: qsTr("System default") }]
                property string userApp: core.user_default_app_for_mime(modelData.mime)
                readonly property string currentApp: userApp

                // Archive rows only matter when "Opening archives" hands
                // them to an app; Browse and Extract stay inside Loaf.
                visible: root.matchDefaultApps && (!modelData.archive || theme.archiveOpenAction === "open")

                function choose(id) {
                    var mime = modelData.mime;
                    if (id === "") {
                        if (core.clear_default_mime_app(mime))
                            userApp = "";
                    } else if (core.set_default_mime_app(mime, id)) {
                        userApp = core.user_default_app_for_mime(mime);
                    }
                }

                icon: modelData.icon
                title: modelData.label
                subtitle: modelData.mime

                LoafSelect {
                    Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 320
                    options: mimeRow.appOptions
                    value: mimeRow.currentApp
                    placeholder: qsTr("System default")
                    onSelected: function(id) { mimeRow.choose(id); }
                }
            }
        }

        Text {
            visible: root.matchDefaultApps
            Layout.fillWidth: true
            Layout.topMargin: 10
            wrapMode: Text.Wrap
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            text: qsTr("Less common types show up here once you open one in Loaf.")
        }
    }

    // Integrations
    SettingCard {
        visible: root.matchSgdb
        title: qsTr("Integrations")
        subtitle: qsTr("Online services Loaf can use for metadata")
        icon: "game-controller"

        SettingRow {
            visible: root.matchSgdb
            icon: "game-controller"
            title: qsTr("SteamGridDB API key")
            subtitle: qsTr("Game covers and names for Bookshelf view. Optional")

            LoafTextField {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 320
                placeholderText: qsTr("Paste API key")
                text: core.get_setting("sgdbApiKey")
                echoMode: TextInput.Password
                onTextEdited: core.set_setting("sgdbApiKey", text.trim())
                onEditingFinished: core.set_setting("sgdbApiKey", text.trim())
            }
        }
    }
}
