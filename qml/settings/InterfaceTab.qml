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

    readonly property bool matchTheme: matches(qsTr("theme appearance light dark auto mode color scheme"))
    readonly property bool matchOpacity: matches(qsTr("background opacity panel backing transparency translucent translucency frosted blur appearance"))
    readonly property bool matchPalette: matches(qsTr("theme palette accent colors wallpaper catppuccin nord tokyonight gruvbox rosepine amber lavender violet ricing"))
    readonly property bool matchIconStyle: matches(qsTr("icon style vector phosphor system adwaita desktop theme custom installed papirus breeze"))
    readonly property bool matchIconWeight: matches(qsTr("phosphor weight variant thin light regular bold fill duotone stroke thickness"))
    readonly property bool matchIconColor: matches(qsTr("icon color colour tint colorize colorise accent monochrome folders files all none hue saturation"))
    readonly property bool matchOutlines: matches(qsTr("outline outlines border borders edge edges chrome intensity thickness stroke strength"))
    readonly property bool matchTopBar: matches(qsTr("top bar toolbar operations undo redo new tab new window path bar chips text breadcrumb"))
    readonly property bool matchThisPc: matches(qsTr("this pc computer hostname name label device system"))
    readonly property bool matchMenus: matches(qsTr("menus context menu right click sidebar customize places navigation layout minimal"))
    readonly property bool matchLanguage: matches(qsTr("language locale translation bahasa indonesia"))
    readonly property bool matchFontChoice: matches(qsTr("font chooser typography typeface opendyslexic dyslexic google flex sans system custom family monospace weight accessibility header heading title body text size scale"))

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchTheme ? 1 : 0) + (matchOpacity ? 1 : 0) + (matchOutlines ? 1 : 0) + (matchPalette ? 1 : 0)
            + (matchIconStyle ? 1 : 0) + (matchIconWeight ? 1 : 0) + (matchIconColor ? 1 : 0) + (matchTopBar ? 1 : 0)
            + (matchThisPc ? 1 : 0) + (matchMenus ? 1 : 0) + (matchLanguage ? 1 : 0) + (matchFontChoice ? 1 : 0))
        : 0
    readonly property var languageOptions: [{ value: "", label: qsTr("System default") }].concat(JSON.parse(core.available_languages() || "[]"))

    Layout.fillWidth: true
    spacing: 16

    // Category 1: Appearance
    SettingCard {
        visible: root.matchTheme || root.matchOpacity || root.matchOutlines || root.matchFontChoice
        title: qsTr("Appearance")
        subtitle: qsTr("Window colors, translucency, chrome outlines and typography")
        icon: "palette"

        SettingRow {
            visible: root.matchTheme
            icon: "circle-half"
            title: qsTr("Color scheme")
            subtitle: qsTr("Follow system preferences, or force dark or light theme")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    { value: "auto", label: qsTr("Auto"), icon: "circle-half" },
                    { value: "light", label: qsTr("Light"), icon: "sun" },
                    { value: "dark", label: qsTr("Dark"), icon: "moon" }
                ]
                value: theme.themeMode
                onSelected: function(v) { theme.themeMode = v; }
            }
        }

        SettingDivider { visible: root.matchTheme && root.matchOpacity }

        SettingRow {
            visible: root.matchOpacity
            icon: "drop"
            title: qsTr("Background opacity")
            subtitle: theme.lowPower
                ? qsTr("Disabled in low-power mode")
                : (theme.backgroundOpacity < 0.999 && !nativeBridge.alphaBuffer
                    ? qsTr("Restart Loaf to apply transparency")
                    : qsTr("Fades the window itself so the desktop shows through margins and gaps"))

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0.0
                to: 1.0
                stepSize: 0.01
                value: theme.backgroundOpacity
                enabled: !theme.lowPower
                formatPercent: true
                accessibleName: qsTr("Background opacity")
                onMoved: function(v) { theme.backgroundOpacity = v; }
            }
        }

        SettingDivider { visible: root.matchOpacity }

        SettingRow {
            visible: root.matchOpacity
            icon: "square-half"
            title: qsTr("Panel backing opacity")
            subtitle: theme.lowPower
                ? qsTr("Disabled in low-power mode")
                : qsTr("Fades file panes, sidebar and cards while keeping text and icons solid")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0.0
                to: 1.0
                stepSize: 0.01
                value: theme.panelOpacity
                enabled: !theme.lowPower
                formatPercent: true
                accessibleName: qsTr("Panel backing opacity")
                onMoved: function(v) { theme.panelOpacity = v; }
            }
        }

        SettingDivider { visible: root.matchOutlines }

        SettingRow {
            visible: root.matchOutlines
            icon: "frame-corners"
            title: qsTr("Outlines")
            subtitle: qsTr("Draw borders around floating pills, cards and inputs. Intensity controls how strong they read")

            LoafSwitch {
                checked: theme.showOutlines
                onToggled: function(c) { theme.showOutlines = c; }
            }
        }

        SettingDivider { visible: root.matchOutlines && theme.showOutlines }

        SettingRow {
            visible: root.matchOutlines && theme.showOutlines
            icon: "squares-four"
            title: qsTr("Outline intensity")
            subtitle: qsTr("How visible the outline borders are, from faint to strong")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 10.0
                to: 100.0
                stepSize: 5
                value: theme.outlineIntensity
                enabled: theme.showOutlines
                accessibleName: qsTr("Outline intensity")
                onMoved: function(v) { theme.outlineIntensity = v; }
            }
        }

        SettingDivider { visible: root.matchOutlines && root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-t"
            title: qsTr("Font chooser")
            subtitle: qsTr("Choose the interface typography (System uses the default desktop font)")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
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
            subtitle: qsTr("Pick any installed system font for the interface")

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
            subtitle: qsTr("Font used for paths, permissions, checksums, and terminal commands")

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
            subtitle: qsTr("Adjust text stroke weight from light to bold across the interface")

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

        SettingDivider { visible: root.matchFontChoice }

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-aa"
            title: qsTr("Body text scaling")
            subtitle: qsTr("Size of file names, labels and other main text")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0.85
                to: 1.30
                stepSize: 0.05
                value: theme.fontScaleSetting
                formatPercent: true
                accessibleName: qsTr("Body text scaling")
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
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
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

        SettingRow {
            visible: root.matchFontChoice
            icon: "text-b"
            title: qsTr("Header font weight")
            subtitle: qsTr("Stroke weight for headings")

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

    // Category: Language
    SettingCard {
        visible: root.matchLanguage
        title: qsTr("Language")
        subtitle: core.language_overridden_by_env() ? qsTr("Set by the LOAF_LANG environment variable") : qsTr("Applies immediately")
        icon: "translate"

        SettingRow {
            visible: true
            icon: "translate"
            title: qsTr("Language")
            subtitle: core.language_overridden_by_env() ? qsTr("Set by the LOAF_LANG environment variable") : qsTr("Applies immediately")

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

    // Category 2: Color Palette
    SettingCard {
        visible: root.matchPalette
        title: qsTr("Color palette")
        subtitle: qsTr("Wallpaper color extraction or curated Material 3 palettes")
        icon: "paint-brush"

        Flow {
            id: palFlow
            Layout.fillWidth: true
            spacing: 10

            Repeater {
                model: [
                    { id: "wallpaper", label: qsTr("Wallpaper") },
                    { id: "lavender", label: qsTr("Loaf Violet") },
                    { id: "amber", label: qsTr("Loaf Amber") },
                    { id: "catppuccin", label: qsTr("Catppuccin") },
                    { id: "nord", label: qsTr("Nord") },
                    { id: "tokyonight", label: qsTr("Tokyo Night") },
                    { id: "gruvbox", label: qsTr("Gruvbox") },
                    { id: "rosepine", label: qsTr("Rosé Pine") }
                ]

                delegate: Item {
                    width: (typeof settingsView !== "undefined" && settingsView.isCompact)
                        ? Math.max(120, Math.floor((palFlow.width - 10) / 2))
                        : 142
                    height: 42

                    readonly property var swatch: theme.palettes[modelData.id] ? theme.palettes[modelData.id] : theme.palettes["lavender"]
                    readonly property bool isSelected: theme.accentName === modelData.id

                    Rectangle {
                        anchors.fill: parent
                        radius: theme.radiusM
                        color: isSelected ? theme.primaryContainer : theme.surfaceContainerHigh
                        border.width: isSelected ? 2 : 1
                        border.color: isSelected ? theme.primary : theme.outlineAlpha(theme.outlineVariant)

                        scale: palMouse.pressed ? 0.95 : (palMouse.containsMouse ? 1.02 : 1.0)

                        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 8

                            Rectangle {
                                implicitWidth: 14
                                implicitHeight: 14
                                radius: 7
                                color: swatch ? swatch.darkPrimary : theme.primary
                                border.width: 1
                                border.color: theme.outlineAlpha(theme.outlineVariant)
                            }

                            Text {
                                text: modelData.label
                                color: isSelected ? theme.primaryContainerFg : theme.textMain
                                font.pixelSize: theme.fs(11)
                                font.bold: isSelected
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                                Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.durationFast } }
                            }

                            LoafIcon {
                                visible: isSelected
                                name: "check"
                                size: 14
                                color: theme.primaryContainerFg
                            }
                        }
                    }

                    MouseArea {
                        id: palMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: theme.accentName = modelData.id
                    }
                }
            }
        }

        SettingRow {
            visible: theme.accentName === "wallpaper"
                && theme.availableWallpaperPaletteSources.length > 0
            icon: "image"
            title: qsTr("Wallpaper palette source")
            subtitle: qsTr("Read generated palette JSON or KDE accent colors on startup")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact)
                    ? 180
                    : 260
                accessibleName: qsTr("Wallpaper palette source")
                options: [
                    { value: "auto", label: qsTr("Automatic") }
                ].concat(theme.availableWallpaperPaletteSources.map(function (s) {
                    return { value: s.id, label: s.label };
                }))
                value: theme.wallpaperPaletteSource
                onSelected: function (v) { theme.wallpaperPaletteSource = v; }
            }
        }
    }

    // Category 3: Icons
    SettingCard {
        visible: (theme.showExperimentalIcons && root.matchIconStyle) || (theme.iconSource === "phosphor" && root.matchIconWeight) || root.matchIconColor
        title: qsTr("Icons")
        subtitle: qsTr("Choose icon style, stroke weight, colorize scope and tint color")
        icon: "shapes"

        SettingRow {
            visible: theme.showExperimentalIcons && root.matchIconStyle
            icon: "app-window"
            title: qsTr("Icon set")
            subtitle: qsTr("Phosphor, system desktop theme, GNOME Adwaita, or installed icon theme")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    { value: "phosphor", label: qsTr("Phosphor"), icon: "sparkle" },
                    { value: "system", label: qsTr("System"), icon: "desktop" },
                    { value: "adwaita", label: qsTr("Adwaita"), icon: "app-window" },
                    { value: "custom", label: qsTr("Custom"), icon: "palette" }
                ]
                value: theme.iconSource
                onSelected: function(v) {
                    if (v === "custom" && theme.customIconTheme.length === 0 && typeof core !== "undefined" && core) {
                        theme.customIconTheme = core.icon_theme;
                    }
                    theme.iconSource = v;
                }
            }
        }

        SettingRow {
            visible: theme.showExperimentalIcons && theme.iconSource === "custom" && root.matchIconStyle
            icon: "folder-simple"
            title: qsTr("Icon theme")
            subtitle: qsTr("Any icon theme installed on this system")

            LoafSelect {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                accessibleName: qsTr("Icon theme")
                options: (theme.iconSource === "custom" && typeof core !== "undefined" && core)
                    ? JSON.parse(core.icon_themes_json() || "[]").map(function (t) {
                        return { value: t.id, label: t.name, iconUrl: core.resolve_icon(t.id, "folder") };
                    })
                    : []
                value: theme.customIconTheme
                onSelected: function (v) { theme.customIconTheme = v; }
            }
        }

        SettingDivider { visible: theme.showExperimentalIcons && root.matchIconStyle && theme.iconSource === "phosphor" && root.matchIconWeight }

        // Icon weight only shows when Phosphor is active (system icons do not have variable weight)
        SettingRow {
            visible: theme.iconSource === "phosphor" && root.matchIconWeight
            icon: "text-b"
            title: qsTr("Icon weight")
            subtitle: qsTr("Stroke thickness and styling variant for Phosphor icons")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    //: Short label for Thin icon weight. Must stay short.
                    { value: "thin", label: qsTr("Thin"), shortLabel: qsTr("Th") },
                    //: Short label for Light icon weight. Must stay short.
                    { value: "light", label: qsTr("Light"), shortLabel: qsTr("Lt") },
                    //: Short label for Regular icon weight. Must stay short.
                    { value: "regular", label: qsTr("Regular"), shortLabel: qsTr("Reg") },
                    //: Short label for Bold icon weight. Must stay short.
                    { value: "bold", label: qsTr("Bold"), shortLabel: qsTr("Bd") },
                    //: Short label for Fill icon weight. Must stay short.
                    { value: "fill", label: qsTr("Fill"), shortLabel: qsTr("Fil") },
                    //: Short label for Duotone icon weight. Must stay short.
                    { value: "duotone", label: qsTr("Duotone"), shortLabel: qsTr("Duo") }
                ]
                value: theme.phosphorWeight
                onSelected: function(v) { theme.phosphorWeight = v; }
            }
        }

        SettingRow {
            visible: root.matchIconColor
            icon: "drop-half"
            title: qsTr("Colorize icons")
            subtitle: qsTr("Tint all icons, files, folders or none with the icon color")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    { value: "all", label: qsTr("All"), shortLabel: "All", icon: "shapes" },
                    { value: "none", label: qsTr("None"), shortLabel: "Non", icon: "minus" },
                    { value: "files", label: qsTr("Files"), shortLabel: "Fil", icon: "file" },
                    { value: "folders", label: qsTr("Folders"), shortLabel: "Fld", icon: "folder" }
                ]
                value: theme.iconColorMode
                onSelected: function(v) { theme.iconColorMode = v; }
            }
        }

        SettingDivider { visible: root.matchIconColor && theme.iconColorMode !== "none" }

        // Pick the actual tint swatch; only meaningful when colorizing is on.
        SettingRow {
            visible: root.matchIconColor && theme.iconColorMode !== "none"
            icon: "drop"
            title: qsTr("Icon color")
            subtitle: qsTr("Foreground Material color used for the colorized file-view icons")

            RowLayout {
                spacing: 10
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter

                Repeater {
                    model: [
                        { value: "primary", label: qsTr("Primary"), color: theme.primary },
                        { value: "secondary", label: qsTr("Secondary"), color: theme.secondaryContainerFg },
                        { value: "tertiary", label: qsTr("Tertiary"), color: theme.tertiaryContainer },
                        { value: "danger", label: qsTr("Error"), color: theme.danger },
                        { value: "textMain", label: qsTr("On Surface"), color: theme.textMain },
                        { value: "textMuted", label: qsTr("On Surface Variant"), color: theme.textMuted }
                    ]

                    delegate: Rectangle {
                        id: swatchDot
                        Layout.preferredWidth: 26
                        Layout.preferredHeight: 26
                        radius: 13
                        color: modelData.color
                        border.width: theme.iconColor === modelData.value ? 2 : 1
                        border.color: theme.iconColor === modelData.value ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                        scale: swatchDotMouse.pressed ? 0.9 : (swatchDotMouse.containsMouse ? 1.12 : 1.0)

                        Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }
                        Behavior on border.width { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }

                        LoafIcon {
                            anchors.centerIn: parent
                            name: "check"
                            size: 14
                            color: theme.onColor(modelData.color)
                            visible: theme.iconColor === modelData.value
                        }

                        MouseArea {
                            id: swatchDotMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (typeof tooltip !== "undefined") tooltip.show(swatchDotMouse, modelData.label)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(swatchDotMouse)
                            onClicked: theme.iconColor = modelData.value
                        }
                    }
                }
            }
        }
    }

    // Category 4: Top Bar & Navigation
    SettingCard {
        visible: root.matchTopBar
        title: qsTr("Top Bar & Navigation")
        subtitle: qsTr("Toolbar actions, path display, and tab controls")
        icon: "browser"

        SettingRow {
            icon: "arrow-u-up-left"
            title: qsTr("Back and forward buttons")
            subtitle: qsTr("Show both navigation arrows, only Forward when available, or hide them")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    //: Short label for Automatic toolbar buttons. Must stay short.
                    { value: "auto", label: qsTr("Automatic"), icon: "arrows-clockwise", shortLabel: qsTr("Auto") },
                    //: Short label for Always toolbar buttons. Must stay short.
                    { value: "always", label: qsTr("Always"), icon: "arrow-left", shortLabel: qsTr("Show") },
                    //: Short label for Hidden toolbar buttons. Must stay short.
                    { value: "hidden", label: qsTr("Hidden"), icon: "eye-slash", shortLabel: qsTr("Hide") }
                ]
                value: theme.toolbarOperations
                onSelected: function(v) { theme.toolbarOperations = v; }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "tabs"
            title: qsTr("New tab button")
            subtitle: qsTr("Show the quick New Tab action on the top bar (Ctrl+T)")

            LoafSwitch {
                checked: theme.showNewTabButton
                onToggled: function(c) { theme.showNewTabButton = c; }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "app-window"
            title: qsTr("New window button")
            subtitle: qsTr("Show the quick New Window action on the top bar (Ctrl+N)")

            LoafSwitch {
                checked: theme.showNewWindowButton
                onToggled: function(c) { theme.showNewWindowButton = c; }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "bread"
            title: qsTr("Path bar display")
            subtitle: qsTr("Choose between clickable breadcrumb chips or raw editable path text")

            LoafSegmented {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                options: [
                    //: Short label for Breadcrumbs path bar mode. Must stay short.
                    { value: "chips", label: qsTr("Breadcrumbs"), icon: "bread", shortLabel: qsTr("Chips") },
                    //: Short label for Text Only path bar mode. Must stay short.
                    { value: "text", label: qsTr("Text Only"), icon: "text-t", shortLabel: qsTr("Text") }
                ]
                value: theme.pathBarMode
                onSelected: function(v) { theme.pathBarMode = v; }
            }
        }
    }

    // Category 5: This PC
    SettingCard {
        visible: root.matchThisPc
        title: qsTr("This PC")
        subtitle: qsTr("Name and identity of the system location")
        icon: "desktop"

        SettingRow {
            icon: "desktop"
            title: qsTr("Display name")
            subtitle: qsTr("Custom label for the This PC page, tab, and sidebar entry. Leave empty to use the hostname (%1)")
                .arg((typeof core !== "undefined" && core && core.hostname.length > 0) ? core.hostname : qsTr("This PC"))

            LoafTextField {
                id: pcNameField
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 180 : 260
                text: (typeof core !== "undefined" && core) ? core.pc_name : ""
                placeholderText: (typeof core !== "undefined" && core && core.hostname.length > 0) ? core.hostname : qsTr("This PC")
                onEditingFinished: if (typeof core !== "undefined" && core && text.trim() !== core.pc_name)
                    core.set_pc_custom_name(text.trim())
                onAccepted: if (typeof core !== "undefined" && core)
                    core.set_pc_custom_name(text.trim())
            }
        }
    }

    // Category 6: Menus & Sidebar
    SettingCard {
        visible: root.matchMenus
        title: qsTr("Menus & Sidebar")
        subtitle: qsTr("Context menus and left sidebar rail pins")
        icon: "sliders"

        SettingRow {
            icon: "list-bullets"
            title: qsTr("Context menu layout")
            subtitle: qsTr("Minimal hides common shortcuts like cut, copy, and delete to keep menus compact")

            RowLayout {
                spacing: 8
                Layout.fillWidth: false
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter

                LoafSegmented {
                    Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 220 : 380
                    options: [
                        { value: "full", label: qsTr("Full"), shortLabel: qsTr("Full"), icon: "list-bullets" },
                        //: Short label for Minimal context menu mode. Must stay short.
                        { value: "minimal", label: qsTr("Minimal"), shortLabel: qsTr("Min"), icon: "minus" },
                        //: Short label for Custom context menu mode. Must stay short.
                        { value: "custom", label: qsTr("Custom"), shortLabel: qsTr("Edit"), icon: "pencil-simple" }
                    ]
                    value: theme.contextMenuMode
                    onSelected: function(v) {
                        theme.contextMenuMode = v;
                        if (v === "custom" && typeof customizeContextMenuDialogLoader !== "undefined") {
                            window.openLazy(customizeContextMenuDialogLoader, "open", []);
                        }
                    }
                }

                LoafButton {
                    visible: theme.contextMenuMode === "custom"
                    text: qsTr("Edit…")
                    icon: "sliders"
                    variant: "tonal"
                    onClicked: if (typeof customizeContextMenuDialogLoader !== "undefined") window.openLazy(customizeContextMenuDialogLoader, "open", [])
                }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "sidebar-simple"
            title: qsTr("Navigation sidebar")
            subtitle: qsTr("Reorder, pin, or hide drives, standard locations, and custom bookmarks")

            LoafButton {
                text: qsTr("Customize Sidebar…")
                icon: "sliders-horizontal"
                variant: "tonal"
                onClicked: if (typeof customizePlacesLoader !== "undefined") window.openLazy(customizePlacesLoader, "open", [])
            }
        }
    }
}
