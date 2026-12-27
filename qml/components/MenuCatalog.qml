import QtQuick
import app.loaf

// Every entry of every right-click menu, in its default order, plus the one
// function that filters and orders a menu by the user's settings.
//
// Menus tag their rows with `itemKey` (a key from here) and, where a shortcut
// does exactly the same thing in that spot, with `shortcutId`. Rows without a
// key (apps, scripts, devices) follow their submenu.
QtObject {
    id: catalog

    // e(key, label, icon, block, extra): a line is drawn between two rows of a
    // menu when their blocks differ. extra: shortcutId, minimal (hidden by the
    // Minimal preset), legacy (older key whose saved choice still applies),
    // children.
    function e(key, label, icon, block, extra) {
        var entry = extra || {};
        entry.key = key;
        entry.label = label;
        entry.icon = icon;
        entry.block = block;
        return entry;
    }

    readonly property var sections: [
        { id: "item", label: qsTr("Files and folders"), entries: [
            e("open", qsTr("Open"), "arrow-square-out", "open", { minimal: true }),
            e("play", qsTr("Play"), "play", "open"),
            e("restore", qsTr("Restore (Trash)"), "arrow-counter-clockwise", "open"),
            e("new_tab", qsTr("Open in New Tab"), "tabs", "open"),
            e("open_containing", qsTr("Open Containing Folder"), "folder-open", "open"),
            e("quick_look", qsTr("Quick Look"), "eye", "open", { shortcutId: "quickLook" }),
            e("open_with", qsTr("Open With"), "app-window", "open", { children: [
                e("open_with.loaf", qsTr("Loaf"), "tabs", "apps"),
                e("open_with.other", qsTr("Other Apps…"), "list", "more"),
                e("open_with.default", qsTr("Use as Default"), "square", "more")
            ] }),
            e("run", qsTr("Run"), "play", "open"),
            e("terminal", qsTr("Open in Terminal"), "terminal", "open"),
            e("flash", qsTr("Flash to USB…"), "usb", "open", { minimal: true }),
            e("admin", qsTr("Open as Admin"), "shield-check", "open", { minimal: true }),
            e("cut", qsTr("Cut"), "scissors", "clipboard", { shortcutId: "cut" }),
            e("copy", qsTr("Copy"), "copy", "clipboard", { children: [
                e("copy.file", qsTr("Copy File"), "copy", "copy", { shortcutId: "copy" }),
                e("copy.name", qsTr("Copy Name"), "text-aa", "copy", { minimal: true }),
                e("copy.path", qsTr("Copy Path"), "copy-simple", "copy", { shortcutId: "copyPath" }),
                e("copy.web_link", qsTr("Copy Web Link"), "link", "web", { minimal: true })
            ] }),
            e("paste_into", qsTr("Paste Into Folder"), "clipboard", "clipboard", { legacy: "paste" }),
            e("rename", qsTr("Rename…"), "pencil-simple", "edit", { shortcutId: "rename" }),
            e("duplicate", qsTr("Duplicate"), "copy-simple", "edit", { minimal: true }),
            e("make_link", qsTr("Make Link"), "link", "edit", { minimal: true }),
            e("extract", qsTr("Extract"), "archive", "archive"),
            e("compress", qsTr("Compress"), "file-archive", "archive", { children: [
                e("compress.zip", qsTr(".zip Archive"), "file-zip", "zip"),
                e("compress.zip_encrypted", qsTr("Encrypted .zip…"), "lock", "zip"),
                e("compress.tar_gz", qsTr(".tar.gz Archive"), "archive", "other"),
                e("compress.7z", qsTr(".7z Archive"), "file-archive", "other"),
                e("compress.7z_encrypted", qsTr("Encrypted .7z…"), "lock", "other"),
                e("compress.tar_xz", ".tar.xz", "archive", "advanced", { minimal: true }),
                e("compress.tar_zst", ".tar.zst", "archive", "advanced", { minimal: true }),
                e("compress.tar_bz2", ".tar.bz2", "archive", "advanced", { minimal: true }),
                e("compress.cpio", ".cpio", "package", "advanced", { minimal: true })
            ] }),
            e("share", qsTr("Share…"), "share-network", "share", { children: [
                e("share.link", qsTr("Share via Link"), "link", "share"),
                e("share.localsend", qsTr("Send with LocalSend…"), "broadcast", "share"),
                e("share.syncthing", qsTr("Sync with Syncthing…"), "arrows-clockwise", "share")
            ] }),
            e("git_web", qsTr("Open on Git Host"), "arrow-square-out", "share", { minimal: true }),
            e("rclone", qsTr("rclone"), "cloud", "share", { minimal: true, children: [
                e("rclone.copy_link", qsTr("Copy Public Link"), "link", "link"),
                e("rclone.open_link", qsTr("Open Link in Browser"), "globe", "link"),
                e("rclone.remote_path", qsTr("Copy Remote Path"), "copy-simple", "link"),
                e("rclone.refresh_cache", qsTr("Refresh Folder Cache"), "arrow-clockwise", "remote"),
                e("rclone.size", qsTr("Remote Size"), "hard-drive", "remote"),
                e("rclone.about", qsTr("Remote Quota / Info"), "info", "remote"),
                e("rclone.copy_to", qsTr("Copy to Remote"), "upload-simple", "transfer"),
                e("rclone.move_to", qsTr("Move to Remote"), "arrow-right", "transfer")
            ] }),
            e("star", qsTr("Star / Unstar"), "star", "organise"),
            e("pin", qsTr("Add / Remove from Sidebar"), "push-pin", "organise"),
            e("scripts", qsTr("Scripts"), "scroll", "organise"),
            e("delete", qsTr("Move to Trash"), "trash", "delete", { shortcutId: "trash" }),
            e("permanent_delete", qsTr("Delete Permanently"), "x-circle", "delete", { shortcutId: "deletePermanent", minimal: true }),
            e("trash_delete", qsTr("Delete Permanently (Trash)"), "trash", "delete", { shortcutId: "trash" }),
            e("properties", qsTr("Properties"), "info", "properties", { shortcutId: "properties" })
        ] },
        { id: "folder", label: qsTr("Folder background"), entries: [
            e("new", qsTr("New…"), "plus-circle", "new", { children: [
                e("new.folder", qsTr("Folder"), "folder-plus", "new", { shortcutId: "newFolder" }),
                e("new.file", qsTr("Empty File"), "file-plus", "new"),
                e("new.symlink", qsTr("Symlink…"), "link", "new", { minimal: true }),
                e("new.clone", qsTr("Clone Repository…"), "git-branch", "new", { minimal: true }),
                e("new.template", qsTr("Templates"), "file-doc", "template")
            ] }),
            e("paste", qsTr("Paste"), "clipboard", "new", { shortcutId: "paste" }),
            e("refresh", qsTr("Refresh"), "arrow-clockwise", "view", { shortcutId: "refresh", minimal: true }),
            e("select_all", qsTr("Select All"), "selection-all", "view", { shortcutId: "selectAll" }),
            e("select_pattern", qsTr("Select by Pattern…"), "selection", "view", { shortcutId: "selectPattern", minimal: true }),
            e("terminal_here", qsTr("Open Terminal Here"), "terminal", "here", { legacy: "terminal", shortcutId: "openTerminal" }),
            e("folder_open_with", qsTr("Open Folder With"), "app-window", "here", { legacy: "open_with" }),
            e("folder_admin", qsTr("Open as Admin"), "shield-check", "here", { legacy: "admin", minimal: true }),
            e("folder_pin", qsTr("Add / Remove from Sidebar"), "push-pin", "organise", { legacy: "pin", shortcutId: "bookmark" }),
            e("folder_scripts", qsTr("Scripts"), "scroll", "organise", { legacy: "scripts" }),
            e("empty_trash", qsTr("Empty Trash"), "trash", "trash"),
            e("folder_properties", qsTr("Properties"), "info", "properties", { legacy: "properties", shortcutId: "properties" })
        ] },
        { id: "drive", label: qsTr("Drives and This PC"), entries: [
            e("drive_open", qsTr("Open"), "folder-open", "open"),
            e("drive_mount", qsTr("Mount / Browse / Connect"), "download", "connect"),
            e("drive_unmount", qsTr("Unmount / Disconnect"), "eject", "eject"),
            e("drive_eject", qsTr("Eject (Safely Remove)"), "eject", "eject"),
            e("drive_lock", qsTr("Lock Encrypted Drive"), "lock", "eject"),
            e("drive_disk_usage", qsTr("Analyze Disk Usage"), "chart-donut", "inspect"),
            e("drive_rename", qsTr("Rename"), "pencil-simple", "manage"),
            e("drive_format", qsTr("Format…"), "eraser", "manage", { minimal: true }),
            e("drive_btrfs", qsTr("Btrfs Subvolumes…"), "tree-structure", "btrfs", { minimal: true }),
            e("drive_sidebar", qsTr("Show / Hide in Sidebar"), "eye-slash", "sidebar"),
            e("remote_edit", qsTr("Edit Remote…"), "pencil-simple", "manage"),
            e("remote_remove", qsTr("Remove Remote"), "x", "manage"),
            e("pc_rename", qsTr("Rename This PC…"), "pencil-simple", "pc"),
            e("pc_icon", qsTr("Change This PC Icon…"), "image", "pc"),
            e("pc_reset", qsTr("Reset to Hostname"), "arrow-counter-clockwise", "reset", { minimal: true })
        ] },
        { id: "sidebar", label: qsTr("Sidebar"), entries: [
            e("sidebar_toggle", qsTr("Collapse / Expand Sidebar"), "sidebar-simple", "toggle", { shortcutId: "toggleSidebar" }),
            e("place_new_tab", qsTr("Open in New Tab"), "tabs", "open"),
            e("place_connect", qsTr("Connect"), "plug", "connect"),
            e("place_disconnect", qsTr("Disconnect"), "plugs", "connect"),
            e("place_shares", qsTr("Connect to Share"), "plug", "shares"),
            e("place_add_found", qsTr("Add Share…"), "plus", "shares"),
            e("place_scan_again", qsTr("Scan Again"), "arrows-clockwise", "shares"),
            e("place_empty_trash", qsTr("Empty Trash"), "trash", "manage"),
            e("place_rename", qsTr("Rename / Change Folder…"), "pencil-simple", "manage"),
            e("place_edit_drive", qsTr("Edit Drive…"), "pencil-simple", "manage"),
            e("place_remove_drive", qsTr("Remove Drive"), "x", "manage"),
            e("place_move_up", qsTr("Move Up"), "arrow-up", "move", { minimal: true }),
            e("place_move_down", qsTr("Move Down"), "arrow-down", "move", { minimal: true }),
            e("place_remove", qsTr("Hide / Remove from Sidebar"), "eye-slash", "remove"),
            e("place_hide_server", qsTr("Hide Server"), "eye-slash", "remove"),
            e("sidebar_customize", qsTr("Customize Sidebar…"), "sliders-horizontal", "add"),
            e("add_share", qsTr("Add Network Share…"), "network", "add"),
            e("add_cloud", qsTr("Add Cloud Account…"), "cloud", "add"),
            e("sidebar_scan", qsTr("Scan for Network Shares"), "arrows-clockwise", "add", { minimal: true }),
            e("sidebar_new_tab", qsTr("New Custom Tab…"), "plus", "tabs"),
            e("sidebar_expand", qsTr("Expand All Sections"), "arrows-out-line-vertical", "tabs", { minimal: true })
        ] },
        { id: "path", label: qsTr("Path bar"), entries: [
            e("path_new_tab", qsTr("Open in New Tab"), "tabs", "path"),
            e("path_new_window", qsTr("Open in New Window"), "app-window", "path"),
            e("path_paste", qsTr("Paste Into Folder"), "clipboard", "path"),
            e("path_copy", qsTr("Copy Path"), "copy-simple", "path"),
            e("path_pin", qsTr("Add to Sidebar"), "push-pin", "path"),
            e("path_properties", qsTr("Properties"), "info", "properties")
        ] },
        { id: "recent", label: qsTr("This PC and device page tiles"), entries: [
            e("recent_open", qsTr("Open"), "folder-open", "open"),
            e("recent_new_tab", qsTr("Open in New Tab"), "tabs", "open"),
            e("recent_quick_look", qsTr("Quick Look"), "eye", "open"),
            e("recent_folder", qsTr("Open Its Folder"), "folder", "folder")
        ] },
        { id: "drop", label: qsTr("Right-button drag and drop"), entries: [
            e("drop_copy", qsTr("Copy Here"), "copy", "drop"),
            e("drop_move", qsTr("Move Here"), "arrows-out-cardinal", "drop"),
            e("drop_link", qsTr("Link Here"), "link", "drop"),
            e("drop_trash", qsTr("Move to Trash"), "trash", "drop"),
            e("drop_cancel", qsTr("Cancel"), "x", "cancel")
        ] },
        { id: "columns", label: qsTr("List column header"), entries: [
            e("column_toggle", qsTr("Column checkboxes"), "check", "columns"),
            e("column_more", qsTr("More…"), "sliders-horizontal", "more"),
            e("column_reset", qsTr("Reset Default Columns"), "arrow-counter-clockwise", "more", { minimal: true })
        ] },
        { id: "video", label: qsTr("Video editor timeline"), entries: [
            e("video_play", qsTr("Play / Pause"), "play", "play"),
            e("video_split", qsTr("Split Here"), "scissors", "split"),
            e("video_split_playhead", qsTr("Split at Playhead"), "scissors", "split"),
            e("video_cut_left", qsTr("Delete Left of Playhead"), "arrow-line-left", "split"),
            e("video_cut_right", qsTr("Delete Right of Playhead"), "arrow-line-right", "split"),
            e("video_duplicate", qsTr("Duplicate"), "copy", "clip"),
            e("video_move_left", qsTr("Move Left"), "arrow-left", "clip", { minimal: true }),
            e("video_move_right", qsTr("Move Right"), "arrow-right", "clip", { minimal: true }),
            e("video_mute", qsTr("Mute / Unmute"), "speaker-x", "sound"),
            e("video_volume", qsTr("Volume"), "speaker-high", "sound"),
            e("video_speed", qsTr("Speed"), "gauge", "sound"),
            e("video_crop", qsTr("Crop…"), "crop", "sound"),
            e("video_reset_clip", qsTr("Reset Clip"), "arrow-u-up-left", "sound"),
            e("video_delete", qsTr("Delete Clip"), "trash", "delete"),
            e("video_undo", qsTr("Undo"), "arrow-counter-clockwise", "history"),
            e("video_redo", qsTr("Redo"), "arrow-clockwise", "history"),
            e("video_snapping", qsTr("Snapping"), "magnet", "view"),
            e("video_zoom_in", qsTr("Zoom In"), "magnifying-glass-plus", "view", { minimal: true }),
            e("video_zoom_out", qsTr("Zoom Out"), "magnifying-glass-minus", "view", { minimal: true }),
            e("video_zoom_fit", qsTr("Fit the Whole Video"), "arrows-out-line-horizontal", "view"),
            e("video_reset_all", qsTr("Reset All Edits…"), "arrow-u-up-left", "reset")
        ] }
    ]

    // key -> entry, and the keys in default order (submenu keys after their parent).
    readonly property var index: {
        var byKey = {};
        var keys = [];
        function add(entry) {
            byKey[entry.key] = entry;
            keys.push(entry.key);
            (entry.children || []).forEach(add);
        }
        sections.forEach(function(section) { section.entries.forEach(add); });
        return { byKey: byKey, keys: keys };
    }

    // A saved order, with every entry it does not mention placed after the
    // one that precedes it by default.
    function merged(saved) {
        var out = [];
        (Array.isArray(saved) ? saved : []).forEach(function(key) {
            if (index.byKey[key] && out.indexOf(key) === -1)
                out.push(key);
        });
        if (out.length === 0)
            return index.keys.slice();
        index.keys.forEach(function(key, i) {
            if (out.indexOf(key) !== -1)
                return;
            var at = 0;
            for (var j = i - 1; j >= 0; --j) {
                var found = out.indexOf(index.keys[j]);
                if (found !== -1) { at = found + 1; break; }
            }
            out.splice(at, 0, key);
        });
        return out;
    }

    // Only the order among siblings shows in a menu, so only that is compared.
    function isDefaultOrder(saved) {
        var list = merged(saved);
        function inOrder(entries) {
            var last = -1;
            return entries.every(function(entry) {
                var at = list.indexOf(entry.key);
                var after = at > last;
                last = at;
                return after && inOrder(entry.children || []);
            });
        }
        return sections.every(function(section) { return inOrder(section.entries); });
    }

    // The presets keep the default order; a saved one applies to Custom only.
    readonly property var order: theme.contextMenuMode === "custom"
        ? merged(theme.contextMenuOrder) : index.keys

    function rank(key) {
        var i = order.indexOf(key);
        return i === -1 ? order.length : i;
    }

    // A hand-made choice for an entry. `false` overrides an older key.
    function hiddenIn(map, key) {
        if (map[key] !== undefined)
            return !!map[key];
        var entry = index.byKey[key];
        return !!(entry && entry.legacy && map[entry.legacy]);
    }

    // Whether the Keyboard preset drops a row carrying this shortcut.
    function hasShortcut(shortcutId) {
        return !!shortcutId && String(theme.shortcutFor(shortcutId)).length > 0;
    }

    function presetHides(mode, key) {
        var entry = index.byKey[key];
        if (mode === "minimal")
            return !!(entry && entry.minimal);
        if (mode === "keyboard")
            return !!entry && hasShortcut(entry.shortcutId);
        return false;
    }

    // Whether the settings list shows an entry as hidden.
    function entryHidden(key) {
        return theme.contextMenuMode === "custom"
            ? hiddenIn(theme.disabledMenuItems || {}, key)
            : presetHides(theme.contextMenuMode, key);
    }

    function rowHidden(row) {
        if (!row.itemKey)
            return false;
        if (theme.contextMenuMode === "keyboard")
            return hasShortcut(row.shortcutId);
        return entryHidden(row.itemKey);
    }

    function shortcutText(shortcutId) {
        return String(theme.shortcutFor(shortcutId)).replace("Delete", "Del").replace("Return", "Enter");
    }

    // A menu as the user wants it. Rows with a key swap places among
    // themselves; rows without one stay where they are.
    function apply(rows) {
        if (!rows)
            return [];
        var kept = [];
        rows.forEach(function(row) {
            if (rowHidden(row))
                return;
            if (typeof row.submenu === "function") {
                var make = row.submenu;
                row.submenu = function() { return catalog.apply(make()); };
            } else if (row.submenu && row.submenu.length > 0) {
                row.submenu = apply(row.submenu);
                if (row.submenu.length === 0)
                    return;
            }
            if (row.shortcutId)
                row.shortcut = shortcutText(row.shortcutId);
            kept.push(row);
        });
        // Value lists (volumes, script trees) keep their own lines.
        if (!kept.some(function(row) { return !!row.itemKey; }))
            return kept;
        var sorted = kept.filter(function(row) { return !!row.itemKey; })
            .map(function(row, i) { return { row: row, at: i }; });
        sorted.sort(function(a, b) { return rank(a.row.itemKey) - rank(b.row.itemKey) || a.at - b.at; });
        var next = 0;
        var out = kept.map(function(row) { return row.itemKey ? sorted[next++].row : row; });
        var block = "";
        for (var i = 0; i < out.length; ++i) {
            var entry = out[i].itemKey ? index.byKey[out[i].itemKey] : null;
            var own = entry ? entry.block : (out[i].block || block);
            out[i].separatorBefore = i > 0 && own !== block;
            block = own;
        }
        return out;
    }

    // ---- editing, for the settings list ----

    // A preset's hidden entries, as a hand-made choice to edit.
    function presetMap(mode) {
        var map = {};
        index.keys.forEach(function(key) {
            if (presetHides(mode, key))
                map[key] = true;
            else if (index.byKey[key].legacy)
                map[key] = false;
        });
        return map;
    }

    function editableMap() {
        return theme.contextMenuMode === "custom"
            ? Object.assign({}, theme.disabledMenuItems || {})
            : presetMap(theme.contextMenuMode);
    }

    // Stores a choice under the preset it equals, or else as Custom.
    function settle(map, saved) {
        var plain = isDefaultOrder(saved);
        var preset = !plain ? undefined : ["full", "minimal", "keyboard"].find(function(mode) {
            return index.keys.every(function(key) { return hiddenIn(map, key) === presetHides(mode, key); });
        });
        theme.disabledMenuItems = preset ? {} : map;
        theme.contextMenuOrder = plain ? [] : saved;
        theme.contextMenuMode = preset || "custom";
    }

    // Moves a key in front of another among its siblings; "" is the end.
    function move(key, beforeKey, siblingKeys) {
        var next = order.filter(function(k) { return k !== key; });
        var at;
        if (beforeKey !== "") {
            at = next.indexOf(beforeKey);
        } else {
            at = 0;
            siblingKeys.forEach(function(k) {
                if (k !== key)
                    at = Math.max(at, next.indexOf(k) + 1);
            });
        }
        next.splice(at, 0, key);
        settle(editableMap(), next);
    }

    // Changing one entry by hand starts from what the current preset shows.
    function setShown(key, shown) {
        var map = editableMap();
        map[key] = !shown;
        settle(map, order.slice());
    }

    function resetOrder() {
        settle(editableMap(), []);
    }

    // Brings what was saved in line with the selector.
    function normalize() {
        if (!theme.loaded)
            return;
        // Orders saved before the presets kept the default one become Custom.
        if (!theme.contextMenuOrderScoped) {
            if (theme.contextMenuMode !== "custom" && !isDefaultOrder(theme.contextMenuOrder)) {
                theme.disabledMenuItems = presetMap(theme.contextMenuMode);
                theme.contextMenuMode = "custom";
            }
            theme.contextMenuOrderScoped = true;
        }
        if (theme.contextMenuMode === "custom")
            settle(theme.disabledMenuItems || {}, theme.contextMenuOrder);
    }

    readonly property bool settingsLoaded: theme.loaded
    onSettingsLoadedChanged: normalize()
    Component.onCompleted: normalize()
}
