# Licensing & Compliance Audit (FFmpeg, MuPDF, Qt PDF, Poppler)

> **Disclaimer:** This analysis is technical license compliance documentation prepared from inspected source files, build flags, and Nix package definitions — **it is not formal legal advice**. Key decisions requiring your confirmation are explicitly flagged below.

---

## 1. Current Loaf Licensing Footprint (`0d79591`)

Inspected files:
- [LICENSE](file:///home/myamusashi/Projects/loaf-fm/LICENSE): **MIT License**, Copyright (c) 2026 Musa Murad `<musamurad@proton.me>` and Loaf contributors.
- [THIRD-PARTY-LICENSES.md](file:///home/myamusashi/Projects/loaf-fm/THIRD-PARTY-LICENSES.md): documents Qt 6 (LGPL-3 / GPL-3, dynamic linking + NixOS relinking note), Phosphor Icons (MIT), M3Shapes / AndroidX Graphics Shapes (Apache-2.0), `libqrencode` (LGPL-2.1-or-later), and external CLI utilities.
- [README.md](file:///home/myamusashi/Projects/loaf-fm/README.md): MIT badge (`line 15`) and License section (`line 228-230`).
- [nix/default.nix](file:///home/myamusashi/Projects/loaf-fm/nix/default.nix): `meta.license = lib.licenses.mit;` (`line 139`), `homepage = "https://github.com/m-uvex/loaf-fm"`.
- [qml/settings/AboutTab.qml](file:///home/myamusashi/Projects/loaf-fm/qml/settings/AboutTab.qml): links to `https://github.com/m-uvex/loaf-fm` (`line 26`), does **not** currently display license text or third-party notices.
- [cpp/src/network/share_service.cpp](file:///home/myamusashi/Projects/loaf-fm/cpp/src/network/share_service.cpp): P2P HTTP file server (`line 378-385`) currently returns raw `application/octet-stream` `Content-Disposition: attachment` downloads (no HTML landing page today).
- `packaging/`: No `metainfo.xml`, Flatpak manifest, `.deb`, `.rpm`, or `PKGBUILD` exist in the repository today (ready-to-use templates are provided in Section 5).

---

## 2. System FFmpeg & MuPDF Dependency Verification

### A. Host System FFmpeg (`ffmpeg -buildconf`, `ffmpeg-9.0.2`)
Verified directly from `ffmpeg -buildconf`:
```
--enable-gpl --enable-version3 --disable-nonfree --disable-static --enable-shared
```
- **Effective license of NixOS's system `pkgs.ffmpeg`:** **GPL-3.0-or-later** (`--enable-gpl` + `--enable-version3`, including `libx264`, `libx265`, `libxvid`, `libdavs2`, etc.; `--disable-nonfree` ensures no non-free components).
- **Consequence for Loaf:**
  - **Dynamic linking on NixOS / Linux distros:** When Loaf dynamically links Nixpkgs' default `pkgs.ffmpeg` (GPL-3.0-or-later), the resulting NixOS binary distribution is subject to **GPL-3.0-or-later** (which is **compatible** with both MIT source and AGPL-3.0-or-later if MuPDF is also linked).
  - **LGPL-only FFmpeg option (`pkgs.ffmpeg-headless` / custom `--disable-gpl --disable-version3`):** If you want MIT + LGPL-3-only binaries (e.g., choosing Qt PDF instead of MuPDF, or shipping a Flatpak/AppImage), you **must** either dynamically link an LGPL-2.1+ build of FFmpeg (built without `--enable-gpl` / `--enable-version3`, which still includes FFmpeg's native H.264/HEVC/VP9/AV1/dav1d decoders!) **or** distribute that Flatpak/AppImage under **GPL-3.0-or-later** with corresponding source. **Never** bundle NixOS's GPL-enabled FFmpeg inside a Flatpak/AppImage while claiming the bundle is MIT-only.

### B. Host System MuPDF (`mupdf-1.28.5` in Nixpkgs)
Verified from the Nix store derivation and `ldd`:
- Built with `shared=yes`, `USE_SYSTEM_LIBS=yes`; Nixpkgs explicitly deletes `thirdparty/{curl,freetype,glfw,harfbuzz,jbig2dec,libjpeg,openjpeg,zlib}` and dynamically links system libraries:
  - `brotli` (MIT), `freetype` (FTL / GPL-2.0-or-later), `gumbo` (Apache-2.0), `harfbuzz` (MIT), `libjpeg-turbo` (IJG / BSD-3-Clause), `zlib` (Zlib), `jbig2dec` (AGPL-3.0-or-later), `openjpeg` (BSD-2-Clause), `openssl` `3.5.9` (Apache-2.0 — compatible with GPL-3 / AGPL-3!).
- Remaining bundled components inside `libmupdf.so`:
  - `mujs` (ISC), `zxing-cpp` (Apache-2.0), `extract` (AGPL-3.0-or-later), `lcms2` (MIT), Noto / URW fonts (OFL-1.1 / AGPL-3.0).
- **Incompatibility check:** **Zero GPL-2.0-only components found.** Every linked and bundled component in Nixpkgs `mupdf-1.28.5` is compatible with **AGPL-3.0-or-later**.

---

## 3. Full License Compatibility Matrix (Against AGPL-3.0-or-later AND Against LGPL-3-Only)

| Component | License | Linking Mode | Notable Transitive Licenses | Compatible w/ AGPL-3.0+ Combined Binary? | Consequence for Loaf |
|---|---|---|---|---|---|
| **Loaf source (`cpp/`, `qml/`)** | **MIT** | Source | — | **Yes** | Source files stay MIT. Under AGPL binary distribution, combined binary is AGPL-3.0-or-later. |
| **Qt 6 (`qtbase`, `qtdeclarative`, `qtwayland`, `qtsvg`, `qtimageformats`)** | **LGPL-3.0** / GPL-3.0 | **Dynamic only** (never static) | PCRE2 (BSD), ICU (Unicode), libpng (libpng), libjpeg-turbo (BSD/IJG), libwebp (BSD-3) | **Yes** (LGPL-3 → GPL-3/AGPL-3 compatible) | Must remain dynamically linked; keep Qt source offer & relinking notice in `THIRD-PARTY-LICENSES.md`. |
| **`libqrencode`** | **LGPL-2.1-or-later** | Dynamic | — | **Yes** (upgradeable to GPL-3 / AGPL-3 via LGPL-2.1 §3) | Compatible. |
| **M3Shapes / AndroidX Shapes** (`cpp/m3shapes/`) | **Apache-2.0** | Compiled in | — | **Yes** (Apache-2.0 is compatible with GPL-3 / AGPL-3, NOT GPL-2-only) | Compatible with AGPL-3.0+ and LGPL-3. |
| **Phosphor Icons** (`assets/fonts/`) | **MIT** | Bundled font | — | **Yes** | Compatible; keep copyright notice. |
| **FFmpeg (`libav*`, system NixOS build)** | **GPL-3.0-or-later** (`--enable-gpl --enable-version3`) | **Dynamic only** (do not bundle) | `dav1d` (BSD-2), `libvpx` (BSD-3), `libaom` (BSD-2), `x264`/`x265` (GPL-2+), `gnutls` (LGPL-2.1+) | **Yes** (GPL-3.0 §13 explicitly permits combination with AGPL-3.0) | NixOS binary linking default `pkgs.ffmpeg` becomes GPL-3.0+ (or AGPL-3.0+ with MuPDF). For MIT+LGPL-only binaries, link an LGPL-2.1+ FFmpeg build (`--disable-gpl --disable-version3`). |
| **Candidate PDF A: MuPDF (`1.28.5`)** | **AGPL-3.0-or-later** (or Artifex commercial) | Dynamic (in-process Option A or helper — both AGPL) | `jbig2dec` (AGPL-3+), `openssl` 3.5 (Apache-2.0), `openjpeg` (BSD-2), `mujs` (ISC), `freetype` (FTL/GPL-2+) | **Yes** (defines combined license: **AGPL-3.0-or-later**) | **Combined Loaf binary becomes AGPL-3.0-or-later.** Requires AGPL license text, corresponding-source offer, About dialog notice, P2P network source offer (AGPL §13), packaging license updates, and upstream maintainer sign-off. |
| **Candidate PDF B: Qt PDF (`QPdfDocument` / PDFium)** | **LGPL-3.0** / GPL-2.0 / Commercial | **Dynamic only** | PDFium (BSD-3-Clause), FreeType, OpenJPEG (BSD-2), LCMS2 (MIT), libjpeg-turbo | **Yes** (if AGPL), **AND keeps Loaf MIT + LGPL-3 if FFmpeg is LGPL** | **Avoids AGPL-3.0 entirely.** Dynamic link only; Nix `qt6.qtwebengine` adds `422 MiB` closure unless split. |
| **Candidate PDF C: Poppler Qt6** *(comparison only)* | **GPL-2.0-or-later / GPL-3.0-or-later** (check Xpdf/Poppler headers; Poppler core is GPL-2-or-later) | Dynamic | Cairo (LGPL-2.1/MPL-1.1), OpenJPEG, LCMS2, NSS (MPL-2.0) | **Yes** (under GPL-3.0+, compatible with AGPL-3.0 via GPL-3 §13 — *verify no GPL-2-only plugins*) | Makes combined binary **GPL-3.0-or-later** (strong copyleft, no network §13 clause, still incompatible with MIT-only binary distribution). |

> **Flagged Compatibility Trap to Avoid:** Never combine **Apache-2.0** (`cpp/m3shapes/`) with **GPL-2.0-only** dependencies (Apache-2.0 is incompatible with GPL-2.0-only, though compatible with GPL-3.0+ and AGPL-3.0+). Neither MuPDF, Qt PDF, nor NixOS's `--enable-version3` FFmpeg introduces a GPL-2.0-only dependency.

---

## 4. Exact Required Changes If MuPDF (Option A: In-Process or Helper) Is Chosen

**Do not apply until Decision 5 is confirmed.** Listing MuPDF in `THIRD-PARTY-LICENSES.md` alone is **not sufficient** — AGPL-3.0-or-later governs the combined binary distribution:

1. **Source files remain MIT:** Keep `LICENSE` (MIT) and MIT headers on Loaf's own source files. Add a companion `LICENSE-AGPL-3.0` file (full AGPL-3.0 text) in the repository root and clearly distinguish: *"Loaf's original source code is licensed under MIT; compiled binaries linked with MuPDF are distributed under AGPL-3.0-or-later."*
2. **Corresponding-source offer:** Every binary release (GitHub Releases, Nix flake, Flatpak, distro packages) must accompany the binary with (or prominently link to) the exact corresponding source commit/tarball and build recipe (`flake.nix`, `CMakeLists.txt`).
3. **In-app About dialog (`qml/settings/AboutTab.qml`):** Add a License & Legal card stating the binary license (`AGPL-3.0-or-later` with MIT source), listing Qt 6 (LGPL-3), FFmpeg, MuPDF (AGPL-3.0), M3Shapes (Apache-2.0), Phosphor (MIT), `libqrencode` (LGPL-2.1+), and linking directly to the exact source repository URL (`https://github.com/m-uvex/loaf-fm`).
4. **P2P Share network clause (AGPL-3.0 Section 13 — `cpp/src/network/share_service.cpp`):**
   - `CShareService` exposes an HTTP server (`share_service.cpp:375-385`) to remote users over LAN or Cloudflare Tunnel. Under AGPL-3.0 §13, anyone interacting remotely over a network with a modified AGPL program must be offered a prominent opportunity to receive the Corresponding Source.
   - Because `share_service.cpp` currently serves raw `application/octet-stream` attachments (no HTML page yet), **two compliant options exist:**
     - **Option 1 (Recommended if keeping raw download):** Add a `Link: <https://github.com/m-uvex/loaf-fm>; rel="source"` + `X-Loaf-License: AGPL-3.0-or-later` HTTP response header on every response, **and** serve a minimal HTML info/download page on `GET /` (with `?download=1` or direct file path for the raw stream) containing a prominent *"Powered by Loaf (AGPL-3.0-or-later) — Get Source Code"* link.
     - **Option 2 (If an HTML landing page is ever added):** Place the prominent source-code link directly in the page footer/header.
5. **Upstream `m-uvex/loaf-fm` Flag (Decision Required):**
   - MIT permits **you** to distribute a fork/port binary under AGPL-3.0-or-later.
   - **However, if this C++26 port is meant to be merged upstream into `m-uvex/loaf-fm`, the upstream maintainer must explicitly accept that compiled binaries (and Nix/distro packages) become AGPL-3.0-or-later** (or gate MuPDF behind an opt-in CMake/Nix flag `-DLOAF_ENABLE_MUPDF=OFF` by default while defaulting to Qt PDF or external fallback upstream).

---

## 5. Proposed Diffs (Unapplied)

### A. `README.md` (if MuPDF is selected)
```diff
-[![License](https://img.shields.io/badge/License-MIT-888888?style=flat-square&labelColor=1a1a1e)](LICENSE)
+[![Source License](https://img.shields.io/badge/Source-MIT-888888?style=flat-square&labelColor=1a1a1e)](LICENSE)
+[![Binary License](https://img.shields.io/badge/Binaries-AGPL--3.0--or--later-blue?style=flat-square&labelColor=1a1a1e)](LICENSE-AGPL-3.0)
...
 ## License

-This project is licensed under the MIT License. See [LICENSE](LICENSE) for the full license text and [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md) for third-party notices and LGPL compliance details.
+Loaf's original source code is licensed under the [MIT License](LICENSE).
+Compiled binaries linked with MuPDF (and GPL-enabled system FFmpeg) are distributed under the [GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)](LICENSE-AGPL-3.0).
+Corresponding source code is available at https://github.com/m-uvex/loaf-fm.
+See [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md) for all linked library licenses and LGPLv3 relinking details.
```

### B. `nix/default.nix` (if MuPDF is selected)
```diff
         meta = {
             description = "Material 3 Expressive file manager for NixOS in C++26, Qt 6.12, QML, and GLSL";
             homepage = "https://github.com/m-uvex/loaf-fm";
-            license = lib.licenses.mit;
+            # Original Loaf source is MIT; packaged binary dynamically links MuPDF (AGPL-3.0+) and system FFmpeg (GPL-3.0+).
+            license = lib.licenses.agpl3Plus;
             platforms = ["x86_64-linux" "aarch64-linux"];
             mainProgram = "loaf";
         };
```
*(If **Qt PDF** is selected instead of MuPDF: with NixOS's default GPL-3.0 FFmpeg, `meta.license = lib.licenses.gpl3Plus;` — or `lib.licenses.mit;` / `[lib.licenses.mit lib.licenses.lgpl3Plus]` if linked against an LGPL-only FFmpeg build.)*

### C. `THIRD-PARTY-LICENSES.md` Additions (Proposed)
Add sections for:
- **FFmpeg (`libavformat`, `libavcodec`, `libavutil`, `libswscale`):** dynamically linked; LGPL-2.1-or-later or GPL-3.0-or-later depending on host system build configuration (`ffmpeg -buildconf`), source at `https://ffmpeg.org/download.html`.
- **MuPDF** *(if selected)*: AGPL-3.0-or-later, Copyright Artifex Software, Inc., source at `https://mupdf.com/releases/`, noting that combined binaries are distributed under AGPL-3.0-or-later and referencing `LICENSE-AGPL-3.0`.
- **Qt PDF (`Qt6Pdf` / PDFium)** *(if selected instead)*: LGPL-3.0 / GPL-2.0 / Commercial, dynamically linked (add `Qt6Pdf` to Section 1's Qt 6 module list).

### D. `qml/settings/AboutTab.qml` (Proposed License & Source Card)
Add a `SettingCard` after the Hero card displaying:
- Source license: `MIT`
- Combined binary license: `AGPL-3.0-or-later` (if MuPDF) or `GPL-3.0-or-later` / `MIT + LGPL-3` (if Qt PDF + GPL/LGPL FFmpeg)
- Corresponding source link button → `root.repoUrl` (`https://github.com/m-uvex/loaf-fm`)
- Third-party summary (`Qt 6 (LGPL-3)`, `FFmpeg`, `MuPDF` or `Qt PDF`, `libqrencode (LGPL-2.1+)`, `M3Shapes (Apache-2.0)`, `Phosphor Icons (MIT)`).

### E. `cpp/src/network/share_service.cpp` (AGPL §13 Notice if MuPDF Selected)
```cpp
// In HTTP response headers (cpp/src/network/share_service.cpp:378-384):
"Link: <https://github.com/m-uvex/loaf-fm>; rel=\"source\"\r\n"
"X-Loaf-License: AGPL-3.0-or-later\r\n"
```
Plus, if an HTML share/landing page is served on `GET /`, include a visible footer link:
`<p>Served by Loaf (AGPL-3.0-or-later) — <a href="https://github.com/m-uvex/loaf-fm">Download Source Code</a></p>`.

### F. Ready-to-Use Packaging Metadata Templates (For Future / External Packaging)

None of these files exist in the repository today; use the matching column once Decision 5 is settled:

| Format | Field | If MuPDF Chosen | If Qt PDF + LGPL FFmpeg Chosen | If Qt PDF + GPL FFmpeg Chosen |
|---|---|---|---|---|
| **AppStream `metainfo.xml`** | `<project_license>` | `AGPL-3.0-or-later` | `MIT AND LGPL-3.0-only` | `GPL-3.0-or-later` |
| **Nix `nix/default.nix`** | `meta.license` | `lib.licenses.agpl3Plus` | `lib.licenses.mit` (with LGPL dynamic deps) | `lib.licenses.gpl3Plus` |
| **Flatpak manifest** | `license` / build | `AGPL-3.0-or-later` (+ include source offer) | `MIT` (build bundled FFmpeg w/ `--disable-gpl --disable-version3`) | `GPL-3.0-or-later` (+ include FFmpeg source) |
| **Debian `debian/copyright`** | `License:` | `MIT` (source files) + `AGPL-3.0+` (binary package) | `MIT` + `LGPL-3.0` | `MIT` + `GPL-3.0+` |
| **RPM `.spec`** | `License:` | `AGPL-3.0-or-later` (source: `MIT`) | `MIT AND Apache-2.0` | `GPL-3.0-or-later` |
| **Arch `PKGBUILD`** | `license=()` | `('AGPL-3.0-or-later')` | `('MIT' 'Apache-2.0')` | `('GPL-3.0-or-later')` |
