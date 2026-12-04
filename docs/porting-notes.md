# Loaf C++26 / Qt 6.12 / QML / GLSL Porting Notes

## Toolchain & Build System
- **Compiler**: GCC 16.2.0 (`-std=c++26 -freflection -fcontracts`)
- **Framework**: Qt 6.12.0 (built with GCC 16.2.0)
- **Build System**: CMake 4.5.0 + Ninja (`CMakeLists.txt` + `CMakePresets.json`)
  - *Decision*: Meson's `import('cmake').subproject()` could not evaluate Qt 6.12's `qt_add_qml_module` / `qt_add_shaders` generator expressions (`$<TARGET_NAME:...>`, `$<GENEX_EVAL:...>`, `$<IN_LIST:...>`) and dropped internal `OBJECT` resource/plugin init targets. Switched to CMake-only per user approval after Slice 0.
- **Formatting & Linting**: `clang-format` (`.clang-format`), `qmlformat` (`.qmlformat.ini`), `qmllint` (`all_qmllint`), and GCC static analysis (`-fanalyzer` + strict GCC warnings via the `analyzer` preset).
- **Dependencies**:
  - Dropped Rust, Cargo, `cxx-qt`, and `Qt5Compat` completely.
  - Replaced `OpacityMask` and `Canvas` with GLSL `#version 440` shaders (`qt_add_shaders`) and custom `QQuickItem`/`QSGGeometryNode` renderers (`QrCodeView`, `SelectionOverlay`, `ThroughputGraph`).
  - Added `libqrencode` (`PkgConfig::QRENCODE`) to replace the Rust `qrcode` crate.
  - Kept `M3Shapes` as its own QML plugin module (`URI M3Shapes`).
  - Using `Qt6::Network` (`QTcpServer`, `QNetworkAccessManager`), `Qt6::DBus`, `Qt6::Concurrent`.

## C++26 Feature Status (GCC 16.2.0)
| Feature | Flag / Header | Status | Notes |
|---|---|---|---|
| Static Reflection (`^^`, `template for`, `std::meta`) | `-freflection`, `<meta>` | Used | Isolated in `.cpp` and non-moc headers (`cpp/src/core/reflection_util.hpp`). Local `-Wno-shadow` pragma around `template for` due to GCC 16 expanding iterations in one scope. |
| Contracts (`pre`, `post`, `contract_assert`) | `-fcontracts`, `-fcontract-evaluation-semantic=...` | Used | `enforce` in debug/test/ASan builds; `ignore` in production. Requires `-lstdc++exp`. Kept out of moc-processed headers. |
| `std::expected` | `<expected>` | Used | `TResult<T>` / `SError` for fallible I/O. |
| `std::flat_map` | `<flat_map>` | Verified | Available for hot lookup tables. |
| `std::inplace_vector` | `<inplace_vector>` | Verified | Available for small bounded buffers. |
| `std::function_ref`, `std::move_only_function` | `<functional>` | Used | Used for cancellation/progress callbacks. |
| `std::print` / `std::println` | `<print>` | Used | CLI output in `main.cpp`. |
| C++26 `std::ranges::find` + string literals | `-std=c++26` | Note | Array-to-string equality requires `std::string_view("...")` instead of raw `"..."` char arrays. |

## Qt 6.12 Build Notes
- `qt_add_translations` in Qt 6.12 disallows combining `QM_FILES_OUTPUT_VARIABLE` with `RESOURCE_PREFIX`.
- `qt_add_qml_module` expects `OUTPUT_DIRECTORY` to end in the module URI path (`${CMAKE_CURRENT_BINARY_DIR}/Loaf`, `${CMAKE_CURRENT_BINARY_DIR}/M3Shapes`) for `qmllint`.
- `qmltyperegistrar` emits `#include <basename.hpp>` for `QML_NAMED_ELEMENT` headers; backend subdirectories are added to `PRIVATE` include directories on `loaf_backend` for generated registration files while source files use relative includes.
- `p7zip` 17.05 reads passwords from `/dev/tty` when a controlling terminal exists; `CArchiveService::runTool` detaches children via `QProcess::setChildProcessModifier([]() { ::setsid(); })` so passwords always come from `stdin` and never `argv`.

## Build-Time Benchmarks (`CCACHE_DISABLE=1`)
| Configuration | Clean Build | Incremental (`touch loaf_core.cpp`) |
|---|---:|---:|
| `debug` (No PCH) | 51.97 s | 6.41 s |
| `debug-pch` (With PCH) | 47.47 s | 2.27 s |

## Rust → C++ Test Traceability (186 / 186 ported & passing — 100%)

| Slice | Rust Module(s) | Rust Tests | C++ Qt Test Target(s) | Status |
|---|---|---:|---|---|
| 1 | *(New C++ skeleton)* | — | `CCoreSkeletonTest` | **Passing** |
| 2 | `main.rs`, `state.rs`, `theme.rs`, `util.rs`, `message.rs` | 30 | `CApplicationStartupTest` (8), `CSettingsStoreTest` (6), `CThemeEngineTest` (6), `CMessageAndUtilTest` (10) | **Passing** |
| 3 | `listing.rs`, `pane.rs`, `watcher.rs`, `size_totals.rs`, `native.rs` | 36 | `CDirectoryScannerTest` (16), `CFilePaneModelTest` (5+1), `CFolderWatcherTest` (1), `CSizeTotalsTest` (9), `CNativeAndShapesTest` (5) | **Passing** |
| 4 | `fsops.rs`, `trash.rs`, `core.rs` | 24 (+1 in Slice 5) | `CFileOperationsTest` (8), `CTrashServiceTest` (6), `CLoafCoreTest` (10+1) | **Passing** |
| 5 | `archive.rs` (6+1), `search.rs` (1), `apps.rs` (9), `xdg.rs` (3), `icons.rs` (4), `custom_icons.rs` (1), `drives.rs` (8), `info.rs` (3), `metadata.rs` (1), `portal/{uri,filters,request}.rs` (25) | 62 | `CArchiveServiceTest` (7), `CSearchServiceTest` (1), `CDesktopIntegrationTest` (12), `CIconResolverTest` (5), `CDriveManagerTest` (8), `CFileInfoProviderTest` (4), `CPortalServiceTest` (25) | **Passing** |
| 7 | `smb.rs` (13), `network.rs` (8), `rclone.rs` (2), `mtp.rs` (4), `mtp_ops.rs` (4), `selfupdate.rs` (3) | 34 | `CNetworkServiceTest` (23), `CMtpServiceTest` (8), `CSelfUpdateTest` (3) | **Passing** |
| **Total** | **All Rust unit test modules (removed)** | **186** | **23 Qt Test executables (186 ported + 2 new C++ tests)** | **100% Passing** |
