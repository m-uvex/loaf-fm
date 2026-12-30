# Loaf Roadmap & Suggestions

Feature suggestions collected from Reddit, DMs, Discussions, PRs, and Idea dumps. This file is written and updated by AI, not reviewed.

Legend: `[x]` done, `[~]` partial / missing a piece, `[ ]` not started, `[-]` skipped

---

## Release Plan

### 0.5.1: Properties dialog rebuild
- [x] **Redesigned Properties dialog** for files and folders.
- [x] **More info**: size on disk, item and folder counts, owner and group, editable permissions, created/modified/accessed dates, file type, link target, checksums, photo details and media info (length, resolution, format, bitrate).
- [x] **Icon editing**: pick a custom icon or image for a file or folder, shown by other file managers too. Reset to default.

---

### 0.5.2: Hotfix for Ubuntu and Debian packages
- [x] Fixed the missing package piece so the Ubuntu and Debian packages install cleanly.

### 0.5.3: Quick View formats
Each format has its own viewer, so files open in tabs and windows too.
- [x] **PDF**: page rendering with scrolling and page count.
- [x] **Video and GIF**: playable, with a seek bar and mute.
- [x] **Audio**: playable, with cover art and tags. (Waveform not done.)
- [x] **Folders**: list of the files inside, with counts and total size.
- [~] **Archives** (zip, tar, 7z, rar and more): browse the contents without extracting. (Basic preview in Quick Look; richer browsing polish still possible.)
- [ ] **`.excalidraw`**: render the drawing.
- [ ] **`.git` folders and repositories**: show branch, remotes, status and a commit history graph.
- [x] **EPUB**: ebook pages render in Quick Look and the reader.
- [ ] More formats as they come up (fonts, 3D models, office documents and more).

### 0.6: Open files inside Loaf
- [x] **Open in Loaf by default**: Open, double-click and Enter open files in a Loaf tab. "Open With" lists Loaf and "Loaf in a New Window" first, and "Set Default Application" can hand a file type back to another app. Archives keep opening as folders.
- [x] **Open from other apps**: a "Loaf Editor" entry lets other programs open files in Loaf.
- [x] **Text and code**: editable with syntax highlighting, Markdown with a themed preview, save, undo, find and unsaved-change prompts.
- [x] **PDF**: one or two pages side by side, pen, highlighter, text, shapes, eraser, and rotate or delete pages. Text lines and pictures already on a page can be moved, retyped or deleted. Markup is saved in the file as standard annotations and can be edited again later.
- [x] **Images**: crop, rotate, flip and the same markup tools, saved in place or as a copy.
- [x] **Light video editing**: a gapless timeline with split, trim, cut at the playhead, snapping, drag to reorder, duplicate, per-clip volume, undo and redo, and export to a new file (shown in the operations panel). The original is never changed.
- [x] **Audio**: a player in the style of Quick Look, with a turning cover, wavy seek bar and volume.
- [x] **Fonts and EPUB**: font samples, sizes and install; EPUB chapters and text size.
- [x] **Zoom**: zoom images, PDFs and text in file tabs and Quick Look with Ctrl+scroll, pinch and buttons.
- [x] **Office files**: Word, Excel, PowerPoint, OpenDocument and RTF files view in tabs and Quick Look, read by Loaf itself. View only; old binary doc, xls and ppt files need LibreOffice.
- [ ] Charts and SmartArt in office files (shown as a placeholder).
- [ ] Edit office files.
- [ ] Edit text inside PDF form fields (some exporters wrap whole pages in one).
- [ ] Fill in PDF forms.

### 0.6.1: Palette files and a community palette store (next after 0.6)
- [~] **Every color comes from the palette**: interface colors, including warning reds, come from the active palette. High contrast mode and the shading over pictures and video keep their own fixed colors.
- [x] **Palettes as `.loaf` files**: built-in palettes ship as readable files. A file holds a name, an optional author and description, and light and dark colors. Missing colors can be inherited from another palette, and a palette may cover only dark or only light. A file carries colors only, never code, so sharing one is safe. Editing a file updates Loaf live.
- [x] **Create palettes in Loaf**: simple mode takes two or three colors and a style and fills in the rest with readable contrast. Advanced mode sets every color for light and dark by hand. Both show a live preview, and palettes can be saved, duplicated, edited, imported and exported as a file.
- [x] **Built-in palettes stay yours to tweak**: saving your own copy under a built-in palette's name overrides it. Reset to default removes your copy.
- [x] **Broken palettes never break the theme**: a bad file is skipped and explained with the line at fault. If the active palette is deleted or breaks, Loaf switches to the last palette that worked, then the wallpaper palette.
- [ ] **Community palette store**: browse, search and filter shared palettes with live previews, install in one click, get updates, remove, and keep hand-edited copies as your own. Opening the store loads only the catalogue, and a palette is downloaded only when picked. New submissions are checked automatically for file type, name, format and readability.

