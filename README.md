<div align="center">

# 🍞 Loaf

**A beautiful and fast C++26 / Qt 6.12 Material 3 Expressive file manager for Linux.**

<img width="1917" height="1078" alt="image" src="https://github.com/user-attachments/assets/df9f8660-61f6-4dd5-a54d-6df0cc399556" />

<br/>

[![Language](https://img.shields.io/badge/Language-C%2B%2B26_%26_QML-00599C?style=flat-square&labelColor=1a1a1e)](https://isocpp.org/)
[![Design](https://img.shields.io/badge/Design-Material_3_Expressive-6750A4?style=flat-square&labelColor=1a1a1e)](https://m3.material.io/)
[![Icons](https://img.shields.io/badge/Icons-Phosphor-f5bd6d?style=flat-square&labelColor=1a1a1e)](https://phosphoricons.com/)
[![Platform](https://img.shields.io/badge/Platform-Linux-5e81ac?style=flat-square&labelColor=1a1a1e)](#installation)
[![License](https://img.shields.io/badge/License-MIT-888888?style=flat-square&labelColor=1a1a1e)](LICENSE)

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

* **Network Storage**: Connect and browse network shares effortlessly over SMB, WebDAV, and other standard protocols.
* **P2P Link Sharing**: Generate a local link to instantly beam files and folders to any phone, PC, or browser on your network.
* **Native XDG File Picker**: Built-in desktop file portal integration that replaces generic system dialogs with Loaf's full interface across all your apps.

---

## Installation

### Quick Install

Install or update Loaf using the interactive script:

```bash
curl -sSL https://raw.githubusercontent.com/m-uvex/loaf-fm/main/install.sh | bash

```

---

### Pre-built Packages

Download pre-compiled binaries from the **[Releases](https://github.com/m-uvex/loaf-fm/releases)** page.

#### AppImage (Universal)

```bash
chmod +x Loaf-*.AppImage
./Loaf-*.AppImage

```

For SMB network shares, GVfs and its SMB backend must be installed on the host.
The install script and native `.deb`, Arch, and RPM packages install these
automatically; for a manually run AppImage, install `gvfs` plus `gvfs-smb`
(Arch/Fedora), `gvfs-backends` (Debian/Ubuntu), or `gvfs-backend-samba`
(openSUSE).

#### Debian / Ubuntu / Mint (`.deb`)

```bash
sudo apt install ./loaf_*_amd64.deb

```

#### Arch / Manjaro / CachyOS

Install from the AUR *(Community maintained)*:

```bash
yay -S loaf-fm-bin
# or
paru -S loaf-fm-bin

```

*Or install the downloaded package manually:*

```bash
sudo pacman -U ./loaf-*.pkg.tar.zst

```

#### Fedora / RHEL / openSUSE (`.rpm`)

```bash
sudo dnf install ./loaf-*.rpm

```

#### Nix / NixOS (Recommended, Tested)

Run directly:

```bash
nix run github:m-uvex/loaf-fm

```

Declarative setup via Flakes:

```nix
# flake.nix
inputs.loaf.url = "github:m-uvex/loaf-fm";

# configuration.nix
{ inputs, pkgs, ... }: {
  nixpkgs.overlays = [ inputs.loaf.overlays.default ];
  environment.systemPackages = [ pkgs.loaf ];
}

```

---

## Building from Source

### Option A: Using Nix (Recommended)

The dev shell provides all Qt6 dependencies and toolchains automatically:

```bash
nix develop --command bash -lc 'cmake --preset production && cmake --build --preset production -- -j 2'
```

### Option B: Manual Build

#### 1. Dependencies

* **Build tools:** GCC 16+ (`g++`), CMake (3.28+), Ninja, `pkg-config`, `libqrencode`
* **Qt 6.12 libraries:** `qtbase` (including QtDBus), `qtdeclarative`, `qtshadertools`, `qtsvg`, `qtwayland`, `qttools` (`lupdate`/`lrelease`)
* *Fedora:* `sudo dnf install gcc-c++ cmake ninja-build pkgconf qrencode-devel qt6-qtbase-devel qt6-qtdeclarative-devel qt6-qtshadertools-devel qt6-qtsvg-devel qt6-qtwayland-devel qt6-qttools-devel`
* *Debian/Ubuntu:* `sudo apt install g++-16 cmake ninja-build pkg-config libqrencode-dev qt6-base-dev qt6-declarative-dev qt6-shadertools-dev libqt6svg6-dev qt6-wayland-dev qt6-l10n-tools`
* *Arch:* `sudo pacman -S gcc cmake ninja pkgconf qrencode qt6-base qt6-declarative qt6-shadertools qt6-svg qt6-wayland qt6-tools`

Qt Linguist tools (`lupdate`/`lrelease`) compile the `translations/*.ts` catalogues into the
binary. The UI language follows the system locale, can be changed in Settings → Text &
Language → Language, or overridden for one launch with `LOAF_LANG` (e.g. `LOAF_LANG=id_ID ./build/production/loaf`).

Contributors: to regenerate the master catalogue, run
`lupdate cpp qml translations/loaf_<locale>.ts`. Edit translations with Qt Linguist (`linguist`), compile them with
`lrelease translations/loaf_<locale>.ts -qm loaf_<locale>.qm`, and list each locale in
`qml/settings/languages.json` so the Language picker shows it.

Optional at runtime (features degrade gracefully without them):
- `7zip`/`p7zip` (zip, 7z, rar, iso, encrypted archives), `tar`, `zstd`, `cpio`
- `udisks2` (mount, eject, unlock encrypted drives, rename labels)
- `gvfs` and its SMB backend (`gvfs-smb` on Arch/Fedora, `gvfs-backends` on Debian/Ubuntu, `gvfs-backend-samba` on openSUSE) for SMB network shares when running a manually built binary
- Optional MTP USB phone support: `kio-extras` package on Arch (`pacman -S kio-extras`), Debian/Ubuntu (`apt install kio-extras`), or `pkgs.kdePackages.kio-extras` on NixOS. This package provides the canonical session D-Bus service `org.kde.kmtpd5` (executed via `kio-extras-service`/`kiod6`) for USB phone browsing and read/write transfers. On NixOS, install it at the system level (`environment.systemPackages = [ pkgs.kdePackages.kio-extras ];` and `services.dbus.packages = [ pkgs.kdePackages.kio-extras ];`) so its D-Bus service is registered in the session activation registry, rather than merely in a transient `nix-shell`. A full KDE Plasma desktop environment or manually running daemon is not required (the host D-Bus session bus activates the service on demand across Hyprland, Sway, GNOME, etc., provided the service file is registered). When absent or unregistered, MTP devices degrade cleanly without affecting local disk browsing or causing UI hangs; KIOFuse is not required.
- `ffmpegthumbnailer` / `evince-thumbnailer` (video and PDF thumbnails)
- `xdg-utils`, `libsecret` (`secret-tool`, to remember drive passphrases), `polkit` (Open as Administrator)


#### 2. Optional Runtime Dependencies

Features degrade gracefully if these are not installed:

* `kio-extras` – MTP USB phone support (requires session D-Bus registration)
* `7zip` / `p7zip`, `tar`, `zstd` – Archive browsing and extraction
* `udisks2` – Drive management, mounting, and passphrase unlocking
* `ffmpegthumbnailer`, `evince-thumbnailer` – Video and PDF thumbnails
* `polkit` – Admin file operations

#### 3. Compile and Run

```bash
cmake --preset production
cmake --build --preset production -- -j 2
./build/production/loaf
```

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
│   │   ├── network/             CNetworkService (SMB/WebDAV/rclone), CMtpService, CShareService (HTTP + cloudflared + QR)
│   │   └── graphics/            CQrCodeItem, CSelectionOverlayItem, CThroughputGraphItem
│   ├── m3shapes/                M3Shapes QML plugin (Material 3 expressive polygon morphing)
│   ├── pch/                     Precompiled header (loaf_pch.hpp) for production builds
│   └── tests/                   Qt Test unit test suite
├── shaders/                     GLSL #version 440 fragment shaders compiled via Qt Shader Baker
├── qml/
│   ├── main.qml                 Main window: top bar, tabs, split view, menus and dialogs
│   ├── FilePane.qml             One file view (grid / list, selection, inline rename)
│   ├── Sidebar.qml              Places, bookmarks, Recent, Starred and Trash
│   ├── QuickLook.qml            Space-bar preview
│   ├── PropertiesDialog.qml / BatchRenameDialog.qml / ConflictDialog.qml
│   ├── OperationsPanel.qml / Toast.qml   Progress pill and messages
│   ├── PCView.qml               This PC tab: storage devices and frequent folders
│   ├── SettingsView.qml         Theme preferences, icons, behavior, and experimental toggles
│   ├── Theme.qml                Material 3 design token engine & palette derivation
│   ├── LoafIcon.qml             Vector icon resolver for Phosphor typography
│   ├── shaders/                 QML ShaderEffect wrappers (WavyUsageBar, RoundedImage, CircularProgress)
│   └── components/              Reusable Material 3 component library
├── packaging/                   Packaging recipes, .desktop entries, icons, and dist artifacts
├── assets/
│   ├── fonts/                   Phosphor & UI fonts
│   └── resources.qrc            Qt resource manifest
├── CMakeLists.txt               CMake build definition (C++26, Qt 6.12, QML AOT, qsb)
├── CMakePresets.json            Presets: debug, debug-pch, production, asan, analyzer, ci
└── flake.nix                    Nix flake declaring devShell and default package
```

---

## Contributing

We welcome contributions of all kinds! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on branch targets (`main`), setting up your development environment with or without Nix, architecture overview, and testing instructions.

---

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for the full license text and [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md) for third-party notices and LGPL compliance details.
