import QtQuick
import M3Shapes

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
    // Translucent panels and their hover effects.
    readonly property bool submenuEffects: effectivePanelOpacity < 1.0

    readonly property real effectiveBackgroundOpacity: lowPower ? 1.0
        : (isFinite(backgroundOpacity) ? Math.max(0.0, Math.min(1.0, backgroundOpacity)) : 1.0)
    readonly property real effectivePanelOpacity: lowPower ? 1.0
        : (isFinite(panelOpacity) ? Math.max(0.0, Math.min(1.0, panelOpacity)) : 1.0)
    readonly property real effectiveMenuOpacity: lowPower || menuOpacity < 0 ? effectivePanelOpacity : menuOpacity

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
    // "wallpaper", "custom" or the id of a .loaf palette.
    property string accentName: "wallpaper"
    property string customAccentColor: "#8b5cf6"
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
    // Small dots on files for git and sync status.
    property bool showStatusDots: true
    // "square": thumbnails cropped to the icon box; "original": their own aspect ratio.
    property string thumbnailShape: "square"
    readonly property var thumbnailShapes: ["square", "original", "circle", "arch", "cookie", "sunny", "clover", "random"]
    readonly property var thumbnailMasks: ({
        circle: MaterialShape.Circle,
        arch: MaterialShape.Arch,
        cookie: MaterialShape.Cookie9Sided,
        sunny: MaterialShape.Sunny,
        clover: MaterialShape.Clover4Leaf
    })
    // Random draws only from shapes that leave most of a photo visible.
    readonly property var randomMasks: [
        MaterialShape.Circle, MaterialShape.Square, MaterialShape.Slanted, MaterialShape.Arch,
        MaterialShape.Cookie4Sided, MaterialShape.Cookie6Sided, MaterialShape.Cookie7Sided,
        MaterialShape.Cookie9Sided, MaterialShape.Cookie12Sided, MaterialShape.Sunny, MaterialShape.Clover4Leaf
    ]
    property bool showExtensions: false

    // MaterialShape for the thumbnail of `path`, or -1 for a plain rectangle.
    function thumbnailMask(path) {
        if (thumbnailShape === "random") {
            // Hashed from the path so a file keeps its shape between visits.
            var hash = 0;
            for (var i = 0; i < path.length; ++i)
                hash = (Math.imul(hash, 31) + path.charCodeAt(i)) | 0;
            return randomMasks[(hash >>> 0) % randomMasks.length];
        }
        var mask = thumbnailMasks[thumbnailShape];
        return mask === undefined ? -1 : mask;
    }

    // Flags after the id of an image://thumb/ URL.
    function thumbnailSuffix(path, cover) {
        var mask = thumbnailMask(path);
        if (mask >= 0)
            return "/cover/shape-" + mask;
        return (cover ? "/cover" : "") + "/round";
    }

    // Name as listed. Dot files keep theirs, and a tail that is all digits or
    // has spaces is part of the name rather than an extension.
    function displayName(name, isDir) {
        if (showExtensions || isDir)
            return name;
        var match = /^(.+?)(\.tar)?\.(?=[0-9]*[A-Za-z_~])[A-Za-z0-9_~-]{1,10}$/.exec(name);
        return match && match[1] !== "." ? match[1] : name;
    }
    // Per-filetype icon overrides: category -> "thumbnail" or a JSON icon spec.
    property string fileTypeIcons: "{}"
    property bool showAdvancedArchives: false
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
    property var contextMenuOrder: [] // saved entry keys; empty is the default order
    property bool contextMenuOrderScoped: false // the saved order belongs to the Custom preset
    property real menuOpacity: -1 // every menu; -1 follows the panel opacity
    property bool hideTrashWhenEmpty: true
    property bool sidebarShowInternalDrives: true
    property var sidebarHiddenDrives: ({})
    property string sidebarTab: "all" // "all", "places", "drives"
    property var sidebarCollapsedSections: ({})
    property var sidebarCustomTabs: []
    property string toolbarOperations: "auto" // "auto", "always", "hidden" -- back/forward buttons
    property string gestureSwipe: "history" // "history", "tabs", "off"
    property string gestureCircle: "reload" // a gesture action id, or "off"
    property string gestureCircleBack: "parent" // a gesture action id, or "off"
    property string gestureShake: "hidden" // a gesture action id, or "off"
    property string gesturePinch: "zoom" // "zoom", "off"
    property bool showNewTabButton: true
    property bool showNewWindowButton: true
    property string pathBarMode: "chips" // "chips", "text"
    property bool showRefreshButton: true
    property bool showPathBar: true
    property bool showSearchBar: true
    property string notificationsButton: "auto" // "auto", "always", "off"
    property var topBarOrder: []
    property string openFolderMode: "current" // "current", "split", "tab"
    // What a launch opens with; src/startup.rs acts on both.
    property string startupMode: "continue" // "continue", "current", "addFolder", "folder"
    property string startupFolder: "" // empty = Home, "pc://" = This PC
    property string openFilesMode: "loaf" // "app": default app, "loaf": inside Loaf when it can
    // MIME types set to open in their own app even so (JSON list).
    property string openFilesOutside: "[]"
    property string archiveOpenAction: "browse" // "browse", "extract", "open"
    property string quickLookMode: "floating" // "floating", "fixed"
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

    property var keybindings: ({})
    readonly property var defaultKeybindings: ({
        "undo": "Ctrl+Z",
        "redo": "Ctrl+Shift+Z",
        "redoAlt": "Ctrl+Y",
        "copy": "Ctrl+C",
        "cut": "Ctrl+X",
        "paste": "Ctrl+V",
        "selectAll": "Ctrl+A",
        "invertSelection": "Ctrl+Shift+I",
        "selectPattern": "Ctrl+S",
        "toggleHidden": "Ctrl+H",
        "toggleBackup": "Ctrl+K",
        "openTerminal": "Ctrl+.",
        "editPath": "Ctrl+L",
        "editPathAlt": "Alt+D",
        "search": "Ctrl+F",
        "searchEverywhere": "Ctrl+Shift+F",
        "rename": "F2",
        "quickLook": "Space",
        "cloneQuickLook": "Ctrl+Shift+Space",
        "closeQuickLook": "Escape",
        "trash": "Delete",
        "deletePermanent": "Shift+Delete",
        "back": "Alt+Left",
        "backStd": "Alt+Left",
        "forward": "Alt+Right",
        "forwardStd": "Alt+Right",
        "up": "Alt+Up",
        "home": "Alt+Home",
        "backAlt": "Backspace",
        "refresh": "F5",
        "refreshAlt": "Ctrl+R",
        "newTab": "Ctrl+T",
        "closeTab": "Ctrl+W",
        "nextTab": "Ctrl+Tab",
        "nextTabAlt": "Ctrl+PgDown",
        "prevTab": "Ctrl+Shift+Tab",
        "prevTabAlt": "Ctrl+PgUp",
        "newWindow": "Ctrl+N",
        "newFolder": "Ctrl+Shift+N",
        "toggleSplit": "F3",
        "toggleSidebar": "F9",
        "zoomIn": "Ctrl+=",
        "zoomInAlt": "Ctrl++",
        "zoomInStd": "Ctrl++",
        "zoomOut": "Ctrl+-",
        "zoomOutAlt": "Ctrl+-",
        "zoomReset": "Ctrl+0",
        "viewGrid": "Ctrl+1",
        "viewList": "Ctrl+2",
        "viewBookshelf": "Ctrl+3",
        "bookmark": "Ctrl+D",
        "copyPath": "Ctrl+Shift+C",
        "properties": "Alt+Return",
        "propertiesAlt": "Ctrl+I",
        "quit": "Ctrl+Q",
        "extendUp": "Shift+Up",
        "extendDown": "Shift+Down",
        "extendLeft": "Shift+Left",
        "extendRight": "Shift+Right",
        "extendHome": "Shift+Home",
        "extendEnd": "Shift+End",
        "clearSelection": "Escape"
    })

    function shortcutFor(id) {
        if (keybindings && typeof keybindings[id] === "string" && keybindings[id].length > 0)
            return keybindings[id];
        return defaultKeybindings[id] || "";
    }

    // Keys are stored in a canonical form so a rebind cannot bypass conflict
    // detection with different casing or modifier order.
    // A sequence is up to four comma-separated keystrokes, as Qt writes them.
    function normalizeSequence(seq) {
        if (typeof seq !== "string" || seq.trim().length === 0)
            return "";
        var strokes = [];
        var parts = seq.split(/,(?=\s*\S)/);
        for (var p = 0; p < parts.length; ++p) {
            var stroke = normalizeKeystroke(parts[p]);
            if (stroke.length === 0)
                return "";
            strokes.push(stroke);
        }
        return strokes.join(", ");
    }

    function normalizeKeystroke(seq) {
        if (seq.trim().length === 0)
            return "";
        var tokens = seq.trim().split("+");
        var mods = [];
        var keys = [];
        for (var i = 0; i < tokens.length; ++i) {
            var token = tokens[i].trim();
            if (token.length === 0 && i < tokens.length - 1)
                continue;
            if (i === tokens.length - 1 && token.length === 0)
                token = "+";
            var lower = token.toLowerCase();
            if (lower === "ctrl" || lower === "control") mods.push("Ctrl");
            else if (lower === "alt" || lower === "option") mods.push("Alt");
            else if (lower === "shift") mods.push("Shift");
            else if (lower === "meta" || lower === "cmd" || lower === "super") mods.push("Meta");
            else {
                var aliases = { esc: "Escape", del: "Delete", space: "Space", spacebar: "Space", plus: "+" };
                keys.push(aliases[lower] || (token.length === 1 ? token.toUpperCase() : token));
            }
        }
        if (keys.length === 0)
            return "";
        var uniqueMods = [];
        ["Ctrl", "Alt", "Shift", "Meta"].forEach(function(m) {
            if (mods.indexOf(m) !== -1) uniqueMods.push(m);
        });
        return uniqueMods.concat(keys).join("+");
    }

    // Alt/Std IDs are aliases of the same command, not separate bindings.
    function shortcutFamily(id) {
        var match = /^(.*?)(Alt|Std)$/.exec(id);
        return match ? match[1] : id;
    }

    function allShortcutIds() {
        var ids = Object.keys(defaultKeybindings);
        var overrides = keybindings || {};
        Object.keys(overrides).forEach(function(id) {
            if (ids.indexOf(id) === -1) ids.push(id);
        });
        return ids;
    }

    // Exact and prefix conflicts. Ctrl+K conflicts with the chord Ctrl+K, X
    // because the first keystroke cannot be resolved unambiguously.
    function conflictsFor(id, seq) {
        var target = normalizeSequence(seq);
        if (target.length === 0)
            return [];
        var out = [];
        var ids = allShortcutIds();
        for (var i = 0; i < ids.length; ++i) {
            var other = ids[i];
            if (other === id || shortcutFamily(other) === shortcutFamily(id))
                continue;
            var bound = normalizeSequence(shortcutFor(other));
            if (bound.length === 0)
                continue;
            if (bound === target || bound.indexOf(target + ", ") === 0 || target.indexOf(bound + ", ") === 0)
                out.push(other);
        }
        return out;
    }

    function isChordPrefix(seq) {
        var target = normalizeSequence(seq);
        if (target.length === 0)
            return false;
        var ids = allShortcutIds();
        for (var i = 0; i < ids.length; ++i) {
            if (normalizeSequence(shortcutFor(ids[i])).indexOf(target + ", ") === 0)
                return true;
        }
        return false;
    }

    function setShortcut(id, seq) {
        if (!defaultKeybindings[id])
            return false;
        var normalized = normalizeSequence(seq);
        if (normalized.length > 0 && conflictsFor(id, normalized).length > 0)
            return false;
        var next = Object.assign({}, keybindings || {});
        if (!normalized || normalized === defaultKeybindings[id])
            delete next[id];
        else
            next[id] = normalized;
        keybindings = next;
        return true;
    }

    function resetShortcut(id) {
        return setShortcut(id, "");
    }

    function resetAllKeybindings() {
        keybindings = ({});
    }

    function resetGestureSettings() {
        gestureSwipe = "history";
        gestureCircle = "reload";
        gestureCircleBack = "parent";
        gestureShake = "hidden";
        gesturePinch = "zoom";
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
        case Qt.Key_Period: keyName = "."; break;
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

    // Dev Options tab in Settings; unlocked by clicking About five times.
    property bool devOptionsUnlocked: false
    // Auto turns on with software rendering, low-end hardware or the system's power-saver profile.
    property string lowPowerSetting: "auto" // "auto", "on", "off"
    property bool reduceMotionSetting: false
    readonly property bool softwareRendering: GraphicsInfo.api === GraphicsInfo.Software
    readonly property bool lowPower: lowPowerSetting === "on"
        || (lowPowerSetting === "auto" && (softwareRendering || (typeof core !== "undefined" && core && core.low_end_hardware)
            || (typeof nativeBridge !== "undefined" && !!nativeBridge && nativeBridge.powerSaver === true)))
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

    // Text size multiplier (also follows the desktop font size).
    property real fontScaleSetting: 1.0
    readonly property real systemFontFactor: {
        if (typeof nativeBridge !== "undefined" && nativeBridge && nativeBridge.isAdmin && core) {
            var importedFactor = core.imported_admin_font_factor();
            if (importedFactor > 0)
                return importedFactor;
        }
        return Math.max(0.8, Math.min(1.6, (Qt.application.font.pointSize > 0 ? Qt.application.font.pointSize : 10) / 10));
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
    readonly property color iconColorValue: iconColor.indexOf("#") === 0 ? iconColor
        : iconColor === "secondary" ? secondary
        : iconColor === "tertiary" ? tertiary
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

    // The share page is read by other people in either scheme, so both sets
    // are sent no matter which one this window is using.
    readonly property string sharePageColors: JSON.stringify({
        light: shareScheme(false),
        dark: shareScheme(true)
    })
    function shareScheme(dark) {
        var p = activePalette;
        function c(name) { return p[dark ? "dark" : "light"][name]; }
        // Qt prints translucent colours as #aarrggbb, which CSS reads differently.
        function hex(v) {
            var k = Qt.lighter(v, 1.0);
            return "#" + [k.r, k.g, k.b].map(function(n) {
                return ("0" + Math.round(n * 255).toString(16)).slice(-2);
            }).join("");
        }
        var primary = hex(c("primary"));
        var onPrimary = c("on_primary");
        if (contrast(onPrimary, primary) < 4)
            onPrimary = contrast("#ffffff", primary) >= contrast("#101014", primary) ? "#ffffff" : "#101014";
        return {
            "bg": hex(c("background")),
            "panel": hex(c("surface_container_low")),
            "item": hex(dark ? c("surface_container") : c("surface_container_lowest")),
            "item-hover": hex(dark ? c("surface_container_high") : c("surface_container")),
            "field": hex(c("surface_container_high")),
            "field-hover": hex(c("surface_container_highest")),
            "raised": hex(dark ? c("surface_container_high") : c("surface_container_lowest")),
            "primary": primary,
            "on-primary": hex(onPrimary),
            "primary-container": hex(c("primary_container")),
            "on-primary-container": hex(c("on_primary_container")),
            "secondary-container": hex(c("secondary_container")),
            "on-secondary-container": hex(c("on_secondary_container")),
            "text": hex(c("on_surface")),
            "text-muted": hex(c("on_surface_variant")),
            "outline": hex(c("outline")),
            "outline-variant": hex(c("outline_variant")),
            "state-hover": primary + "14",
            "state-press": primary + "24",
            "folder-bg": hex(c("primary_container")),
            "folder-fg": hex(c("on_primary_container")),
            "misc-bg": hex(c("secondary_container")),
            "misc-fg": hex(c("on_secondary_container")),
            "viewer-accent": hex(p.dark.primary),
            "viewer-on-accent": hex(p.dark.on_primary)
        };
    }
    function pushShareColors() {
        if (typeof core !== "undefined" && core && typeof core.set_share_colors === "function")
            core.set_share_colors(sharePageColors);
    }
    onSharePageColorsChanged: pushShareColors()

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
    // Typing searches subfolders too instead of only filtering the folder.
    property bool searchSubfolders: false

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

    // The weight iconFontFor really gives: the other fonts load on demand.
    function iconWeightFor(weight) {
        var l = ({ regular: wRegular, bold: wBold, fill: wFill, duotone: wDuotone, light: wLight, thin: wThin })[weight];
        return l && l.status === FontLoader.Ready ? weight : phosphorWeight;
    }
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
    FontLoader { id: googleFlexFont; source: (fontChoice === "google_flex" || headerFontChoice === "google_flex") ? "qrc:/loaf/fonts/GoogleSansFlex-Regular.ttf" : "" }
    FontLoader { id: openDyslexicFont; source: (fontChoice === "opendyslexic" || headerFontChoice === "opendyslexic") ? "qrc:/loaf/fonts/OpenDyslexic-Regular.ttf" : "" }

    readonly property string defaultFontFamily: {
        if (fontChoice === "google_flex")
            return googleFlexFont.status === FontLoader.Ready ? googleFlexFont.name : "Google Sans Flex";
        if (fontChoice === "opendyslexic")
            return openDyslexicFont.status === FontLoader.Ready ? openDyslexicFont.name : "OpenDyslexic";
        if (fontChoice === "custom")
            return customFontFamily;
        if (typeof nativeBridge !== "undefined" && nativeBridge) {
            if (nativeBridge.isAdmin && core) {
                var importedFont = core.imported_admin_font_family();
                if (importedFont !== "")
                    return importedFont;
            }
            return nativeBridge.systemFontFamily();
        }
        return "";
    }
    readonly property string fontFamily: defaultFontFamily
    readonly property string monoFont: monoFontFamily.length > 0 ? monoFontFamily : "monospace"

    // Headings (pane titles, section headers, dialog titles, column headers)
    // are tuned independently of body text. "inherit" preserves old behaviour.
    property string headerFontChoice: "inherit" // inherit, system, google_flex, opendyslexic, custom
    property string headerCustomFontFamily: ""
    property real headerScaleSetting: 1.0
    property int headerFontWeight: 700
    readonly property string headerFontFamily: {
        if (headerFontChoice === "inherit") return fontFamily;
        if (headerFontChoice === "google_flex")
            return googleFlexFont.status === FontLoader.Ready ? googleFlexFont.name : "Google Sans Flex";
        if (headerFontChoice === "opendyslexic")
            return openDyslexicFont.status === FontLoader.Ready ? openDyslexicFont.name : "OpenDyslexic";
        if (headerFontChoice === "custom") return headerCustomFontFamily;
        if (typeof nativeBridge !== "undefined" && nativeBridge) return nativeBridge.systemFontFamily();
        return fontFamily;
    }

    property int fontWeight: 400 // 200 to 800

    function fw(isBold) {
        return isBold ? Math.min(900, Math.max(600, fontWeight + 250)) : fontWeight;
    }
    function hfs(px) { return Math.round(px * fontScale * headerScaleSetting); }
    function hfw() { return Math.max(200, Math.min(900, headerFontWeight)); }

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
        if (typeof nativeBridge !== "undefined" && nativeBridge)
            nativeBridge.setApplicationFont(defaultFontFamily, fontWeight);
    }

    function syncScrollStrength() {
        if (typeof nativeBridge !== "undefined" && nativeBridge && "scrollStrength" in nativeBridge)
            nativeBridge.scrollStrength = scrollStrength;
        if (typeof nativeBridge !== "undefined" && nativeBridge && "animate" in nativeBridge)
            nativeBridge.animate = animate;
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

    readonly property var customPaletteData: {
        try {
            return (typeof core !== "undefined" && core && customAccentColor.indexOf("#") === 0)
                ? JSON.parse(core.derive_palette_json(customAccentColor))
                : {};
        } catch (e) {
            return {};
        }
    }

    function wp(key, fallback, isDarkTheme, data) {
        var d = data || wallpaperData;
        if (!d || typeof d !== "object") return fallback;
        if (isDarkTheme && d.dark && d.dark[key]) return d.dark[key];
        if (!isDarkTheme && d.light && d.light[key]) return d.light[key];
        if (isDarkTheme && d[key]) return d[key];
        if (!isDarkTheme && d["light_" + key]) return d["light_" + key];
        return fallback;
    }

    // What a source leaves out is filled from these.
    readonly property var darkDefaults: ({
        background: "#121214",
        surface_container_lowest: "#0d0e0f",
        surface_container_low: "#18191a",
        surface_container: "#1e2021",
        surface_container_high: "#282a2b",
        surface_container_highest: "#333537",
        primary: "#cfc6ab",
        on_primary: "#201b0a",
        primary_container: "#4c4732",
        on_primary_container: "#ece2c6",
        secondary_container: "#454336",
        on_secondary_container: "#ece2c6",
        tertiary_container: "#524332",
        on_surface: "#e6e2dd",
        on_surface_variant: "#cac6c1",
        outline: "#92908a",
        outline_variant: "#484742",
        error: "#e8a191",
        on_error: "#690005",
        error_container: "#4d211a",
        on_error_container: "#ffdad6"
    })
    readonly property var lightDefaults: ({
        background: "#fcf8f4",
        surface_container_lowest: "#ffffff",
        surface_container_low: "#f7f2ed",
        surface_container: "#f1ece6",
        surface_container_high: "#ebe5df",
        surface_container_highest: "#e5dfd8",
        primary: "#655e48",
        on_primary: "#ffffff",
        primary_container: "#ece2c6",
        on_primary_container: "#201b0a",
        secondary_container: "#ece2cf",
        on_secondary_container: "#201b0a",
        tertiary_container: "#f0ddd0",
        on_surface: "#1d1c16",
        on_surface_variant: "#525048",
        outline: "#7a7770",
        outline_variant: "#cbc7be",
        error: "#a33d2a",
        on_error: "#ffffff",
        error_container: "#f5ded6",
        on_error_container: "#410e0b"
    })

    // A palette is { dark, light }, each keyed by the .loaf token names.
    function paletteFrom(d) {
        function fill(defaults, dark) {
            var out = {};
            for (var key in defaults)
                out[key] = wp(key, defaults[key], dark, d);
            return out;
        }
        return { dark: fill(darkDefaults, true), light: fill(lightDefaults, false) };
    }

    // Every .loaf palette, built-in and the user's own, resolved to full
    // colour sets, plus the files that could not be read.
    readonly property var paletteCatalog: {
        try {
            var catalog = JSON.parse(typeof core !== "undefined" && core ? core.palettes_json : "{}");
            return { palettes: catalog.palettes || [], errors: catalog.errors || [] };
        } catch (e) {
            return { palettes: [], errors: [] };
        }
    }

    // The Material 3 colour style picked for each palette id; a palette with
    // none shows the colours it was written with.
    property var paletteStyles: ({})
    function paletteStyle(id) {
        return paletteStyles[id] || "";
    }
    function setPaletteStyle(id, style) {
        var next = Object.assign({}, paletteStyles);
        if (style)
            next[id] = style;
        else
            delete next[id];
        paletteStyles = next;
        writeSetting("paletteStyles", JSON.stringify(next));
    }
    function styledPalette(id, palette) {
        var style = paletteStyle(id);
        if (!style || typeof core === "undefined" || !core)
            return palette;
        return JSON.parse(core.palette_restyle(JSON.stringify(palette), style));
    }

    readonly property var palettes: {
        var all = {
            "wallpaper": styledPalette("wallpaper", paletteFrom(wallpaperData)),
            "custom": styledPalette("custom", paletteFrom(customPaletteData))
        };
        var files = paletteCatalog.palettes;
        for (var i = 0; i < files.length; ++i)
            all[files[i].id] = styledPalette(files[i].id, paletteFrom({ dark: files[i].dark || {}, light: files[i].light || {} }));
        return all;
    }

    function paletteTokens(id, dark) {
        var p = palettes[id];
        return p ? (dark ? p.dark : p.light) : {};
    }

    function paletteEntry(id) {
        var files = paletteCatalog.palettes;
        for (var i = 0; i < files.length; ++i)
            if (files[i].id === id)
                return files[i];
        return null;
    }
    function paletteExists(id) {
        return id === "wallpaper" || id === "custom" || paletteEntry(id) !== null;
    }
    // A palette may cover only dark or only light.
    function paletteFits(id, dark) {
        var entry = paletteEntry(id);
        return entry ? !!(dark ? entry.dark : entry.light) : paletteExists(id);
    }
    // What is on screen: the chosen palette, or the wallpaper one while the
    // choice has no colours for this mode.
    readonly property string shownPalette: paletteFits(accentName, isDark) ? accentName : "wallpaper"

    // The palette to return to if the chosen one is deleted or breaks.
    property string heldPalette: ""
    signal paletteLost(string name)
    property string heldPaletteName: ""
    function holdPalette() {
        var entry = paletteEntry(accentName);
        heldPalette = accentName;
        heldPaletteName = entry ? entry.name : accentName;
    }
    function checkPalette() {
        if (!loaded)
            return;
        if (paletteExists(accentName)) {
            holdPalette();
            return;
        }
        // An elevated window has no palette folder of its own and must not
        // save over the choice.
        if (typeof nativeBridge !== "undefined" && nativeBridge && nativeBridge.isAdmin)
            return;
        var lost = heldPalette === accentName && heldPaletteName ? heldPaletteName : accentName;
        var previous = readSetting("previousAccentName");
        accentName = previous && paletteExists(previous) ? previous : "wallpaper";
        paletteLost(lost);
    }
    onPaletteCatalogChanged: checkPalette()
    onShownPaletteChanged: {
        if (shownPalette === "wallpaper" && typeof core !== "undefined" && core)
            core.reload_wallpaper_colors();
    }

    // Phosphor glyph codepoints (generated from the bundled font's ligature
    // table), shared by every LoafIcon: one copy instead of one per icon.
    function systemIcon(name) {
        if (typeof core === "undefined" || !core)
            return "";
        // Read here so every icon binding re-resolves once the real system
        // theme is known (it is detected off the UI thread at startup).
        void core.icon_theme;
        var source = iconSource === "adwaita" ? "adwaita"
                   : iconSource === "custom" ? customIconTheme
                   : "system";
        return core.resolve_icon(source, name);
    }

    // The icon theme's symbolic name for each glyph that has a counterpart.
    // Glyphs without one stay Phosphor in every icon set.
    readonly property var systemGlyphNames: ({
        "app-window": "window-new",
        "archive": "package-x-generic",
        "arrow-circle-down": "software-update-available",
        "arrow-clockwise": "view-refresh",
        "arrow-counter-clockwise": "edit-undo",
        "arrow-down": "go-down",
        "arrow-left": "go-previous",
        "arrow-line-left": "go-first",
        "arrow-line-right": "go-last",
        "arrow-right": "go-next",
        "arrow-u-up-left": "edit-undo",
        "arrow-up": "go-up",
        "arrows-clockwise": "view-refresh",
        "arrows-counter-clockwise": "view-refresh",
        "arrows-down-up": "view-sort-descending",
        "arrows-out-cardinal": "view-fullscreen",
        "bell": "preferences-system-notifications",
        "bell-ringing": "preferences-system-notifications",
        "bookmark": "user-bookmarks",
        "bookmark-simple": "user-bookmarks",
        "bookmarks": "user-bookmarks",
        "books": "user-bookmarks",
        "calendar-blank": "x-office-calendar",
        "caret-down": "pan-down",
        "caret-left": "pan-start",
        "caret-right": "pan-end",
        "caret-up": "pan-up",
        "check": "object-select",
        "check-circle": "object-select",
        "check-square": "checkbox-checked",
        "chat-circle-dots": "chat-message-new",
        "chat-teardrop-text": "chat-message-new",
        "circle-half": "night-light",
        "clipboard": "edit-paste",
        "clipboard-text": "edit-paste",
        "clock": "document-open-recent",
        "clock-counter-clockwise": "document-open-recent",
        "copy": "edit-copy",
        "copy-simple": "edit-copy",
        "corners-in": "view-restore",
        "corners-out": "view-fullscreen",
        "desktop": "user-desktop",
        "device-mobile": "phone",
        "devices": "phone",
        "dots-six-vertical": "list-drag-handle",
        "dots-three": "view-more-horizontal",
        "download": "folder-download",
        "download-simple": "folder-download",
        "drop": "color-select",
        "eject": "media-eject",
        "eraser": "edit-clear",
        "export": "send-to",
        "eye": "view-reveal",
        "eye-slash": "view-conceal",
        "eyedropper": "color-select",
        "fast-forward": "media-seek-forward",
        "file": "text-x-generic",
        "file-archive": "package-x-generic",
        "file-audio": "audio-x-generic",
        "file-code": "text-x-generic",
        "file-doc": "x-office-document",
        "file-image": "image-x-generic",
        "file-pdf": "x-office-document",
        "file-plus": "document-new",
        "file-text": "text-x-generic",
        "file-video": "video-x-generic",
        "file-zip": "package-x-generic",
        "files": "edit-copy",
        "film-strip": "video-x-generic",
        "fingerprint": "auth-fingerprint",
        "flip-horizontal": "object-flip-horizontal",
        "flip-vertical": "object-flip-vertical",
        "floppy-disk": "document-save",
        "folder": "folder",
        "folder-open": "folder-open",
        "folder-plus": "folder-new",
        "folder-simple": "folder",
        "folder-simple-plus": "folder-new",
        "folders": "folder",
        "game-controller": "input-gaming",
        "gear": "emblem-system",
        "globe": "web-browser",
        "hard-drive": "drive-harddisk",
        "hard-drives": "drive-multidisk",
        "house": "user-home",
        "image": "image-x-generic",
        "info": "help-about",
        "key": "dialog-password",
        "keyboard": "input-keyboard",
        "laptop": "computer",
        "link": "insert-link",
        "link-simple": "insert-link",
        "list": "view-list",
        "list-bullets": "view-list-bullet",
        "list-checks": "selection-mode",
        "lock": "system-lock-screen",
        "lock-key": "system-lock-screen",
        "lock-simple": "system-lock-screen",
        "lock-open": "changes-allow",
        "magnifying-glass": "system-search",
        "magnifying-glass-minus": "zoom-out",
        "magnifying-glass-plus": "zoom-in",
        "minus": "list-remove",
        "monitor": "video-display",
        "moon": "weather-clear-night",
        "music-note": "audio-x-generic",
        "network": "network-workgroup",
        "package": "package-x-generic",
        "paint-brush": "preferences-desktop-appearance",
        "palette": "preferences-color",
        "paper-plane-tilt": "mail-send",
        "pause": "media-playback-pause",
        "pen": "document-edit",
        "pencil-simple": "document-edit",
        "pencil-simple-line": "document-edit",
        "person-arms-spread": "preferences-desktop-accessibility",
        "play": "media-playback-start",
        "plus": "list-add",
        "printer": "printer",
        "prohibit": "action-unavailable",
        "push-pin": "view-pin",
        "question": "help-faq",
        "rectangle": "view-continuous",
        "rewind": "media-seek-backward",
        "rows": "view-list",
        "scissors": "edit-cut",
        "selection": "edit-select",
        "selection-all": "edit-select-all",
        "share": "send-to",
        "share-network": "preferences-system-sharing",
        "shield-check": "security-high",
        "shield-warning": "security-low",
        "shuffle": "media-playlist-shuffle",
        "sidebar": "sidebar-show",
        "sidebar-simple": "sidebar-show",
        "skip-back": "media-skip-backward",
        "skip-forward": "media-skip-forward",
        "sliders": "preferences-other",
        "sliders-horizontal": "preferences-other",
        "sort-ascending": "view-sort-ascending",
        "sort-descending": "view-sort-descending",
        "speaker-high": "audio-volume-high",
        "speaker-low": "audio-volume-low",
        "speaker-slash": "audio-volume-muted",
        "speaker-x": "audio-volume-muted",
        "squares-four": "view-grid",
        "star": "starred",
        "sun": "weather-clear",
        "tabs": "tab-new",
        "terminal": "utilities-terminal",
        "terminal-window": "utilities-terminal",
        "text-aa": "font-select",
        "text-align-left": "format-justify-left",
        "text-b": "format-text-bold",
        "trash": "user-trash",
        "upload-simple": "send-to",
        "usb": "drive-removable-media",
        "user": "avatar-default",
        "user-circle": "avatar-default",
        "users": "system-users",
        "users-three": "system-users",
        "video": "camera-video",
        "warning": "dialog-warning",
        "warning-circle": "dialog-warning",
        "warning-octagon": "dialog-error",
        "wifi-slash": "network-wireless-offline",
        "x": "window-close",
        "x-circle": "edit-clear"
    })

    // Material Symbols codepoints, keyed by the Phosphor names used across the app.
    readonly property var materialGlyphs: ({
        "airplane": "\ue539",
        "alien": "\ue24e",
        "anchor": "\uf1cd",
        "aperture": "\ue3af",
        "app-window": "\ue069",
        "archive": "\ue149",
        "arrow-circle-down": "\uf181",
        "arrow-clockwise": "\ue5d5",
        "arrow-counter-clockwise": "\ue042",
        "arrow-down": "\ue5db",
        "arrow-left": "\ue5c4",
        "arrow-line-down": "\ue258",
        "arrow-line-left": "\uec73",
        "arrow-line-right": "\ue31c",
        "arrow-line-up": "\ue25a",
        "arrow-right": "\ue5c8",
        "arrow-square-out": "\ue895",
        "arrow-u-up-left": "\ue166",
        "arrow-up": "\ue5d8",
        "arrow-up-right": "\uf1e1",
        "arrows-clockwise": "\ue627",
        "arrows-counter-clockwise": "\ue627",
        "arrows-down-up": "\ue0c3",
        "arrows-left-right": "\ue8d4",
        "arrows-out-cardinal": "\ue89f",
        "arrows-out-line-horizontal": "\uf730",
        "arrows-out-line-vertical": "\uea16",
        "asterisk": "\uf525",
        "basketball": "\uea26",
        "battery-charging": "\ue1a3",
        "battery-full": "\ue1a4",
        "battery-high": "\uebd4",
        "battery-low": "\uebd9",
        "battery-medium": "\uebdd",
        "bell": "\ue7f4",
        "bell-ringing": "\ue7f7",
        "boat": "\ue502",
        "book": "\ue865",
        "book-open": "\uea19",
        "bookmark": "\ue866",
        "bookmark-simple": "\ue866",
        "bookmarks": "\ue98b",
        "books": "\ue02f",
        "bounding-box": "\ue162",
        "bread": "\uea53",
        "broadcast": "\uf048",
        "broom": "\uf0ff",
        "browser": "\ue051",
        "browsers": "\ue9ee",
        "bug": "\ue868",
        "calendar": "\uebcc",
        "calendar-blank": "\ue935",
        "camera": "\ue3b0",
        "car": "\ue531",
        "cards": "\ue41d",
        "caret-down": "\ue313",
        "caret-left": "\ue408",
        "caret-right": "\ue409",
        "caret-up": "\ue316",
        "castle-turret": "\ueab1",
        "cat": "\ue91d",
        "chart-donut": "\ue917",
        "chat-circle-dots": "\ue0b7",
        "chat-teardrop-text": "\ue0b7",
        "check": "\ue5ca",
        "check-circle": "\ue86c",
        "check-square": "\ue834",
        "circle": "\uef4a",
        "circle-dashed": "\uef64",
        "circle-half": "\ueb37",
        "clipboard": "\ue14f",
        "clipboard-text": "\ue85d",
        "clock": "\ue192",
        "clock-counter-clockwise": "\ue28e",
        "cloud": "\ue2bd",
        "cloud-check": "\ue2bf",
        "clover": "\uea35",
        "code": "\ue86f",
        "columns": "\ue8ec",
        "compass": "\ue87a",
        "control": "\ueae6",
        "cookie": "\ueaac",
        "copy": "\ue14d",
        "copy-simple": "\ue14d",
        "corners-in": "\ue5d1",
        "corners-out": "\ue5d0",
        "cpu": "\ue322",
        "crop": "\ue3be",
        "cross": "\ue145",
        "crosshair": "\ue1b3",
        "crown": "\uecb3",
        "cube": "\uf720",
        "cursor": "\uf82f",
        "cursor-click": "\ue762",
        "database": "\uf20e",
        "desktop": "\ue30c",
        "device-tablet": "\ue32f",
        "devices": "\ue1b1",
        "diamond": "\uead5",
        "dice-five": "\ueb40",
        "discord-logo": "\ue0bf",
        "documents": "\ue173",
        "dog": "\ue91d",
        "dot": "\ue061",
        "dots-six-vertical": "\ue945",
        "dots-three": "\ue5d3",
        "download": "\ue171",
        "download-simple": "\ue171",
        "drop": "\ue798",
        "drop-half": "\ue91c",
        "dropbox-logo": "\ue2bd",
        "eject": "\ue8fb",
        "empty": "\uf023",
        "engine": "\ue8b8",
        "eraser": "\ue6d0",
        "export": "\ue2c6",
        "eye": "\ue417",
        "eye-slash": "\ue8f5",
        "eyedropper": "\ue3b8",
        "fast-forward": "\ue01f",
        "file-archive": "\ueb2c",
        "file-audio": "\ueb82",
        "file-code": "\ue86f",
        "file-css": "\ueb93",
        "file-dashed": "\uf74f",
        "file-doc": "\ue873",
        "file-html": "\ueb7e",
        "file-image": "\ue251",
        "file-magnifying-glass": "\ue880",
        "file-pdf": "\ue415",
        "file-plus": "\ue89c",
        "file-text": "\ue873",
        "file-video": "\ueb87",
        "file-x": "\uf74f",
        "file-zip": "\ueb2c",
        "files": "\ue173",
        "film-strip": "\ue02c",
        "fingerprint": "\ue90d",
        "fire": "\uea05",
        "fish": "\uf1ea",
        "flask": "\uea4b",
        "flip-horizontal": "\ue3e8",
        "flip-vertical": "\ue3e8",
        "floppy-disk": "\ue161",
        "folder": "\ue2c7",
        "folder-dashed": "\ueb83",
        "folder-open": "\ue2c8",
        "folder-plus": "\ue2cc",
        "folder-simple": "\ue2c7",
        "folder-simple-plus": "\ue2cc",
        "folders": "\uebbd",
        "football": "\uea29",
        "frame-corners": "\ue3c2",
        "function": "\uf866",
        "game-controller": "\ue6ec",
        "gauge": "\ue9e4",
        "gear": "\ue8b8",
        "gear-six": "\ue8b8",
        "ghost": "\ue24e",
        "gif": "\ue7a3",
        "git-branch": "\ue97a",
        "git-diff": "\ueb7d",
        "github-logo": "\ue86f",
        "globe": "\ue894",
        "globe-hemisphere-west": "\ue80b",
        "golf": "\ueb45",
        "google-drive-logo": "\ue65c",
        "google-logo": "\ue894",
        "gps": "\ue1b3",
        "hand": "\ue764",
        "hand-grabbing": "\uf71e",
        "hard-drive": "\uf80e",
        "hard-drives": "\ue1db",
        "hash": "\ue9ef",
        "heart": "\ue87d",
        "hexagon": "\ueb39",
        "highlighter": "\ue6d1",
        "horse": "\ue91d",
        "hourglass": "\ue88b",
        "house": "\ue88a",
        "image": "\ue251",
        "images": "\ue413",
        "info": "\ue88e",
        "jar": "\uef97",
        "joystick": "\uf5ee",
        "key": "\ue73c",
        "keyboard": "\ue312",
        "laptop": "\ue31f",
        "lightbulb": "\ue0f0",
        "lightning": "\uea0b",
        "line-segment": "\uf108",
        "link": "\ue157",
        "link-break": "\ue16f",
        "link-simple": "\ue157",
        "linux-logo": "\ueb8e",
        "list": "\ue896",
        "list-bullets": "\ue241",
        "list-checks": "\ue6b1",
        "lock": "\ue88d",
        "lock-key": "\ue88d",
        "lock-open": "\ue898",
        "lock-simple": "\ue88d",
        "log": "\uef42",
        "magic-wand": "\uf31e",
        "magnet": "\uea52",
        "magnifying-glass": "\ue8b6",
        "magnifying-glass-minus": "\ue900",
        "magnifying-glass-plus": "\ue8ff",
        "microphone": "\ue029",
        "minus": "\ue15b",
        "monitor": "\uef5b",
        "moon": "\ue51c",
        "mountains": "\ue3f7",
        "music": "\ue3a1",
        "music-note": "\ue3a1",
        "music-notes": "\ue03d",
        "network": "\ueb2f",
        "note": "\uf1fc",
        "option": "\ueae8",
        "package": "\uf569",
        "paint-brush": "\ue3ae",
        "palette": "\ue3b7",
        "paper-plane-tilt": "\ue163",
        "paragraph": "\uf865",
        "parallelogram": "\ueb54",
        "password": "\uf042",
        "path": "\ueacd",
        "pause": "\ue034",
        "pen": "\ue150",
        "pencil-simple": "\ue150",
        "pencil-simple-line": "\ue745",
        "percent": "\ueb58",
        "person-arms-spread": "\ue92c",
        "phone": "\ue0b0",
        "pi": "\uf866",
        "pictures": "\ue413",
        "pill": "\uf033",
        "planet": "\ue80b",
        "plant": "\uf8aa",
        "play": "\ue037",
        "plug": "\ue63c",
        "plugs": "\ue63c",
        "plugs-connected": "\ue63c",
        "plus": "\ue145",
        "plus-circle": "\ue147",
        "plus-square": "\ue146",
        "presentation": "\ueaf0",
        "presentation-chart": "\uef3e",
        "printer": "\ue555",
        "prohibit": "\ue033",
        "pulse": "\ueaa2",
        "push-pin": "\ue6aa",
        "puzzle-piece": "\ue87b",
        "qr-code": "\uef6b",
        "question": "\ue887",
        "rectangle": "\ueb54",
        "rewind": "\ue020",
        "robot": "\uf06c",
        "rocket": "\ueba5",
        "rocket-launch": "\ueb9b",
        "rows": "\uf101",
        "scissors": "\ue14e",
        "scroll": "\uef6e",
        "selection": "\uf74d",
        "selection-all": "\ue162",
        "shapes": "\ue574",
        "share": "\ue80d",
        "share-network": "\ue80d",
        "shield": "\ue75b",
        "shield-check": "\ue8e8",
        "shield-warning": "\uf014",
        "shuffle": "\ue043",
        "sidebar": "\ue9e2",
        "sidebar-simple": "\ue9e2",
        "skip-back": "\ue045",
        "skip-forward": "\ue044",
        "skull": "\uf89a",
        "sliders": "\ue429",
        "sliders-horizontal": "\ue429",
        "soccer-ball": "\uea2f",
        "sort-ascending": "\ue5d8",
        "sort-descending": "\ue5db",
        "sparkle": "\ue65f",
        "speaker-high": "\ue050",
        "speaker-low": "\ue04d",
        "speaker-slash": "\ue04f",
        "speaker-x": "\ue04f",
        "square": "\ueb36",
        "square-half": "\ue6a1",
        "squares-four": "\ue9b0",
        "stack": "\ue53b",
        "stack-plus": "\ue02e",
        "star": "\ue838",
        "steam-logo": "\ue6ec",
        "sun": "\ue518",
        "swap": "\ue8d4",
        "sword": "\uf889",
        "table": "\uf191",
        "tabs": "\ue8d8",
        "tag": "\ue54e",
        "target": "\ue719",
        "television": "\ue333",
        "terminal": "\ueb8e",
        "terminal-window": "\ueb8e",
        "text-aa": "\uf6f1",
        "text-align-left": "\ue236",
        "text-b": "\ue238",
        "text-indent": "\ue23e",
        "text-t": "\ue264",
        "timer": "\ue425",
        "toggle-left": "\ue9f5",
        "toggle-right": "\ue9f6",
        "translate": "\ue8e2",
        "trash": "\ue872",
        "tree": "\uea63",
        "tree-structure": "\ue97a",
        "triangle": "\ue86b",
        "upload": "\ue2c6",
        "upload-simple": "\ue2c6",
        "usb": "\ue1e0",
        "user": "\ue7fd",
        "user-circle": "\ue853",
        "users": "\ue7ef",
        "users-three": "\uf233",
        "vibrate": "\ue62d",
        "video": "\ue04b",
        "videos": "\ue04a",
        "warning": "\ue002",
        "warning-circle": "\ue000",
        "warning-octagon": "\ue160",
        "wifi-high": "\ue63e",
        "wifi-slash": "\ue648",
        "windows-logo": "\uf088",
        "x": "\ue14c",
        "x-circle": "\ue5c9",
        "device-mobile": "\ue7ba",
        "file": "\ue873"
    })

    // Drawn from an icon font, as opposed to a desktop icon theme.
    readonly property bool glyphIcons: iconSource === "phosphor" || iconSource === "material"
    FontLoader { id: materialFont; source: theme.iconSource === "material" ? "qrc:/loaf/fonts/MaterialSymbolsRounded.ttf" : "" }
    readonly property string materialFontFamily: materialFont.status === FontLoader.Ready ? materialFont.name : ""

    readonly property var glyphs: ({
        "acorn": "\ueb9a",
        "address-book": "\ue6f8",
        "address-book-tabs": "\uee4e",
        "air-traffic-control": "\uecd8",
        "airplane": "\ue002",
        "airplane-in-flight": "\ue4fe",
        "airplane-landing": "\ue502",
        "airplane-takeoff": "\ue504",
        "airplane-taxiing": "\ue500",
        "airplane-tilt": "\ue5d6",
        "airplay": "\ue004",
        "alarm": "\ue006",
        "alien": "\ue8a6",
        "align-bottom": "\ue506",
        "align-bottom-simple": "\ueb0c",
        "align-center-horizontal": "\ue50a",
        "align-center-horizontal-simple": "\ueb0e",
        "align-center-vertical": "\ue50c",
        "align-center-vertical-simple": "\ueb10",
        "align-left": "\ue50e",
        "align-left-simple": "\ueaee",
        "align-right": "\ue510",
        "align-right-simple": "\ueb12",
        "align-top": "\ue512",
        "align-top-simple": "\ueb14",
        "amazon-logo": "\ue96c",
        "ambulance": "\ue572",
        "anchor": "\ue514",
        "anchor-simple": "\ue5d8",
        "android-logo": "\ue008",
        "angle": "\ue7bc",
        "angular-logo": "\ueb80",
        "aperture": "\ue00a",
        "app-store-logo": "\ue974",
        "app-window": "\ue5da",
        "apple-logo": "\ue516",
        "apple-podcasts-logo": "\ueb96",
        "approximate-equals": "\uedaa",
        "archive": "\ue00c",
        "armchair": "\ue012",
        "arrow-arc-left": "\ue014",
        "arrow-arc-right": "\ue016",
        "arrow-bend-double-up-left": "\ue03a",
        "arrow-bend-double-up-right": "\ue03c",
        "arrow-bend-down-left": "\ue018",
        "arrow-bend-down-right": "\ue01a",
        "arrow-bend-left-down": "\ue01c",
        "arrow-bend-left-up": "\ue01e",
        "arrow-bend-right-down": "\ue020",
        "arrow-bend-right-up": "\ue022",
        "arrow-bend-up-left": "\ue024",
        "arrow-bend-up-right": "\ue026",
        "arrow-circle-down": "\ue028",
        "arrow-circle-down-left": "\ue02a",
        "arrow-circle-down-right": "\ue02c",
        "arrow-circle-left": "\ue05a",
        "arrow-circle-right": "\ue02e",
        "arrow-circle-up": "\ue030",
        "arrow-circle-up-left": "\ue032",
        "arrow-circle-up-right": "\ue034",
        "arrow-clockwise": "\ue036",
        "arrow-counter-clockwise": "\ue038",
        "arrow-down": "\ue03e",
        "arrow-down-left": "\ue040",
        "arrow-down-right": "\ue042",
        "arrow-elbow-down-left": "\ue044",
        "arrow-elbow-down-right": "\ue046",
        "arrow-elbow-left": "\ue048",
        "arrow-elbow-left-down": "\ue04a",
        "arrow-elbow-left-up": "\ue04c",
        "arrow-elbow-right": "\ue04e",
        "arrow-elbow-right-down": "\ue050",
        "arrow-elbow-right-up": "\ue052",
        "arrow-elbow-up-left": "\ue054",
        "arrow-elbow-up-right": "\ue056",
        "arrow-fat-down": "\ue518",
        "arrow-fat-left": "\ue51a",
        "arrow-fat-line-down": "\ue51c",
        "arrow-fat-line-left": "\ue51e",
        "arrow-fat-line-right": "\ue520",
        "arrow-fat-line-up": "\ue522",
        "arrow-fat-lines-down": "\ue524",
        "arrow-fat-lines-left": "\ue526",
        "arrow-fat-lines-right": "\ue528",
        "arrow-fat-lines-up": "\ue52a",
        "arrow-fat-right": "\ue52c",
        "arrow-fat-up": "\ue52e",
        "arrow-left": "\ue058",
        "arrow-line-down": "\ue05c",
        "arrow-line-down-left": "\ue05e",
        "arrow-line-down-right": "\ue060",
        "arrow-line-left": "\ue062",
        "arrow-line-right": "\ue064",
        "arrow-line-up": "\ue066",
        "arrow-line-up-left": "\ue068",
        "arrow-line-up-right": "\ue06a",
        "arrow-right": "\ue06c",
        "arrow-square-down": "\ue06e",
        "arrow-square-down-left": "\ue070",
        "arrow-square-down-right": "\ue072",
        "arrow-square-in": "\ue5dc",
        "arrow-square-left": "\ue074",
        "arrow-square-out": "\ue5de",
        "arrow-square-right": "\ue076",
        "arrow-square-up": "\ue078",
        "arrow-square-up-left": "\ue07a",
        "arrow-square-up-right": "\ue07c",
        "arrow-u-down-left": "\ue07e",
        "arrow-u-down-right": "\ue080",
        "arrow-u-left-down": "\ue082",
        "arrow-u-left-up": "\ue084",
        "arrow-u-right-down": "\ue086",
        "arrow-u-right-up": "\ue088",
        "arrow-u-up-left": "\ue08a",
        "arrow-u-up-right": "\ue08c",
        "arrow-up": "\ue08e",
        "arrow-up-left": "\ue090",
        "arrow-up-right": "\ue092",
        "arrows-clockwise": "\ue094",
        "arrows-counter-clockwise": "\ue096",
        "arrows-down-up": "\ue098",
        "arrows-horizontal": "\ueb06",
        "arrows-in": "\ue09a",
        "arrows-in-cardinal": "\ue09c",
        "arrows-in-line-horizontal": "\ue530",
        "arrows-in-line-vertical": "\ue532",
        "arrows-in-simple": "\ue09e",
        "arrows-left-right": "\ue0a0",
        "arrows-merge": "\ued3e",
        "arrows-out": "\ue0a2",
        "arrows-out-cardinal": "\ue0a4",
        "arrows-out-line-horizontal": "\ue534",
        "arrows-out-line-vertical": "\ue536",
        "arrows-out-simple": "\ue0a6",
        "arrows-split": "\ued3c",
        "arrows-vertical": "\ueb04",
        "article": "\ue0a8",
        "article-medium": "\ue5e0",
        "article-ny-times": "\ue5e2",
        "asclepius": "\uee34",
        "asterisk": "\ue0aa",
        "asterisk-simple": "\ue832",
        "at": "\ue0ac",
        "atom": "\ue5e4",
        "avocado": "\uee04",
        "axe": "\ue9fc",
        "baby": "\ue774",
        "baby-carriage": "\ue818",
        "backpack": "\ue922",
        "backspace": "\ue0ae",
        "bag": "\ue0b0",
        "bag-simple": "\ue5e6",
        "balloon": "\ue76c",
        "bandaids": "\ue0b2",
        "bank": "\ue0b4",
        "barbell": "\ue0b6",
        "barcode": "\ue0b8",
        "barn": "\uec72",
        "barricade": "\ue948",
        "baseball": "\ue71a",
        "baseball-cap": "\uea28",
        "baseball-helmet": "\uee4a",
        "basket": "\ue964",
        "basketball": "\ue724",
        "bathtub": "\ue81e",
        "battery-charging": "\ue0ba",
        "battery-charging-vertical": "\ue0bc",
        "battery-empty": "\ue0be",
        "battery-full": "\ue0c0",
        "battery-high": "\ue0c2",
        "battery-low": "\ue0c4",
        "battery-medium": "\ue0c6",
        "battery-plus": "\ue808",
        "battery-plus-vertical": "\uec50",
        "battery-vertical-empty": "\ue7c6",
        "battery-vertical-full": "\ue7c4",
        "battery-vertical-high": "\ue7c2",
        "battery-vertical-low": "\ue7be",
        "battery-vertical-medium": "\ue7c0",
        "battery-warning": "\ue0c8",
        "battery-warning-vertical": "\ue0ca",
        "beach-ball": "\ued24",
        "beanie": "\uea2a",
        "bed": "\ue0cc",
        "beer-bottle": "\ue7b0",
        "beer-stein": "\ueb62",
        "behance-logo": "\ue7f4",
        "bell": "\ue0ce",
        "bell-ringing": "\ue5e8",
        "bell-simple": "\ue0d0",
        "bell-simple-ringing": "\ue5ea",
        "bell-simple-slash": "\ue0d2",
        "bell-simple-z": "\ue5ec",
        "bell-slash": "\ue0d4",
        "bell-z": "\ue5ee",
        "belt": "\uea2c",
        "bezier-curve": "\ueb00",
        "bicycle": "\ue0d6",
        "binary": "\uee60",
        "binoculars": "\uea64",
        "biohazard": "\ue9e0",
        "bird": "\ue72c",
        "blueprint": "\ueda0",
        "bluetooth": "\ue0da",
        "bluetooth-connected": "\ue0dc",
        "bluetooth-slash": "\ue0de",
        "bluetooth-x": "\ue0e0",
        "boat": "\ue786",
        "bomb": "\uee0a",
        "bone": "\ue7f2",
        "book": "\ue0e2",
        "book-bookmark": "\ue0e4",
        "book-open": "\ue0e6",
        "book-open-text": "\ue8f2",
        "book-open-user": "\uede0",
        "bookmark": "\ue0e8",
        "bookmark-simple": "\ue0ea",
        "bookmarks": "\ue0ec",
        "bookmarks-simple": "\ue5f0",
        "books": "\ue758",
        "boot": "\uecca",
        "boules": "\ue722",
        "bounding-box": "\ue6ce",
        "bowl-food": "\ueaa4",
        "bowl-steam": "\ue8e4",
        "bowling-ball": "\uea34",
        "box-arrow-down": "\ue00e",
        "box-arrow-up": "\uee54",
        "boxing-glove": "\uea36",
        "brackets-angle": "\ue862",
        "brackets-curly": "\ue860",
        "brackets-round": "\ue864",
        "brackets-square": "\ue85e",
        "brain": "\ue74e",
        "brandy": "\ue6b4",
        "bread": "\ue81c",
        "bridge": "\uea68",
        "briefcase": "\ue0ee",
        "briefcase-metal": "\ue5f2",
        "broadcast": "\ue0f2",
        "broom": "\uec54",
        "browser": "\ue0f4",
        "browsers": "\ue0f6",
        "bug": "\ue5f4",
        "bug-beetle": "\ue5f6",
        "bug-droid": "\ue5f8",
        "building": "\ue100",
        "building-apartment": "\ue0fe",
        "building-office": "\ue0ff",
        "buildings": "\ue102",
        "bulldozer": "\uec6c",
        "bus": "\ue106",
        "butterfly": "\uea6e",
        "cable-car": "\ue49c",
        "cactus": "\ue918",
        "cake": "\ue780",
        "calculator": "\ue538",
        "calendar": "\ue108",
        "calendar-blank": "\ue10a",
        "calendar-check": "\ue712",
        "calendar-dot": "\ue7b2",
        "calendar-dots": "\ue7b4",
        "calendar-heart": "\ue8b0",
        "calendar-minus": "\uea14",
        "calendar-plus": "\ue714",
        "calendar-slash": "\uea12",
        "calendar-star": "\ue8b2",
        "calendar-x": "\ue10c",
        "call-bell": "\ue7de",
        "camera": "\ue10e",
        "camera-plus": "\uec58",
        "camera-rotate": "\ue7a4",
        "camera-slash": "\ue110",
        "campfire": "\ue9d8",
        "car": "\ue112",
        "car-battery": "\uee30",
        "car-profile": "\ue8cc",
        "car-simple": "\ue114",
        "cardholder": "\ue5fa",
        "cards": "\ue0f8",
        "cards-three": "\uee50",
        "caret-circle-double-down": "\ue116",
        "caret-circle-double-left": "\ue118",
        "caret-circle-double-right": "\ue11a",
        "caret-circle-double-up": "\ue11c",
        "caret-circle-down": "\ue11e",
        "caret-circle-left": "\ue120",
        "caret-circle-right": "\ue122",
        "caret-circle-up": "\ue124",
        "caret-circle-up-down": "\ue13e",
        "caret-double-down": "\ue126",
        "caret-double-left": "\ue128",
        "caret-double-right": "\ue12a",
        "caret-double-up": "\ue12c",
        "caret-down": "\ue136",
        "caret-left": "\ue138",
        "caret-line-down": "\ue134",
        "caret-line-left": "\ue132",
        "caret-line-right": "\ue130",
        "caret-line-up": "\ue12e",
        "caret-right": "\ue13a",
        "caret-up": "\ue13c",
        "caret-up-down": "\ue140",
        "carrot": "\ued38",
        "cash-register": "\ued80",
        "cassette-tape": "\ued2e",
        "castle-turret": "\ue9d0",
        "cat": "\ue748",
        "cell-signal-full": "\ue142",
        "cell-signal-high": "\ue144",
        "cell-signal-low": "\ue146",
        "cell-signal-medium": "\ue148",
        "cell-signal-none": "\ue14a",
        "cell-signal-slash": "\ue14c",
        "cell-signal-x": "\ue14e",
        "cell-tower": "\uebaa",
        "certificate": "\ue766",
        "chair": "\ue950",
        "chalkboard": "\ue5fc",
        "chalkboard-simple": "\ue5fe",
        "chalkboard-teacher": "\ue600",
        "champagne": "\ueaca",
        "charging-station": "\ue8d0",
        "chart-bar": "\ue150",
        "chart-bar-horizontal": "\ue152",
        "chart-donut": "\ueaa6",
        "chart-line": "\ue154",
        "chart-line-down": "\ue8b6",
        "chart-line-up": "\ue156",
        "chart-pie": "\ue158",
        "chart-pie-slice": "\ue15a",
        "chart-polar": "\ueaa8",
        "chart-scatter": "\ueaac",
        "chat": "\ue15c",
        "chat-centered": "\ue160",
        "chat-centered-dots": "\ue164",
        "chat-centered-slash": "\ue162",
        "chat-centered-text": "\ue166",
        "chat-circle": "\ue168",
        "chat-circle-dots": "\ue16c",
        "chat-circle-slash": "\ue16a",
        "chat-circle-text": "\ue16e",
        "chat-dots": "\ue170",
        "chat-slash": "\ue15e",
        "chat-teardrop": "\ue172",
        "chat-teardrop-dots": "\ue176",
        "chat-teardrop-slash": "\ue174",
        "chat-teardrop-text": "\ue178",
        "chat-text": "\ue17a",
        "chats": "\ue17c",
        "chats-circle": "\ue17e",
        "chats-teardrop": "\ue180",
        "check": "\ue182",
        "check-circle": "\ue184",
        "check-fat": "\ueba6",
        "check-square": "\ue186",
        "check-square-offset": "\ue188",
        "checkerboard": "\ue8c4",
        "checks": "\ue53a",
        "cheers": "\uea4a",
        "cheese": "\ue9fe",
        "chef-hat": "\ued8e",
        "cherries": "\ue830",
        "church": "\uecea",
        "cigarette": "\ued90",
        "cigarette-slash": "\ued92",
        "circle": "\ue18a",
        "circle-dashed": "\ue602",
        "circle-half": "\ue18c",
        "circle-half-tilt": "\ue18e",
        "circle-notch": "\ueb44",
        "circles-four": "\ue190",
        "circles-three": "\ue192",
        "circles-three-plus": "\ue194",
        "circuitry": "\ue9c2",
        "city": "\uea6a",
        "clipboard": "\ue196",
        "clipboard-text": "\ue198",
        "clock": "\ue19a",
        "clock-afternoon": "\ue19c",
        "clock-clockwise": "\ue19e",
        "clock-countdown": "\ued2c",
        "clock-counter-clockwise": "\ue1a0",
        "clock-user": "\uedec",
        "closed-captioning": "\ue1a4",
        "cloud": "\ue1aa",
        "cloud-arrow-down": "\ue1ac",
        "cloud-arrow-up": "\ue1ae",
        "cloud-check": "\ue1b0",
        "cloud-fog": "\ue53c",
        "cloud-lightning": "\ue1b2",
        "cloud-moon": "\ue53e",
        "cloud-rain": "\ue1b4",
        "cloud-slash": "\ue1b6",
        "cloud-snow": "\ue1b8",
        "cloud-sun": "\ue540",
        "cloud-warning": "\uea98",
        "cloud-x": "\uea96",
        "clover": "\uedc8",
        "club": "\ue1ba",
        "coat-hanger": "\ue7fe",
        "coda-logo": "\ue7ce",
        "code": "\ue1bc",
        "code-block": "\ueafe",
        "code-simple": "\ue1be",
        "codepen-logo": "\ue978",
        "codesandbox-logo": "\uea06",
        "coffee": "\ue1c2",
        "coffee-bean": "\ue1c0",
        "coin": "\ue60e",
        "coin-vertical": "\ueb48",
        "coins": "\ue78e",
        "columns": "\ue546",
        "columns-plus-left": "\ue544",
        "columns-plus-right": "\ue542",
        "command": "\ue1c4",
        "compass": "\ue1c8",
        "compass-rose": "\ue1c6",
        "compass-tool": "\uea0e",
        "computer-tower": "\ue548",
        "confetti": "\ue81a",
        "contactless-payment": "\ued42",
        "control": "\ueca6",
        "cookie": "\ue6ca",
        "cooking-pot": "\ue764",
        "copy": "\ue1ca",
        "copy-simple": "\ue1cc",
        "copyleft": "\ue86a",
        "copyright": "\ue54a",
        "corners-in": "\ue1ce",
        "corners-out": "\ue1d0",
        "couch": "\ue7f6",
        "court-basketball": "\uee36",
        "cow": "\ueabe",
        "cowboy-hat": "\ued12",
        "cpu": "\ue610",
        "crane": "\ued48",
        "crane-tower": "\ued49",
        "credit-card": "\ue1d2",
        "cricket": "\uee12",
        "crop": "\ue1d4",
        "cross": "\ue8a0",
        "crosshair": "\ue1d6",
        "crosshair-simple": "\ue1d8",
        "crown": "\ue614",
        "crown-cross": "\uee5e",
        "crown-simple": "\ue616",
        "cube": "\ue1da",
        "cube-focus": "\ued0a",
        "cube-transparent": "\uec7c",
        "currency-btc": "\ue618",
        "currency-circle-dollar": "\ue54c",
        "currency-cny": "\ue54e",
        "currency-dollar": "\ue550",
        "currency-dollar-simple": "\ue552",
        "currency-eth": "\ueada",
        "currency-eur": "\ue554",
        "currency-gbp": "\ue556",
        "currency-inr": "\ue558",
        "currency-jpy": "\ue55a",
        "currency-krw": "\ue55c",
        "currency-kzt": "\uec4c",
        "currency-ngn": "\ueb52",
        "currency-rub": "\ue55e",
        "cursor": "\ue1dc",
        "cursor-click": "\ue7c8",
        "cursor-text": "\ue7d8",
        "cylinder": "\ue8fc",
        "database": "\ue1de",
        "desk": "\ued16",
        "desktop": "\ue560",
        "desktop-tower": "\ue562",
        "detective": "\ue83e",
        "dev-to-logo": "\ued0e",
        "device-mobile": "\ue1e0",
        "device-mobile-camera": "\ue1e2",
        "device-mobile-slash": "\uee46",
        "device-mobile-speaker": "\ue1e4",
        "device-rotate": "\uedf2",
        "device-tablet": "\ue1e6",
        "device-tablet-camera": "\ue1e8",
        "device-tablet-speaker": "\ue1ea",
        "devices": "\ueba4",
        "diamond": "\ue1ec",
        "diamonds-four": "\ue8f4",
        "dice-five": "\ue1ee",
        "dice-four": "\ue1f0",
        "dice-one": "\ue1f2",
        "dice-six": "\ue1f4",
        "dice-three": "\ue1f6",
        "dice-two": "\ue1f8",
        "disc": "\ue564",
        "disco-ball": "\ued98",
        "discord-logo": "\ue61a",
        "divide": "\ue1fa",
        "dna": "\ue924",
        "documents": "\ue23a",
        "dog": "\ue74a",
        "door": "\ue61c",
        "door-open": "\ue7e6",
        "dot": "\uecde",
        "dot-outline": "\uece0",
        "dots-nine": "\ue1fc",
        "dots-six": "\ue794",
        "dots-six-vertical": "\ueae2",
        "dots-three": "\ue1fe",
        "dots-three-circle": "\ue200",
        "dots-three-circle-vertical": "\ue202",
        "dots-three-outline": "\ue204",
        "dots-three-outline-vertical": "\ue206",
        "dots-three-vertical": "\ue208",
        "download": "\ue20a",
        "download-simple": "\ue20c",
        "dress": "\uea7e",
        "dresser": "\ue94e",
        "dribbble-logo": "\ue20e",
        "drone": "\ued74",
        "drop": "\ue210",
        "drop-half": "\ue566",
        "drop-half-bottom": "\ueb40",
        "drop-simple": "\uee32",
        "drop-slash": "\ue954",
        "dropbox-logo": "\ue7d0",
        "ear": "\ue70c",
        "ear-slash": "\ue70e",
        "egg": "\ue812",
        "egg-crack": "\ueb64",
        "eject": "\ue212",
        "eject-simple": "\ue6ae",
        "elevator": "\uecc0",
        "empty": "\uedbc",
        "engine": "\uea80",
        "envelope": "\ue214",
        "envelope-open": "\ue216",
        "envelope-simple": "\ue218",
        "envelope-simple-open": "\ue21a",
        "equalizer": "\uebbc",
        "equals": "\ue21c",
        "eraser": "\ue21e",
        "escalator-down": "\uecba",
        "escalator-up": "\uecbc",
        "exam": "\ue742",
        "exclamation-mark": "\uee44",
        "exclude": "\ue882",
        "exclude-square": "\ue880",
        "export": "\ueaf0",
        "eye": "\ue220",
        "eye-closed": "\ue222",
        "eye-slash": "\ue224",
        "eyedropper": "\ue568",
        "eyedropper-sample": "\ueac4",
        "eyeglasses": "\ue7ba",
        "eyes": "\uee5c",
        "face-mask": "\ue56a",
        "facebook-logo": "\ue226",
        "factory": "\ue760",
        "faders": "\ue228",
        "faders-horizontal": "\ue22a",
        "fallout-shelter": "\ue9de",
        "fan": "\ue9f2",
        "farm": "\uec70",
        "fast-forward": "\ue6a6",
        "fast-forward-circle": "\ue22c",
        "feather": "\ue9c0",
        "fediverse-logo": "\ued66",
        "figma-logo": "\ue22e",
        "file": "\ue230",
        "file-archive": "\ueb2a",
        "file-arrow-down": "\ue232",
        "file-arrow-up": "\ue61e",
        "file-audio": "\uea20",
        "file-c": "\ueb32",
        "file-c-sharp": "\ueb30",
        "file-cloud": "\ue95e",
        "file-code": "\ue914",
        "file-cpp": "\ueb2e",
        "file-css": "\ueb34",
        "file-csv": "\ueb1c",
        "file-dashed": "\ue704",
        "file-doc": "\ueb1e",
        "file-html": "\ueb38",
        "file-image": "\uea24",
        "file-ini": "\ueb33",
        "file-jpg": "\ueb1a",
        "file-js": "\ueb24",
        "file-jsx": "\ueb3a",
        "file-lock": "\ue95c",
        "file-magnifying-glass": "\ue238",
        "file-md": "\ued50",
        "file-minus": "\ue234",
        "file-pdf": "\ue702",
        "file-plus": "\ue236",
        "file-png": "\ueb18",
        "file-ppt": "\ueb20",
        "file-py": "\ueb2c",
        "file-rs": "\ueb28",
        "file-sql": "\ued4e",
        "file-svg": "\ued08",
        "file-text": "\ue23a",
        "file-ts": "\ueb26",
        "file-tsx": "\ueb3c",
        "file-txt": "\ueb35",
        "file-video": "\uea22",
        "file-vue": "\ueb3e",
        "file-x": "\ue23c",
        "file-xls": "\ueb22",
        "file-zip": "\ue958",
        "files": "\ue710",
        "film-reel": "\ue8c0",
        "film-script": "\ueb50",
        "film-slate": "\ue8c2",
        "film-strip": "\ue792",
        "fingerprint": "\ue23e",
        "fingerprint-simple": "\ue240",
        "finn-the-human": "\ue56c",
        "fire": "\ue242",
        "fire-extinguisher": "\ue9e8",
        "fire-simple": "\ue620",
        "fire-truck": "\ue574",
        "first-aid": "\ue56e",
        "first-aid-kit": "\ue570",
        "fish": "\ue728",
        "fish-simple": "\ue72a",
        "flag": "\ue244",
        "flag-banner": "\ue622",
        "flag-banner-fold": "\uecf2",
        "flag-checkered": "\uea38",
        "flag-pennant": "\uecf0",
        "flame": "\ue624",
        "flashlight": "\ue246",
        "flask": "\ue79e",
        "flip-horizontal": "\ued6a",
        "flip-vertical": "\ued6c",
        "floppy-disk": "\ue248",
        "floppy-disk-back": "\ueaf4",
        "flow-arrow": "\ue6ec",
        "flower": "\ue75e",
        "flower-lotus": "\ue6cc",
        "flower-tulip": "\ueacc",
        "flying-saucer": "\ueb4a",
        "folder": "\ue24a",
        "folder-dashed": "\ue8f8",
        "folder-lock": "\uea3c",
        "folder-minus": "\ue254",
        "folder-open": "\ue256",
        "folder-plus": "\ue258",
        "folder-simple": "\ue25a",
        "folder-simple-dashed": "\uec2a",
        "folder-simple-lock": "\ueb5e",
        "folder-simple-minus": "\ue25c",
        "folder-simple-plus": "\ue25e",
        "folder-simple-star": "\uec2e",
        "folder-simple-user": "\ueb60",
        "folder-star": "\uea86",
        "folder-user": "\ueb46",
        "folders": "\ue260",
        "football": "\ue718",
        "football-helmet": "\uee4c",
        "footprints": "\uea88",
        "fork-knife": "\ue262",
        "four-k": "\uea5c",
        "frame-corners": "\ue626",
        "framer-logo": "\ue264",
        "function": "\uebe4",
        "funnel": "\ue266",
        "funnel-simple": "\ue268",
        "funnel-simple-x": "\ue26a",
        "funnel-x": "\ue26c",
        "game-controller": "\ue26e",
        "garage": "\uecd6",
        "gas-can": "\ue8ce",
        "gas-pump": "\ue768",
        "gauge": "\ue628",
        "gavel": "\uea32",
        "gear": "\ue270",
        "gear-fine": "\ue87c",
        "gear-six": "\ue272",
        "gender-female": "\ue6e0",
        "gender-intersex": "\ue6e6",
        "gender-male": "\ue6e2",
        "gender-neuter": "\ue6ea",
        "gender-nonbinary": "\ue6e4",
        "gender-transgender": "\ue6e8",
        "ghost": "\ue62a",
        "gif": "\ue274",
        "gift": "\ue276",
        "git-branch": "\ue278",
        "git-commit": "\ue27a",
        "git-diff": "\ue27c",
        "git-fork": "\ue27e",
        "git-merge": "\ue280",
        "git-pull-request": "\ue282",
        "github-logo": "\ue576",
        "gitlab-logo": "\ue694",
        "gitlab-logo-simple": "\ue696",
        "globe": "\ue288",
        "globe-hemisphere-east": "\ue28a",
        "globe-hemisphere-west": "\ue28c",
        "globe-simple": "\ue28e",
        "globe-simple-x": "\ue284",
        "globe-stand": "\ue290",
        "globe-x": "\ue286",
        "goggles": "\uecb4",
        "golf": "\uea3e",
        "goodreads-logo": "\ued10",
        "google-cardboard-logo": "\ue7b6",
        "google-chrome-logo": "\ue976",
        "google-drive-logo": "\ue8f6",
        "google-logo": "\ue292",
        "google-photos-logo": "\ueb92",
        "google-play-logo": "\ue294",
        "google-podcasts-logo": "\ueb94",
        "gps": "\uedd8",
        "gps-fix": "\uedd6",
        "gps-slash": "\uedd4",
        "gradient": "\ueb42",
        "graduation-cap": "\ue62c",
        "grains": "\uec68",
        "grains-slash": "\uec6a",
        "graph": "\ueb58",
        "graphics-card": "\ue612",
        "greater-than": "\uedc4",
        "greater-than-or-equal": "\ueda2",
        "grid-four": "\ue296",
        "grid-nine": "\uec8c",
        "guitar": "\uea8a",
        "hair-dryer": "\uea66",
        "hamburger": "\ue790",
        "hammer": "\ue80e",
        "hand": "\ue298",
        "hand-arrow-down": "\uea4e",
        "hand-arrow-up": "\uee5a",
        "hand-coins": "\uea8c",
        "hand-deposit": "\uee82",
        "hand-eye": "\uea4c",
        "hand-fist": "\ue57a",
        "hand-grabbing": "\ue57c",
        "hand-heart": "\ue810",
        "hand-palm": "\ue57e",
        "hand-peace": "\ue7cc",
        "hand-pointing": "\ue29a",
        "hand-soap": "\ue630",
        "hand-swipe-left": "\uec94",
        "hand-swipe-right": "\uec92",
        "hand-tap": "\uec90",
        "hand-waving": "\ue580",
        "hand-withdraw": "\uee80",
        "handbag": "\ue29c",
        "handbag-simple": "\ue62e",
        "hands-clapping": "\ue6a0",
        "hands-praying": "\uecc8",
        "handshake": "\ue582",
        "hard-drive": "\ue29e",
        "hard-drives": "\ue2a0",
        "hard-hat": "\ued46",
        "hash": "\ue2a2",
        "hash-straight": "\ue2a4",
        "head-circuit": "\ue7d4",
        "headlights": "\ue6fe",
        "headphones": "\ue2a6",
        "headset": "\ue584",
        "heart": "\ue2a8",
        "heart-break": "\uebe8",
        "heart-half": "\uec48",
        "heart-straight": "\ue2aa",
        "heart-straight-break": "\ueb98",
        "heartbeat": "\ue2ac",
        "hexagon": "\ue2ae",
        "high-definition": "\uea8e",
        "high-heel": "\ue8e8",
        "highlighter": "\uec76",
        "highlighter-circle": "\ue632",
        "hockey": "\uec86",
        "hoodie": "\uecd0",
        "horse": "\ue2b0",
        "hospital": "\ue844",
        "hourglass": "\ue2b2",
        "hourglass-high": "\ue2b4",
        "hourglass-low": "\ue2b6",
        "hourglass-medium": "\ue2b8",
        "hourglass-simple": "\ue2ba",
        "hourglass-simple-high": "\ue2bc",
        "hourglass-simple-low": "\ue2be",
        "hourglass-simple-medium": "\ue2c0",
        "house": "\ue2c2",
        "house-line": "\ue2c4",
        "house-simple": "\ue2c6",
        "hurricane": "\ue88e",
        "ice-cream": "\ue804",
        "identification-badge": "\ue6f6",
        "identification-card": "\ue2c8",
        "image": "\ue2ca",
        "image-broken": "\ue7a8",
        "image-square": "\ue2cc",
        "images": "\ue836",
        "images-square": "\ue834",
        "infinity": "\ue634",
        "info": "\ue2ce",
        "instagram-logo": "\ue2d0",
        "intersect": "\ue2d2",
        "intersect-square": "\ue87a",
        "intersect-three": "\uecc4",
        "intersection": "\uedba",
        "invoice": "\uee42",
        "island": "\uee06",
        "jar": "\ue7e0",
        "jar-label": "\ue7e1",
        "jeep": "\ue2d4",
        "joystick": "\uea5e",
        "kanban": "\ueb54",
        "key": "\ue2d6",
        "key-return": "\ue782",
        "keyboard": "\ue2d8",
        "keyhole": "\uea78",
        "knife": "\ue636",
        "ladder": "\ue9e4",
        "ladder-simple": "\uec26",
        "lamp": "\ue638",
        "lamp-pendant": "\uee2e",
        "laptop": "\ue586",
        "lasso": "\uedc6",
        "lastfm-logo": "\ue842",
        "layout": "\ue6d6",
        "leaf": "\ue2da",
        "lectern": "\ue95a",
        "lego": "\ue8c6",
        "lego-smiley": "\ue8c7",
        "less-than": "\uedac",
        "less-than-or-equal": "\ueda4",
        "letter-circle-h": "\uebf8",
        "letter-circle-p": "\uec08",
        "letter-circle-v": "\uec14",
        "lifebuoy": "\ue63a",
        "lightbulb": "\ue2dc",
        "lightbulb-filament": "\ue63c",
        "lighthouse": "\ue9f6",
        "lightning": "\ue2de",
        "lightning-a": "\uea84",
        "lightning-slash": "\ue2e0",
        "line-segment": "\ue6d2",
        "line-segments": "\ue6d4",
        "line-vertical": "\ued70",
        "link": "\ue2e2",
        "link-break": "\ue2e4",
        "link-simple": "\ue2e6",
        "link-simple-break": "\ue2e8",
        "link-simple-horizontal": "\ue2ea",
        "link-simple-horizontal-break": "\ue2ec",
        "linkedin-logo": "\ue2ee",
        "linktree-logo": "\uedee",
        "linux-logo": "\ueb02",
        "list": "\ue2f0",
        "list-bullets": "\ue2f2",
        "list-checks": "\ueadc",
        "list-dashes": "\ue2f4",
        "list-heart": "\uebde",
        "list-magnifying-glass": "\uebe0",
        "list-numbers": "\ue2f6",
        "list-plus": "\ue2f8",
        "list-star": "\uebdc",
        "lock": "\ue2fa",
        "lock-key": "\ue2fe",
        "lock-key-open": "\ue300",
        "lock-laminated": "\ue302",
        "lock-laminated-open": "\ue304",
        "lock-open": "\ue306",
        "lock-simple": "\ue308",
        "lock-simple-open": "\ue30a",
        "lockers": "\uecb8",
        "log": "\ued82",
        "magic-wand": "\ue6b6",
        "magnet": "\ue680",
        "magnet-straight": "\ue682",
        "magnifying-glass": "\ue30c",
        "magnifying-glass-minus": "\ue30e",
        "magnifying-glass-plus": "\ue310",
        "mailbox": "\uec1e",
        "map-pin": "\ue316",
        "map-pin-area": "\uee3a",
        "map-pin-line": "\ue318",
        "map-pin-plus": "\ue314",
        "map-pin-simple": "\uee3e",
        "map-pin-simple-area": "\uee3c",
        "map-pin-simple-line": "\uee38",
        "map-trifold": "\ue31a",
        "markdown-logo": "\ue508",
        "marker-circle": "\ue640",
        "martini": "\ue31c",
        "mask-happy": "\ue9f4",
        "mask-sad": "\ueb9e",
        "mastodon-logo": "\ued68",
        "math-operations": "\ue31e",
        "matrix-logo": "\ued64",
        "medal": "\ue320",
        "medal-military": "\uecfc",
        "medium-logo": "\ue322",
        "megaphone": "\ue324",
        "megaphone-simple": "\ue642",
        "member-of": "\uedc2",
        "memory": "\ue9c4",
        "messenger-logo": "\ue6d8",
        "meta-logo": "\ued02",
        "meteor": "\ue9ba",
        "metronome": "\uec8e",
        "microphone": "\ue326",
        "microphone-slash": "\ue328",
        "microphone-stage": "\ue75c",
        "microscope": "\uec7a",
        "microsoft-excel-logo": "\ueb6c",
        "microsoft-outlook-logo": "\ueb70",
        "microsoft-powerpoint-logo": "\ueace",
        "microsoft-teams-logo": "\ueb66",
        "microsoft-word-logo": "\ueb6a",
        "minus": "\ue32a",
        "minus-circle": "\ue32c",
        "minus-square": "\ued4c",
        "money": "\ue588",
        "money-wavy": "\uee68",
        "monitor": "\ue32e",
        "monitor-arrow-up": "\ue58a",
        "monitor-play": "\ue58c",
        "moon": "\ue330",
        "moon-stars": "\ue58e",
        "moped": "\ue824",
        "moped-front": "\ue822",
        "mosque": "\uecee",
        "motorcycle": "\ue80a",
        "mountains": "\ue7ae",
        "mouse": "\ue33a",
        "mouse-left-click": "\ue334",
        "mouse-middle-click": "\ue338",
        "mouse-right-click": "\ue336",
        "mouse-scroll": "\ue332",
        "mouse-simple": "\ue644",
        "music": "\ue340",
        "music-note": "\ue33c",
        "music-note-simple": "\ue33e",
        "music-notes": "\ue340",
        "music-notes-minus": "\uee0c",
        "music-notes-plus": "\ueb7c",
        "music-notes-simple": "\ue342",
        "navigation-arrow": "\ueade",
        "needle": "\ue82e",
        "network": "\uedde",
        "network-slash": "\ueddc",
        "network-x": "\uedda",
        "newspaper": "\ue344",
        "newspaper-clipping": "\ue346",
        "not-equals": "\ueda6",
        "not-member-of": "\uedae",
        "not-subset-of": "\uedb0",
        "not-superset-of": "\uedb2",
        "notches": "\ued3a",
        "note": "\ue348",
        "note-blank": "\ue34a",
        "note-pencil": "\ue34c",
        "notebook": "\ue34e",
        "notepad": "\ue63e",
        "notification": "\ue6fa",
        "notion-logo": "\ue9a0",
        "nuclear-plant": "\ued7c",
        "number-circle-eight": "\ue352",
        "number-circle-five": "\ue358",
        "number-circle-four": "\ue35e",
        "number-circle-nine": "\ue364",
        "number-circle-one": "\ue36a",
        "number-circle-seven": "\ue370",
        "number-circle-six": "\ue376",
        "number-circle-three": "\ue37c",
        "number-circle-two": "\ue382",
        "number-circle-zero": "\ue388",
        "number-eight": "\ue350",
        "number-five": "\ue356",
        "number-four": "\ue35c",
        "number-nine": "\ue362",
        "number-one": "\ue368",
        "number-seven": "\ue36e",
        "number-six": "\ue374",
        "number-square-eight": "\ue354",
        "number-square-five": "\ue35a",
        "number-square-four": "\ue360",
        "number-square-nine": "\ue366",
        "number-square-one": "\ue36c",
        "number-square-seven": "\ue372",
        "number-square-six": "\ue378",
        "number-square-three": "\ue37e",
        "number-square-two": "\ue384",
        "number-square-zero": "\ue38a",
        "number-three": "\ue37a",
        "number-two": "\ue380",
        "number-zero": "\ue386",
        "numpad": "\ue3c8",
        "nut": "\ue38c",
        "ny-times-logo": "\ue646",
        "octagon": "\ue38e",
        "office-chair": "\uea46",
        "onigiri": "\uee2c",
        "open-ai-logo": "\ue7d2",
        "option": "\ue8a8",
        "orange": "\uee40",
        "orange-slice": "\ued36",
        "oven": "\ued8c",
        "package": "\ue390",
        "paint-brush": "\ue6f0",
        "paint-brush-broad": "\ue590",
        "paint-brush-household": "\ue6f2",
        "paint-bucket": "\ue392",
        "paint-roller": "\ue6f4",
        "palette": "\ue6c8",
        "panorama": "\ueaa2",
        "pants": "\uec88",
        "paper-plane": "\ue394",
        "paper-plane-right": "\ue396",
        "paper-plane-tilt": "\ue398",
        "paperclip": "\ue39a",
        "paperclip-horizontal": "\ue592",
        "parachute": "\uea7c",
        "paragraph": "\ue960",
        "parallelogram": "\uecc6",
        "park": "\uecb2",
        "password": "\ue752",
        "path": "\ue39c",
        "patreon-logo": "\ue98a",
        "pause": "\ue39e",
        "pause-circle": "\ue3a0",
        "paw-print": "\ue648",
        "paypal-logo": "\ue98c",
        "peace": "\ue3a2",
        "pen": "\ue3aa",
        "pen-nib": "\ue3ac",
        "pen-nib-straight": "\ue64a",
        "pencil": "\ue3ae",
        "pencil-circle": "\ue3b0",
        "pencil-line": "\ue3b2",
        "pencil-ruler": "\ue906",
        "pencil-simple": "\ue3b4",
        "pencil-simple-line": "\uebc6",
        "pencil-simple-slash": "\uecf6",
        "pencil-slash": "\uecf8",
        "pentagon": "\uec7e",
        "pentagram": "\uec5c",
        "pepper": "\ue94a",
        "percent": "\ue3b6",
        "person": "\ue3a8",
        "person-arms-spread": "\uecfe",
        "person-simple": "\ue72e",
        "person-simple-bike": "\ue734",
        "person-simple-circle": "\uee58",
        "person-simple-hike": "\ued54",
        "person-simple-run": "\ue730",
        "person-simple-ski": "\ue71c",
        "person-simple-snowboard": "\ue71e",
        "person-simple-swim": "\ue736",
        "person-simple-tai-chi": "\ued5c",
        "person-simple-throw": "\ue732",
        "person-simple-walk": "\ue73a",
        "perspective": "\uebe6",
        "phone": "\ue3b8",
        "phone-call": "\ue3ba",
        "phone-disconnect": "\ue3bc",
        "phone-incoming": "\ue3be",
        "phone-list": "\ue3cc",
        "phone-outgoing": "\ue3c0",
        "phone-pause": "\ue3ca",
        "phone-plus": "\uec56",
        "phone-slash": "\ue3c2",
        "phone-transfer": "\ue3c6",
        "phone-x": "\ue3c4",
        "phosphor-logo": "\ue3ce",
        "pi": "\uec80",
        "piano-keys": "\ue9c8",
        "picnic-table": "\uee26",
        "picture-in-picture": "\ue64c",
        "pictures": "\ue2ca",
        "piggy-bank": "\uea04",
        "pill": "\ue700",
        "ping-pong": "\uea42",
        "pint-glass": "\uedd0",
        "pinterest-logo": "\ue64e",
        "pinwheel": "\ueb9c",
        "pipe": "\ued86",
        "pipe-wrench": "\ued88",
        "pix-logo": "\uecc2",
        "pizza": "\ue796",
        "placeholder": "\ue650",
        "planet": "\ue652",
        "plant": "\uebae",
        "play": "\ue3d0",
        "play-circle": "\ue3d2",
        "play-pause": "\ue8be",
        "playlist": "\ue6aa",
        "plug": "\ue946",
        "plug-charging": "\ueb5c",
        "plugs": "\ueb56",
        "plugs-connected": "\ueb5a",
        "plus": "\ue3d4",
        "plus-circle": "\ue3d6",
        "plus-minus": "\ue3d8",
        "plus-square": "\ued4a",
        "poker-chip": "\ue594",
        "police-car": "\uec4a",
        "polygon": "\ue6d0",
        "popcorn": "\ueb4e",
        "popsicle": "\uebbe",
        "potted-plant": "\uec22",
        "power": "\ue3da",
        "prescription": "\ue7a2",
        "presentation": "\ue654",
        "presentation-chart": "\ue656",
        "printer": "\ue3dc",
        "prohibit": "\ue3de",
        "prohibit-inset": "\ue3e0",
        "projector-screen": "\ue658",
        "projector-screen-chart": "\ue65a",
        "projects": "\ue1bc",
        "pulse": "\ue000",
        "push-pin": "\ue3e2",
        "push-pin-simple": "\ue65c",
        "push-pin-simple-slash": "\ue65e",
        "push-pin-slash": "\ue3e4",
        "puzzle-piece": "\ue596",
        "qr-code": "\ue3e6",
        "question": "\ue3e8",
        "question-mark": "\ue3e9",
        "queue": "\ue6ac",
        "quotes": "\ue660",
        "rabbit": "\ueac2",
        "racquet": "\uee02",
        "radical": "\ue3ea",
        "radio": "\ue77e",
        "radio-button": "\ueb08",
        "radioactive": "\ue9dc",
        "rainbow": "\ue598",
        "rainbow-cloud": "\ue59a",
        "ranking": "\ued62",
        "read-cv-logo": "\ued0c",
        "receipt": "\ue3ec",
        "receipt-x": "\ued40",
        "record": "\ue3ee",
        "rectangle": "\ue3f0",
        "rectangle-dashed": "\ue3f2",
        "recycle": "\ue75a",
        "reddit-logo": "\ue59c",
        "repeat": "\ue3f6",
        "repeat-once": "\ue3f8",
        "replit-logo": "\ueb8a",
        "resize": "\ued6e",
        "rewind": "\ue6a8",
        "rewind-circle": "\ue3fa",
        "road-horizon": "\ue838",
        "robot": "\ue762",
        "rocket": "\ue3fc",
        "rocket-launch": "\ue3fe",
        "rows": "\ue5a2",
        "rows-plus-bottom": "\ue59e",
        "rows-plus-top": "\ue5a0",
        "rss": "\ue400",
        "rss-simple": "\ue402",
        "rug": "\uea1a",
        "ruler": "\ue6b8",
        "sailboat": "\ue78a",
        "scales": "\ue750",
        "scan": "\uebb6",
        "scan-smiley": "\uebb4",
        "scissors": "\ueae0",
        "scooter": "\ue820",
        "screencast": "\ue404",
        "screwdriver": "\ue86e",
        "scribble": "\ue806",
        "scribble-loop": "\ue662",
        "scroll": "\ueb7a",
        "seal": "\ue604",
        "seal-check": "\ue606",
        "seal-percent": "\ue60a",
        "seal-question": "\ue608",
        "seal-warning": "\ue60c",
        "seat": "\ueb8e",
        "seatbelt": "\uedfe",
        "security-camera": "\ueca4",
        "selection": "\ue69a",
        "selection-all": "\ue746",
        "selection-background": "\ueaf8",
        "selection-foreground": "\ueaf6",
        "selection-inverse": "\ue744",
        "selection-plus": "\ue69c",
        "selection-slash": "\ue69e",
        "shapes": "\uec5e",
        "share": "\ue406",
        "share-fat": "\ued52",
        "share-network": "\ue408",
        "shield": "\ue40a",
        "shield-check": "\ue40c",
        "shield-checkered": "\ue708",
        "shield-chevron": "\ue40e",
        "shield-plus": "\ue706",
        "shield-slash": "\ue410",
        "shield-star": "\uec34",
        "shield-warning": "\ue412",
        "shipping-container": "\ue78c",
        "shirt-folded": "\uea92",
        "shooting-star": "\uecfa",
        "shopping-bag": "\ue416",
        "shopping-bag-open": "\ue418",
        "shopping-cart": "\ue41e",
        "shopping-cart-simple": "\ue420",
        "shovel": "\ue9e6",
        "shower": "\ue776",
        "shrimp": "\ueab4",
        "shuffle": "\ue422",
        "shuffle-angular": "\ue424",
        "shuffle-simple": "\ue426",
        "sidebar": "\ueab6",
        "sidebar-simple": "\uec24",
        "sigma": "\ueab8",
        "sign-in": "\ue428",
        "sign-out": "\ue42a",
        "signature": "\uebac",
        "signpost": "\ue89c",
        "sim-card": "\ue664",
        "siren": "\ue9b8",
        "sketch-logo": "\ue42c",
        "skip-back": "\ue5a4",
        "skip-back-circle": "\ue42e",
        "skip-forward": "\ue5a6",
        "skip-forward-circle": "\ue430",
        "skull": "\ue916",
        "skype-logo": "\ue8dc",
        "slack-logo": "\ue5a8",
        "sliders": "\ue432",
        "sliders-horizontal": "\ue434",
        "slideshow": "\ued32",
        "smiley": "\ue436",
        "smiley-angry": "\uec62",
        "smiley-blank": "\ue438",
        "smiley-meh": "\ue43a",
        "smiley-melting": "\uee56",
        "smiley-nervous": "\ue43c",
        "smiley-sad": "\ue43e",
        "smiley-sticker": "\ue440",
        "smiley-wink": "\ue666",
        "smiley-x-eyes": "\ue442",
        "snapchat-logo": "\ue668",
        "sneaker": "\ue80c",
        "sneaker-move": "\ued60",
        "snowflake": "\ue5aa",
        "soccer-ball": "\ue716",
        "sock": "\uecce",
        "solar-panel": "\ued7a",
        "solar-roof": "\ued7b",
        "sort-ascending": "\ue444",
        "sort-descending": "\ue446",
        "soundcloud-logo": "\ue8de",
        "spade": "\ue448",
        "sparkle": "\ue6a2",
        "speaker-hifi": "\uea08",
        "speaker-high": "\ue44a",
        "speaker-low": "\ue44c",
        "speaker-none": "\ue44e",
        "speaker-simple-high": "\ue450",
        "speaker-simple-low": "\ue452",
        "speaker-simple-none": "\ue454",
        "speaker-simple-slash": "\ue456",
        "speaker-simple-x": "\ue458",
        "speaker-slash": "\ue45a",
        "speaker-x": "\ue45c",
        "speedometer": "\uee74",
        "sphere": "\uee66",
        "spinner": "\ue66a",
        "spinner-ball": "\uee28",
        "spinner-gap": "\ue66c",
        "spiral": "\ue9fa",
        "split-horizontal": "\ue872",
        "split-vertical": "\ue876",
        "spotify-logo": "\ue66e",
        "spray-bottle": "\ue7e4",
        "square": "\ue45e",
        "square-half": "\ue462",
        "square-half-bottom": "\ueb16",
        "square-logo": "\ue690",
        "square-split-horizontal": "\ue870",
        "square-split-vertical": "\ue874",
        "squares-four": "\ue464",
        "stack": "\ue466",
        "stack-minus": "\uedf4",
        "stack-overflow-logo": "\ueb78",
        "stack-plus": "\uedf6",
        "stack-simple": "\ue468",
        "stairs": "\ue8ec",
        "stamp": "\uea48",
        "standard-definition": "\uea90",
        "star": "\ue46a",
        "star-and-crescent": "\uecf4",
        "star-four": "\ue6a4",
        "star-half": "\ue70a",
        "star-of-david": "\ue89e",
        "steam-logo": "\uead4",
        "steering-wheel": "\ue9ac",
        "steps": "\uecbe",
        "stethoscope": "\ue7ea",
        "sticker": "\ue5ac",
        "stool": "\uea44",
        "stop": "\ue46c",
        "stop-circle": "\ue46e",
        "storefront": "\ue470",
        "strategy": "\uea3a",
        "stripe-logo": "\ue698",
        "student": "\ue73e",
        "subset-of": "\uedc0",
        "subset-proper-of": "\uedb6",
        "subtitles": "\ue1a8",
        "subtitles-slash": "\ue1a6",
        "subtract": "\uebd6",
        "subtract-square": "\uebd4",
        "subway": "\ue498",
        "suitcase": "\ue5ae",
        "suitcase-rolling": "\ue9b0",
        "suitcase-simple": "\ue5b0",
        "sun": "\ue472",
        "sun-dim": "\ue474",
        "sun-horizon": "\ue5b6",
        "sunglasses": "\ue816",
        "superset-of": "\uedb8",
        "superset-proper-of": "\uedb4",
        "swap": "\ue83c",
        "swatches": "\ue5b8",
        "swimming-pool": "\uecb6",
        "sword": "\ue5ba",
        "synagogue": "\uecec",
        "syringe": "\ue968",
        "t-shirt": "\ue670",
        "table": "\ue476",
        "tabs": "\ue778",
        "tag": "\ue478",
        "tag-chevron": "\ue672",
        "tag-simple": "\ue47a",
        "target": "\ue47c",
        "taxi": "\ue902",
        "tea-bag": "\ue8e6",
        "telegram-logo": "\ue5bc",
        "television": "\ue754",
        "television-simple": "\ueae6",
        "tennis-ball": "\ue720",
        "tent": "\ue8ba",
        "terminal": "\ue47e",
        "terminal-window": "\ueae8",
        "test-tube": "\ue7a0",
        "text-a-underline": "\ued34",
        "text-aa": "\ue6ee",
        "text-align-center": "\ue480",
        "text-align-justify": "\ue482",
        "text-align-left": "\ue484",
        "text-align-right": "\ue486",
        "text-b": "\ue5be",
        "text-columns": "\uec96",
        "text-h": "\ue6ba",
        "text-h-five": "\ue6c4",
        "text-h-four": "\ue6c2",
        "text-h-one": "\ue6bc",
        "text-h-six": "\ue6c6",
        "text-h-three": "\ue6c0",
        "text-h-two": "\ue6be",
        "text-indent": "\uea1e",
        "text-italic": "\ue5c0",
        "text-outdent": "\uea1c",
        "text-strikethrough": "\ue5c2",
        "text-subscript": "\uec98",
        "text-superscript": "\uec9a",
        "text-t": "\ue48a",
        "text-t-slash": "\ue488",
        "text-underline": "\ue5c4",
        "textbox": "\ueb0a",
        "thermometer": "\ue5c6",
        "thermometer-cold": "\ue5c8",
        "thermometer-hot": "\ue5ca",
        "thermometer-simple": "\ue5cc",
        "threads-logo": "\ued9e",
        "three-d": "\uea5a",
        "thumbs-down": "\ue48c",
        "thumbs-up": "\ue48e",
        "ticket": "\ue490",
        "tidal-logo": "\ued1c",
        "tiktok-logo": "\ueaf2",
        "tilde": "\ueda8",
        "timer": "\ue492",
        "tip-jar": "\ue7e2",
        "tipi": "\ued30",
        "tire": "\uedd2",
        "toggle-left": "\ue674",
        "toggle-right": "\ue676",
        "toilet": "\ue79a",
        "toilet-paper": "\ue79c",
        "toolbox": "\ueca0",
        "tooth": "\ue9cc",
        "tornado": "\ue88c",
        "tote": "\ue494",
        "tote-simple": "\ue678",
        "towel": "\uede6",
        "tractor": "\uec6e",
        "trademark": "\ue9f0",
        "trademark-registered": "\ue3f4",
        "traffic-cone": "\ue9a8",
        "traffic-sign": "\ue67a",
        "traffic-signal": "\ue9aa",
        "train": "\ue496",
        "train-regional": "\ue49e",
        "train-simple": "\ue4a0",
        "tram": "\ue9ec",
        "translate": "\ue4a2",
        "trash": "\ue4a6",
        "trash-simple": "\ue4a8",
        "tray": "\ue4aa",
        "tray-arrow-down": "\ue010",
        "tray-arrow-up": "\uee52",
        "treasure-chest": "\uede2",
        "tree": "\ue6da",
        "tree-evergreen": "\ue6dc",
        "tree-palm": "\ue91a",
        "tree-structure": "\ue67c",
        "tree-view": "\uee48",
        "trend-down": "\ue4ac",
        "trend-up": "\ue4ae",
        "triangle": "\ue4b0",
        "triangle-dashed": "\ue4b2",
        "trolley": "\ue5b2",
        "trolley-suitcase": "\ue5b4",
        "trophy": "\ue67e",
        "truck": "\ue4b4",
        "truck-trailer": "\ue4b6",
        "tumblr-logo": "\ue8d4",
        "twitch-logo": "\ue5ce",
        "twitter-logo": "\ue4ba",
        "umbrella": "\ue684",
        "umbrella-simple": "\ue686",
        "union": "\uedbe",
        "unite": "\ue87e",
        "unite-square": "\ue878",
        "upload": "\ue4be",
        "upload-simple": "\ue4c0",
        "usb": "\ue956",
        "user": "\ue4c2",
        "user-check": "\ueafa",
        "user-circle": "\ue4c4",
        "user-circle-check": "\uec38",
        "user-circle-dashed": "\uec36",
        "user-circle-gear": "\ue4c6",
        "user-circle-minus": "\ue4c8",
        "user-circle-plus": "\ue4ca",
        "user-focus": "\ue6fc",
        "user-gear": "\ue4cc",
        "user-list": "\ue73c",
        "user-minus": "\ue4ce",
        "user-plus": "\ue4d0",
        "user-rectangle": "\ue4d2",
        "user-sound": "\ueca8",
        "user-square": "\ue4d4",
        "user-switch": "\ue756",
        "users": "\ue4d6",
        "users-four": "\ue68c",
        "users-three": "\ue68e",
        "van": "\ue826",
        "vault": "\ue76e",
        "vector-three": "\uee62",
        "vector-two": "\uee64",
        "vibrate": "\ue4d8",
        "video": "\ue740",
        "video-camera": "\ue4da",
        "video-camera-slash": "\ue4dc",
        "video-conference": "\uedce",
        "videos": "\ue740",
        "vignette": "\ueba2",
        "vinyl-record": "\uecac",
        "virtual-reality": "\ue7b8",
        "virus": "\ue7d6",
        "visor": "\uee2a",
        "voicemail": "\ue4de",
        "volleyball": "\ue726",
        "wall": "\ue688",
        "wallet": "\ue68a",
        "warehouse": "\uecd4",
        "warning": "\ue4e0",
        "warning-circle": "\ue4e2",
        "warning-diamond": "\ue7fc",
        "warning-octagon": "\ue4e4",
        "washing-machine": "\uede8",
        "watch": "\ue4e6",
        "wave-sawtooth": "\uea9c",
        "wave-sine": "\uea9a",
        "wave-square": "\uea9e",
        "wave-triangle": "\ueaa0",
        "waveform": "\ue802",
        "waveform-slash": "\ue800",
        "waves": "\ue6de",
        "webcam": "\ue9b2",
        "webcam-slash": "\uecdc",
        "webhooks-logo": "\uecae",
        "wechat-logo": "\ue8d2",
        "whatsapp-logo": "\ue5d0",
        "wheelchair": "\ue4e8",
        "wheelchair-motion": "\ue89a",
        "wifi-high": "\ue4ea",
        "wifi-low": "\ue4ec",
        "wifi-medium": "\ue4ee",
        "wifi-none": "\ue4f0",
        "wifi-slash": "\ue4f2",
        "wifi-x": "\ue4f4",
        "wind": "\ue5d2",
        "windmill": "\ue9f8",
        "windows-logo": "\ue692",
        "wine": "\ue6b2",
        "wrench": "\ue5d4",
        "x": "\ue4f6",
        "x-circle": "\ue4f8",
        "x-logo": "\ue4bc",
        "x-square": "\ue4fa",
        "yarn": "\ued9a",
        "yin-yang": "\ue92a",
        "youtube-logo": "\ue4fc",
        "": "\uee82"
    })

    readonly property var activePalette: palettes[shownPalette] || paletteFrom(wallpaperData)
    readonly property var tones: isDark ? activePalette.dark : activePalette.light

    // Background & Surfaces
    readonly property color background: highContrast
        ? (isDark ? "#000000" : "#ffffff")
        : tones.background
    readonly property color surfaceDim: highContrast
        ? (isDark ? "#080808" : "#f0f0f0")
        : (isDark ? tones.background : tones.surface_container_low)
    readonly property color surface: highContrast
        ? (isDark ? "#0c0c0e" : "#f8f8fa")
        : tones.background
    readonly property color surfaceBright: highContrast
        ? (isDark ? "#2a2a30" : "#ffffff")
        : (isDark ? tones.surface_container_highest : tones.surface_container_lowest)
    readonly property color surfaceContainerLowest: highContrast
        ? (isDark ? "#050505" : "#ffffff")
        : tones.surface_container_lowest
    readonly property color surfaceContainerLow: highContrast
        ? (isDark ? "#101014" : "#f2f2f4")
        : tones.surface_container_low
    readonly property color surfaceContainer: highContrast
        ? (isDark ? "#18181c" : "#e8e8ec")
        : tones.surface_container
    readonly property color surfaceContainerHigh: highContrast
        ? (isDark ? "#222228" : "#dedee4")
        : tones.surface_container_high
    readonly property color surfaceContainerHighest: highContrast
        ? (isDark ? "#2c2c34" : "#d4d4dc")
        : tones.surface_container_highest

    // Primary Accents
    readonly property color rawPrimary: tones.primary
    readonly property color primary: highContrast
        ? contrasted(isDark ? Qt.lighter(rawPrimary, 1.25) : Qt.darker(rawPrimary, 1.35), background)
        : rawPrimary
    // High contrast keeps a palette's hues but not its lightness: c moves away
    // from the mode's tone until it stands out from `against`.
    function contrasted(c, against) {
        for (var i = 0; i < 24 && contrast(c, against) < 7; ++i)
            c = Qt.tint(c, isDark ? "#26ffffff" : "#26000000");
        return c;
    }
    // A filled area that has to carry the high contrast text colour.
    function contrastedFill(c) {
        if (!highContrast) return c;
        for (var i = 0; i < 24 && contrast(c, textMain) < 7; ++i)
            c = Qt.tint(c, isDark ? "#26000000" : "#26ffffff");
        return c;
    }
    // Accents taken from a wallpaper can be too dark or too light for the
    // palette's own text colour, so fall back to whichever end stays readable.
    readonly property color primaryFg: {
        var own = tones.on_primary;
        if (contrast(own, primary) >= (highContrast ? 7 : 4)) return own;
        return contrast("#ffffff", primary) >= contrast("#101014", primary) ? "#ffffff" : "#101014";
    }
    // The accent as text or thin marks on a surface.
    readonly property color accentText: readable(primary)
    // c moved towards the text end until it reads on a surface.
    function readable(c) {
        for (var i = 0; i < 12 && contrast(c, surfaceContainerHigh) < 4.5; ++i)
            c = Qt.tint(c, isDark ? "#26ffffff" : "#26000000");
        return c;
    }
    function contrast(a, b) {
        function lum(c) {
            function lin(v) { return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }
            c = Qt.lighter(c, 1.0);
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
        }
        var x = lum(a), y = lum(b);
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    }
    readonly property color primaryContainer: contrastedFill(tones.primary_container)
    readonly property color primaryContainerFg: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : tones.on_primary_container

    // Secondary Accents
    readonly property color secondaryContainer: contrastedFill(tones.secondary_container)
    readonly property color secondaryContainerFg: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : tones.on_secondary_container
    readonly property color tertiaryContainer: contrastedFill(tones.tertiary_container)
    // Palettes hold the containers only, so the accents and the tertiary
    // text colour come from them.
    readonly property color tertiaryContainerFg: textMain
    readonly property color secondary: readable(secondaryContainer)
    readonly property color tertiary: readable(tertiaryContainer)

    // Text & Outlines
    readonly property color textMain: highContrast
        ? (isDark ? "#ffffff" : "#000000")
        : tones.on_surface
    readonly property color textMuted: highContrast
        ? (isDark ? "#e4e4e8" : "#242428")
        : tones.on_surface_variant
    readonly property color outline: highContrast
        ? (isDark ? "#dcdce2" : "#24242c")
        : tones.outline
    readonly property color outlineVariant: highContrast
        ? (isDark ? "#8e8e98" : "#60606a")
        : tones.outline_variant

    // Semantic component tokens (derived so components never pick raw surface tokens)
    readonly property color menuSurface: highContrast ? surfaceContainerHigh
        : (isDark ? tones.surface_container_high : tones.surface_container_lowest)
    readonly property color hoverOverlay: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.08) : Qt.rgba(0.0, 0.0, 0.0, 0.08)
    readonly property color activeOverlay: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.10) : Qt.rgba(0.0, 0.0, 0.0, 0.10)
    readonly property color menuItemHover: isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.08) : Qt.rgba(0.0, 0.0, 0.0, 0.08)
    readonly property color scrim: Qt.rgba(0.0, 0.0, 0.0, 0.32)
    // Snackbars sit on the inverse of the surface.
    readonly property color inverseSurface: textMain
    readonly property color inverseSurfaceFg: tones.surface_container
    readonly property color shadow: isDark ? Qt.rgba(0.0, 0.0, 0.0, 0.45) : Qt.rgba(0.0, 0.0, 0.0, 0.14)
    readonly property color selectionBox: Qt.rgba(primary.r, primary.g, primary.b, isDark ? 0.24 : 0.16)
    readonly property color syntaxString: readable(isDark ? tertiaryContainer : primary)
    readonly property color syntaxNumber: isDark ? secondaryContainerFg : primary
    readonly property color syntaxKeyword: accentText
    readonly property color rawDanger: tones.error
    readonly property color danger: highContrast ? contrasted(rawDanger, background) : rawDanger
    readonly property color dangerContainer: contrastedFill(tones.error_container)
    readonly property color dangerContainerFg: highContrast ? textMain : tones.on_error_container
    readonly property color dangerFg: highContrast
        ? (contrast("#ffffff", danger) >= contrast("#000000", danger) ? "#ffffff" : "#000000")
        : tones.on_error
    readonly property color track: highContrast ? surfaceContainerHighest
        : (isDark ? tones.surface_container_highest : tones.surface_container_high)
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
    readonly property real radiusL: scaledRadius(16)
    readonly property real radiusM: cornerRadius
    readonly property real radiusS: scaledRadius(8)
    // M3 state layers: the content colour laid over the container.
    function hoverOn(base, content) { return Qt.tint(base, Qt.rgba(content.r, content.g, content.b, 0.08)); }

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

    // M3 Expressive motion as bezier curves. Spatial ones move things and may
    // overshoot; effects ones fade colour and opacity and never do.
    readonly property var curveSpatialFast: [0.42, 1.67, 0.21, 0.90, 1, 1]
    readonly property var curveSpatial: [0.38, 1.21, 0.22, 1.00, 1, 1]
    readonly property var curveSize: [0.05, 0.70, 0.10, 1.00, 1, 1]
    readonly property var curveEffects: [0.31, 0.94, 0.34, 1.00, 1, 1]
    readonly property int motionFast: animate ? 350 : 0
    readonly property int motionSpatial: animate ? 500 : 0
    readonly property int motionEffects: animate ? 200 : 0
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
        value = readSetting("paletteStyles");
        if (value.length > 0) {
            try { paletteStyles = JSON.parse(value); } catch (e) {}
        }
        value = readSetting("accentName");
        if (value.length > 0) accentName = value;
        value = readSetting("customAccentColor");
        if (/^#[0-9a-fA-F]{6}$/.test(value)) customAccentColor = value;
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

        value = readSetting("showStatusDots");
        if (value.length > 0) showStatusDots = (value === "true");
        value = readSetting("showThumbnails");
        if (value.length > 0) showThumbnails = (value === "true");
        value = readSetting("thumbnailShape");
        if (thumbnailShapes.indexOf(value) >= 0) thumbnailShape = value;
        value = readSetting("showExtensions");
        if (value.length > 0) showExtensions = (value === "true");
        value = readSetting("fileTypeIcons");
        if (value.length > 0) fileTypeIcons = value;
        value = readSetting("showAdvancedArchives");
        if (value.length > 0) showAdvancedArchives = (value === "true");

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
        value = readSetting("devOptionsUnlocked");
        if (value.length > 0) devOptionsUnlocked = (value === "true");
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
        value = readSetting("searchSubfolders");
        if (value.length > 0) searchSubfolders = (value === "true");
        value = readSetting("contextMenuMode");
        if (value.length > 0) contextMenuMode = value;
        value = readSetting("contextMenuOrderScoped");
        if (value.length > 0) contextMenuOrderScoped = (value === "true");
        value = readSetting("contextMenuOrder");
        if (value.length > 0) {
            try { contextMenuOrder = JSON.parse(value); } catch (e) { contextMenuOrder = []; }
        }
        value = readSetting("menuOpacity");
        if (value.trim().length > 0 && isFinite(Number(value)))
            menuOpacity = Number(value) < 0 ? -1 : Math.min(1.0, Number(value));
        value = readSetting("disabledMenuItems");
        if (value.length > 0) {
            try { disabledMenuItems = JSON.parse(value); } catch (e) { disabledMenuItems = {}; }
        }
        value = readSetting("hideTrashWhenEmpty");
        if (value.length > 0) hideTrashWhenEmpty = (value === "true");
        value = readSetting("gestureSwipe");
        if (value.length > 0) gestureSwipe = value;
        value = readSetting("gestureCircle");
        if (value.length > 0) gestureCircle = value;
        value = readSetting("gestureCircleBack");
        if (value.length > 0) gestureCircleBack = value;
        value = readSetting("gestureShake");
        if (value.length > 0) gestureShake = value;
        value = readSetting("gesturePinch");
        if (value.length > 0) gesturePinch = value;
        value = readSetting("toolbarOperations");
        if (value.length > 0) toolbarOperations = value;
        value = readSetting("showRefreshButton");
        if (value.length > 0) showRefreshButton = (value === "true");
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
        value = readSetting("showPathBar");
        if (value.length > 0) showPathBar = (value === "true");
        value = readSetting("showSearchBar");
        if (value.length > 0) showSearchBar = (value === "true");
        value = readSetting("notificationsButton");
        if (value.length > 0) notificationsButton = value;
        value = readSetting("topBarOrder");
        if (value.length > 0) {
            try { topBarOrder = JSON.parse(value); } catch (e) { topBarOrder = []; }
        }
        value = readSetting("openFolderMode");
        if (value.length > 0) openFolderMode = value;
        value = readSetting("startupMode");
        if (value.length > 0) startupMode = value;
        else if (readSetting("restoreSession") === "false") startupMode = "folder";
        value = readSetting("startupFolder");
        if (value.length > 0) startupFolder = value;
        value = readSetting("openFilesOutside");
        if (value.length > 0) openFilesOutside = value;
        value = readSetting("openFilesMode");
        if (value.length > 0) openFilesMode = value;
        value = readSetting("archiveOpenAction");
        if (value === "browse" || value === "extract" || value === "open") archiveOpenAction = value;
        value = readSetting("quickLookMode");
        if (value === "floating" || value === "fixed") quickLookMode = value;
        value = readSetting("keybindings");
        keybindings = ({});
        if (value.length > 0) {
            var stored = null;
            try { stored = JSON.parse(value); } catch (e) { stored = null; }
            if (stored && typeof stored === "object") {
                Object.keys(stored).forEach(function(id) {
                    var seq = normalizeSequence(stored[id]);
                    if (!defaultKeybindings[id] || seq.length === 0)
                        return;
                    if (conflictsFor(id, seq).length > 0)
                        return;
                    var next = Object.assign({}, keybindings || {});
                    next[id] = seq;
                    keybindings = next;
                });
            }
        }
        value = readSetting("clickToOpen");
        if (value.length > 0) clickToOpen = value;
        value = readSetting("iconColorMode");
        if (value === "folders" || value === "files" || value === "all" || value === "none")
            iconColorMode = value;
        value = readSetting("iconColor");
        if (value === "primary" || value === "secondary" || value === "tertiary"
            || value === "danger" || value === "textMain" || value === "textMuted"
            || /^#[0-9a-fA-F]{6,8}$/.test(value))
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
        value = readSetting("headerFontChoice");
        if (value.length > 0) headerFontChoice = value;
        value = readSetting("headerCustomFontFamily");
        if (value.length > 0) headerCustomFontFamily = value;
        value = readSetting("headerFontScale");
        if (value.length > 0) headerScaleSetting = parseFloat(value) || 1.0;
        value = readSetting("headerFontWeight");
        if (value.length > 0 && isFinite(parseInt(value)))
            headerFontWeight = Math.max(200, Math.min(900, parseInt(value)));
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

    readonly property var topBarDefaultOrder: ["nav", "refresh", "newTab", "newWindow", "pathBar", "search", "view", "notifications"]

    // The saved order, with anything it lacks put back after its usual neighbour.
    function topBarKeys() {
        var def = topBarDefaultOrder;
        var keys = (Array.isArray(topBarOrder) ? topBarOrder : []).filter(function(k, i, all) {
            return def.indexOf(k) >= 0 && all.indexOf(k) === i;
        });
        for (var i = 0; i < def.length; ++i)
            if (keys.indexOf(def[i]) < 0)
                keys.splice(i === 0 ? 0 : keys.indexOf(def[i - 1]) + 1, 0, def[i]);
        return keys;
    }

    // beforeKey "" moves to the end.
    function moveTopBar(key, beforeKey) {
        var keys = topBarKeys().filter(function(k) { return k !== key; });
        var at = beforeKey ? keys.indexOf(beforeKey) : -1;
        keys.splice(at < 0 ? keys.length : at, 0, key);
        topBarOrder = keys;
    }

    function movedById(list, id, beforeId) {
        var moving = list.filter(function(e) { return e && e.id === id; });
        var rest = list.filter(function(e) { return e && e.id !== id; });
        var at = rest.findIndex(function(e) { return e.id === beforeId; });
        rest.splice.apply(rest, [at < 0 ? rest.length : at, 0].concat(moving));
        return rest;
    }

    function moveCustomTab(tabId, beforeId) {
        sidebarCustomTabs = movedById(sidebarCustomTabs || [], tabId, beforeId);
    }

    function moveCustomTabItem(tabId, itemId, beforeId) {
        sidebarCustomTabs = (sidebarCustomTabs || []).map(function(t) {
            if (!t || t.id !== tabId) return t;
            var copy = Object.assign({}, t);
            copy.items = movedById(copy.items || [], itemId, beforeId);
            return copy;
        });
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

    Component.onCompleted: {
        loadSettings();
        holdPalette();
        checkPalette();
        pushShareColors();
    }

    onThemeModeChanged: writeSetting("themeMode", themeMode)
    onBackgroundOpacityChanged: writeSetting("backgroundOpacity", backgroundOpacity)
    onPanelOpacityChanged: writeSetting("panelOpacity", panelOpacity)
    onAccentNameChanged: {
        if (loaded && heldPalette !== accentName && paletteExists(heldPalette))
            writeSetting("previousAccentName", heldPalette);
        if (paletteExists(accentName))
            holdPalette();
        writeSetting("accentName", accentName);
        if (accentName === "wallpaper" && typeof core !== "undefined" && core)
            core.reload_wallpaper_colors();
    }
    onCustomAccentColorChanged: writeSetting("customAccentColor", customAccentColor)
    // Wallpaper tools (hyprpaper, awww, swaybg, ...) don't announce changes,
    // so re-check periodically while the wallpaper palette is in use. The
    // image colour is cached by path + mtime, so a quiet check is cheap.
    property Timer wallpaperPoll: Timer {
        interval: 10000
        repeat: true
        running: theme.shownPalette === "wallpaper"
        onTriggered: if (typeof core !== "undefined" && core) core.reload_wallpaper_colors()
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
    onShowStatusDotsChanged: writeSetting("showStatusDots", showStatusDots)
    onThumbnailShapeChanged: writeSetting("thumbnailShape", thumbnailShape)
    onShowExtensionsChanged: writeSetting("showExtensions", showExtensions)
    onFileTypeIconsChanged: writeSetting("fileTypeIcons", fileTypeIcons)
    onShowAdvancedArchivesChanged: writeSetting("showAdvancedArchives", showAdvancedArchives)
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
    onDevOptionsUnlockedChanged: writeSetting("devOptionsUnlocked", devOptionsUnlocked ? "true" : "false")
    onReduceMotionSettingChanged: writeSetting("reduceMotion", reduceMotionSetting)
    onZoomIndexChanged: writeSetting("zoomIndex", zoomIndex)
    onFontScaleSettingChanged: writeSetting("fontScale", fontScaleSetting)
    onClickToRenameChanged: writeSetting("clickToRename", clickToRename)
    onSearchContentsChanged: writeSetting("searchContents", searchContents)
    onSearchSubfoldersChanged: writeSetting("searchSubfolders", searchSubfolders)
    onContextMenuModeChanged: writeSetting("contextMenuMode", contextMenuMode)
    onDisabledMenuItemsChanged: writeSetting("disabledMenuItems", JSON.stringify(disabledMenuItems))
    onContextMenuOrderScopedChanged: writeSetting("contextMenuOrderScoped", contextMenuOrderScoped ? "true" : "false")
    onContextMenuOrderChanged: writeSetting("contextMenuOrder", JSON.stringify(contextMenuOrder))
    onMenuOpacityChanged: writeSetting("menuOpacity", menuOpacity)
    onHideTrashWhenEmptyChanged: writeSetting("hideTrashWhenEmpty", hideTrashWhenEmpty)
    onToolbarOperationsChanged: writeSetting("toolbarOperations", toolbarOperations)
    onGestureSwipeChanged: writeSetting("gestureSwipe", gestureSwipe)
    onGestureCircleChanged: writeSetting("gestureCircle", gestureCircle)
    onGestureCircleBackChanged: writeSetting("gestureCircleBack", gestureCircleBack)
    onGestureShakeChanged: writeSetting("gestureShake", gestureShake)
    onGesturePinchChanged: writeSetting("gesturePinch", gesturePinch)
    onShowNewTabButtonChanged: writeSetting("showNewTabButton", showNewTabButton ? "true" : "false")
    onShowNewWindowButtonChanged: writeSetting("showNewWindowButton", showNewWindowButton ? "true" : "false")
    onPathBarModeChanged: writeSetting("pathBarMode", pathBarMode)
    onShowRefreshButtonChanged: writeSetting("showRefreshButton", showRefreshButton ? "true" : "false")
    onShowPathBarChanged: writeSetting("showPathBar", showPathBar ? "true" : "false")
    onShowSearchBarChanged: writeSetting("showSearchBar", showSearchBar ? "true" : "false")
    onNotificationsButtonChanged: writeSetting("notificationsButton", notificationsButton)
    onTopBarOrderChanged: writeSetting("topBarOrder", JSON.stringify(topBarOrder))
    onOpenFolderModeChanged: writeSetting("openFolderMode", openFolderMode)
    onStartupModeChanged: writeSetting("startupMode", startupMode)
    onStartupFolderChanged: writeSetting("startupFolder", startupFolder)
    onOpenFilesOutsideChanged: writeSetting("openFilesOutside", openFilesOutside)
    onOpenFilesModeChanged: writeSetting("openFilesMode", openFilesMode)
    onArchiveOpenActionChanged: writeSetting("archiveOpenAction", archiveOpenAction)
    onQuickLookModeChanged: writeSetting("quickLookMode", quickLookMode)
    onKeybindingsChanged: writeSetting("keybindings", JSON.stringify(keybindings))
    onClickToOpenChanged: writeSetting("clickToOpen", clickToOpen)
    onIconColorModeChanged: writeSetting("iconColorMode", iconColorMode)
    onIconColorChanged: writeSetting("iconColor", iconColor)
    onShowOutlinesChanged: writeSetting("showOutlines", showOutlines ? "true" : "false")
    onOutlineIntensityChanged: writeSetting("outlineIntensity", String(outlineIntensity))
    onCornerRadiusChanged: writeSetting("cornerRadius", String(cornerRadius))
    onShowTooltipsChanged: writeSetting("showTooltips", showTooltips ? "true" : "false")
    onFontChoiceChanged: { writeSetting("fontChoice", fontChoice); syncAppFont(); }
    onCustomFontFamilyChanged: { writeSetting("customFontFamily", customFontFamily); syncAppFont(); }
    onMonoFontFamilyChanged: writeSetting("monoFontFamily", monoFontFamily)
    onDensityChanged: writeSetting("density", density)
    onFontWeightChanged: { writeSetting("fontWeight", fontWeight); syncAppFont(); }
    onHeaderFontChoiceChanged: writeSetting("headerFontChoice", headerFontChoice)
    onHeaderCustomFontFamilyChanged: writeSetting("headerCustomFontFamily", headerCustomFontFamily)
    onHeaderScaleSettingChanged: writeSetting("headerFontScale", headerScaleSetting)
    onHeaderFontWeightChanged: writeSetting("headerFontWeight", headerFontWeight)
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