## Navigation & Views
- [ ] **Column View**: browse folders in side-by-side columns like Finder's column view, one level per column for fast drilling.
- [~] **Per-Folder View Preferences**: each folder remembers its layout, icon size, sort order and grouping, and can pass its setting down to subfolders. Choosing a layout automatically by folder type (large pictures in Pictures and Videos, compact list in documents) is not done.
- [ ] **Pictures Gallery View**: a large gallery for Pictures and its subfolders, with a bottom strip for other files in the folder.
- [x] **Bookshelf for Games**: game folders show as a bookshelf of disc covers with titles on the spines, and a carousel to launch them.
- [ ] **Minecraft Folder View**: a launcher-like layout inside Minecraft folders that groups screenshots, worlds and mods.
- [ ] **Physics Toy View (Trash and fun)**: files fall, drag, throw and bounce around, especially fun inside Trash.
- [ ] **"This PC" Desk View**: folders and places sit as objects in a room: Trash as a bin, Pictures on the wall, Projects in a drawer, Music on a record player.
- [x] **Split View**: two folders side by side.
  - [x] **Keep the active pane**: closing split view keeps the focused half and collapses the other.
  - [x] **Pane tools**: a handle between the panes links them, moves selected files across and compares their files.
  - [ ] **Hover to focus**: option to switch panes by moving the pointer over them, without a click.
  - [ ] **Full-page screens in split view**: Settings and This PC open in their own tab instead of replacing one side.
- [~] **Quick Look**: instant preview with Space, plus a collapsible preview sidebar on the right. (Quick Look done; the sidebar is not.)
  - [x] **Many formats**: video, GIF, audio, PDF, folders, layered images (Krita, GIMP, Photoshop, Clip Studio and more), archives and more.
  - [x] **EPUB**: ebook pages render in Quick Look and the reader.
  - [x] **Open from Quick Look**: Enter opens the file in Loaf.
  - [x] **Code highlighting**: syntax-highlighted preview for common languages and config files.
  - [x] **Markdown preview**: headers, tables, links and code blocks render as formatted text.
  - [ ] **Preview sidebar**: collapsible right side with file info and preview.
