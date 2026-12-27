# Loaf Roadmap & Suggestions

Feature suggestions collected from Reddit, DMs, Discussions, PRs, and Idea dumps. This file is written and updated by AI, not reviewed.

Legend: `[x]` done, `[~]` partial / missing a piece, `[ ]` not started

---

## Release Plan

### 0.5.1 — Properties dialog rebuild
- [x] **Redesigned Properties dialog** for files and folders.
- [x] **More info**: size on disk, item/folder counts, owner and group, permissions editor, created/modified/accessed times, MIME type, symlink target, checksums, EXIF and media metadata (duration, resolution, codec, bitrate).
- [x] **Icon editing**: pick a custom icon or image for a file or folder, stored as the GIO `metadata::custom-icon` attribute so Nautilus and Dolphin show it too; reset to default.

### 0.5.2 — Hotfix: Ubuntu .deb dependency fix
- [x] Fixed `qml6-module-qtquick-templates2` → `qml6-module-qtquick-templates` dependency for Ubuntu/Debian compatibility.

### 0.5.3 — Quick View formats
Each format is its own viewer component so 0.6 can reuse it.
- [x] **PDF**: page rendering with scrolling and page count.
- [x] **Video and GIF**: playable, with seek bar and mute.
- [x] **Audio**: playable, with cover art and tags. (Waveform not done.)
- [x] **Folders**: list of the files inside with counts and total size.
- [~] **Archives** (zip, tar, 7z, rar, ...): browse the contents without extracting. (Basic contents preview in Quick Look; richer browser polish still possible.)
- [ ] **`.excalidraw`**: render the drawing.
- [ ] **`.git` folders / repos**: branch, remotes, status, and a commit history graph.
- [~] **EPUB**: render ebook pages. (Reads in a Loaf tab; Quick Look still shows it as a document only.)
- [ ] More formats as they come up (fonts, 3D models, ebooks, ...).

### 0.6 — Open files inside Loaf
- [x] Loaf opens files itself by default, in a tab: Open, double-click and Enter all use it. "Open With" lists Loaf and "Loaf in a New Window" first, and "Set Default Application" can hand a file type back to another app. Archives keep browsing as folders.
- [x] Desktop entry ("Loaf Editor", `loaf --edit FILE`) so other apps can open files in Loaf.
- [x] Text-based files are editable (plain text, code with syntax highlighting, Markdown with a themed preview), with save, undo, find and unsaved-change prompts.
- [x] PDF: one or two pages side by side, pen, highlighter, text, shapes, eraser, and rotating or deleting pages. Text lines and pictures already on a page can be moved, retyped or deleted. Markup is saved as standard PDF annotations and can be edited again later.
- [x] Images: crop, rotate, flip and the same markup tools, saved in place or as a copy.
- [x] Light video editing: a gapless timeline with split, trim, cut to the playhead, snapping, drag to reorder, duplicate, per-clip volume, undo/redo, and export to a new file through ffmpeg (shown in the operations panel). The original is never changed.
- [x] Audio: player in the style of Quick Look (turning cover, wavy seek bar, volume).
- [x] Viewers for fonts (sample sizes, install) and EPUB books (chapters, text size).
- [x] Zoom in file tabs and Quick Look for images, PDFs and text (Ctrl+scroll, pinch, buttons).
- [x] Office files in tabs and Quick Look: Word, Excel, PowerPoint, OpenDocument and RTF, read by Loaf itself. View only. The old binary doc, xls and ppt need LibreOffice.
- [ ] Charts and SmartArt in office files (shown as a placeholder).
- [ ] Edit office files.
- [ ] Edit text inside PDF form objects (some exporters wrap whole pages in one).
- [ ] Fill in PDF forms.

---

