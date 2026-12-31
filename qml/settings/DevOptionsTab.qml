import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// Dev Options: build and runtime facts, resets, folder shortcuts and the
// component gallery. Hidden unless unlocked by clicking About five times.
ColumnLayout {
    id: root
    objectName: "devOptionsTab"

    property string searchQuery: ""

    // Build info from the updater status file; commit lands here too.
    property var updateStatus: ({})
    // Tracked environment variables and folder paths (core.diagnostics_json).
    property var diagnostics: ({})
    readonly property bool hasDiagnostics: typeof core !== "undefined" && core
        && typeof core.diagnostics_json === "function"

    readonly property string version: updateStatus.version || Qt.application.version
    readonly property string commit: updateStatus.commit || ""
    readonly property string buildKind: updateStatus.build_kind || ""
    readonly property string channel: updateStatus.channel || ""
    readonly property string label: updateStatus.label || ""
    readonly property string configDir: diagnostics.config_dir || ""
    readonly property string dataDir: diagnostics.data_dir || ""
    readonly property string cacheDir: diagnostics.cache_dir || ""

    readonly property string qtVersion: (typeof nativeBridge !== "undefined" && nativeBridge
        && nativeBridge.qtVersion !== undefined) ? String(nativeBridge.qtVersion) : ""
    readonly property string renderer: {
        if (typeof nativeBridge !== "undefined" && nativeBridge
                && nativeBridge.renderer !== undefined && String(nativeBridge.renderer).length > 0)
            return String(nativeBridge.renderer);
        return graphicsApiName(GraphicsInfo.api);
    }
    readonly property string deviceType: (typeof core !== "undefined" && core && core.device_type)
        ? String(core.device_type) : ""
    readonly property string deviceLabel: deviceType.length > 0
        ? deviceType.charAt(0).toUpperCase() + deviceType.slice(1) : qsTr("Unknown")

    function graphicsApiName(api) {
        switch (api) {
        case GraphicsInfo.Software: return qsTr("Software");
        case GraphicsInfo.OpenGL: return qsTr("OpenGL");
        case GraphicsInfo.Vulkan: return qsTr("Vulkan");
        case GraphicsInfo.Metal: return qsTr("Metal");
        case GraphicsInfo.Direct3D11: return qsTr("Direct3D 11");
        case GraphicsInfo.Direct3D12: return qsTr("Direct3D 12");
        case GraphicsInfo.OpenVG: return qsTr("OpenVG");
        case GraphicsInfo.Null: return qsTr("Null");
        default: return qsTr("Unknown");
        }
    }

    readonly property string buildKindLabel: {
        switch (buildKind) {
        case "debug": return qsTr("Debug");
        case "local": return qsTr("Local build");
        case "nightly": return qsTr("Nightly");
        case "release": return qsTr("Release");
        default: return label.length > 0 ? label : version;
        }
    }

    readonly property var flags: {
        var f = [];
        function add(name, on) { f.push({ label: name, on: !!on }); }
        var nb = (typeof nativeBridge !== "undefined") ? nativeBridge : null;
        add("Admin", nb && nb.isAdmin);
        add("Portal only", nb && nb.portalOnly);
        add("New window", nb && nb.newWindowOnly);
        add("Alpha buffer", nb && nb.alphaBuffer);
        add("Power saver", nb && nb.powerSaver);
        add("Low power", theme.lowPower);
        add("Software rendering", theme.softwareRendering);
        add("Reduce motion", theme.reduceMotionSetting);
        add("Low-end hardware", (typeof core !== "undefined" && core) ? core.low_end_hardware : false);
        return f;
    }

    readonly property var envEntries: {
        var env = diagnostics.env || {};
        var out = [];
        for (var key in env)
            out.push(key + "=" + env[key]);
        out.sort();
        return out;
    }

    readonly property var infoRows: [
        { label: qsTr("Version"), value: version, note: qsTr("From the running binary") },
        { label: qsTr("Build type"), value: buildKindLabel, note: "" },
        { label: qsTr("Commit"), value: commit.length > 0 ? commit : qsTr("Unknown"), note: "" },
        { label: qsTr("Channel"), value: channel.length > 0 ? channel : "unknown", note: "" },
        { label: qsTr("Qt version"), value: qtVersion.length > 0 ? qtVersion : qsTr("Unknown"), note: "" },
        { label: qsTr("Renderer"), value: renderer, note: qsTr("Scene graph backend in use") },
        { label: qsTr("Device type"), value: deviceLabel, note: "" },
        { label: qsTr("Platform"), value: platformName(), note: "" }
    ]

    function platformName() {
        var env = diagnostics.env || {};
        if (env.QT_QPA_PLATFORM)
            return env.QT_QPA_PLATFORM;
        return qsTr("Unknown");
    }

    function refreshInfo() {
        if (typeof core === "undefined" || !core)
            return;
        try {
            updateStatus = JSON.parse(core.update_status_json() || "{}");
        } catch (e) { /* keep the last known status */ }
        if (typeof core.diagnostics_json === "function") {
            try {
                diagnostics = JSON.parse(core.diagnostics_json() || "{}");
            } catch (e) { /* keep the last known diagnostics */ }
        }
    }

    Component.onCompleted: refreshInfo()
    onVisibleChanged: if (visible) refreshInfo()

    function openFolder(path) {
        if (!path || path.length === 0)
            return;
        if (typeof core !== "undefined" && core)
            core.open_uri(encodeURI("file://" + path));
    }

    function activeFlagNames() {
        var names = [];
        for (var i = 0; i < flags.length; ++i) {
            if (flags[i].on)
                names.push(flags[i].label);
        }
        return names;
    }

    function diagnosticsText() {
        var lines = [
            "Loaf " + version + " (" + buildKindLabel + ")",
            "Generated: " + new Date().toISOString(),
            "Commit: " + (commit.length > 0 ? commit : "unknown"),
            "Channel: " + (channel.length > 0 ? channel : "unknown"),
            "Qt: " + (qtVersion.length > 0 ? qtVersion : "unknown"),
            "Renderer: " + renderer,
            "Device: " + deviceLabel,
            "Platform: " + platformName(),
            "Flags: " + activeFlagNames().join(", "),
            "Low power setting: " + theme.lowPowerSetting + " (" + (theme.lowPower ? "on" : "off") + ")",
            "",
            qsTr("Environment:"),
        ];
        for (var i = 0; i < envEntries.length; ++i)
            lines.push("  " + envEntries[i]);
        if (configDir.length > 0)
            lines.push(qsTr("Config folder: ") + configDir);
        if (dataDir.length > 0)
            lines.push(qsTr("Data folder: ") + dataDir);
        if (cacheDir.length > 0)
            lines.push(qsTr("Cache folder: ") + cacheDir);
        return lines.join("\n");
    }

    function copyDiagnostics() {
        if (typeof nativeBridge !== "undefined" && nativeBridge)
            nativeBridge.setClipboardText(diagnosticsText());
        if (typeof window !== "undefined" && window && typeof window.toast === "function")
            window.toast("info", qsTr("Diagnostics copied"));
    }

    function resetUpdateNotes() {
        if (typeof core !== "undefined" && core)
            core.set_setting("seenUpdateNotes", "");
        if (typeof window !== "undefined" && window) {
            if (typeof window.maybeShowUpdateNotes === "function")
                window.maybeShowUpdateNotes();
            if (typeof window.toast === "function")
                window.toast("info", qsTr("Update notes reset"));
        }
    }

    function matches(keywords) {
        if (!searchQuery || searchQuery.trim().length === 0) return true;
        var q = searchQuery.toLowerCase().trim();
        var parts = q.split(/\s+/);
        var kw = keywords.toLowerCase();
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0 && kw.indexOf(parts[i]) === -1)
                return false;
        }
        return true;
    }

    readonly property bool matchAll: matches("dev options developer debug build commit qt renderer version device flags environment low power reset update notes config folder logs gallery components diagnostics copy")
    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? (matchAll ? 1 : 0) : 0

    Layout.fillWidth: true
    spacing: 16

    SettingCard {
        visible: root.matchAll
        title: qsTr("Dev Options")
        subtitle: qsTr("Hidden until unlocked from the About tab")
        icon: "terminal-window"

        SettingRow {
            icon: "terminal-window"
            title: qsTr("Developer options")
            subtitle: qsTr("Click About Loaf five times to unlock. Turn off to hide this tab and lock it again.")

            LoafSwitch {
                id: devSwitch
                objectName: "devOptionsSwitch"
                checked: theme.devOptionsUnlocked
                onToggled: function(checked) {
                    if (!checked)
                        theme.devOptionsUnlocked = false;
                    else
                        theme.devOptionsUnlocked = true;
                }
            }

            Connections {
                target: theme
                function onDevOptionsUnlockedChanged() {
                    if (devSwitch.checked !== theme.devOptionsUnlocked)
                        devSwitch.checked = theme.devOptionsUnlocked;
                }
            }
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Build")
        icon: "package"

        Repeater {
            model: root.infoRows.slice(0, 4)

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 0
                required property var modelData
                required property int index

                SettingRow {
                    title: modelData.label
                    subtitle: modelData.note
                    Text {
                        text: modelData.value
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        font.family: theme.monoFont
                        elide: Text.ElideMiddle
                        Layout.maximumWidth: 320
                    }
                }

                SettingDivider { visible: index < 3 }
            }
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Runtime")
        icon: "monitor"
        subtitle: qsTr("Renderer, device type and the flags Loaf sees")

        Repeater {
            model: root.infoRows.slice(4)

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                spacing: 0
                required property var modelData
                required property int index

                SettingRow {
                    title: modelData.label
                    subtitle: modelData.note
                    Text {
                        text: modelData.value
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                        font.family: theme.monoFont
                        elide: Text.ElideMiddle
                        Layout.maximumWidth: 320
                    }
                }

                SettingDivider { visible: index < 3 }
            }
        }

        SettingDivider { }

        Text {
            text: qsTr("Active flags")
            color: theme.textMain
            font.pixelSize: theme.fs(13)
            font.bold: true
            font.weight: theme.fw(true)
            Layout.topMargin: 12
        }

        Flow {
            Layout.fillWidth: true
            Layout.topMargin: 8
            spacing: 8

            Repeater {
                model: root.flags

                Rectangle {
                    required property var modelData
                    radius: theme.pillRadius(width, height)
                    color: modelData.on ? theme.primaryContainer : theme.surfaceContainerHighest
                    implicitHeight: 26
                    implicitWidth: flagTxt.implicitWidth + 18

                    Text {
                        id: flagTxt
                        anchors.centerIn: parent
                        text: modelData.label
                        color: modelData.on ? theme.primaryContainerFg : theme.textMuted
                        font.pixelSize: theme.fs(11)
                    }
                }
            }
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Power")
        icon: "battery-charging"
        subtitle: qsTr("Force low power over the automatic choice")

        SettingRow {
            icon: "battery-charging"
            title: qsTr("Force low power")
            subtitle: theme.lowPower
                ? qsTr("Low power is active, effects are off")
                : qsTr("Auto follows the power-saver profile, software rendering and low-end hardware")

            LoafSwitch {
                id: lowPowerSwitch
                checked: theme.lowPowerSetting === "on"
                onToggled: function(checked) { theme.lowPowerSetting = checked ? "on" : "off" }
            }

            Connections {
                target: theme
                function onLowPowerSettingChanged() {
                    if (lowPowerSwitch.checked !== (theme.lowPowerSetting === "on"))
                        lowPowerSwitch.checked = (theme.lowPowerSetting === "on");
                }
            }
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Environment")
        icon: "info"
        subtitle: qsTr("Variables that change how Loaf starts")

        Text {
            Layout.fillWidth: true
            visible: root.envEntries.length === 0
            text: root.hasDiagnostics
                ? qsTr("No tracked variables are set.")
                : qsTr("This build has no diagnostics interface. Rebuild Loaf to see the environment list.")
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            wrapMode: Text.Wrap
        }

        Text {
            Layout.fillWidth: true
            visible: root.envEntries.length > 0
            text: root.envEntries.join("\n")
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.monoFont
            wrapMode: Text.NoWrap
            textFormat: Text.PlainText
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Resets")
        icon: "arrow-counter-clockwise"
        subtitle: qsTr("Re-run what Loaf has already shown")

        SettingRow {
            icon: "arrow-counter-clockwise"
            title: qsTr("Reset update notes")
            subtitle: qsTr("Shows the What's new notes again after the next check")

            LoafButton {
                text: qsTr("Reset")
                icon: "arrow-counter-clockwise"
                variant: "tonal"
                onClicked: root.resetUpdateNotes()
            }
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Folders")
        icon: "folder-open"
        subtitle: qsTr("Where Loaf keeps settings, data and caches")

        SettingRow {
            icon: "folder-open"
            title: qsTr("Configuration folder")
            subtitle: root.configDir.length > 0 ? root.configDir : qsTr("Path not available on this build")

            LoafButton {
                text: qsTr("Open")
                icon: "folder-open"
                variant: "tonal"
                onClicked: root.openFolder(root.configDir)
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "folder-open"
            title: qsTr("Logs")
            subtitle: qsTr("Loaf writes nothing to disk; run it with loaf -v from a terminal to see messages")
        }
    }

    SettingCard {
        visible: root.matchAll
        title: qsTr("Component gallery")
        icon: "shapes"
        subtitle: qsTr("Every Loaf component in its states, in one window")

        SettingRow {
            icon: "shapes"
            title: qsTr("Design components")
            subtitle: qsTr("Buttons, toggles, fields, cards, tooltips and dialogs")

            LoafButton {
                text: qsTr("Open gallery")
                icon: "shapes"
                variant: "tonal"
                onClicked: gallery.open()
            }
        }

        SettingDivider { }

        SettingRow {
            icon: "copy"
            title: qsTr("Copy diagnostics")
            subtitle: qsTr("Build, Qt, renderer, flags and environment as plain text")

            LoafButton {
                text: qsTr("Copy")
                icon: "copy"
                variant: "tonal"
                onClicked: root.copyDiagnostics()
            }
        }
    }

    DevGallery {
        id: gallery
        objectName: "devGallery"
    }
}