- [~] **Tabs and Vertical Tabs**: tabs done; a vertical tab layout is not.
- [ ] **Alternative Views**: a 2D infinite canvas of bubbles sorted outward by date, and a horizontally scrolling flow like Niri.
- [ ] **Command Palette**: one shortcut opens a fuzzy search over every action, setting and Nautilus script. (From Sigma File Manager.)
- [ ] **Typo-Tolerant Global Search**: indexed search across whole drives in a couple of seconds, forgiving typos, wrong case, word order and missing words. (From Sigma File Manager.)
- [x] **Advanced Search Filters and Saved Searches**: filter by files or folders, size, modified date, letter case and patterns, and save searches to reuse. (From Sigma File Manager.)
- [ ] **Vim Keybindings**: h, j, k, l, visual selection and quick filtering for keyboard-driven users.
- [x] **Direct Path Entry**: click the path bar to type a raw path with tab completion.
- [ ] **Copy Path from the Path Bar** (#11): click the empty area beside the path to copy the current path, while segments still navigate.
- [x] **State and Session Persistence**: tabs, last folder and window size return after a restart.
  - [x] **Startup Choices**: continue where you left off, continue with the last tab only, keep tabs and start in a chosen place, or start fresh in a chosen folder.
- [ ] **Global Hide Filters**: a user list of names and patterns (like `.git`, `.DS_Store`, build outputs) hidden in every folder.
- [ ] **File Tree View**: an inline expandable folder tree inside the main workspace.
- [x] **Grouping**: group files by name, date, size, type and more, with reversed group order.
- [~] **Starred Files**: star any file and browse Starred in the sidebar. Pinning a file to the top of its folder is not done.
- [x] **View Size Control**: zoom files with the view menu or Ctrl+scroll.

---

## Animation & Performance
- [ ] **Complete Animation Overhaul**: consistent transitions, spring physics, hover feedback, dialog reveals and layout shifts, smooth throughout.
- [x] **Large-Directory Scrolling**: smooth wheel scrolling and wheel acceleration in folders with 500+ files (#169, #39).

---

## Localization & Internationalization
- [x] **Multi-Language Support**: full translations with a language picker, instant switching, right-to-left layouts and localized dates and numbers (#103).
- [x] **Community Translation Platform**: translations are done on Weblate and flow back into the app without waiting for a release.

---

## Drives & System Storage Overview
- [x] **"This PC" Hub**: a storage dashboard with internal drives, removable drives and network mounts, usage bars, and mount, unmount, rename and eject actions.
  - [x] **Custom "This PC" Name**: rename the page instead of using the computer's default name.

---

## File Operations & Reliability
- [x] **Safe Flush**: copied and moved files are fully written to disk before Loaf marks them done, so unplugging a drive early can't lose data.
- [x] **Fast Safe Copies and Moves**: copy and move data efficiently while keeping the same safety.
- [ ] **Fast Copies on Network Shares** (#137): let the server or filesystem copy directly instead of sending every byte through this computer.
- [x] **Inline File Renaming**: rename in place with F2, or by clicking a selected name.
- [x] **Smart Conflict Dialog**: when pasting or moving onto existing files, compare dates and sizes, then overwrite, auto-rename, skip or replace all.
- [x] **Bulk Renamer**: rename many files by pattern or sequence.
- [x] **Symlink Creation**: make relative or absolute links from the context menu or with a drag modifier.
- [x] **Archive Management**: create and extract zip, tar.gz, 7z and more, with passwords and progress.
- [x] **Editing Inside Archives**: open a file inside a zip, edit it and save it back; extract only the selected items.
- [~] **Virtual Disk Reader**: browse and extract ISO disc images. Other disk image and virtual machine formats are not supported yet.
- [ ] **Downloads Organizer**: an Organize action for Downloads that sorts files into folders, finds duplicates and suggests installers to remove.
- [x] **File Picker**: Loaf can serve as the system open and save dialog (`loaf --portal`).
- [ ] **File Converter**: convert files from the right-click menu, like PNG to JPG, in bulk.
- [ ] **Video Compressor**: compress videos with presets and target sizes (Discord, WhatsApp and similar).
- [ ] **PDF Tools**: extract images, merge PDFs and more from the context menu.
- [~] **Trash Drag and Drop**: dropping files onto Trash works; dragging files out of Trash to restore does not.
- [ ] **Trash Animations**: polished motion for trashing, restoring and emptying.
- [x] **Operations Panel**: a floating pill with active operations, history, pause, resume, cancel and undo, including resuming copies after a crash.

---

## Theming & Personalization
- [x] **Custom Icon Themes**: Phosphor, Adwaita, the system theme, or installed themes like Papirus, WhiteSur and Breeze, plus stroke weight and colorizing.
- [~] **Popular Theme Presets**: Catppuccin, Rosé Pine, Tokyo Night, Gruvbox, Nord, Loaf Violet and Loaf Amber are built in. Everforest and Breeze are requested; the store in 0.6.1 lets anyone share more.
- [x] **Wallpaper Colors**: colors generated from the current wallpaper in both dark and light versions, following Light, Dark or Auto mode, kept readable, and reading from common wallpaper color tools.
- [~] **Custom Palette**: preset accents, a custom accent color, palette files and a palette creator. The community store is still to come.
- [x] **Custom Font**: choose any installed font for the interface from Settings.
- [ ] **Background Blur**: blur the desktop behind the translucent window where the desktop supports it.
- [x] **Customizable Top Bar and Layout**: reorder or hide top bar actions, and adjust layout density.
- [x] **Path Bar Toggle**: switch between breadcrumbs and the app badge.
- [~] **Mini Mode**: `--mini` starts with a collapsed sidebar and smaller icons; a fuller compact mode is not done.
- [x] **Background Opacity Control**: adjust window, panel and menu opacity while keeping text and icons readable.
- [ ] **Custom Background Image or Color**: a window background image or solid color, separate from the wallpaper palette (#39).
- [~] **Customizable Directory Icons**: set a custom icon for any file or folder from Properties, and pick per-type icons in Settings. A dedicated manager to view and bulk-edit all custom folder icons is not done.

---

## Sidebar & Context Menu Customization
- [x] **Sidebar Editor**: reorder, add, remove and hide places, tabs, drives and network items.
- [ ] **Editable Place Paths**: let users change the folder a default place points to (#17).
- [x] **Context Menu Editor**: presets, drag to reorder, hide and menu opacity.

---

## Network, Cloud & Remote Storage
- [x] **Named SMB Profiles**: friendly names for network shares.
- [x] **Automatic SMB Discovery**: find shares on the local network without typing the server, with a toggle, refresh and ignore list.
  - [x] **One-Click Add**: turn a found share into a saved profile and mount it right away.
- [~] **Remote and Cloud Storage**: Google Drive, OneDrive, Dropbox, Nextcloud and more connect from one place, and SFTP drives sign in with SSH keys. Other remote types like FTP, NFS and standalone WebDAV are not supported yet.
- [~] **Phones and Nearby Devices** (0.6):
  - [x] USB phones over ADB, one entry per phone.
  - [x] NectarLink: browse the NectarLink app's phone mount, send files and drag onto the phone.
  - [x] KDE Connect: paired phones show as drives, with folders and file sharing.
  - [x] Syncthing: a Sync page in Settings, a sync dialog, shared-folder controls and sync status in folders.
  - [x] LocalSend: send to nearby devices from Share, with a PIN, a device number for hidden devices and progress in the operations panel. Receiving stays LocalSend's job.
  - [-] RQuickShare: skipped. The app accepts no files from other apps, and LocalSend already covers sending to phones.
  - [x] Git: Publish Branch for branches that were never pushed.
  - [x] GitHub: open and copy links, clone repositories.
  - [x] Cloud accounts: connect, open or remove Google Drive, Google Photos, OneDrive, Dropbox, Box, pCloud, Yandex and Nextcloud without leaving Loaf.
  - [x] SFTP: SSH keys from the agent, `~/.ssh/config` or a chosen key, with host suggestions from `~/.ssh/config`. NFS is not planned for now.
- [x] **Keyring**: passwords for network shares and encrypted drives go in the system keyring.

- [x] **QR Code for Share Links**: scan to open a shared link on a phone.
- [x] **Stream Shared Media**: video and audio play in the receiver's browser instead of downloading first.

---

## Command Line & Startup Options
- [x] **Command-Line Options**:
  - `-v` / `--verbose`: detailed logging.
  - `-p` / `--path <dir>`: start in a folder.
  - `-m` / `--mini`: start in Mini mode.
  - `--version`: show the version and quit.
  - `-h` / `--help`: show usage and flags.

- [x] **In-App Updates**: AppImage and portable copies offer new releases and install them. Package-managed installs (distro, Nix, Flatpak) still update through their package manager.

---

## Integrations & Context Actions
- [x] **Default Applications**: one row per file type with its own app picker and a System default option.
- [x] **Terminal Choice**: pick which installed terminal opens for "Open in Terminal".
- [ ] **Integrated Terminal**: an embedded terminal panel inside Loaf, matched to the active theme.
- [x] **Open and Edit Files in Loaf**: text, code, Markdown, office files, ebooks, PDFs, images, audio, video and fonts open and can be edited or adjusted without leaving Loaf.
- [x] **Syncthing**: folder sync status, shared folders and sync settings inside Loaf.
- [~] **Device Sharing**: send files to nearby devices with KDE Connect or LocalSend. Bluetooth is not done.
- [x] **Share via Link**: share from this computer over the local network or a Cloudflare tunnel, with zip, 7z and tar.gz compression, password protection, expiry, speed limits and an active shares manager.
- [ ] **Hosted Share Links**: upload to a hosted server with automatic cleanup, streaming for very large files and direct links.
- [~] **Custom Share Links**: short loaf.muvex.dev links and a themed receiving page exist. Choosing other link styles, custom domains and self-hosted addresses is not done.
- [ ] **HTML Live Server**: right-click an HTML file or folder to serve it on localhost and open it in the browser.
- [~] **Git**: branch, changed files, Pull, Push, Fetch, Publish Branch, open on GitHub and copy links work. Commit history and a full repository page are not done.
- [x] **Nautilus Scripts**: scripts placed in the system scripts folder appear and run.
- [x] **Open as Administrator**: actions that need root rights ask for permission through the system prompt.
- [ ] **Side Terminal Panel**: embedded terminal beside previews.
- [x] **Browse Inside Archives**: explore an archive like a folder without extracting.
- [x] **Android Over USB**: phones appear as storage via USB.
- [x] **Video Thumbnails**: video frames in grid and list views.
- [~] **Selection**: Shift selection follows the grid exactly. Seamless selection across vertical and list layouts is not done.

---

## Web & Landing Page
- [x] **Landing Page (`loaf.muvex.dev`)**: home, install and gallery pages.
  - [x] **App Icon on the Site**: favicon and logo use the duotone bread icon.