## Navigation & Views
- [ ] **Miller Columns (Cascading View)**: Hierarchical column-by-column browsing mode (like macOS Finder / Yazi) for rapid drill-down directory traversal.
- [~] **Per-Folder View Preferences**: (togglable in settings) Remember layout preferences per directory with auto-detection (e.g. automatic large thumbnail grid for `Pictures` and `Videos`, compact list/table view for code and documents). (Per-folder and universal view scopes that cascade down the folder tree are done; auto-detection by folder type is not.)
- [ ] **Pictures Gallery View**: Dedicated gallery view for `Pictures/` and any subdirectories, displaying all images in a large gallery layout with a bottom pane/window for any non-picture files.
- [ ] **Bookshelf View (`~/Games` default)**: Horizontally scrollable bookshelf layout for games/roms where directories render as physical disc covers with titles and metadata printed sideways on their spines.
- [ ] **Minecraft Folder Specific View**: Special launcher-like categorized workspace layout inside any Minecraft directory to neatly organize screenshots, worlds, and mods.
- [ ] **Physics-Enabled Toy View (Trash / Fun)**: Physics-enabled sandbox view where files fall, can be dragged, thrown, and bounced around (especially fun inside the Trash directory).
- [ ] **"This PC" 3D Room Desk View**: Immersive room layout view where folders and system locations sit on physical desk items (e.g., Trashcan on the floor, Pictures on the wall, Projects in a drawer, Music on a vinyl player).
- [x] **Split View**: Side-by-side split view mode to view and manage multiple directories simultaneously.
  - [ ] **Split View Close Preference**: When closing split view, retain the active/focused half and collapse the inactive pane.
  - [ ] **Split View Focus-Follows-Mouse**: Optional tiling WM / Hyprland-style focus switching where hovering over a split pane automatically activates it without requiring a click.
  - [ ] **Split-View Safe Page Routing**: Automatically open singleton full-page views (like Settings and "This PC") in a dedicated new tab when split view is active to avoid breaking the split pane layout.
- [~] **Quick Look / File Preview & Right Sidebar**: Instant preview panel / overlay (Spacebar trigger) and dedicated collapsible right sidebar with file info and preview.
  - [x] **Multi-Format QuickLook Expansion**: Interactive video playback (MP4/GIF), PDF page rendering, audio playback with metadata, folder grid, and layered image previews in Spacebar Quick Look. (Landed on main; release packaging pending.)
  - [ ] **EPUB Quick Look**: Render ebook pages in Quick Look. (Detected, not rendered yet.)
  - [ ] **Quick Look "Open" action**: Fix/confirm Enter-to-open from Quick Look for supported formats (reported for PDF).
  - [x] **Rich Code Syntax Highlighting**: Expand file preview parser with syntax-highlighted and formatted rendering for common languages and config files.
  - [x] **Markdown Live Preview**: Render formatted Markdown `.md` text with headers, tables, links, and code blocks directly in QuickLook.
- [~] **Tabs & Experimental Vertical Tabs**: Tabbed browsing interface with support for an experimental vertical tabs layout mode. (Tabs done; vertical tabs not yet.)
- [ ] **Alternative View Experiments**:
  - [ ] 2D infinite canvas / plane view (spatial Apple-Watch-style bubble view sorted outwards from the center by date/criteria).
  - [ ] Horizontal scrolling flow (Niri-inspired horizontal scroll grid instead of vertical grid).
