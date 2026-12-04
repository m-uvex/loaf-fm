import QtQuick

Item {
    id: theme
    visible: false

    property string themeMode: "auto" // "auto", "light", "dark"

    property string language: ""

    // How much of the desktop shows through the window itself.
    property real backgroundOpacity: 1.0
    // How solid the surfaces drawn on top of it are: file panes, the sidebar
    // and settings cards. Text, icons, menus and dialogs stay out of this, so
    // this only fades the backing behind them.
    property real panelOpacity: 0.65
    // Menus follow panel translucency; no separate setting.
    readonly property bool submenuEffects: effectivePanelOpacity < 1.0

    readonly property real effectiveBackgroundOpacity: lowPower ? 1.0
        : (isFinite(backgroundOpacity) ? Math.max(0.0, Math.min(1.0, backgroundOpacity)) : 1.0)
    readonly property real effectivePanelOpacity: lowPower ? 1.0
        : (isFinite(panelOpacity) ? Math.max(0.0, Math.min(1.0, panelOpacity)) : 1.0)

    // Window background RGB is premultiplied by alpha for Wayland compositors.
    readonly property color windowBackground: {
        var a = effectiveBackgroundOpacity;
        return Qt.rgba(background.r * a, background.g * a, background.b * a, a);
    }

    // Panels are drawn over the window, so what reaches the screen is
    // `panelOpacity` of the panel color over whatever the window alpha let
    // through. At 0% a panel is as clear as the desktop behind it; at 100% it is
    // solid even when the window is not. The default keeps labels readable on a
    // wallpaper without hiding it.
    function backdropSurface(color) {
        if (effectivePanelOpacity >= 1.0)
            return color;
        return Qt.rgba(color.r, color.g, color.b, effectivePanelOpacity);
    }
    property string accentName: "wallpaper" // "wallpaper", "lavender", "amber", "catppuccin", "nord", "tokyonight", "gruvbox", "rosepine"
    // Which wallpaper palette source to extract colors from when accentName is "wallpaper".
    // "auto" uses the first detected generated palette or KDE accent source.
    property string wallpaperPaletteSource: "auto"
    // Detected wallpaper palette sources: [{ id, label, path }]. Populated from core.
    property var availableWallpaperPaletteSources: []
    property string iconSource: "phosphor" // "phosphor", "system", "adwaita" or "custom"
    property string customIconTheme: "" // icon theme folder name used when iconSource is "custom"
    property string phosphorWeight: "regular" // "regular", "bold", "fill", "duotone", "light", "thin"
    property string dragAction: "select" // "select" (selection box) or "scroll" (pan view)
    property bool showThumbnails: true
    // "square": thumbnails cropped to the icon box; "original": their own aspect ratio.
    property string thumbnailShape: "square"
    property bool showExperimentalIcons: false
    property bool showAdvancedArchives: false
    property bool shareViaLinkEnabled: false
    property bool smbAutoDiscovery: true
    property string shareProvider: "local" // "local" (Cloudflare Tunnel), "cloud" (Loaf Cloud - coming soon)
    property bool shareCompressFolders: true
    property bool shareCompressFiles: false
    property string shareCompressFormat: "zip" // "zip", "7z", "tar.gz"
    property string sharePassword: ""
    property int shareExpirationHours: 24 // 0 for disabled
    property int shareThrottleKbps: 0 // 0 for unlimited
    property string contextMenuMode: "full" // "full", "minimal", "custom"
    property var disabledMenuItems: ({})
    property bool hideTrashWhenEmpty: true
    property bool sidebarShowInternalDrives: true
    property var sidebarHiddenDrives: ({})
    property string sidebarTab: "all" // "all", "places", "drives"
    property var sidebarCollapsedSections: ({})
    property var sidebarCustomTabs: []
    property string toolbarOperations: "auto" // "auto", "always", "hidden" -- back/forward buttons
    property bool showNewTabButton: true
    property bool showNewWindowButton: true
    property string pathBarMode: "chips" // "chips", "text"
    property string openFolderMode: "current" // "current", "split", "tab"
    property string archiveOpenAction: "browse" // "browse", "extract", "open"
    property string clickToOpen: "double" // "double", "single"
    property int scrollStrength: 33
    // Which file-view icons pick up the accent tint.
    property string iconColorMode: "folders" // "folders", "files", "all", "none"
    // The foreground Material color used for the tint above.
    property string iconColor: "primary" // "primary", "secondary", "tertiary", "danger", "textMain", "textMuted"
    // Hover tooltips on icon-only controls.
    property bool showTooltips: true
    // Chrome outlines (borders on floating pills, cards, inputs). Optional,
    // with an intensity slider that scales their alpha.
    property bool showOutlines: true
    property int outlineIntensity: 100
    property bool showBackgroundShapes: true

    property var keybindings: ({})
    readonly property var defaultKeybindings: ({
        "undo": "Ctrl+Z",
        "redo": "Ctrl+Shift+Z",
        "copy": "Ctrl+C",
        "cut": "Ctrl+X",
        "paste": "Ctrl+V",
        "selectAll": "Ctrl+A",
        "invertSelection": "Ctrl+Shift+I",
        "selectPattern": "Ctrl+S",
        "toggleHidden": "Ctrl+H",
        "editPath": "Ctrl+L",
        "search": "Ctrl+F",
        "rename": "F2",
        "quickLook": "Space",
        "cloneQuickLook": "Ctrl+Shift+Space",
        "closeQuickLook": "Escape",
        "trash": "Delete",
        "deletePermanent": "Shift+Delete",
        "back": "Alt+Left",
        "forward": "Alt+Right",
        "up": "Alt+Up",
        "home": "Alt+Home",
        "backAlt": "Backspace",
        "refresh": "F5",
        "newTab": "Ctrl+T",
        "closeTab": "Ctrl+W",
        "nextTab": "Ctrl+Tab",
        "prevTab": "Ctrl+Shift+Tab",
        "newWindow": "Ctrl+N",
        "newFolder": "Ctrl+Shift+N",
        "toggleSplit": "F3",
        "toggleSidebar": "F9",
        "zoomIn": "Ctrl+=",
        "zoomOut": "Ctrl+-",
        "zoomReset": "Ctrl+0",
        "viewGrid": "Ctrl+1",
        "viewList": "Ctrl+2",
        "viewBookshelf": "Ctrl+3",
        "bookmark": "Ctrl+D",
        "copyPath": "Ctrl+Shift+C",
        "properties": "Alt+Return",
        "quit": "Ctrl+Q"
    })

    function shortcutFor(id) {
        if (keybindings && typeof keybindings[id] === "string" && keybindings[id].length > 0)
            return keybindings[id];
        return defaultKeybindings[id] || "";
    }

    function setShortcut(id, seq) {
        var next = Object.assign({}, keybindings || {});
        if (!seq || seq === defaultKeybindings[id])
            delete next[id];
        else
            next[id] = seq;
        keybindings = next;
    }

    function resetShortcut(id) {
        setShortcut(id, "");
    }

    function resetAllKeybindings() {
        keybindings = ({});
    }

    function keyEventToSequence(event) {
        var k = event.key;
        if (k === Qt.Key_Control || k === Qt.Key_Shift || k === Qt.Key_Alt || k === Qt.Key_Meta || k === Qt.Key_AltGr)
            return "";
        var parts = [];
        if (event.modifiers & Qt.ControlModifier) parts.push("Ctrl");
        if (event.modifiers & Qt.AltModifier) parts.push("Alt");
        if (event.modifiers & Qt.ShiftModifier) parts.push("Shift");
        if (event.modifiers & Qt.MetaModifier) parts.push("Meta");
        var keyName = "";
        switch (k) {
        case Qt.Key_Space: keyName = "Space"; break;
        case Qt.Key_Return: keyName = "Return"; break;
        case Qt.Key_Enter: keyName = "Enter"; break;
        case Qt.Key_Delete: keyName = "Delete"; break;
        case Qt.Key_Backspace: keyName = "Backspace"; break;
        case Qt.Key_Tab:
        case Qt.Key_Backtab: keyName = "Tab"; break;
        case Qt.Key_Left: keyName = "Left"; break;
        case Qt.Key_Right: keyName = "Right"; break;
        case Qt.Key_Up: keyName = "Up"; break;
        case Qt.Key_Down: keyName = "Down"; break;
        case Qt.Key_Home: keyName = "Home"; break;
        case Qt.Key_End: keyName = "End"; break;
        case Qt.Key_PageUp: keyName = "PgUp"; break;
        case Qt.Key_PageDown: keyName = "PgDown"; break;
        case Qt.Key_Plus:
        case Qt.Key_Equal: keyName = (k === Qt.Key_Plus) ? "+" : "="; break;
        case Qt.Key_Minus: keyName = "-"; break;
        default:
            if (k >= Qt.Key_F1 && k <= Qt.Key_F12)
                keyName = "F" + (k - Qt.Key_F1 + 1);
            else if (k >= Qt.Key_A && k <= Qt.Key_Z)
                keyName = String.fromCharCode(k);
            else if (k >= Qt.Key_0 && k <= Qt.Key_9)
                keyName = String.fromCharCode(k);
            else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) > 32)
                keyName = event.text.toUpperCase();
        }
        if (!keyName)
            return "";
        parts.push(keyName);
        return parts.join("+");
    }

    // Low-power mode turns on by itself with software rendering or on low-end hardware.
    property string lowPowerSetting: "auto" // "auto", "on", "off"
    property bool reduceMotionSetting: false
    readonly property bool softwareRendering: GraphicsInfo.api === GraphicsInfo.Software
    readonly property bool lowPower: lowPowerSetting === "on"
        || (lowPowerSetting === "auto" && (softwareRendering || (typeof core !== "undefined" && core && core.low_end_hardware)))
    // Every Behavior / transition checks this; false makes changes instant.
    readonly property bool animate: !reduceMotionSetting && !lowPower

    function formatBytes(bytes) {
        var b = Number(bytes) || 0;
        var gb = 1024 * 1024 * 1024;
        var tb = 1024 * gb;
        var mb = 1024 * 1024;
        if (b >= tb) return (b / tb).toFixed(1) + " TB";
        if (b >= gb) return (b / gb).toFixed(1) + " GB";
        if (b >= mb) return (b / mb).toFixed(1) + " MB";
        if (b > 0) return (b / 1024).toFixed(0) + " KB";
        return "0 B";
    }

    // Icon size in the file views (Ctrl + scroll / Ctrl +/-).
    readonly property var zoomLevels: [0.75, 0.875, 1.0, 1.25, 1.5, 2.0, 4.0, 6.0, 8.0]
    property int zoomIndex: 2
    readonly property real zoom: zoomLevels[Math.max(0, Math.min(zoomLevels.length - 1, zoomIndex))]
    function stepZoom(dir) {
        zoomIndex = Math.max(0, Math.min(zoomLevels.length - 1, zoomIndex + dir));
    }

    // Text size multiplier (standard 10-12pt desktop fonts map to 1.0x so 100% matches designed pixel sizes).
    property real fontScaleSetting: 1.0
    readonly property real systemFontFactor: {
        if (typeof NativeBridge !== "undefined" && NativeBridge && NativeBridge.isAdmin && core) {
            var importedFactor = core.imported_admin_font_factor();
            if (importedFactor > 0)
                return importedFactor;
        }
        var pt = Qt.application.font.pointSize;
        if (pt <= 0 || (pt >= 10 && pt <= 12))
            return 1.0;
        return Math.max(0.85, Math.min(1.4, pt < 10 ? pt / 10.0 : pt / 12.0));
    }
    readonly property real fontScale: fontScaleSetting * systemFontFactor
    function fs(px) {
        return Math.round(px * fontScale);
    }

    // True when a file-view icon should be tinted with the accent colour.
    // Shared by the grid card, the list row and the grouped list so the
    // setting can never drift between views.
    function tintIcon(isDir) {
        if (iconColorMode === "all") return true;
        if (iconColorMode === "none") return false;
        if (iconColorMode === "files") return !isDir;
        return isDir;
    }

    // The foreground Material color the tint uses. Resolved once so every
    // view picks the same swatch for "Icon color".
    readonly property color iconColorValue: iconColor === "secondary" ? secondaryContainerFg
        : iconColor === "tertiary" ? tertiaryContainer
        : iconColor === "danger" ? danger
        : iconColor === "textMain" ? textMain
        : iconColor === "textMuted" ? textMuted
        : primary

    // Outline chrome: one switch + one intensity knob drive every resting
    // border in the app. Intensity scales the border alpha; off hides it.
    function outlineAlpha(base) {
        if (!showOutlines) return "transparent";
        return Qt.rgba(base.r, base.g, base.b, base.a * Math.max(0, Math.min(100, outlineIntensity)) / 100);
    }

    // Black or white, whichever reads on top of c. Used for marks on swatches.
    function onColor(c) {
        var l = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b;
        return l > 0.45 ? "#000000" : "#ffffff";
    }

    // English singular/plural without a translation catalogue loaded:
    // plural(n, qsTr("1 item"), qsTr("%1 items")).
    function plural(n, one, many) {
        return n === 1 ? one : many.arg(number(n));
    }

    // "100,000" (grouped the way the user's locale writes numbers).
    function number(n) {
        return Number(n).toLocaleString(Qt.locale(), "f", 0);
    }

    function relativeTime(timestampSeconds) {
        var ts = Number(timestampSeconds) || 0;
        if (ts <= 0) return "-";
        var elapsed = Math.floor(Date.now() / 1000) - ts;
        if (elapsed < 0) elapsed = 0;
        if (elapsed < 60) return qsTr("Just now");
        if (elapsed < 3600) return qsTr("%1m ago").arg(number(Math.floor(elapsed / 60)));
        if (elapsed < 86400) return qsTr("%1h ago").arg(number(Math.floor(elapsed / 3600)));
        if (elapsed < 86400 * 7) return qsTr("%1d ago").arg(number(Math.floor(elapsed / 86400)));
        return Qt.formatDate(new Date(ts * 1000), Qt.locale(), Locale.ShortFormat);
    }


    function substitute(template, values) {
        return template.replace(/%(\d+)/g, function (m, index) { var value = values[Number(index) - 1]; return value === undefined || value === null ? m : String(value); });
    }

    Messages { id: messages }

    // Rust emits {key,args} JSON for strings lupdate cannot see.
    // Non-JSON text (OS/tool errors) is shown verbatim.
    function resolveRustMessage(text) {
        if (!text || text.length === 0 || text.charAt(0) !== "{") return text || "";
        var decoded;
        try { decoded = JSON.parse(text); } catch (e) { return text; }
        if (!decoded || decoded.v !== 1) return text;
        if (typeof decoded.raw === "string") return decoded.raw;
        var key = decoded && decoded.key;
        var a = (decoded && decoded.args) || [];
        var resolvedArgs = a.map(function (item) { return (item !== null && typeof item === "object") ? resolveRustMessage(JSON.stringify(item)) : item; });
        var out = messages.resolve(key, resolvedArgs);
        if (out === undefined) return text;
        return substitute(out, resolvedArgs);
    }

    function categoryName(key) {
        if (key === "folder") return qsTr("Folder");
        if (key === "image") return qsTr("Image");
        if (key === "video") return qsTr("Video");
        if (key === "audio") return qsTr("Audio");
        if (key === "code") return qsTr("Code");
        if (key === "archive") return qsTr("Archive");
        if (key === "document") return qsTr("Document");
        if (key === "text") return qsTr("Text");
        if (key === "font") return qsTr("Font");
        if (key === "application") return qsTr("Application");
        if (key === "file") return qsTr("File");
        return key || "";
    }

    // Single click on a selected item's name starts renaming.
    property bool clickToRename: false
    property bool searchContents: false

    // Only the weight in use is loaded (each file is ~0.5 MB; there are six).
    readonly property string iconFontFile: ({ bold: "Phosphor-Bold", fill: "Phosphor-Fill", duotone: "Phosphor-Duotone",
                                              light: "Phosphor-Light", thin: "Phosphor-Thin" })[phosphorWeight] || "Phosphor"
    FontLoader { id: iconFont; source: "qrc:/loaf/fonts/" + iconFontFile + ".ttf" }

    // The other weights load only once a custom icon or the icon picker
    // needs them.
    property bool allIconWeights: readSetting("customIcons").indexOf("glyph") >= 0
    readonly property var iconWeightFiles: ({ regular: "Phosphor", bold: "Phosphor-Bold", fill: "Phosphor-Fill",
                                             duotone: "Phosphor-Duotone", light: "Phosphor-Light", thin: "Phosphor-Thin" })
    FontLoader { id: wRegular; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor.ttf" : "" }
    FontLoader { id: wBold; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor-Bold.ttf" : "" }
    FontLoader { id: wFill; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor-Fill.ttf" : "" }
    FontLoader { id: wDuotone; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor-Duotone.ttf" : "" }
    FontLoader { id: wLight; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor-Light.ttf" : "" }
    FontLoader { id: wThin; source: theme.allIconWeights ? "qrc:/loaf/fonts/Phosphor-Thin.ttf" : "" }

    function iconFontFor(weight) {
        if (!weight || weight === phosphorWeight)
            return getFontFamily();
        var l = ({ regular: wRegular, bold: wBold, fill: wFill, duotone: wDuotone, light: wLight, thin: wThin })[weight];
        return l && l.status === FontLoader.Ready ? l.name : getFontFamily();
    }

    property string fontChoice: "system" // "system", "google_flex", "opendyslexic", "custom"
    property string customFontFamily: ""
    property string monoFontFamily: ""
    property string density: "comfortable" // "compact", "comfortable", "spacious"
    readonly property real densityFactor: density === "compact" ? 0.85 : (density === "spacious" ? 1.18 : 1.0)
    // Only load bundled fonts when selected so unused TTFs stay out of RAM at startup.
    FontLoader { id: googleFlexFont; source: fontChoice === "google_flex" ? "qrc:/loaf/fonts/GoogleSansFlex-Regular.ttf" : "" }
    FontLoader { id: openDyslexicFont; source: fontChoice === "opendyslexic" ? "qrc:/loaf/fonts/OpenDyslexic-Regular.ttf" : "" }

    readonly property string defaultFontFamily: {
        if (fontChoice === "google_flex")
            return googleFlexFont.status === FontLoader.Ready ? googleFlexFont.name : "Google Sans Flex";
        if (fontChoice === "opendyslexic")
            return openDyslexicFont.status === FontLoader.Ready ? openDyslexicFont.name : "OpenDyslexic";
        if (fontChoice === "custom")
            return customFontFamily;
        if (typeof NativeBridge !== "undefined" && NativeBridge) {
            if (NativeBridge.isAdmin && core) {
                var importedFont = core.imported_admin_font_family();
                if (importedFont !== "")
                    return importedFont;
            }
            return NativeBridge.systemFontFamily();
        }
        return "";
    }
    readonly property string fontFamily: defaultFontFamily
    readonly property string monoFont: monoFontFamily.length > 0 ? monoFontFamily : "monospace"

    property int fontWeight: 400 // 200 to 800

    function fw(isBold) {
        return isBold ? Math.min(900, Math.max(600, fontWeight + 250)) : fontWeight;
    }

    function weightName(w) {
        if (w <= 200) return qsTr("Thin");
        if (w <= 300) return qsTr("Light");
        if (w <= 400) return qsTr("Regular");
        if (w <= 500) return qsTr("Medium");
        if (w <= 600) return qsTr("SemiBold");
        if (w <= 700) return qsTr("Bold");
        return qsTr("Heavy");
    }

    function syncAppFont() {
        if (typeof NativeBridge !== "undefined" && NativeBridge)
            NativeBridge.setApplicationFont(defaultFontFamily, fontWeight);
    }

    function syncScrollStrength() {
        if (typeof NativeBridge !== "undefined" && NativeBridge && "scrollStrength" in NativeBridge)
            NativeBridge.scrollStrength = scrollStrength;
        if (typeof NativeBridge !== "undefined" && NativeBridge && "animate" in NativeBridge)
            NativeBridge.animate = animate;
    }

    property bool highContrast: false

    function getFontFamily() {
        return iconFont.status === FontLoader.Ready ? iconFont.name : iconFontFile;
    }

    readonly property bool isDark: themeMode === "dark" ? true
        : (themeMode === "light" ? false
        : ((typeof core !== "undefined" && core && typeof core.is_dark === "boolean") ? core.is_dark
        : false))

    readonly property var wallpaperData: {
        try {
            return JSON.parse(core ? core.wallpaper_colors_json : "{}")
        } catch (e) {
            return {}
        }
    }

    function wp(key, fallback, isDarkTheme) {
        if (!wallpaperData || typeof wallpaperData !== "object") return fallback;
        if (isDarkTheme && wallpaperData.dark && wallpaperData.dark[key]) return wallpaperData.dark[key];
        if (!isDarkTheme && wallpaperData.light && wallpaperData.light[key]) return wallpaperData.light[key];
        if (isDarkTheme && wallpaperData[key]) return wallpaperData[key];
        if (!isDarkTheme && wallpaperData["light_" + key]) return wallpaperData["light_" + key];
        return fallback;
    }

    readonly property var palettes: ({
        "wallpaper": {
            darkBg: wp("background", "#121214", true),
            darkSurfaceLowest: wp("surface_container_lowest", "#0d0e0f", true),
            darkSurfaceLow: wp("surface_container_low", "#18191a", true),
            darkSurface: wp("surface_container", "#1e2021", true),
            darkSurfaceHigh: wp("surface_container_high", "#282a2b", true),
            darkSurfaceHighest: wp("surface_container_highest", "#333537", true),
            darkPrimary: wp("primary", "#cfc6ab", true),
            darkFg: wp("on_primary", "#201b0a", true),
            darkContainer: wp("primary_container", "#4c4732", true),
            darkContainerFg: wp("on_primary_container", "#ece2c6", true),
            darkSecondaryContainer: wp("secondary_container", "#454336", true),
            darkSecondaryContainerFg: wp("on_secondary_container", "#ece2c6", true),
            darkTertiaryContainer: wp("tertiary_container", "#524332", true),
            darkTextMain: wp("on_surface", "#e6e2dd", true),
            darkTextMuted: wp("on_surface_variant", "#cac6c1", true),
            darkOutline: wp("outline", "#92908a", true),
            darkOutlineVariant: wp("outline_variant", "#484742", true),

            lightBg: wp("background", "#fcf8f4", false),
            lightSurfaceLowest: wp("surface_container_lowest", "#ffffff", false),
            lightSurfaceLow: wp("surface_container_low", "#f7f2ed", false),
            lightSurface: wp("surface_container", "#f1ece6", false),
            lightSurfaceHigh: wp("surface_container_high", "#ebe5df", false),
            lightSurfaceHighest: wp("surface_container_highest", "#e5dfd8", false),
            lightPrimary: wp("primary", "#655e48", false),
            lightFg: wp("on_primary", "#ffffff", false),
            lightContainer: wp("primary_container", "#ece2c6", false),
            lightContainerFg: wp("on_primary_container", "#201b0a", false),
            lightSecondaryContainer: wp("secondary_container", "#ece2cf", false),
            lightSecondaryContainerFg: wp("on_secondary_container", "#201b0a", false),
            lightTertiaryContainer: wp("tertiary_container", "#f0ddd0", false),
            lightTextMain: wp("on_surface", "#1d1c16", false),
            lightTextMuted: wp("on_surface_variant", "#525048", false),
            lightOutline: wp("outline", "#7a7770", false),
            lightOutlineVariant: wp("outline_variant", "#cbc7be", false)
        },
        "lavender": {
            darkBg: "#121214",
            darkSurfaceLowest: "#0d0e0f",
            darkSurfaceLow: "#18181b",
            darkSurface: "#1f1f23",
            darkSurfaceHigh: "#29292f",
            darkSurfaceHighest: "#35343c",
            darkPrimary: "#d0bcff",
            darkFg: "#381e72",
            darkContainer: "#4f378b",
            darkContainerFg: "#eaddff",
            darkSecondaryContainer: "#4a4458",
            darkSecondaryContainerFg: "#eaddff",
            darkTertiaryContainer: "#633b48",
            darkTextMain: "#e6e6e8",
            darkTextMuted: "#b2adb9",
            darkOutline: "#938f99",
            darkOutlineVariant: "#49454f",

            lightBg: "#faf8fc",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f4eef7",
            lightSurface: "#eee8f1",
            lightSurfaceHigh: "#e8e2eb",
            lightSurfaceHighest: "#e2dce5",
            lightPrimary: "#65558f",
            lightFg: "#ffffff",
            lightContainer: "#eaddff",
            lightContainerFg: "#210f47",
            lightSecondaryContainer: "#e8def8",
            lightSecondaryContainerFg: "#1d192b",
            lightTertiaryContainer: "#ffd8e4",
            lightTextMain: "#1d1b20",
            lightTextMuted: "#5e5765",
            lightOutline: "#79747e",
            lightOutlineVariant: "#cac4d0"
        },
        "amber": {
            darkBg: "#131315",
            darkSurfaceLowest: "#0d0e0f",
            darkSurfaceLow: "#19181a",
            darkSurface: "#212023",
            darkSurfaceHigh: "#2c2a2f",
            darkSurfaceHighest: "#38363c",
            darkPrimary: "#f5bd6d",
            darkFg: "#432c00",
            darkContainer: "#5e4100",
            darkContainerFg: "#ffdea7",
            darkSecondaryContainer: "#443a29",
            darkSecondaryContainerFg: "#ffdea7",
            darkTertiaryContainer: "#52361c",
            darkTextMain: "#f5ede4",
            darkTextMuted: "#cbbfae",
            darkOutline: "#958978",
            darkOutlineVariant: "#484136",

            lightBg: "#fdf8f4",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f7efe7",
            lightSurface: "#ede4db",
            lightSurfaceHigh: "#e2d8cd",
            lightSurfaceHighest: "#d6cbc0",
            lightPrimary: "#825500",
            lightFg: "#ffffff",
            lightContainer: "#ffdea7",
            lightContainerFg: "#2a1800",
            lightSecondaryContainer: "#f0dfc8",
            lightSecondaryContainerFg: "#2f1e00",
            lightTertiaryContainer: "#ffdcc1",
            lightTextMain: "#221b14",
            lightTextMuted: "#544b3f",
            lightOutline: "#867b6e",
            lightOutlineVariant: "#c4b7a7"
        },
        "catppuccin": {
            darkBg: "#1e1e2e",
            darkSurfaceLowest: "#11111b",
            darkSurfaceLow: "#181825",
            darkSurface: "#24253a",
            darkSurfaceHigh: "#313244",
            darkSurfaceHighest: "#45475a",
            darkPrimary: "#cba6f7",
            darkFg: "#11111b",
            darkContainer: "#45475a",
            darkContainerFg: "#cdd6f4",
            darkSecondaryContainer: "#313244",
            darkSecondaryContainerFg: "#89b4fa",
            darkTertiaryContainer: "#453347",
            darkTextMain: "#cdd6f4",
            darkTextMuted: "#a6adc8",
            darkOutline: "#7f849c",
            darkOutlineVariant: "#45475a",

            lightBg: "#eff1f5",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f5f6f8",
            lightSurface: "#e6e9ef",
            lightSurfaceHigh: "#dce0e8",
            lightSurfaceHighest: "#ccd0da",
            lightPrimary: "#8839ef",
            lightFg: "#ffffff",
            lightContainer: "#dce0e8",
            lightContainerFg: "#5c1db6",
            lightSecondaryContainer: "#ccd0da",
            lightSecondaryContainerFg: "#0c4ecf",
            lightTertiaryContainer: "#e8c0cc",
            lightTextMain: "#4c4f69",
            lightTextMuted: "#5c5f77",
            lightOutline: "#8c8fa1",
            lightOutlineVariant: "#bcc0cc"
        },
        "nord": {
            darkBg: "#2e3440",
            darkSurfaceLowest: "#1e222a",
            darkSurfaceLow: "#242933",
            darkSurface: "#353c4a",
            darkSurfaceHigh: "#3b4252",
            darkSurfaceHighest: "#434c5e",
            darkPrimary: "#88c0d0",
            darkFg: "#1f232a",
            darkContainer: "#434c5e",
            darkContainerFg: "#eceff4",
            darkSecondaryContainer: "#3b4252",
            darkSecondaryContainerFg: "#8fbcbb",
            darkTertiaryContainer: "#4c3a42",
            darkTextMain: "#eceff4",
            darkTextMuted: "#abb5c7",
            darkOutline: "#616e88",
            darkOutlineVariant: "#434c5e",

            lightBg: "#eceff4",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f4f6f9",
            lightSurface: "#e5e9f0",
            lightSurfaceHigh: "#d8dee9",
            lightSurfaceHighest: "#cbd3df",
            lightPrimary: "#3b608a",
            lightFg: "#ffffff",
            lightContainer: "#d8dee9",
            lightContainerFg: "#2e3440",
            lightSecondaryContainer: "#ccd5e2",
            lightSecondaryContainerFg: "#234167",
            lightTertiaryContainer: "#dfc5c5",
            lightTextMain: "#2e3440",
            lightTextMuted: "#434c5e",
            lightOutline: "#6b778f",
            lightOutlineVariant: "#c2cbda"
        },
        "tokyonight": {
            darkBg: "#1a1b26",
            darkSurfaceLowest: "#13141c",
            darkSurfaceLow: "#16161e",
            darkSurface: "#1f2335",
            darkSurfaceHigh: "#24283b",
            darkSurfaceHighest: "#292e42",
            darkPrimary: "#7aa2f7",
            darkFg: "#15161e",
            darkContainer: "#292e42",
            darkContainerFg: "#c0caf5",
            darkSecondaryContainer: "#232c45",
            darkSecondaryContainerFg: "#7dcfff",
            darkTertiaryContainer: "#4a2c3d",
            darkTextMain: "#c0caf5",
            darkTextMuted: "#8994bd",
            darkOutline: "#565f89",
            darkOutlineVariant: "#343b58",

            lightBg: "#e6e7ed",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#edeef3",
            lightSurface: "#dfe0e8",
            lightSurfaceHigh: "#d1d3de",
            lightSurfaceHighest: "#c4c6d3",
            lightPrimary: "#34548a",
            lightFg: "#ffffff",
            lightContainer: "#d1d3de",
            lightContainerFg: "#1a1b26",
            lightSecondaryContainer: "#c4cae0",
            lightSecondaryContainerFg: "#192e59",
            lightTertiaryContainer: "#dbb8c3",
            lightTextMain: "#2e3347",
            lightTextMuted: "#4e546e",
            lightOutline: "#6d738f",
            lightOutlineVariant: "#b6b9cb"
        },
        "gruvbox": {
            darkBg: "#282828",
            darkSurfaceLowest: "#1d2021",
            darkSurfaceLow: "#222425",
            darkSurface: "#32302f",
            darkSurfaceHigh: "#3c3836",
            darkSurfaceHighest: "#504945",
            darkPrimary: "#fabd2f",
            darkFg: "#1d2021",
            darkContainer: "#504945",
            darkContainerFg: "#fabd2f",
            darkSecondaryContainer: "#3e3832",
            darkSecondaryContainerFg: "#fadb7f",
            darkTertiaryContainer: "#4c2c2a",
            darkTextMain: "#ebdbb2",
            darkTextMuted: "#bdae93",
            darkOutline: "#7c6f64",
            darkOutlineVariant: "#48433f",

            lightBg: "#fbf1c7",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f6ebc1",
            lightSurface: "#ebdbb2",
            lightSurfaceHigh: "#d5c4a1",
            lightSurfaceHighest: "#bdae93",
            lightPrimary: "#af3a03",
            lightFg: "#ffffff",
            lightContainer: "#d5c4a1",
            lightContainerFg: "#282828",
            lightSecondaryContainer: "#ddcdab",
            lightSecondaryContainerFg: "#7c3504",
            lightTertiaryContainer: "#e0b4a4",
            lightTextMain: "#282828",
            lightTextMuted: "#504945",
            lightOutline: "#7c6f64",
            lightOutlineVariant: "#bdae93"
        },
        "rosepine": {
            darkBg: "#191724",
            darkSurfaceLowest: "#110f1a",
            darkSurfaceLow: "#151320",
            darkSurface: "#1f1d2e",
            darkSurfaceHigh: "#26233a",
            darkSurfaceHighest: "#393552",
            darkPrimary: "#ebbcba",
            darkFg: "#191724",
            darkContainer: "#393552",
            darkContainerFg: "#e0def4",
            darkSecondaryContainer: "#2a273f",
            darkSecondaryContainerFg: "#9ccfd8",
            darkTertiaryContainer: "#3e2b3d",
            darkTextMain: "#e0def4",
            darkTextMuted: "#a29eb8",
            darkOutline: "#6e6a86",
            darkOutlineVariant: "#38344e",

            lightBg: "#faf4ed",
            lightSurfaceLowest: "#ffffff",
            lightSurfaceLow: "#f6ede3",
            lightSurface: "#fffaf3",
            lightSurfaceHigh: "#f2e9de",
            lightSurfaceHighest: "#e4dcd0",
            lightPrimary: "#b85854",
            lightFg: "#ffffff",
            lightContainer: "#f2e9de",
            lightContainerFg: "#575279",
            lightSecondaryContainer: "#e8dfd3",
            lightSecondaryContainerFg: "#184f65",
            lightTertiaryContainer: "#dfbebe",
            lightTextMain: "#575279",
            lightTextMuted: "#68637e",
            lightOutline: "#797593",
            lightOutlineVariant: "#d2c9bd"
        }
    })


    readonly property var activePalette: palettes[accentName] || palettes["lavender"]

    // Background & Surfaces
    readonly property color background: highContrast
        ? (isDark ? "#000000" : "#ffffff")
        : (isDark ? activePalette.darkBg : activePalette.lightBg)
    readonly property color surfaceDim: highContrast
        ? (isDark ? "#080808" : "#f0f0f0")
        : (isDark ? activePalette.darkBg : activePalette.lightSurfaceLow)
    readonly property color surface: highContrast
        ? (isDark ? "#0c0c0e" : "#f8f8fa")
        : (isDark ? activePalette.darkBg : activePalette.lightBg)
    readonly property color surfaceBright: highContrast
        ? (isDark ? "#2a2a30" : "#ffffff")
        : (isDark ? activePalette.darkSurfaceHighest : activePalette.lightSurfaceLowest)
    readonly property color surfaceContainerLowest: highContrast
        ? (isDark ? "#050505" : "#ffffff")
        : (isDark ? activePalette.darkSurfaceLowest : activePalette.lightSurfaceLowest)
    readonly property color surfaceContainerLow: highContrast
        ? (isDark ? "#101014" : "#f2f2f4")
        : (isDark ? activePalette.darkSurfaceLow : activePalette.lightSurfaceLow)
    readonly property color surfaceContainer: highContrast
        ? (isDark ? "#18181c" : "#e8e8ec")
        : (isDark ? activePalette.darkSurface : activePalette.lightSurface)
    readonly property color surfaceContainerHigh: highContrast
        ? (isDark ? "#222228" : "#dedee4")
        : (isDark ? activePalette.darkSurfaceHigh : activePalette.lightSurfaceHigh)
    readonly property color surfaceContainerHighest: highContrast
        ? (isDark ? "#2c2c34" : "#d4d4dc")
        : (isDark ? activePalette.darkSurfaceHighest : activePalette.lightSurfaceHighest)

    // Primary Accents
    readonly property color rawPrimary: isDark ? activePalette.darkPrimary : activePalette.lightPrimary
    readonly property color primary: highContrast
        ? (isDark ? Qt.lighter(rawPrimary, 1.25) : Qt.darker(rawPrimary, 1.35))
        : rawPrimary
    readonly property color primaryFg: isDark ? activePalette.darkFg : activePalette.lightFg
    readonly property color primaryContainer: isDark ? activePalette.darkContainer : activePalette.lightContainer
    readonly property color primaryContainerFg: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : (isDark ? activePalette.darkContainerFg : activePalette.lightContainerFg)

    // Secondary Accents
    readonly property color secondaryContainer: isDark ? activePalette.darkSecondaryContainer : activePalette.lightSecondaryContainer
    readonly property color secondaryContainerFg: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : (isDark ? activePalette.darkSecondaryContainerFg : activePalette.lightSecondaryContainerFg)
    readonly property color tertiaryContainer: isDark ? activePalette.darkTertiaryContainer : activePalette.lightTertiaryContainer

    // Text & Outlines
    readonly property color textMain: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : (isDark ? activePalette.darkTextMain : activePalette.lightTextMain)
    readonly property color textMuted: highContrast
        ? (isDark ? "#e4e4e8" : "#242428")
        : (isDark ? activePalette.darkTextMuted : activePalette.lightTextMuted)
    readonly property color outline: highContrast
        ? (isDark ? "#dcdce2" : "#24242c")
        : (isDark ? activePalette.darkOutline : activePalette.lightOutline)
    readonly property color outlineVariant: highContrast
        ? (isDark ? "#8e8e98" : "#60606a")
        : (isDark ? activePalette.darkOutlineVariant : activePalette.lightOutlineVariant)

    // Semantic component tokens (derived so components never pick raw surface tokens)
    readonly property color menuSurface: isDark ? activePalette.darkSurfaceHigh : activePalette.lightSurfaceLowest
    readonly property color hoverOverlay: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.08) : Qt.rgba(0.0, 0.0, 0.0, 0.06)
    readonly property color activeOverlay: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.14) : Qt.rgba(0.0, 0.0, 0.0, 0.10)
    readonly property color menuItemHover: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.09) : Qt.rgba(0.0, 0.0, 0.0, 0.05)
    readonly property color scrim: isDark ? Qt.rgba(0.0, 0.0, 0.0, 0.60) : Qt.rgba(0.0, 0.0, 0.0, 0.35)
    readonly property color shadow: isDark ? Qt.rgba(0.0, 0.0, 0.0, 0.45) : Qt.rgba(0.0, 0.0, 0.0, 0.14)
    readonly property color selectionBox: Qt.rgba(primary.r, primary.g, primary.b, isDark ? 0.24 : 0.16)
    readonly property color syntaxString: isDark ? tertiaryContainer : primary
    readonly property color syntaxNumber: isDark ? secondaryContainerFg : primary
    readonly property color syntaxKeyword: primary
    readonly property color danger: isDark ? "#e8a191" : "#a33d2a"
    readonly property color dangerContainer: isDark ? "#4d211a" : "#f5ded6"
    readonly property color dangerFg: isDark ? "#690005" : "#ffffff"
    readonly property color track: isDark ? activePalette.darkSurfaceHighest : activePalette.lightSurfaceHigh
    readonly property color borderSubtle: outlineVariant
    readonly property color separator: outlineVariant

    // Corner radius setting. 12 is the default; every radius scales relative to it.
    property int cornerRadius: 12
    function scaledRadius(base: real): real {
        return base * cornerRadius / 12;
    }

    // 0 = square, 12 = full pill (default), >12 = full pill.
    function pillRadius(width: real, height: real): real {
        return Math.min(width, height) / 2 * Math.min(cornerRadius / 12, 1);
    }

    readonly property real radiusXl: scaledRadius(28)
    readonly property real radiusL: scaledRadius(18)
    readonly property real radiusM: cornerRadius
    readonly property real radiusS: scaledRadius(8)

    // M3 Expressive motion scheme as Qt SpringAnimation parameters. Qt's
    // spring/damping are not stiffness/damping-ratio, so each pair was fitted
    // to the official curve (expressive spatial: fast 800/0.6, default
    // 380/0.8, slow 200/0.8; effects: 3800, 1600, 800 at damping 1) and
    // matches it within ~1% RMS. Spatial = position, size, corners, rotation
    // (overshoots); effects = opacity, colour-ish values (no overshoot).
    readonly property real springFast: 4.0
    readonly property real springFastDamping: 0.3
    readonly property real springDefault: 2.0
    readonly property real springDefaultDamping: 0.3
    readonly property real springSlow: 1.0
    readonly property real springSlowDamping: 0.2
    readonly property real effectsFast: 10.0
    readonly property real effectsFastDamping: 0.6
    readonly property real effectsDefault: 6.0
    readonly property real effectsDefaultDamping: 0.5
    readonly property real effectsSlow: 3.0
    readonly property real effectsSlowDamping: 0.35

    readonly property int durationFast: animate ? 150 : 0
    readonly property int durationNormal: animate ? 250 : 0

    function readSetting(key) {
        if (typeof core === "undefined" || !core)
            return "";
        var value = core.get_setting(key);
        return (value === undefined || value === null) ? "" : String(value);
    }

    function writeSetting(key, value) {
        if (!loaded)
            return;
        if (typeof core === "undefined" || !core)
            return;
        core.set_setting(key, String(value));
    }

    function loadSettings() {
        var value = "";

        value = readSetting("themeMode");
        if (value.length > 0) themeMode = value;
        value = readSetting("language");
        if (value.length > 0) language = value;
        value = readSetting("backgroundOpacity");
        if (value.trim().length > 0 && isFinite(Number(value)))
            backgroundOpacity = Math.max(0.0, Math.min(1.0, Number(value)));
        value = readSetting("panelOpacity");
        if (value.trim().length > 0 && isFinite(Number(value)))
            panelOpacity = Math.max(0.0, Math.min(1.0, Number(value)));
        value = readSetting("accentName");
        if (value.length > 0) accentName = value;
        if (accentName === "wallpaper" && typeof core !== "undefined" && core)
            core.reload_wallpaper_colors();
        value = readSetting("wallpaperPaletteSource");
        if (value.length > 0) wallpaperPaletteSource = value;
        if (typeof core !== "undefined" && core) {
            try {
                availableWallpaperPaletteSources =
                    JSON.parse(core.wallpaperPaletteSourcesJson() || "[]");
            } catch (e) {
                availableWallpaperPaletteSources = [];
            }
        }
        value = readSetting("iconSource");
        if (value.length > 0) iconSource = value;
        value = readSetting("customIconTheme");
        if (value.length > 0) customIconTheme = value;
        value = readSetting("phosphorWeight");
        if (value.length > 0) phosphorWeight = value;
        value = readSetting("dragAction");
        if (value.length > 0) dragAction = value;

        value = readSetting("showThumbnails");
        if (value.length > 0) showThumbnails = (value === "true");
        value = readSetting("thumbnailShape");
        if (value === "square" || value === "original") thumbnailShape = value;
        value = readSetting("showExperimentalIcons");
        if (value.length > 0) showExperimentalIcons = (value === "true");
        value = readSetting("showAdvancedArchives");
        if (value.length > 0) showAdvancedArchives = (value === "true");

        value = readSetting("shareViaLinkEnabled");
        if (value.length > 0) shareViaLinkEnabled = (value === "true");
        value = readSetting("smbAutoDiscovery");
        if (value.length > 0) smbAutoDiscovery = (value !== "false");

        value = readSetting("shareProvider");
        if (value === "lan") value = "local";
        if (value.length > 0) shareProvider = value;

        value = readSetting("shareCompressFolders");
        if (value.length > 0) shareCompressFolders = (value === "true");

        value = readSetting("shareCompressFiles");
        if (value.length > 0) shareCompressFiles = (value === "true");

        value = readSetting("shareCompressFormat");
        if (value.length > 0) shareCompressFormat = value;

        value = readSetting("sharePassword");
        if (value.length > 0) sharePassword = value;

        value = readSetting("shareExpirationHours");
        if (value.length > 0) shareExpirationHours = parseInt(value) || 0;

        value = readSetting("shareThrottleKbps");
        if (value.length > 0) shareThrottleKbps = parseInt(value) || 0;
        value = readSetting("lowPower");
        if (value.length > 0) lowPowerSetting = value;
        value = readSetting("reduceMotion");
        if (value.length > 0) reduceMotionSetting = (value === "true");
        value = readSetting("zoomIndex");
        if (value.length > 0) zoomIndex = parseInt(value);
        value = readSetting("fontScale");
        if (value.length > 0) fontScaleSetting = parseFloat(value) || 1.0;
        value = readSetting("clickToRename");
        if (value.length > 0) clickToRename = (value === "true");
        value = readSetting("searchContents");
        if (value.length > 0) searchContents = (value === "true");
        value = readSetting("contextMenuMode");
        if (value.length > 0) contextMenuMode = value;
        value = readSetting("disabledMenuItems");
        if (value.length > 0) {
            try { disabledMenuItems = JSON.parse(value); } catch (e) { disabledMenuItems = {}; }
        }
        value = readSetting("hideTrashWhenEmpty");
        if (value.length > 0) hideTrashWhenEmpty = (value === "true");
        value = readSetting("toolbarOperations");
        if (value.length > 0) toolbarOperations = value;
        value = readSetting("showNewTabButton");
        if (value.length > 0) showNewTabButton = (value === "true");
        value = readSetting("showNewWindowButton");
        if (value.length > 0) showNewWindowButton = (value === "true");
        // Migrate the old combined toggle (pre per-button setting).
        value = readSetting("showNewTabWindowButtons");
        if (value.length > 0 && readSetting("showNewTabButton").length === 0) {
            showNewTabButton = (value === "true");
            showNewWindowButton = (value === "true");
        }
        value = readSetting("pathBarMode");
        if (value.length > 0) pathBarMode = value;
        value = readSetting("openFolderMode");
        if (value.length > 0) openFolderMode = value;
        value = readSetting("archiveOpenAction");
        if (value === "browse" || value === "extract" || value === "open") archiveOpenAction = value;
        value = readSetting("keybindings");
        if (value.length > 0) {
            try { keybindings = JSON.parse(value); } catch (e) { keybindings = {}; }
        }
        value = readSetting("clickToOpen");
        if (value.length > 0) clickToOpen = value;
        value = readSetting("iconColorMode");
        if (value === "folders" || value === "files" || value === "all" || value === "none")
            iconColorMode = value;
        value = readSetting("iconColor");
        if (value === "primary" || value === "secondary" || value === "tertiary"
            || value === "danger" || value === "textMain" || value === "textMuted")
            iconColor = value;
        value = readSetting("showOutlines");
        if (value.length > 0) showOutlines = (value !== "false");
        value = readSetting("outlineIntensity");
        if (value.length > 0 && isFinite(parseInt(value)))
            outlineIntensity = Math.max(0, Math.min(100, parseInt(value)));
        value = readSetting("cornerRadius");
        if (value.length > 0 && isFinite(parseInt(value)))
            cornerRadius = Math.max(0, Math.min(24, parseInt(value)));
        value = readSetting("showTooltips");
        if (value.length > 0) showTooltips = (value !== "false");
        value = readSetting("showBackgroundShapes");
        if (value.length > 0) showBackgroundShapes = (value !== "false");
        value = readSetting("fontChoice");
        if (value.length > 0) fontChoice = value;
        value = readSetting("customFontFamily");
        if (value.length > 0) customFontFamily = value;
        value = readSetting("monoFontFamily");
        if (value.length > 0) monoFontFamily = value;
        value = readSetting("density");
        if (value === "compact" || value === "comfortable" || value === "spacious") density = value;
        value = readSetting("fontWeight");
        if (value.length > 0 && isFinite(parseInt(value)))
            fontWeight = Math.max(200, Math.min(800, parseInt(value)));
        value = readSetting("highContrast");
        if (value.length > 0) highContrast = (value === "true");
        value = readSetting("scrollStrength");
        if (value.trim().length > 0 && isFinite(Number(value))) {
            var parsedScroll = Math.round(Number(value));
            scrollStrength = Math.max(1, Math.min(100, parsedScroll));
        } else {
            scrollStrength = 33;
        }

        value = readSetting("sidebarShowInternalDrives");
        if (value.length > 0) sidebarShowInternalDrives = (value === "true");
        value = readSetting("sidebarHiddenDrives");
        if (value.length > 0) {
            try { sidebarHiddenDrives = JSON.parse(value); } catch (e) { sidebarHiddenDrives = {}; }
        }
        value = readSetting("sidebarTab");
        if (value.length > 0) sidebarTab = value;
        value = readSetting("sidebarCollapsedSections");
        if (value.length > 0) {
            try { sidebarCollapsedSections = JSON.parse(value); } catch (e) { sidebarCollapsedSections = {}; }
        }
        value = readSetting("sidebarCustomTabs");
        if (value.length > 0) {
            try { sidebarCustomTabs = JSON.parse(value); } catch (e) { sidebarCustomTabs = []; }
        }
        loaded = true;
        syncAppFont();
        syncScrollStrength();
    }

    function isDriveHiddenInSidebar(deviceId) {
        if (!deviceId) return false;
        return Boolean(sidebarHiddenDrives && sidebarHiddenDrives[deviceId] === true);
    }

    function setDriveHiddenInSidebar(deviceId, hidden) {
        if (!deviceId) return;
        var copy = Object.assign({}, sidebarHiddenDrives);
        if (hidden) {
            copy[deviceId] = true;
        } else {
            delete copy[deviceId];
        }
        sidebarHiddenDrives = copy;
    }

    function isSectionCollapsed(secKey) {
        if (!secKey) return false;
        return Boolean(sidebarCollapsedSections && sidebarCollapsedSections[secKey] === true);
    }

    function toggleSectionCollapsed(secKey) {
        if (!secKey) return;
        var copy = Object.assign({}, sidebarCollapsedSections);
        copy[secKey] = !copy[secKey];
        sidebarCollapsedSections = copy;
    }

    function setSectionCollapsed(secKey, collapsed) {
        if (!secKey) return;
        var copy = Object.assign({}, sidebarCollapsedSections);
        if (collapsed) copy[secKey] = true;
        else delete copy[secKey];
        sidebarCollapsedSections = copy;
    }

    function addCustomTab(name, icon) {
        var n = String(name || "").trim();
        if (n.length === 0) return "";
        var id = "tab_" + Date.now();
        var arr = (sidebarCustomTabs || []).slice();
        arr.push({
            id: id,
            name: n,
            icon: icon || "folder-simple",
            items: []
        });
        sidebarCustomTabs = arr;
        return id;
    }

    function removeCustomTab(tabId) {
        if (!tabId) return;
        var arr = (sidebarCustomTabs || []).filter(function(t) { return t && t.id !== tabId; });
        sidebarCustomTabs = arr;
    }

    function renameCustomTab(tabId, newName) {
        var n = String(newName || "").trim();
        if (!tabId || n.length === 0) return;
        var arr = (sidebarCustomTabs || []).map(function(t) {
            if (t && t.id === tabId) {
                var copy = Object.assign({}, t);
                copy.name = n;
                return copy;
            }
            return t;
        });
        sidebarCustomTabs = arr;
    }

    function addCustomTabItem(tabId, item) {
        if (!tabId || !item || !item.path) return;
        var arr = (sidebarCustomTabs || []).map(function(t) {
            if (t && t.id === tabId) {
                var copy = Object.assign({}, t);
                var items = (copy.items || []).slice();
                for (var i = 0; i < items.length; ++i) {
                    if (items[i] && items[i].path === item.path) return copy;
                }
                var p = String(item.path);
                var defaultName = p.substring(p.lastIndexOf("/") + 1) || p;
                items.push({
                    id: item.id || ("item_" + Date.now() + "_" + items.length),
                    name: item.name || defaultName,
                    path: item.path,
                    icon: item.icon || "folder"
                });
                copy.items = items;
                return copy;
            }
            return t;
        });
        sidebarCustomTabs = arr;
    }

    function removeCustomTabItem(tabId, itemId) {
        if (!tabId || !itemId) return;
        var arr = (sidebarCustomTabs || []).map(function(t) {
            if (t && t.id === tabId) {
                var copy = Object.assign({}, t);
                copy.items = (copy.items || []).filter(function(it) {
                    return it && it.id !== itemId && it.path !== itemId;
                });
                return copy;
            }
            return t;
        });
        sidebarCustomTabs = arr;
    }

    // Writes are skipped until the stored values have been read.
    property bool loaded: false

    Component.onCompleted: loadSettings()

    onThemeModeChanged: writeSetting("themeMode", themeMode)
    onBackgroundOpacityChanged: writeSetting("backgroundOpacity", backgroundOpacity)
    onPanelOpacityChanged: writeSetting("panelOpacity", panelOpacity)
    onAccentNameChanged: {
        writeSetting("accentName", accentName);
        if (accentName === "wallpaper" && typeof core !== "undefined" && core)
            core.reload_wallpaper_colors();
    }

    onWallpaperPaletteSourceChanged: {
        writeSetting("wallpaperPaletteSource", wallpaperPaletteSource);
        if (accentName === "wallpaper" && typeof core !== "undefined" && core)
            core.reload_wallpaper_colors();
    }
    onIconSourceChanged: writeSetting("iconSource", iconSource)
    onCustomIconThemeChanged: writeSetting("customIconTheme", customIconTheme)
    onPhosphorWeightChanged: writeSetting("phosphorWeight", phosphorWeight)
    onDragActionChanged: writeSetting("dragAction", dragAction)
    onShowThumbnailsChanged: writeSetting("showThumbnails", showThumbnails)
    onThumbnailShapeChanged: writeSetting("thumbnailShape", thumbnailShape)
    onShowExperimentalIconsChanged: writeSetting("showExperimentalIcons", showExperimentalIcons)
    onShowAdvancedArchivesChanged: writeSetting("showAdvancedArchives", showAdvancedArchives)
    onShareViaLinkEnabledChanged: writeSetting("shareViaLinkEnabled", shareViaLinkEnabled)
    onSmbAutoDiscoveryChanged: {
        writeSetting("smbAutoDiscovery", smbAutoDiscovery);
        if (typeof core !== "undefined" && core)
            core.set_smb_discovery_enabled(smbAutoDiscovery);
    }
    onShareProviderChanged: writeSetting("shareProvider", shareProvider)
    onShareCompressFoldersChanged: writeSetting("shareCompressFolders", shareCompressFolders)
    onShareCompressFilesChanged: writeSetting("shareCompressFiles", shareCompressFiles)
    onShareCompressFormatChanged: writeSetting("shareCompressFormat", shareCompressFormat)
    onSharePasswordChanged: writeSetting("sharePassword", sharePassword)
    onShareExpirationHoursChanged: writeSetting("shareExpirationHours", shareExpirationHours)
    onShareThrottleKbpsChanged: writeSetting("shareThrottleKbps", shareThrottleKbps)
    onLowPowerSettingChanged: writeSetting("lowPower", lowPowerSetting)
    onReduceMotionSettingChanged: writeSetting("reduceMotion", reduceMotionSetting)
    onZoomIndexChanged: writeSetting("zoomIndex", zoomIndex)
    onFontScaleSettingChanged: writeSetting("fontScale", fontScaleSetting)
    onClickToRenameChanged: writeSetting("clickToRename", clickToRename)
    onSearchContentsChanged: writeSetting("searchContents", searchContents)
    onContextMenuModeChanged: writeSetting("contextMenuMode", contextMenuMode)
    onDisabledMenuItemsChanged: writeSetting("disabledMenuItems", JSON.stringify(disabledMenuItems))
    onHideTrashWhenEmptyChanged: writeSetting("hideTrashWhenEmpty", hideTrashWhenEmpty)
    onToolbarOperationsChanged: writeSetting("toolbarOperations", toolbarOperations)
    onShowNewTabButtonChanged: writeSetting("showNewTabButton", showNewTabButton ? "true" : "false")
    onShowNewWindowButtonChanged: writeSetting("showNewWindowButton", showNewWindowButton ? "true" : "false")
    onPathBarModeChanged: writeSetting("pathBarMode", pathBarMode)
    onOpenFolderModeChanged: writeSetting("openFolderMode", openFolderMode)
    onArchiveOpenActionChanged: writeSetting("archiveOpenAction", archiveOpenAction)
    onKeybindingsChanged: writeSetting("keybindings", JSON.stringify(keybindings))
    onClickToOpenChanged: writeSetting("clickToOpen", clickToOpen)
    onIconColorModeChanged: writeSetting("iconColorMode", iconColorMode)
    onIconColorChanged: writeSetting("iconColor", iconColor)
    onShowOutlinesChanged: writeSetting("showOutlines", showOutlines ? "true" : "false")
    onOutlineIntensityChanged: writeSetting("outlineIntensity", String(outlineIntensity))
    onCornerRadiusChanged: writeSetting("cornerRadius", String(cornerRadius))
    onShowTooltipsChanged: writeSetting("showTooltips", showTooltips ? "true" : "false")
    onShowBackgroundShapesChanged: writeSetting("showBackgroundShapes", showBackgroundShapes ? "true" : "false")
    onFontChoiceChanged: { writeSetting("fontChoice", fontChoice); syncAppFont(); }
    onCustomFontFamilyChanged: { writeSetting("customFontFamily", customFontFamily); syncAppFont(); }
    onMonoFontFamilyChanged: writeSetting("monoFontFamily", monoFontFamily)
    onDensityChanged: writeSetting("density", density)
    onFontWeightChanged: { writeSetting("fontWeight", fontWeight); syncAppFont(); }
    onAnimateChanged: syncScrollStrength()
    onDefaultFontFamilyChanged: syncAppFont()
    onHighContrastChanged: writeSetting("highContrast", highContrast ? "true" : "false")
    onScrollStrengthChanged: {
        writeSetting("scrollStrength", scrollStrength);
        syncScrollStrength();
    }
    onSidebarShowInternalDrivesChanged: writeSetting("sidebarShowInternalDrives", sidebarShowInternalDrives ? "true" : "false")
    onSidebarHiddenDrivesChanged: writeSetting("sidebarHiddenDrives", JSON.stringify(sidebarHiddenDrives))
    onSidebarTabChanged: writeSetting("sidebarTab", sidebarTab)
    onSidebarCollapsedSectionsChanged: writeSetting("sidebarCollapsedSections", JSON.stringify(sidebarCollapsedSections))
    onSidebarCustomTabsChanged: writeSetting("sidebarCustomTabs", JSON.stringify(sidebarCustomTabs))
}
