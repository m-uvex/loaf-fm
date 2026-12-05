<div align="center">

# 🍞 Loaf

**A beautiful and fast C++26 / Qt 6.12 Material 3 Expressive file manager for NixOS.**

<img width="1917" height="1078" alt="image" src="https://github.com/user-attachments/assets/df9f8660-61f6-4dd5-a54d-6df0cc399556" />

<br/>

[![Language](https://img.shields.io/badge/Language-C%2B%2B26_%26_QML-00599C?style=flat-square&labelColor=1a1a1e)](https://isocpp.org/)
[![Design](https://img.shields.io/badge/Design-Material_3_Expressive-6750A4?style=flat-square&labelColor=1a1a1e)](https://m3.material.io/)
[![Icons](https://img.shields.io/badge/Icons-Phosphor-f5bd6d?style=flat-square&labelColor=1a1a1e)](https://phosphoricons.com/)
[![Platform](https://img.shields.io/badge/Platform-NixOS-5e81ac?style=flat-square&labelColor=1a1a1e)](#installation)
[![Source License](https://img.shields.io/badge/Source-MIT-888888?style=flat-square&labelColor=1a1a1e)](LICENSE)
[![Binary License](https://img.shields.io/badge/Binaries-AGPL--3.0--or--later-5e81ac?style=flat-square&labelColor=1a1a1e)](THIRD-PARTY-LICENSES.md)

<br/>

</div>

---

## Overview

Loaf is designed to replace crowded, outdated file managers with an interface that looks modern, runs fast, and doesn't compromise on functionality. Built using **C++26** for native system performance, **Qt 6.12 Quick / QML** for fluid Material 3 Expressive animations, and **GLSL shaders** (Qt Shader Baker) for GPU-accelerated visuals.
> Note: Loaf is still at a very alpha stage, expect bugs or missing features. Contributions of any kind are very welcome!

---

## Features

### Performance & Design

* **Fast by Design**: Built with a native C++26 / Qt 6.12 backend, ahead-of-time QML compilation, and hardware-accelerated GLSL shaders for snappy folder navigation and low memory usage.
* **Material 3 Expressive UI**: Modern interface with fluid spring animations, modular rounded geometry, and curated icons.
* **Dynamic Theming & Opacity**: 8 built-in palettes, automatic accent extraction from your desktop wallpaper, and granular slider control over window transparency, foreground, and background opacity.
* **Low-Power Mode**: Automatically disables animations, transparencies, and blur effects when on battery or low-spec hardware to conserve resources.

### Navigation & Layout

* **Tabs & Split View**: Multi-task efficiently with browser-style tabs (`Ctrl+T`) and side-by-side dual pane view (`F3`).
* **Flexible View Modes**: Responsive Grid and Detailed List views featuring connected, fluid item selection.
* **Drive & Storage Dashboard**: A dedicated "This PC" hub with partition usage bars, mount/eject controls, and customizable layouts.

### Deep Customization & Extensibility

* **Total Interface Customization**: Tailor the UI to your workflow—show, hide, or reorder sidebar entries, toolbar buttons, headers, and context menu actions.
* **Full Nautilus Scripts Support**: Run your existing Nautilus scripts directly from the context menu for automated file actions.
* **Power Actions**: Built-in context options for **Open In Terminal**, **Open With...**, and elevated administrative operations.

### File Operations & Previews

* **Quick Look**: Press `Space` to instantly preview images, videos, audio, and documents without launching an external app.
* **Rich Thumbnails**: High-resolution thumbnail generation for photos, video clips, PDFs, and font files.
* **Built-in Archive Engine**: Browse, extract, and compress `.zip`, `.tar.*`, `.7z`, and other standard formats directly within the directory tree.

### Connectivity & System Integration

* **Network Storage**: Discover and connect to SMB / CIFS and WebDAV shares with libsecret keyring integration (`secret-tool`).
* **MTP Devices**: Browse and preview files on USB Android/MTP devices via KDE's session D-Bus `kmtpd` service (`pkgs.kdePackages.kio-extras`).
* **P2P Link Sharing**: Generate a local link (with optional Cloudflare Tunnel) and QR code to share files and folders on your network.
* **Native XDG File Picker**: Built-in desktop file portal integration that replaces generic system dialogs with Loaf's full interface across all your apps.

---

## Installation (NixOS)

Run directly with Flakes:

```bash
nix run github:m-uvex/loaf-fm
```

Declarative NixOS setup via Flakes:

```nix
# flake.nix
inputs.loaf.url = "github:m-uvex/loaf-fm";

# configuration.nix
{ inputs, pkgs, ... }: {
  nixpkgs.overlays = [ inputs.loaf.overlays.default ];
  environment.systemPackages = [ pkgs.loaf ];

  # Optional: GVfs for SMB/WebDAV network shares
  services.gvfs.enable = true;

  # Optional: MTP USB phone browsing via kmtpd D-Bus service
  # environment.systemPackages = [ pkgs.kdePackages.kio-extras ];
  # services.dbus.packages = [ pkgs.kdePackages.kio-extras ];
}
```

---

## Building & Testing from Source (Nix)

The flake dev shell (`nix/shell.nix`) provides GCC 16, Qt 6.12, CMake, Ninja, `mold`, `clang-format`, `qmlformat`, and `qmllint` automatically:

```bash
# Run unit tests + formatting checks via Nix CI
nix flake check

# Build the Nix package
nix build

# Or build interactively inside the dev shell
nix develop --command bash -lc 'cmake --preset debug && cmake --build --preset debug'
nix develop --command bash -lc 'cmake --preset ci && cmake --build --preset ci --target loaf_tests format_check qml_format_check && ctest --preset ci --output-on-failure'
```

Qt Linguist tools (`lupdate`/`lrelease`) compile the `translations/*.ts` catalogues into the binary. The UI language follows the system locale, can be switched live in Settings → Text & Language → Language, or overridden for one launch with `LOAF_LANG` (e.g. `LOAF_LANG=id_ID loaf`).

Optional runtime integrations on NixOS (features degrade gracefully without them):
* `services.gvfs.enable = true` (plus `avahi` / `samba` for LAN SMB discovery)
* `pkgs.kdePackages.kio-extras` in `environment.systemPackages` and `services.dbus.packages` for MTP USB devices
* `udisks2` (mount, eject, unlock encrypted drives, rename labels) and `polkit` (Open as Administrator)

---

## Command Line Usage

 ```text
loaf [OPTIONS] [PATH...]

  PATH               Folder to open, or a file to show selected in its folder
  -p, --path <DIR>   Start in DIR
  -m, --mini         Start in the compact layout
      --new-window   Open a separate window instead of a tab in the running one
      --class <NAME> Use NAME as the window class (Wayland app id / WM_CLASS)
      --portal       Serve the xdg-desktop-portal file chooser (D-Bus activation)
  -v, --verbose      Print diagnostic messages
      --version      Print the version
  -h, --help         Print help
``` 

### Integration Notes

* **Window Behavior**: By default each launch opens a new window. Disable "Open in new window" in Settings > Behavior to attach paths as tabs in a running instance instead.
* **Desktop "Show in Folder"**: Registers as the default `org.freedesktop.FileManager1` D-Bus provider so browsers and external apps reveal files directly in Loaf.
* **Window Rules**: Passing `--class <NAME>` spawns an isolated instance with a distinct identity, making it easy to configure floating, sizing, or workspace rules in Hyprland, Sway, or i3.
* **System File Dialogs**: Running with `--portal` allows Loaf to replace generic system open/save file pickers. See [docs/portal.md](docs/portal.md) for details.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Ctrl` + `Z` | Undo last operation |
| `Ctrl` + `Y` / `Ctrl` + `Shift` + `Z` | Redo last operation |
| `Ctrl` + `H` | Toggle hidden files |
| `Ctrl` + `L` | Edit path bar directly |
| `Alt` + `Left` / `Mouse Back` | Navigate back in history |
| `Alt` + `Right` / `Mouse Forward` | Navigate forward in history |
| `Alt` + `Up` / `Backspace` | Navigate to parent directory |
| `F2` | Rename selected item |
| `Delete` | Move selected items to Trash |
| `Ctrl` + `A` | Select all items |
| `Ctrl` + `C` / `Ctrl` + `X` / `Ctrl` + `V` | Copy / Cut / Paste |
| `Arrow Keys` | Move selection across files and folders |
| `Enter` / `Return` | Open selected item |
| `Escape` | Dismiss modal / Close context menu / Defocus search |
| `Shift` + `Delete` | Delete permanently (asks first) |
| `Space` | Quick Look preview |
| `F2` (several selected) | Rename several items at once |
| `Ctrl` + `T` / `Ctrl` + `W` | New tab / Close tab |
| `Ctrl` + `Tab` / `Ctrl` + `Shift` + `Tab` | Next / previous tab |
| `F3` | Toggle split view |
| `F5` / `Ctrl` + `R` | Reload the folder |
| `F9` | Expand / collapse the sidebar |
| `Ctrl` + `F` | Search |
| `Ctrl` + `N` | New window |
| `Ctrl` + `Shift` + `N` | New folder |
| `Ctrl` + `D` | Add the folder to the sidebar |
| `Ctrl` + `S` / `Ctrl` + `Shift` + `I` | Select by pattern / Invert selection |
| `Ctrl` + `Shift` + `C` | Copy path |
| `Alt` + `Enter` | Properties |
| `Ctrl` + `+` / `Ctrl` + `-` / `Ctrl` + `0` / `Ctrl` + Scroll | Icon size |
| `Ctrl` + `1` / `Ctrl` + `2` | Grid / List view |
| `Alt` + `Home` | Home folder |

---

## Architecture

```text
loaf/
├── cpp/
│   ├── src/
│   │   ├── main.cpp             Entry point: CLI, single instance, QML engine
│   │   ├── core/                CLoafCore, CSettingsStore, CUndoStack, startup, helpers
│   │   ├── fs/                  CFilePaneModel, CDirectoryScanner, CFolderWatcher, CFileOperationRunner, CTrashService, CArchiveService, CSearchService
│   │   ├── desktop/             CNativeBridge, CThumbnailProvider, CDesktopIntegration, CDriveManager, CIconResolver, CFileInfoProvider, CThemeEngine, CPortalService
│   │   ├── network/             CNetworkService (SMB/WebDAV + libsecret keyring), CMtpService (kmtpd D-Bus), CShareService (HTTP + cloudflared + QR)
│   │   ├── graphics/            CQrCodeItem, CSelectionOverlayItem
│   │   └── ui/                  CLoafFormat, CKeymapRegistry, CThemePalette, CBatchRenameModel
│   ├── m3shapes/                M3Shapes QML plugin (Material 3 expressive polygon morphing)
│   ├── pch/                     Precompiled header (loaf_pch.hpp)
│   └── tests/                   Qt Test unit test suite
├── shaders/                     GLSL #version 440 fragment shaders compiled via Qt Shader Baker
├── qml/                         Acyclic Qt 6 QML sub-modules (Loaf.Core -> Loaf.Theme -> Loaf.Shaders -> Loaf.Components -> {Loaf.FilePane, Loaf.Dialogs, Loaf.Settings} -> Loaf.App -> Loaf)
│   ├── theme/                   Theme.qml, Messages.qml
│   ├── shaders/                 CircularProgress, RoundedImage, WavyUsageBar
│   ├── components/              Reusable Material 3 component library
│   ├── filepane/                FilePane, FileGridCard
│   ├── dialogs/                 PropertiesDialog, QuickLook (+ lazy preview views), BatchRenameDialog, ConfirmDialog, ConflictDialog, IconPickerDialog, NetworkDriveDialog, PasswordDialog, PlaceEditDialog, ShareLinkDialog
│   ├── settings/                SettingsView, SettingsNavButton, SettingsSearch, and settings tabs
│   ├── app/                     Sidebar, PCView, PickerWindow, OperationsPanel, Toast, DriveCard, RemoteCard
│   └── main.qml                 Application shell
├── nix/                         NixOS packaging (default.nix) and devShell (shell.nix)
├── packaging/assets/            .desktop entry, icons, portal & D-Bus service files
├── assets/                      Phosphor & UI fonts and Qt resource manifest
├── CMakeLists.txt               CMake build definition (C++26, Qt 6.12, QML sub-modules, qsb)
├── CMakePresets.json            Presets: debug, debug-pch, production, asan, analyzer, ci
└── flake.nix                    Nix flake entrypoint (package, overlay, checks, devShell)
```

---

## Contributing

We welcome contributions of all kinds! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on branch targets (`main`), setting up your development environment with or without Nix, architecture overview, and testing instructions.

---

## License

Loaf's original source code is licensed under the [MIT License](LICENSE). Compiled binaries dynamically linked with MuPDF (and system FFmpeg) are distributed under the **GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)**. Corresponding source code is available at https://github.com/m-uvex/loaf-fm. See [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md) for all third-party notices, AGPL-3.0 details, and LGPLv3 relinking instructions.
