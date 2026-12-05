# Third-Party Licenses and Legal Notices

Loaf's original source code (`cpp/src/`, `qml/`, `shaders/`, `translations/`) is licensed under the **MIT License** (see [LICENSE](LICENSE)).

Because compiled Loaf binaries dynamically link against **MuPDF** (AGPL-3.0-or-later) for native PDF thumbnail rendering and system **FFmpeg** libraries (LGPL-2.1-or-later or GPL-3.0-or-later depending on the host build configuration), **distributed compiled binaries of Loaf are licensed under the GNU Affero General Public License version 3.0 or later (AGPL-3.0-or-later)**.

## Corresponding Source Offer (AGPL-3.0)

Complete corresponding source code for Loaf, including build scripts (`CMakeLists.txt`, `flake.nix`, `nix/default.nix`), is available at:
- https://github.com/m-uvex/loaf-fm

The full text of the GNU Affero General Public License version 3.0 is available at:
- https://www.gnu.org/licenses/agpl-3.0.html (plain text: https://www.gnu.org/licenses/agpl-3.0.txt)

---

## 1. Qt 6 (LGPL v3 / GPL v3)

Loaf dynamically links against the Qt 6 libraries (`Qt6Core`, `Qt6Gui`, `Qt6Qml`, `Qt6Quick`, `Qt6QuickControls2`, `Qt6DBus`, `Qt6Network`, `Qt6Concurrent`, `Qt6WaylandClient`, `Qt6Svg`, and `Qt6ImageFormats` plugins), which are copyright (C) The Qt Company Ltd. and other contributors.

Qt is licensed under the GNU Lesser General Public License version 3 (LGPLv3) and the GNU General Public License version 3 (GPLv3).

### Source Code
The source code of the Qt libraries used with Loaf can be obtained from:
- Official Qt Project archives: https://download.qt.io/archive/qt/
- Qt git repositories: https://code.qt.io/cgit/qt/

### Library Replacement and Relinking
Under LGPLv3, you have the right to modify or replace the Qt libraries linked by Loaf. On NixOS, you can override the `qt6` inputs in `flake.nix` or override `LD_LIBRARY_PATH` at runtime to link against a custom build of Qt 6.

A copy of the GNU Lesser General Public License version 3 (LGPLv3) and the GNU General Public License version 3 (GPLv3) can be found at https://www.gnu.org/licenses/lgpl-3.0.html and https://www.gnu.org/licenses/gpl-3.0.html.

---

## 2. MuPDF (AGPL v3 or later)

Loaf dynamically links against `libmupdf` for in-process PDF thumbnail generation.

- Copyright (C) Artifex Software, Inc.
- License: GNU Affero General Public License version 3.0 or later (AGPL-3.0-or-later)
- Source Code: https://mupdf.com/releases/

---

## 3. FFmpeg (LGPL v2.1+ / GPL v3+)

Loaf dynamically links against system FFmpeg libraries (`libavformat`, `libavcodec`, `libavutil`, `libswscale`) for in-process video thumbnails and embedded audio cover-art extraction. Loaf does not bundle FFmpeg; it links the host/distribution shared libraries. On NixOS, `pkgs.ffmpeg` is built with `--enable-gpl --enable-version3` (GPL-3.0-or-later), which is compatible with AGPL-3.0-or-later.

- Copyright (C) The FFmpeg developers
- License: LGPL-2.1-or-later or GPL-3.0-or-later (per host `ffmpeg -buildconf`)
- Source Code: https://ffmpeg.org/download.html

---

## 4. libpng

Loaf dynamically links against `libpng` for streaming row-by-row downscaled decoding of large PNG thumbnails.

- Copyright (C) 1995-2026 The PNG Reference Library Authors
- License: PNG Reference Library License (libpng-2.0)
- Source Code: https://libpng.sourceforge.io/

---

## 5. Phosphor Icons

The vector icon fonts bundled in `assets/fonts/` (`Phosphor.ttf`, `Phosphor-Fill.ttf`, `Phosphor-Bold.ttf`, `Phosphor-Light.ttf`, `Phosphor-Thin.ttf`, `Phosphor-Duotone.ttf`) are from the Phosphor Icons project.

- Copyright (c) 2020-2024 Phosphor Icons (Helena Zhang & Tobias Fried)
- License: MIT License (https://github.com/phosphor-icons/core/blob/main/LICENSE)

---

## 6. M3Shapes / AndroidX Graphics Shapes

The Material 3 Expressive shape and morphing C++ engine in `cpp/m3shapes/` is adapted from `soramanew/m3shapes` and the Android Open Source Project (`androidx.graphics.shapes` / `androidx.compose.material3.MaterialShapes`).

- Copyright (c) soramanew (https://github.com/soramanew/m3shapes)
- Copyright (c) The Android Open Source Project
- License: Apache License 2.0 (https://www.apache.org/licenses/LICENSE-2.0)

---

## 7. libqrencode

Loaf dynamically links against `libqrencode` for generating QR codes for P2P share links.

- Copyright (c) 2006-2012 Kentaro Fukuchi
- License: GNU Lesser General Public License version 2.1 or later (LGPL-2.1-or-later)

---

## 8. External Runtime Utilities

Loaf integrates with standard Linux command-line utilities wrapped via `flake.nix` or installed on the host system:
- `7zip` / `p7zip` & `zip`: archive browsing, creation, and extraction (LGPL / Info-ZIP)
- `util-linux` (`lsblk`) & `udisks2`: disk drive management via D-Bus (GPL-2.0-or-later / LGPL-2.0-or-later)
- `glib` (`gio`, `gsettings`): network mounts and desktop theme queries (LGPL-2.1-or-later)
- `libsecret` (`secret-tool`): keyring credential storage (LGPL-2.1-or-later)
- `exiftool`: optional extended file metadata columns
- `cloudflared`: optional P2P share tunnel
- `xdg-utils`: default application launching (MIT)
- Optional freedesktop `.thumbnailer` plugins for uncommon non-image/video/PDF formats