- [ ] **Command Palette**: One shortcut (e.g. `Ctrl+Shift+P`) opens a fuzzy search box over every app action, setting, and Nautilus script. (From Sigma File Manager.)
- [ ] **Typo-Tolerant Global Search**: Indexed search across whole drives in a couple of seconds, forgiving typos, wrong case, word order, and missing words. Needs a background file index on the Rust side. (From Sigma File Manager.)
- [ ] **Advanced Item Filter**: Narrow the current folder with glob patterns (`*.mkv`) plus property filters for size, modified date, and MIME type. (From Sigma File Manager.)
- [ ] **Vim Navigation Keybindings**: Full keyboard-driven navigation (`h`, `j`, `k`, `l`, visual select, quick filter jump) for power users who want a GUI with terminal-speed navigation.
- [x] **Direct Path Entry**: Clickable path bar toggle to edit raw Unix paths directly with tab completion.
- [ ] **Copy Path from Breadcrumb Bar**: Click the breadcrumb/path bar area to copy the current full path (while keeping segment click navigation). (#11)
- [~] **State & Session Persistence**: Retain last visited directory, open tabs, and window geometry across application restarts.
  - [ ] **Configurable Startup Target**: User setting to choose startup behavior (resume previous session, resume previous session + open a specific tab, or start fresh from a designated folder).
- [ ] **Global File Hide Filter (Global Ignore Pattern)**: Configurable global exclusion list (e.g. `.idea`, `.git`, `.DS_Store`, build outputs) to hide designated files and directories across every visited folder.
- [ ] **IDE-Like File Tree View**: Integrated inline file tree directory view directly inside the main workspace.
- [ ] **Grouping in Directory View**: Group items by criteria such as modification date, size, or type.
- [~] **Starred / Pinned Files**: Star any file to pin it to a dedicated Starred section at the top of the directory view. (Star + Starred sidebar view done; pinning to the top of a folder not yet.)
- [x] **View Size Control**: Adjustable view size/zoom via view menu or `Ctrl + Scroll` wheel.

---

## Animation & Performance
- [ ] **Complete Animation Overhaul**: Remake all UI transitions, spring physics, hover micro-interactions, modal reveals, and layout state shifts for maximum consistency, 60+ FPS performance, and visual polish.
- [x] **Large-Directory Scroll Performance**: Fix slow mouse-wheel scrolling and missing scroll acceleration in big folders (e.g. 500+ items, high-step wheels like MX Master). (#169, #39; wheel acceleration shipped in v0.5.3)

---

## Localization & Internationalization
- [x] **Multi-Language Support (i18n)**: Full localization pipeline supporting multiple UI languages, locale-aware date/number formatting, and right-to-left layout support. (PR #103, merged: Qt Linguist `.ts`/`.qm` pipeline, dynamic runtime language switching, and `languages.json` picker).
- [ ] **Crowdsourced Translation Platform**: Connect repository to an open-source translation platform (Weblate or Crowdin) so community members can translate strings across the app from their browser, with automated PR/commit synchronization of `translations/loaf_*.ts` catalogues.

---

## Drives & System Storage Overview
- [x] **"This PC" / Drives Hub**: Centralized system storage dashboard (inspired by `nautilus-my-computer`):
  - Categorized display for internal partitions, external USB drives, and active network mounts.
  - Visual disk usage gauge bars showing used and available capacity at a glance.
  - Quick action buttons to mount, unmount, rename, and safely eject removable storage.
  - [x] **Custom "This PC" Name**: Allow customizing the label of the "This PC" tab/page alongside the default hostname-based title.

---

## File Operations & Reliability
- [x] **Guaranteed Sync / Safe Buffer Flush**: Enforce filesystem buffer flush (`sync`) before marking file copy/move operations as completed on removable drives, preventing data loss on early disconnect.
- [x] **High-Performance Safe Copy/Move Pipeline**: Explore integration with tools like [`cppp`](https://github.com/kernelginar/cppp) or native Rust `copy_file_range` / `io_uring` with guaranteed buffer sync.
- [ ] **Server-Side / CoW Copy for Remote Shares**: Use server-side copy and reflink/CoW where available (e.g. `FICLONE`/`BTRFS_IOC_CLONE`, CIFS `CIFS_IOC_COPYCHUNK_FILE`/`FSCTL_DUPLICATE_EXTENTS_TO_FILE`, opportunistic `copy_file_range`) to avoid client round-trips on NAS/NFS/SMB copies. (#137)
- [x] **Inline File Renaming**: Direct in-place text label editing on `F2` without spawning intrusive modal dialog windows.
- [x] **Smart Conflict Resolution Dialog**: Intelligent conflict prompt when pasting or moving existing files (side-by-side date and size comparisons, overwrite, auto-rename, skip, replace all).
- [x] **Bulk Renamer**: Pattern-based and sequential multi-file renaming utility.
- [x] **Symlink Creation**: Context menu action and drag-and-drop modifier to create relative or absolute symbolic links.
- [x] **Archive Management**: Native archive creation and extraction (zip, tar.gz, 7z + advanced formats) with password encryption and progress feedback.
- [~] **Universal Virtual Disk Archive Reader**: Support browsing and extracting raw disk images and virtual machine container formats (`.iso`, `.img`, `.vmdk`, `.vdi`) including GPT/MBR partitions. (`.iso` browsing/extraction via 7-Zip done.)
- [ ] **Downloads Smart Organizer**: Context menu "Organize" action for the Downloads folder using an intelligent rule-based / AI assistant structure to categorize files, purge useless installers, and remove duplicates.
- [x] **File Picker portal**: Standalone file picker integration mode (`loaf --portal`) allowing Loaf to serve as the system file open/save dialog.
- [ ] **File Converter**: On-the-fly file conversion utility supporting bulk image conversions (e.g. PNG to JPG) directly in the right-click context menu.
- [ ] **Video Compressor**: Video compression utility in media context menus with target size selection and presets (e.g. Discord, WhatsApp).
- [ ] **PDF Tools Submenu**: Right-click context menu actions for PDF files to extract images, merge multiple PDFs, and more.
- [~] **Trash View Operations & Drag/Drop**:
  - [ ] **Bidirectional Trash Drag & Drop**: Enable dragging files out of the trash view to restore/move them, and allow dragging files directly into the trash view area itself (not just onto the sidebar/tab).
  - [ ] **Animated Trashcan**: Polished animations for trashing items, restoring files from trash, and emptying/cleaning the trash can.
- [x] **M3E Operation Progress Indicator**: Bottom-right floating Material 3 Expressive loading pill with active operation count, expandable history drawer, and cancellation controls.

---

## Theming & Personalization
- [x] **Custom Icon Themes**: Selector in Settings for Phosphor, Adwaita, System desktop theme, or installed custom icon themes (Papirus, WhiteSur, Breeze).
- [~] **Popular Theme Presets**: Catppuccin, Rosé Pine, Tokyo Night, Gruvbox, Nord (Everforest & Breeze requested).
- [~] **Dynamic Wallpaper Theming (Matugen / Pywal)**:
  - [x] Automatic color extraction and dynamic M3 palette generation based on current desktop wallpaper.
  - [ ] **Respect Theme Mode in Wallpaper Palette**: Fix wallpaper color extraction overwriting explicit dark/light theme choices. Maintain independent light and dark variants of wallpaper tokens so choosing Dark mode stays dark, Light mode stays light, and Auto mode adheres to system color-scheme preference regardless of wallpaper luminance.
  - [ ] **Distinct Light/Dark Token Sets**: Make light mode use clearly distinct tokens (not near-dark values) so custom palettes/renderers can target light and dark separately. (#53)
- [~] **Custom Color Palette / User Config**: Preset accent palettes exist, but user-defined custom color tokens / config file planned.
  - [ ] **Palette Creator, Manager & Sharing**: In-app UI to build custom M3-compliant color palettes, save them locally, and export/import/share palette presets (JSON or sharing link).
  - [ ] **Custom Theme Files & Sharing**: Load and save custom `.theme` / `.json` palettes from `~/.config/loaf/themes/` to easily rice and share.
- [x] **Custom Font Selection**: Setting in Interface -> Appearance to choose custom or system fonts (e.g. OpenDyslexic, Inter, system UI font) rather than hardcoded fonts.
- [ ] **Compositor Window Blur**: Wayland compositor background blur protocol support (`ext-background-effect-v1` / `org_kde_kwin_blur`) for translucent window backing.
- [~] **Customizable Toolbar & Layout**: Configurable toolbar actions and adjustable layout density. (Layout density done; toolbar actions not yet.)
- [x] **Header Hierarchy & Layout Polish**: Branding badge vs breadcrumb path toggle and polish.
- [~] **Mini / Compact Mode**: Ultra-compact layout mode showing only essential information for minimalist workflows. (`--mini` starts with a collapsed sidebar and smaller icons.)
- [x] **Background Opacity Control**: Adjustable background opacity with opaque text and icons; desktop compositor supplies blur. See [usage and checks](docs/background-opacity.md).
- [ ] **Custom Background Image / Color**: Optional custom window background image or solid color (separate from wallpaper-derived palette). (#39)
- [ ] **Customizable Directory Icons**: Override theme and app defaults for any directory's icon and color. Dedicated settings manager tab for viewing and bulk-customizing all custom folder icons.

---

## Sidebar & Context Menu Customization
- [x] **Sidebar Customization**: Reorder, add, or remove items (including "Any file" and default places) and manage storage/remote devices.
- [ ] **Editable XDG Place Paths**: Let users edit default sidebar place paths (Documents/Pictures/etc.) for localized/non-English folder names. (#17)
- [x] **Context Menu Editor**: Customizer to enable, disable, or reorder any button in context menus for complete decluttering.

---

## Network, Cloud & Remote Storage
- [x] **Named SMB Profile Manager**: Friendly aliases for SMB connections.
- [x] **Automatic SMB Discovery**: Detect SMB/CIFS servers and shares on the local network without manual host entry, using mDNS/Avahi, WS-Discovery, and NetBIOS name resolution, and surface discovered hosts in the sidebar and "This PC" network section.
  - [x] **Discovery Toggle & Refresh**: Setting to enable/disable LAN scanning, plus manual refresh and an ignore list for unwanted hosts.
  - [x] **One-Click Add from Discovery**: Turn a discovered server/share into a saved SMB profile with prompted credentials, then mount it directly.
- [~] **Remote Protocols & Cloud Services**: WebDAV cloud storage mounted natively; rclone remotes shown as drives with copy/move-to-remote actions; signing in to Google Drive, OneDrive and more from Loaf; SFTP (with SSH keys) and FTP as network drives; NFS planned.
- [~] **Phones & Nearby Devices (0.6)**: Built in this order: NectarLink (browse the app's phone mount) → KDE Connect at the same level as NectarLink → Syncthing → LocalSend → RQuickShare → git → GitHub → cloud accounts → SFTP and similar.
  - [x] USB phones over ADB, one entry per phone.
  - [~] NectarLink: sidebar, send, storage browsing and drag to send built; needs a live test.
  - [x] KDE Connect parity with NectarLink.
  - [x] Syncthing: Sync page in Settings, a Syncthing dialog, and sync status in synced folders.
  - [x] LocalSend: on-demand sending from the Share menu, with PIN, a device number for ones that don't show up, and progress in the operations panel. Receiving stays LocalSend's job.
  - [-] RQuickShare: skipped. The app accepts no files from other apps, and LocalSend already covers sending to phones.
  - [x] git: Publish Branch for branches that were never pushed.
  - [x] GitHub: open and copy web links, clone repositories.
  - [x] Cloud accounts: Settings → Network lists rclone and GNOME accounts together to open, connect or remove; an Add Account dialog adds them. Google Drive, Google Photos, OneDrive, Dropbox, Box, pCloud and Yandex sign in through the browser, through rclone's setup in a terminal, or with your own client ID or a token; Nextcloud takes a few fields. GNOME accounts are added through GNOME Settings from the same dialog.
  - [x] SFTP: sign in with SSH keys (the agent, ~/.ssh/config, or a chosen key Loaf adds to the agent, asking for its passphrase), and pick hosts from ~/.ssh/config when adding a drive. NFS not planned for now.
- [x] **Keyring Integration**: Secure password storage in system keyring for SMB and encrypted volumes.

- [x] **QR Code for P2P Share Links**: Show a scannable QR next to the generated local share link so phones can open it without typing. (From Sigma File Manager.)
- [x] **Stream Shared Media in the Browser**: Shared video and audio play directly on the receiving device's browser page (range requests, seekable) instead of having to download first. (From Sigma File Manager.)
---

## CLI & Runtime Options
- [x] **Robust CLI Argument Parser**: Command-line interface flags for startup behavior and diagnostics:
  - `-v` / `--verbose`: Detailed stdout/stderr logging (file scanning, IPC, thumbnail generation).
  - `-p` / `--path <dir>`: Launch directly into a specific directory.
  - `-m` / `--mini`: Start in ultra-compact Mini mode.
  - `--version`: Display version information and exit.
  - `-h` / `--help`: Print CLI usage instructions and flags.

- [ ] **In-App Updates (AppImage / Windows)**: Notify about new releases and download + install them from the notification. Skip for distro, Nix, and Flatpak installs where the package manager owns updates. (From Sigma File Manager.)
---

## Integrations & Context Actions
- [x] **Default Applications Settings**: One row per file type in Behavior → Default Applications, each with its own app picker and a System default option. Common types (folders, text, PDF, images, video, audio, HTML, archives) are always listed; less common types appear once opened in Loaf. Archive rows show only when "Opening archives" is set to Default App.
- [x] **Custom Terminal Emulator Selection**: User setting in Behavior → Default Applications to configure the preferred installed terminal emulator for "Open in Terminal".
- [ ] **Integrated Terminal**: Embedded terminal panel that opens directly inside Loaf, styled to match the active theme.
- [ ] **Direct File Viewer & Editor**: In-app viewing and lightweight editing support for documents and markup (e.g. `.md`).
- [~] **Syncthing Integration**: Native integration with Syncthing to show folder sync status, manage shared folders, and control sync settings directly inside Loaf.
- [~] **Device Sharing (LocalSend, KDE Connect & Bluetooth)**: Send selected files directly to local devices via LocalSend, KDE Connect, or Bluetooth file transfer. (KDE Connect done: paired devices show as drives and files can be shared to them; LocalSend and Bluetooth not yet.)
- [x] **Share via Link (Local Host / Cloudflare Tunnel)**: Instant peer-to-peer link sharing served directly from the user's machine via an on-demand Cloudflare Tunnel without third-party cloud storage limits. Includes configurable compression (.zip, .7z, .tar.gz), optional password encryption, link expiration, bandwidth throttling, and an active shares manager.
- [ ] **Share via Link (Dedicated Server / Cloud Backend)**: Upload-and-host file sharing to a dedicated backend server (e.g. self-hosted on home server or VPS) with automatic 24-hour expiration sweeps, chunked streaming for 10–50GB+ large files, and direct download links.
- [ ] **Custom & Pickable Share URLs**: Ability to select from multiple public URL formats and custom domains when sharing (e.g. default trycloudflare tunnel URL, `loaf.muvex.dev/send/<filename>`, `muvex.dev/loafshare/<filename>`, and custom branded variants).
- [ ] **HTML Live Server**: Context menu action on `.html` files or web folders to spin up an instant localhost server and open in browser.
- [ ] **Git Integration**: In git repositories, display repository info/commits, and provide a Git submenu in folder context menus (Sync, Pull, Push, Open on GitHub/GitLab).
- [x] **Nautilus Scripts Support**: Full compatibility with standard Nautilus scripts system.
- [x] **Open as Administrator**: Root / pkexec operations support.
- [ ] **Side Terminal Panel**: Embedded terminal panel next to previews.
- [x] **Browse Inside Archives**: Direct archive tree navigation without extraction.
- [x] **MTP / Android Device Support**: Native phone-over-USB storage access via KIO/KMTPd.
- [x] **Video Thumbnails**: Extract and display video frame thumbnails in grid and list views.
- [ ] **Advanced Selection Behaviors**:
  - [x] Grid-accurate shift selection (selecting a file then `Shift + Down` selects only the item directly underneath, bypassing left-to-right row wrapping).
  - [ ] Seamless connected selection supporting vertical and list view layouts.

---

## Web & Landing Page
- [x] **Landing Page (`loaf.muvex.dev`)**: Build and publish a clean landing page website for `loaf` at `loaf.muvex.dev`. (Live from the `website` branch: home, install, and gallery pages.)
  - [x] **New App Icon on the Site**: Swap the favicon and logo badge for the new duotone bread icon.
