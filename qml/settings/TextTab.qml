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

    readonly property bool matchFontChoice: matches(qsTr("font chooser typography typeface opendyslexic dyslexic google flex sans system custom family monospace weight accessibility header heading title"))
    readonly property bool matchTextScale: matches("text size font scale scaling accessibility larger zoom")
    readonly property bool matchLanguage: matches(qsTr("language locale translation") + " "
        + languageOptions.map(function(o) { return o.label; }).join(" "))

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchFontChoice ? 1 : 0) + (matchTextScale ? 1 : 0) + (matchLanguage ? 1 : 0))
        : 0
    property string languagesJson: core.available_languages() || "[]"
    readonly property var languageOptions: [{ value: "", label: qsTr("System default") }].concat(JSON.parse(languagesJson))

    // A download may land while this page is open.
    Timer {
        interval: 2000
        repeat: true
        running: root.visible
        onTriggered: root.languagesJson = core.available_languages() || "[]"
    }

    Layout.fillWidth: true
    spacing: 16

    // Fonts
    SettingCard {
        visible: root.matchFontChoice || root.matchTextScale
        title: qsTr("Fonts")
        subtitle: qsTr("Interface typeface, monospace font, weight and size")
        icon: "text-aa"

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-t"
            title: qsTr("Font chooser")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "system", label: qsTr("System"), shortLabel: qsTr("System") },
                    { value: "google_flex", label: qsTr("Google Flex Sans"), shortLabel: qsTr("Flex") },
                    { value: "opendyslexic", label: qsTr("OpenDyslexic"), shortLabel: qsTr("Dyslexic") },
                    { value: "custom", label: qsTr("Custom"), shortLabel: qsTr("Custom") }
                ]
                value: theme.fontChoice
                onSelected: function(v) { theme.fontChoice = v; }
            }
        }

        SettingRow {
            visible: root.matchFontChoice && theme.fontChoice === "custom"
            icon: "text-aa"
            title: qsTr("Custom font family")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                accessibleName: qsTr("Custom font family")
                options: (theme.fontChoice === "custom" && typeof nativeBridge !== "undefined" && nativeBridge)
                    ? [{ value: "", label: qsTr("System Default") }].concat(
                        nativeBridge.systemFontFamilies().map(function (f) { return { value: f, label: f }; })
                      )
                    : [{ value: "", label: qsTr("System Default") }]
                value: theme.customFontFamily
                onSelected: function(v) { theme.customFontFamily = v; }
            }
        }

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "code"
            title: qsTr("Monospace font")
            subtitle: qsTr("Used for paths, checksums and commands")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                accessibleName: qsTr("Monospace font")
                options: (typeof nativeBridge !== "undefined" && nativeBridge)
                    ? [{ value: "", label: qsTr("System Monospace") }].concat(
                        nativeBridge.monospaceFontFamilies().map(function (f) { return { value: f, label: f }; })
                      )
                    : [{ value: "", label: qsTr("System Monospace") }]
                value: theme.monoFontFamily
                onSelected: function(v) { theme.monoFontFamily = v; }
            }
        }

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-b"
            title: qsTr("Font weight")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 200
                to: 800
                stepSize: 100
                value: theme.fontWeight
                customValueText: theme.weightName(theme.fontWeight)
                accessibleName: qsTr("Font weight")
                onMoved: function(v) { theme.fontWeight = Math.round(v); }
            }
        }

        SettingDivider { visible: root.matchFontChoice && root.matchTextScale }

        SettingRow {
            visible: root.matchTextScale
            icon: "text-aa"
            title: qsTr("Text scaling")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0.85
                to: 1.30
                stepSize: 0.05
                value: theme.fontScaleSetting
                formatPercent: true
                accessibleName: qsTr("Text scaling")
                onMoved: function(v) { theme.fontScaleSetting = v; }
            }
        }

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-t"
            title: qsTr("Header font")
            subtitle: qsTr("Typeface for pane titles, section headings and dialog titles")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "inherit", label: qsTr("Same as body"), shortLabel: qsTr("Same") },
                    { value: "system", label: qsTr("System"), shortLabel: qsTr("System") },
                    { value: "google_flex", label: qsTr("Google Flex Sans"), shortLabel: qsTr("Flex") },
                    { value: "opendyslexic", label: qsTr("OpenDyslexic"), shortLabel: qsTr("Dyslexic") },
                    { value: "custom", label: qsTr("Custom"), shortLabel: qsTr("Custom") }
                ]
                value: theme.headerFontChoice
                onSelected: function(v) { theme.headerFontChoice = v; }
            }
        }

        SettingRow {
            visible: root.matchFontChoice && theme.headerFontChoice === "custom"
            icon: "text-aa"
            title: qsTr("Custom header font family")
            subtitle: qsTr("Pick any installed system font for headings")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                accessibleName: qsTr("Custom header font family")
                options: (theme.headerFontChoice === "custom" && typeof nativeBridge !== "undefined" && nativeBridge)
                    ? [{ value: "", label: qsTr("System Default") }].concat(
                        nativeBridge.systemFontFamilies().map(function (f) { return { value: f, label: f }; })
                      )
                    : [{ value: "", label: qsTr("System Default") }]
                value: theme.headerCustomFontFamily
                onSelected: function(v) { theme.headerCustomFontFamily = v; }
            }
        }

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-aa"
            title: qsTr("Header text scaling")
            subtitle: qsTr("Size of headings, independently of the main text")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0.85
                to: 1.40
                stepSize: 0.05
                value: theme.headerScaleSetting
                formatPercent: true
                accessibleName: qsTr("Header text scaling")
                onMoved: function(v) { theme.headerScaleSetting = v; }
            }
        }

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-b"
            title: qsTr("Header font weight")
            subtitle: qsTr("Boldness of pane titles and section headings")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 200
                to: 900
                stepSize: 100
                value: theme.headerFontWeight
                customValueText: theme.weightName(theme.headerFontWeight)
                accessibleName: qsTr("Header font weight")
                onMoved: function(v) { theme.headerFontWeight = Math.round(v); }
            }
        }
    }

    SettingCard {
        visible: root.matchLanguage
        title: qsTr("Language")
        icon: "translate"

        SettingRow {
            visible: true
            icon: "translate"
            title: qsTr("Interface language")
            subtitle: core.language_overridden_by_env() ? qsTr("Set by the LOAF_LANG environment variable") : ""

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                accessibleName: qsTr("Language")
                options: root.languageOptions
                value: core.language_overridden_by_env() ? core.effective_language() : theme.language
                enabled: !core.language_overridden_by_env()
                onSelected: function(v) {
                    theme.language = v;
                    core.set_language(v);
                }
            }
        }
    }
}
