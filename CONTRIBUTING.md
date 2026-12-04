# Contributing to Loaf

Thank you for your interest in contributing to **Loaf**! Loaf is a modern Material 3 Expressive file manager for Linux, built with C++26, Qt 6.12 Quick/QML, and GLSL shaders.

Whether you are fixing a bug, adding new features, improving packaging, or helping with documentation, all contributions are welcome.

---

## Branching Strategy

- **`main`** is our primary active development and release branch. **All pull requests must target `main`**.

### Opening a Pull Request
1. Fork the repository and clone your fork.
2. Branch off of the latest `main` branch:
   ```bash
   git checkout main
   git pull origin main
   git checkout -b feature/my-cool-feature
   ```
3. Keep your commits clean and descriptive (we follow [Conventional Commits](https://www.conventionalcommits.org/), e.g. `feat:`, `fix:`, `perf:`, `chore:`).
4. If `main` has moved forward while you were working, **rebase** your branch onto `origin/main` before opening your PR:
   ```bash
   git fetch origin
   git rebase origin/main
   ```

---

## Development Environment

### Using Nix (Recommended)

The repository provides a complete Nix flake containing GCC 16, Qt 6.12, `libqrencode`, and build tooling:

```bash
# Configure and build debug with unit tests:
nix develop --command bash -lc 'cmake --preset debug && cmake --build --preset debug -- -j 2'

# Run unit tests:
nix develop --command ctest --preset debug --output-on-failure

# Run Loaf:
nix develop --command ./build/debug/loaf

# Build an optimized production binary (PCH, LTO, contracts=ignore):
nix develop --command bash -lc 'cmake --preset production && cmake --build --preset production -- -j 2'
```

### Manual Setup (Without Nix)

If you prefer building directly on your host distribution:

1. **C++ Compiler**: GCC 16 or newer (`g++`) with C++26 support (`-freflection`, `-fcontracts`).
2. **Qt 6.12 Libraries**:
   - `qtbase` (including `QtDBus`, `QtNetwork`, `QtConcurrent`)
   - `qtdeclarative` (QML and Quick engine, `qmlcachegen`, `qmltyperegistrar`)
   - `qtshadertools` (`qsb` for GLSL shaders)
   - `qtsvg`
   - `qtwayland`
   - `qttools` (provides `lupdate`/`lrelease` for translation catalogues)
3. **Other Libraries & Tools**: `cmake` (3.28+), `ninja`, `pkg-config`, `libqrencode`, `clang-format`.

Then build and test:
```bash
cmake --preset debug
cmake --build --preset debug -- -j 2
ctest --preset debug --output-on-failure
./build/debug/loaf
```

---

## Codebase Architecture

Loaf is organized into three layers:

```text
loaf/
├── cpp/
│   ├── src/
│   │   ├── main.cpp      # Entry point: CLI, single instance, QML engine
│   │   ├── core/         # CLoafCore, CSettingsStore, CUndoStack, startup, helpers
│   │   ├── fs/           # CFilePaneModel, CDirectoryScanner, CFolderWatcher, CFileOperationRunner, CTrashService, CArchiveService, CSearchService
│   │   ├── desktop/      # CNativeBridge, CThumbnailProvider, CDesktopIntegration, CDriveManager, CIconResolver, CFileInfoProvider, CThemeEngine, CPortalService
│   │   ├── network/      # CNetworkService (SMB/WebDAV/rclone), CMtpService, CShareService
│   │   └── graphics/     # CQrCodeItem, CSelectionOverlayItem, CThroughputGraphItem
│   ├── m3shapes/         # M3Shapes QML plugin
│   ├── pch/              # Precompiled header (loaf_pch.hpp)
│   └── tests/            # Qt Test unit test suite
├── shaders/              # GLSL #version 440 fragment shaders compiled with Qt Shader Baker
└── qml/                  # Material 3 Expressive QML Interface
    ├── main.qml          # App shell, global shortcuts, dialog routing, top navigation bar
    ├── FilePane.qml      # Primary file view pane: tabs, split view (F3), grid/list views
    ├── Sidebar.qml       # Collapsible navigation rail: places, drives, bookmarks, trash
    ├── QuickLook.qml     # Spacebar file preview modal
    ├── SettingsView.qml  # Preferences panel
    ├── PCView.qml        # "This PC" storage drive cards and frequent directory dashboard
    ├── ConflictDialog.qml# File transfer conflict resolution dialog
    ├── Theme.qml         # Material 3 tokens, dynamic palettes, wallpaper extraction
    ├── shaders/          # QML ShaderEffect wrappers
    └── components/       # Reusable Material 3 design components
```

---

## Design & Coding Guidelines

### 1. Material 3 Expressive Design
- Loaf adheres to Material 3 Expressive aesthetics: generous paddings, pill-shaped tags, rounded surface containers (`theme.radiusXl`), and smooth spring/cubic transitions.
- Every animation must respect `theme.animate` (which honors the user's Reduce Motion and Low-Power settings).
- Use reusable components in `qml/components/` (`LoafButton`, `LoafMenu`, `LoafSwitch`, `LoafSegmented`, `LoafDialog`, `LoafCard`) rather than hand-rolling one-off UI primitives.

### 2. Performance & Responsiveness
- **Never block the main UI thread**: Filesystem I/O, thumbnail generation, large directory scans, drive queries, and compression must run on worker threads or async providers.
- **Image Thumbnails**: All thumbnails use `image://thumb/...` through the native `QQuickAsyncImageProvider`. Always specify an explicit `sourceSize` on `Image` items.
- **QML Layouts**: Avoid circular height/width references in QML items.

### 3. Broad Linux Distribution Portability
- **Never hardcode Nix store paths** or distro-specific paths in code or packaging. Use runtime `PATH` discovery.
- Keep optional runtime tools (7-Zip, ffmpegthumbnailer, secret-tool, cloudflared) non-fatal when absent.

### 4. Comments
Comments are for the next person reading the code. Write them like a person would, and only where they add something.
- **Explain why, not what.** A comment should say what the code can't: the reason for a choice, a constraint, a gotcha, or the spec it follows.
- **Describe the code as it is now.** No history or changelog notes.
- **No issue or PR numbers.** Put those in the commit message or PR description.
- **Keep it plain.** Short, normal sentences.
- **Delete instead of patching.** If a comment goes stale or stops being useful, remove it.

---

## Testing Your Changes

Before submitting your PR, verify:

1. **Backend Tests**: Run the Qt Test suite:
   ```bash
   cmake --preset debug
   cmake --build --preset debug -- -j 2
   ctest --preset debug --output-on-failure
   ```
2. **Formatting & Static Analysis**:
   ```bash
   cmake --build --preset debug --target format_check
   cmake --preset asan && cmake --build --preset asan -- -j 2 && ctest --preset asan --output-on-failure
   ```
3. **Runtime Check**: Launch Loaf and ensure there are no QML warnings or console errors in `stdout` / `stderr`:
   ```bash
   ./build/debug/loaf
   ```

---

## Feature Ideas & Roadmap

Check [`TODO.md`](./TODO.md) before submitting large feature suggestions to see existing roadmap items, community requests, and planned view experiments.
