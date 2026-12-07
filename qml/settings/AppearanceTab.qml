import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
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
    readonly property bool matchPalette: matches(qsTr("theme palette accent colors wallpaper catppuccin nord tokyonight gruvbox rosepine amber lavender violet ricing"))
    readonly property bool matchOpacity: matches(qsTr("background opacity panel backing transparency translucent translucency frosted blur appearance submenu submenus menus"))
    readonly property bool matchOutlines: matches(qsTr("outline outlines border borders edge edges chrome intensity thickness stroke strength"))
    readonly property bool matchCorners: matches(qsTr("corner corners radius round square sharp pixel"))
    readonly property bool matchIconStyle: matches(qsTr("icon style vector phosphor system adwaita desktop theme custom installed papirus breeze"))
    readonly property bool matchIconWeight: matches(qsTr("phosphor weight variant thin light regular bold fill duotone stroke thickness"))
    readonly property bool matchIconColor: matches(qsTr("icon color colour tint colorize colorise accent monochrome folders files all none hue saturation"))
    readonly property bool matchTopBar: matches(qsTr("top bar toolbar operations undo redo new tab new window path bar chips text breadcrumb"))
    readonly property bool matchMenus: matches(qsTr("menus context menu right click sidebar customize places navigation layout minimal"))

    readonly property var paletteOptions: [
        { id: "wallpaper", label: qsTr("Wallpaper") },
        { id: "lavender", label: qsTr("Loaf Violet") },
        { id: "amber", label: qsTr("Loaf Amber") },
        { id: "catppuccin", label: qsTr("Catppuccin") },
        { id: "nord", label: qsTr("Nord") },
        { id: "tokyonight", label: qsTr("Tokyo Night") },
        { id: "gruvbox", label: qsTr("Gruvbox") },
        { id: "rosepine", label: qsTr("Rosé Pine") },
        { id: "custom", label: qsTr("Custom") }
    ]

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0)
        ? ((matchTheme ? 1 : 0) + (matchPalette ? 1 : 0) + (matchOpacity ? 1 : 0) + (matchOutlines ? 1 : 0) + (matchCorners ? 1 : 0) + (matchIconStyle ? 1 : 0) + (matchIconWeight ? 1 : 0) + (matchIconColor ? 1 : 0) + (matchTopBar ? 1 : 0) + (matchMenus ? 1 : 0))
        : 0

    Layout.fillWidth: true
    spacing: 16

    // Theme: light/dark and the accent palette
    SettingCard {
        visible: root.matchTheme || root.matchPalette
        title: qsTr("Theme")
        subtitle: qsTr("Color scheme and accent palette")
        icon: "palette"

        SettingRow {
            id: schemeRow
            visible: root.matchTheme
            icon: "circle-half"
            title: qsTr("Color scheme")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    { value: "auto", label: qsTr("Auto"), icon: "circle-half" },
                    { value: "light", label: qsTr("Light"), icon: "sun" },
                    { value: "dark", label: qsTr("Dark"), icon: "moon" }
                ]
                value: theme.themeMode
                onSelected: function(v) { theme.themeMode = v; }
            }
        }

        SettingDivider { visible: schemeRow.visible && root.matchPalette }

        SettingRow {
            id: paletteRow
            visible: root.matchPalette
            icon: "paint-brush"
            title: qsTr("Accent palette")
            subtitle: {
                for (var i = 0; i < root.paletteOptions.length; ++i)
                    if (root.paletteOptions[i].id === theme.accentName) return root.paletteOptions[i].label;
                return "";
            }

            Flow {
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                Layout.maximumWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 5 * 40 : 9 * 40
                Layout.preferredWidth: Layout.maximumWidth
                spacing: 8
                layoutDirection: Qt.RightToLeft

                Repeater {
                    // Reversed so the right-to-left flow reads left to right.
                    model: root.paletteOptions.slice().reverse()

                    delegate: Item {
                        id: palSwatch
                        width: 32
                        height: 32
                        readonly property var pal: theme.palettes[modelData.id] || theme.palettes["lavender"]
                        readonly property bool isSelected: theme.accentName === modelData.id
                        readonly property color primaryColor: modelData.id === "custom"
                            ? theme.customAccentColor
                            : (modelData.id === "wallpaper" && isSelected
                                ? theme.primary : (theme.isDark ? pal.darkPrimary : pal.lightPrimary))
                        readonly property color surfaceColor: modelData.id === "custom"
                            ? (theme.isDark ? Qt.darker(theme.customAccentColor, 2.6) : Qt.lighter(theme.customAccentColor, 1.85))
                            : (theme.isDark ? pal.darkSurfaceHighest : pal.lightSurfaceHighest)

                        // Selection ring sits outside the swatch.
                        Rectangle {
                            anchors.centerIn: parent
                            width: parent.width + 6
                            height: width
                            radius: width / 2
                            color: "transparent"
                            border.width: 2
                            border.color: theme.primary
                            opacity: palSwatch.isSelected ? 1 : 0
                            Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: width / 2
                            color: palSwatch.surfaceColor
                            border.width: 1
                            border.color: theme.outlineAlpha(theme.outlineVariant)
                            scale: palMouse.pressed ? 0.9 : (palMouse.containsMouse ? 1.08 : 1.0)
                            Behavior on scale { enabled: theme.animate; NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: palSwatch.primaryColor
                            }

                            LoafIcon {
                                anchors.centerIn: parent
                                visible: modelData.id === "wallpaper" || modelData.id === "custom" || palSwatch.isSelected
                                name: palSwatch.isSelected ? "check" : (modelData.id === "custom" ? "eyedropper" : "image")
                                size: 12
                                color: theme.onColor(palSwatch.primaryColor)
                            }
                        }

                        MouseArea {
                            id: palMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (typeof tooltip !== "undefined") tooltip.show(palMouse, modelData.label)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(palMouse)
                            onClicked: theme.accentName = modelData.id
                        }
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: modelData.label
                        Accessible.checked: isSelected
                    }
                }
            }
        }

        SettingDivider { visible: paletteRow.visible && (wallpaperSourceRow.visible || customAccentRow.visible) }

        SettingRow {
            id: customAccentRow
            visible: root.matchPalette && theme.accentName === "custom"
            icon: "eyedropper"
            title: qsTr("Custom accent color")
            subtitle: qsTr("Pick any color or enter a hex code")

            RowLayout {
                spacing: 8
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter

                Rectangle {
                    width: 24
                    height: 24
                    radius: 12
                    color: theme.customAccentColor
                    border.width: 1
                    border.color: theme.outlineAlpha(theme.outlineVariant)
                }

                TextField {
                    id: customHexInput
                    Layout.preferredWidth: 96
                    text: theme.customAccentColor
                    maximumLength: 7
                    selectByMouse: true
                    color: theme.textMain
                    font.family: theme.monoFontFamily
                    font.pixelSize: theme.fs(12)
                    background: Rectangle {
                        radius: theme.scaledRadius(8)
                        color: theme.surfaceContainerHigh
                        border.width: customHexInput.activeFocus ? 2 : 1
                        border.color: customHexInput.activeFocus ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                    }
                    onEditingFinished: {
                        var v = text.trim();
                        if (/^#[0-9a-fA-F]{6}$/.test(v))
                            theme.customAccentColor = v;
                        else
                            text = theme.customAccentColor;
                    }
                    Accessible.name: qsTr("Custom accent hex color")
                }

                LoafButton {
                    text: qsTr("Pick color")
                    icon: "eyedropper"
                    variant: "tonal"
                    onClicked: accentColorDialog.open()
                }
            }
        }

        ColorDialog {
            id: accentColorDialog
            title: qsTr("Choose accent color")
            selectedColor: theme.customAccentColor
            onAccepted: {
                theme.customAccentColor = selectedColor.toString();
                theme.accentName = "custom";
            }
        }

        SettingRow {
            id: wallpaperSourceRow
            visible: root.matchPalette && theme.accentName === "wallpaper"
                && theme.availableWallpaperPaletteSources.length > 0
            icon: "image"
            title: qsTr("Wallpaper palette source")
            subtitle: qsTr("Where the wallpaper colors are read from")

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

    // Surfaces: window translucency and outlines
    SettingCard {
        visible: root.matchOpacity || root.matchOutlines || root.matchCorners
        title: qsTr("Surfaces")
        subtitle: qsTr("Window translucency, outline borders and corner radius")
        icon: "drop"

        SettingRow {
            visible: root.matchOpacity
            icon: "drop"
            title: qsTr("Background opacity")
            subtitle: theme.lowPower
                ? qsTr("Disabled in low-power mode")
                : (theme.backgroundOpacity < 0.999 && !nativeBridge.alphaBuffer
                    ? qsTr("Restart Loaf to apply transparency")
                    : qsTr("Lets the desktop show through"))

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
                : qsTr("Also used for menus")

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

        SettingDivider { visible: root.matchOpacity && root.matchOutlines }

        SettingRow {
            visible: root.matchOutlines
            icon: "frame-corners"
            title: qsTr("Outlines")
            subtitle: qsTr("Borders around cards, pills and inputs. 0 turns them off")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0
                to: 100
                stepSize: 5
                value: theme.showOutlines ? theme.outlineIntensity : 0
                customValueText: value <= 0 ? qsTr("Off") : Math.round(value) + "%"
                accessibleName: qsTr("Outlines")
                onMoved: function(v) {
                    theme.showOutlines = v > 0;
                    if (v > 0) theme.outlineIntensity = Math.max(10, v);
                }
            }
        }

        SettingDivider { visible: (root.matchOpacity || root.matchOutlines) && root.matchCorners }

        SettingRow {
            visible: root.matchCorners
            icon: "corners-out"
            title: qsTr("Corner radius")
            subtitle: qsTr("Surface roundness, from square (0 px) to extra round")

            LoafSlider {
                Layout.preferredWidth: (typeof settingsView !== "undefined" && settingsView.isCompact) ? 170 : 260
                from: 0
                to: 24
                stepSize: 1
                value: theme.cornerRadius
                customValueText: theme.cornerRadius + " px"
                accessibleName: qsTr("Corner radius")
                onMoved: function(v) { theme.cornerRadius = Math.round(v); }
            }
        }
    }

    // Icons
    SettingCard {
        visible: (theme.showExperimentalIcons && root.matchIconStyle) || (theme.iconSource === "phosphor" && root.matchIconWeight) || root.matchIconColor
        title: qsTr("Icons")
        subtitle: qsTr("Choose icon style, stroke weight, colorize scope and tint color")
        icon: "shapes"

        SettingRow {
            visible: theme.showExperimentalIcons && root.matchIconStyle
            icon: "app-window"
            title: qsTr("Icon set")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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
            subtitle: qsTr("Which icons get tinted")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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
                        radius: theme.scaledRadius(13)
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

                Rectangle {
                    id: customIconSwatch
                    readonly property bool isCustom: theme.iconColor.indexOf("#") === 0
                    Layout.preferredWidth: 26
                    Layout.preferredHeight: 26
                    radius: theme.scaledRadius(13)
                    color: isCustom ? theme.iconColor : theme.surfaceContainerHigh
                    border.width: isCustom ? 2 : 1
                    border.color: isCustom ? theme.primary : theme.outlineAlpha(theme.outlineVariant)
                    scale: customIconMouse.pressed ? 0.9 : (customIconMouse.containsMouse ? 1.12 : 1.0)
                    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

                    LoafIcon {
                        anchors.centerIn: parent
                        name: customIconSwatch.isCustom ? "check" : "eyedropper"
                        size: 13
                        color: customIconSwatch.isCustom ? theme.onColor(customIconSwatch.color) : theme.textMain
                    }

                    MouseArea {
                        id: customIconMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: if (typeof tooltip !== "undefined") tooltip.show(customIconMouse, qsTr("Custom color"))
                        onExited: if (typeof tooltip !== "undefined") tooltip.hide(customIconMouse)
                        onClicked: iconColorDialog.open()
                    }
                }

                ColorDialog {
                    id: iconColorDialog
                    title: qsTr("Choose icon color")
                    selectedColor: theme.iconColor.indexOf("#") === 0 ? theme.iconColor : theme.primary
                    onAccepted: theme.iconColor = selectedColor.toString()
                }
            }
        }
    }

    // Top bar
    SettingCard {
        visible: root.matchTopBar
        title: qsTr("Top Bar")
        subtitle: qsTr("Toolbar buttons and path display")
        icon: "browser"

        SettingRow {
            icon: "arrow-u-up-left"
            title: qsTr("Back and forward buttons")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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

            LoafSwitch {
                checked: theme.showNewTabButton
                onToggled: function(c) { theme.showNewTabButton = c; }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "app-window"
            title: qsTr("New window button")

            LoafSwitch {
                checked: theme.showNewWindowButton
                onToggled: function(c) { theme.showNewWindowButton = c; }
            }
        }

        SettingDivider {}

        SettingRow {
            icon: "bread"
            title: qsTr("Path bar display")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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

    // Sidebar & menus
    SettingCard {
        visible: root.matchMenus
        title: qsTr("Sidebar & Menus")
        subtitle: qsTr("Sidebar contents and context menus")
        icon: "sliders"

        SettingRow {
            visible: root.matchMenus
            icon: "list-bullets"
            title: qsTr("Context menu layout")
            subtitle: qsTr("Minimal hides cut, copy and delete")

            RowLayout {
                spacing: 8
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter

                LoafSegmented {
                    segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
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

        SettingDivider { visible: root.matchMenus }

        SettingRow {
            visible: root.matchMenus
            icon: "sidebar-simple"
            title: qsTr("Navigation sidebar")

            LoafButton {
                text: qsTr("Customize Sidebar…")
                icon: "sliders-horizontal"
                variant: "tonal"
                onClicked: if (typeof customizePlacesLoader !== "undefined") window.openLazy(customizePlacesLoader, "open", [])
            }
        }

        SettingDivider { visible: root.matchMenus }

        SettingRow {
            visible: root.matchMenus
            icon: "hard-drive"
            title: qsTr("Show internal drives")

            LoafSwitch {
                checked: theme.sidebarShowInternalDrives
                onToggled: function(c) { theme.sidebarShowInternalDrives = c; }
            }
        }
    }
}
