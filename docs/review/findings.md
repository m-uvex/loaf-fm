# Deduplicated Adversarial Findings Catalog (62 Findings)

Sorted strictly by severity (`blocker` → `high` → `medium` → `low` → `nit`) and priority (data loss & security > correctness/parity > lifetime/memory > concurrency > build/packaging > lazy-loading > rules > QML structure > perf > maintainability).

---

## Blockers (12)

### F-BLK-01 — `copyTree()` deletes pre-existing target directory/file on `EEXIST` (Data Loss)
- **Severity**: `blocker` | **Category**: `security`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_operation_runner.cpp:208-215`, `cpp/src/core/loaf_core.cpp:823-842`
- **Evidence**:
  ```cpp
  auto res = copyTreeInner(src, dst, monitor);
  if (!res.has_value())
      (void)removeTree(dst); // executes even when res.error().code == EErrorCode::AlreadyExists!
  ```
- **Impact**: If `dst` already exists (via concurrent race after `uniqueName()` or `CLoafCore::transfer()` with empty/unknown `resolution`), `open(..., O_EXCL)`/`mkdir()` fails with `EEXIST` and `copyTree()` immediately calls `std::filesystem::remove_all(dst)`, permanently destroying the pre-existing file or directory.
- **Suggested Fix**: Track `bool createdDst = false` inside `copyTreeInner` (or skip `removeTree(dst)` when `res.error().code == EErrorCode::AlreadyExists` and `dst` was not created by this call).

### F-BLK-02 — Cross-FS `movePath()` silently deletes special files (FIFOs, Unix sockets, device nodes)
- **Severity**: `blocker` | **Category**: `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_operation_runner.cpp:129-158, 260-263`
- **Evidence**: `copyTreeInner()` handles only `S_ISLNK`, `S_ISDIR`, `S_ISREG` and returns `{}` (success) for all other file types. Cross-FS `movePath()` calls `copyTree(src, dst, monitor)`, receives success, and calls `removeTree(src)`.
- **Impact**: Moving a directory containing FIFOs, sockets, or device nodes across filesystems silently deletes those entries from the source without copying them.
- **Suggested Fix**: Handle `S_ISFIFO` via `::mkfifo()` and return `std::unexpected(SError{EErrorCode::Unsupported, ...})` for unsupported special files so `movePath()` aborts before `removeTree(src)`.

### F-BLK-03 — `CLoafCore::undo()` / `redo()` abort on empty stack (`contract_assert` crash / UB in production)
- **Severity**: `blocker` | **Category**: `correctness` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:1124-1144`, `cpp/src/core/undo_stack.cpp:29-30, 76-77`
- **Evidence**:
  ```cpp
  void CLoafCore::undo() { const auto res = mUndoStack.undo(); ... } // no canUndo() check
  TResult<std::string> CUndoStack::undo() { contract_assert(!mUndo.empty()); auto entry = std::move(mUndo.back()); }
  ```
- **Impact**: Pressing Undo/Redo with an empty stack aborts the process in Debug/ASan (`contracts=enforce`) and dereferences `mUndo.back()` on an empty vector (UB crash) in Production (`contracts=ignore`).
- **Suggested Fix**: Check `if (!mUndoStack.canUndo()) return;` in `CLoafCore::undo()` (and `canRedo()` in `redo()`), and replace `contract_assert` in `CUndoStack` with returning `std::unexpected(SError::invalidArgument(...))`.

### F-BLK-04 — 24 thread-unsafe cross-thread `QPointer<T>` dereferences in `QtConcurrent::run` (UAF / Race)
- **Severity**: `blocker` | **Category**: `threading`, `lifetime` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:778-782, 903-908, 1046-1057, 1082-1086, 1099-1153`; `cpp/src/core/loaf_core.cpp:602-612, 627-634, 655-662, 679-687, 710-718, 739-746, 762-770, 792-804, 855-858, 905-921, 945-963, 981-1003, 1021-1027, 1163-1171, 1195-1203, 1262-1273, 1283-1303, 1603-1626, 1825-1831`
- **Evidence**: Worker lambdas check `if (!self) return;` and call `QMetaObject::invokeMethod(self, ..., Qt::QueuedConnection)` from `QThreadPool` threads while `~CFilePaneModel()` / `~CLoafCore()` can run concurrently on the GUI thread.
- **Impact**: `QPointer` is not thread-safe; closing a split pane or exiting while any background task finishes races with destruction, causing UAF inside `QCoreApplication::postEvent`.
- **Suggested Fix**: Use GUI-thread-owned `QFutureWatcher<T>` (parented to `this`) or post through a GUI-thread-only dispatcher object destroyed after `QThreadPool::waitForDone()`.

### F-BLK-05 — `CShareService` broken HTTP auth, response splitting, plaintext password, GUI-thread `readAll()` OOM & broken QML QR contract
- **Severity**: `blocker` | **Category**: `security`, `memory`, `parity` | **Status**: `verified`
- **Location**: `cpp/src/network/share_service.cpp:77-188`, `cpp/src/core/loaf_core.cpp:1659-1727`, `qml/ShareLinkDialog.qml:158-203`
- **Evidence**:
  1. `request.contains("X-Loaf-Password: " + mConfig.password)` (`share_service.cpp:163`) is non-constant-time, matches anywhere in the request (URL/body), accepts prefix bypass (`pw` matches `pw123`), and breaks across TCP packets.
  2. Unescaped `fname` in `Content-Disposition: attachment; filename="{}"` (`share_service.cpp:181`) permits HTTP response splitting via `\r\n`/`"`.
  3. `QByteArray body = file.readAll()` (`share_service.cpp:177`) loads multi-GiB files into RAM synchronously on the GUI thread (instant OOM; hangs forever on FIFOs).
  4. `sharePassword` read in plaintext from `0644`/`0666` `config.json` (`loaf_core.cpp:1668`); lifetime `mRequestCount` never resets (`share_service.cpp:155`); folders return 404; multi-file drops all but `paths.front()`; `cloudflared` lacks `PR_SET_PDEATHSIG` (orphans public tunnel on crash); `share_links_json()` omits `kind`/`label`/`qr` expected by `ShareLinkDialog.qml:158-203` (blank QR) and never wires `shareUrlChanged`/`shareStopped`.
- **Suggested Fix**: Implement proper buffered HTTP request parsing with max header size, constant-time auth + browser login/capability token, RFC 5987 sanitized headers, `S_ISREG` + 64 KiB chunked streaming via `bytesWritten`, per-minute sliding rate limiter, `PR_SET_PDEATHSIG`, folder streaming ZIP/HTML, and full QML `share_links_json` contract.

### F-BLK-06 — CLI path arguments completely ignored on startup + combined `--mini` broken
- **Severity**: `blocker` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/native_bridge.cpp:252-259`, `cpp/src/main.cpp:81-87`, `qml/main.qml:1254-1261`
- **Evidence**: `CNativeBridge::takePendingOpen()` returns `QVariantMap{{"paths", ...}, {"mode", ...}}`, whereas `qml/main.qml:1254-1261` iterates `pending.length` expecting a `QStringList` (on a JS object, `.length` is `undefined`). Verified live in the migration smoke test: `loaf --new-window /tmp/.../target` saved `"location": "/tmp/.../home"` instead of `target`! Additionally `main.cpp:81-87` comma-joins `startupMode` (`"mini,new-window"`), breaking `startupMode === "mini"` at `main.qml:1256`.
- **Impact**: `loaf /some/dir`, `loaf --new-window /some/dir`, and `loaf --mini --new-window` silently ignore passed paths/modes.
- **Suggested Fix**: Return `QStringList` from `takePendingOpen()` (matching Rust `cpp/native.cpp:309`) or update `main.qml:1254` to read `pending.paths`; store primary `startupMode` separately from `--new-window`.

### F-BLK-07 — `setApplicationFont` signature mismatch blows up entire UI font to 1.6×
- **Severity**: `blocker` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/native_bridge.cpp:401-408`, `qml/Theme.qml:421`
- **Evidence**: `Theme.qml:421` calls `NativeBridge.setApplicationFont(defaultFontFamily, fontWeight)` passing CSS weight `400` (matching Rust `cpp/native.cpp:448`). C++ `setApplicationFont(const QString& family, double factor)` interprets `400` as a scale factor and executes `std::clamp(400.0, 0.8, 1.6)` → **`1.6`**, multiplying the application's base `QFont` point size by 1.6× while discarding `fontWeight`.
- **Impact**: Explains why 100% text scaling appeared dramatically oversized; breaks font-weight customization completely.
- **Suggested Fix**: Restore the Rust signature `setApplicationFont(const QString& family, int weight)` and apply `QFont::setWeight(static_cast<QFont::Weight>(std::clamp(weight, 100, 900)))` without mutating point size.

### F-BLK-08 — XDG Desktop Portal file filtering 100% broken (hides ALL files) + `--portal` exits prematurely
- **Severity**: `blocker` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:855-866`, `cpp/src/desktop/portal_service.cpp:549`, `cpp/src/desktop/native_bridge.cpp:150-182, 458-464`, `qml/PickerWindow.qml:188`
- **Evidence**: `portal_service.cpp:549` emits `"patterns": [["glob", "*.png"]]`. `set_picker_rules()` calls `v.toString()` on each `QJsonArray`, yielding `""`; `fnmatchGlob("", name)` rejects every file. **Reproduced live** via `test_model_tester`: with `subdir/`, `photo.png`, `notes.txt` and `patterns: [["glob","*.png"]]`, `item_count = 1`, `found photo.png = false`. `CMimeFilterMatcher` is 100% dead code. Also `--portal` omits `QGuiApplication::setQuitOnLastWindowClosed(false)` (exits after first dialog), ignores `registerService()` return value, and drops X11 `fromWinId()` transient parenting.
- **Impact**: Any app using Loaf's XDG FileChooser portal with a file filter sees empty folders; `--portal` daemon dies after one dialog.
- **Suggested Fix**: Parse 2-element `[kind, value]` arrays in `set_picker_rules()`, wire `CMimeFilterMatcher` for `"mime"` entries, set `setQuitOnLastWindowClosed(false)` and check `registerService()` in `--portal` mode, and restore X11 `fromWinId()` transient parenting.

### F-BLK-09 — `org.freedesktop.FileManager1` never decodes `file://` URIs
- **Severity**: `blocker` | **Category**: `parity`, `security` | **Status**: `verified`
- **Location**: `cpp/src/desktop/native_bridge.cpp:55-84, 163-168, 261-265`, `qml/main.qml:1201-1209`
- **Evidence**: `CFileManager1Adaptor::ShowFolders`/`ShowItems`/`ShowItemProperties` pass raw D-Bus `file://...` URIs straight into `queueOpen()` without decoding via `portal::fileUriToPath()`. `main.qml:1207` passes `"file:///..."` to `core.get_item_info()`, which calls `lstat("file:///...")` → `exists: false` and silently drops the request. Both D-Bus adaptors are also registered on `this` instead of separate host QObjects per path, and `setApplicationIdentity` (`native_bridge.cpp:196`) hardcodes `"Loaf"` ignoring `--class`.
- **Impact**: Browser/app "Show in folder" (`FileManager1`) fails silently for every file.
- **Suggested Fix**: Decode and validate `file://` URIs (rejecting non-local hosts and `%00`) in `CFileManager1Adaptor` and `CLoafAppAdaptor::Open`, register adaptors on distinct host QObjects, and honor `--class`.

### F-BLK-10 — CI build & lint broken (`-Wshadow` fails `-Werror`, `all_qmllint` fails exit 255, `actions/checkout@v7`)
- **Severity**: `blocker` | **Category**: `build`, `rules` | **Status**: `verified`
- **Location**: `cpp/src/graphics/throughput_graph_item.cpp:53:26`, `.github/workflows/ci.yml:19, 28`, `.qmllint.ini:71`
- **Evidence**:
  - Clean debug & production builds emit `throughput_graph_item.cpp:53:26: warning: declaration of 'd' shadows a member of 'loaf::CThroughputGraphItem' [-Wshadow]` → fails `ci` preset (`-Werror`).
  - `cmake --build --preset debug --target all_qmllint` exits with code **255** and emits **2,477** diagnostics (`2,429` `[unqualified]` errors, `39` `[missing-property]`, `2` `[id-shadows-member]`, `2` `[attached-property-reuse]`, `2` `[Quick.layout-positioning]`, `3` var-hoisting).
  - `.github/workflows/ci.yml:19` specifies `uses: actions/checkout@v7` (non-existent; `release.yml`/`nightly.yml` use `v4`).
- **Impact**: GitHub Actions CI cannot pass.
- **Suggested Fix**: Rename local `d` in `throughput_graph_item.cpp:53`, change `ci.yml:19` to `actions/checkout@v4`, and fix unqualified QML lookups (see Phase 9 singleton/bound refactor) so `all_qmllint` passes cleanly.

### F-BLK-11 — Packaging & installer broken (`DESTDIR` `--prefix /usr`, `install.sh`, `loaf-run`, Nix→non-Nix `patchelf`)
- **Severity**: `blocker` | **Category**: `build` | **Status**: `verified`
- **Location**: `CMakeLists.txt:427-431`, `install.sh:33-37, 421-436, 494-495, 549-550`, `packaging/assets/loaf-run:4`, `packaging/build-packages.sh:30, 45`, `.github/workflows/{release,nightly}.yml`
- **Evidence**:
  - Verified live: `DESTDIR=/tmp/.../stage cmake --install build/production --prefix /usr` installs `/usr/bin/loaf` while writing `Exec=/usr/local/bin/loaf --portal` into `org.freedesktop.impl.portal.desktop.loaf.service` because `${CMAKE_INSTALL_FULL_BINDIR}` is expanded at configure time.
  - `install.sh:549-550` shifts `--system` without setting `SYSTEM_INSTALL=1`; lines `421-436` fall back to `./Cargo.toml` + `cargo build --release`; lines `33-37` have ANSI colon typos (`38;5:38m`).
  - `packaging/assets/loaf-run:4` navigates to `..` from tarball root, looking for `../bin/loaf` instead of `./bin/loaf`.
  - `build-packages.sh:45` strips rpath/interpreter from a Nix-built glibc 2.44 / GCC 16 (`GLIBCXX_3.4.35+`) / Qt 6.12 binary and packages it into `.deb`/`.rpm`/`.pkg.tar.zst` claiming `libc6 (>= 2.38)`, which fails to launch on Ubuntu 24.04 (`libc6 2.39`, GCC 13).
- **Suggested Fix**: Generate the D-Bus service using `CMAKE_INSTALL_PREFIX` or `install(CODE ...)` / distro-configured `-DCMAKE_INSTALL_PREFIX=/usr`; fix `install.sh` (`--system`, CMake build fallback, ANSI `;`) and `loaf-run`; build distro packages inside target distro containers (or ship a self-contained AppImage/Nix bundle with bundled libs).

### F-BLK-12 — Missing `WheelEventFilter`, broken paste-as-link (`ENOENT`), and broken Open-as-Admin
- **Severity**: `blocker` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/native_bridge.cpp:448-456`, `cpp/src/core/loaf_core.cpp:261-272, 834-835, 1488-1503`, `cpp/src/core/core_helpers.cpp:239-249`, `cpp/src/fs/file_operation_runner.cpp:314`, `qml/main.qml:579-608, 771`
- **Evidence**:
  1. `WheelEventFilter` was never ported (`cancelScrollAnimation()` is `{}`): `spacePressed`/`spaceReleased`/`ctrlScroll` are never emitted (breaking Space Quick Look, Ctrl+Scroll zoom, smooth scroll), and `dropMouseButtons()` reads live released buttons at drop time (breaking external RMB drop menu).
  2. `CLoafCore::transfer(..., "link", ...)` unconditionally calls `replaceWithLink()` which calls `::rename(dst, old)` — failing with `ENOENT` whenever `target` does not already exist.
  3. `CLoafCore::open_as_admin()` writes `{"adminFontFamily":...}` instead of `CSettingsStore::buildAdminSnapshot()` (rejected by `parseAdminSnapshot()` for missing `"version": 1`), `imported_admin_font_*()` reads `CSettingsStore::get` instead of `importedAdminSnapshot()`, and `buildAdminCommand()` omits `WAYLAND_DISPLAY`/`DISPLAY`/`XDG_RUNTIME_DIR`/`XAUTHORITY` (stripped by `pkexec`) and `--` before `dir`.
- **Suggested Fix**: Port `WheelEventFilter` and drag-button tracking from Rust `cpp/native.cpp:161-884`; use `create_symlink()` when `!exists` in `transfer("link")`; use `buildAdminSnapshot()`, read `importedAdminSnapshot()`, and forward display env vars + `--` in `buildAdminCommand()`.

---

## High Severity (22)

### F-HI-01 — Uncaught `std::filesystem::filesystem_error` on GUI and worker threads (Permanent `CSizeLane` livelock & aborts)
- **Severity**: `high` | **Category**: `correctness`, `threading` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:429, 585`; `cpp/src/fs/size_totals.cpp:63, 248`; `cpp/src/fs/search_service.cpp:95`; `cpp/src/fs/file_operation_runner.cpp:146`; `cpp/src/fs/trash_service.cpp:400, 491`; `cpp/src/fs/archive_service.cpp:408`; `cpp/src/desktop/{desktop_integration,file_info_provider,icon_resolver}.cpp`; `cpp/src/core/{core_helpers,startup}.cpp`
- **Evidence**: Throwing `exists()`/`is_directory()` on GUI thread (`loaf_core.cpp:429,585`), plus 15 range-for `directory_iterator` loops (C++ `++it` throws even when the iterator was constructed with `ec`). In `size_totals.cpp:63`, an uncaught exception exits `QtConcurrent::run` without clearing `state->inFlight = false`, permanently wedging `CSizeLane`; in `search_service.cpp:95`, it leaves `mLoading = true` forever.
- **Suggested Fix**: Pass `ec` to all `exists`/`is_directory`, iterate manually with `it.increment(ec)`, and reset `inFlight` via a RAII scope guard.

### F-HI-02 — Data races: `static QMimeDatabase` across thumbnail workers + permanent `gShutdown` + TSan-verified stack `cv` race in `test_size_totals.cpp`
- **Severity**: `high` | **Category**: `threading` | **Status**: `verified`
- **Location**: `cpp/src/desktop/thumbnail_provider.cpp:151, 314-315, 437-446`; `cpp/tests/test_size_totals.cpp:179-188`
- **Evidence**:
  - `thumbnail_provider.cpp:314` shares `static QMimeDatabase mimeDb;` (reentrant, not thread-safe) across 2 worker threads; `gShutdown` is set `true` in `~CThumbnailProvider()` and never reset (breaks subsequent instances) and misses `gInflightDone.wakeAll()`.
  - **Verified live under TSan**: `WARNING: ThreadSanitizer: data race` at `test_size_totals.cpp:188` (`pthread_cond_destroy` on main thread stack) vs `test_size_totals.cpp:179` (`pthread_cond_broadcast` on thread T2 after unlocking mutex).
- **Suggested Fix**: Use stack/thread-local `QMimeDatabase`, per-instance `std::shared_ptr<std::atomic<bool>>` + `wakeAll()` in `CThumbnailProvider`, and call `cv.notify_all()` under lock (or join/wait properly) in `test_size_totals.cpp`.

### F-HI-03 — Global `QThreadPool` starvation, missing shutdown `waitForDone()`, uncancelled ops in `~CLoafCore()`, unguarded `this` in `computeChecksums`
- **Severity**: `high` | **Category**: `threading`, `lifetime` | **Status**: `verified`
- **Location**: `cpp/src/main.cpp:104`, `cpp/src/core/loaf_core.cpp:179` (+ 25 `QtConcurrent::run(QThreadPool::globalInstance(), ...)` sites), `cpp/src/desktop/native_bridge.cpp:423-446`
- **Evidence**: Multi-GiB copies, archives, `computeChecksums`, `udisksctl`/`lsblk` (`waitForFinished(-1)`), and directory scans all share `QThreadPool::globalInstance()`. `~CLoafCore() = default;` never sets `cancelFlag` on `mActiveOps`; `main()` never calls `waitForDone()`. `computeChecksums` captures raw `this`, has no cancel, hangs on FIFOs, and ignores `file.read() < 0`.
- **Suggested Fix**: Separate interactive vs. bulk `QThreadPool`s, cancel all ops in `~CLoafCore()`, call `waitForDone()` before `main()` exits, verify `S_ISREG` + `file.error()` in `computeChecksums`.

### F-HI-04 — `CFolderWatcher` / `CDeviceWatcher` fd-close-before-`QSocketNotifier` bug + `IN_Q_OVERFLOW` dropped + `forceOverdue` dead code + dead `CDeviceWatcher`
- **Severity**: `high` | **Category**: `lifetime`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/folder_watcher.hpp:39-46, 65-69`, `cpp/src/fs/folder_watcher.cpp:29-30, 44, 69, 102-117, 119-156`
- **Evidence**:
  1. `CScopedFd mInotifyFd` is destroyed before `~QObject()` deletes child `QSocketNotifier* mNotifier`, causing `epoll_ctl(DEL)` on a closed/recycled fd.
  2. `if (ev.wd == expectedWd && (ev.mask & IN_IGNORED) == 0)` drops `IN_Q_OVERFLOW` (`ev.wd == -1`); `IN_IGNORED` leaves stale `mWatchDescriptor`; `ENOSPC`/`EMFILE` silently ignored.
  3. `if (!forceOverdue) return; return;` makes `forceOverdue` dead code.
  4. `CDeviceWatcher` is never instantiated in `CLoafCore` (Drives sidebar relies on 15s polling instead of hotplug events).
- **Suggested Fix**: `delete mNotifier` before closing `mInotifyFd`; treat `IN_Q_OVERFLOW` as relevant and reset `mWatchDescriptor = -1` on `IN_IGNORED`; fix `forceOverdue`; instantiate `CDeviceWatcher` in `CLoafCore`.

### F-HI-05 — Archive security & correctness defects (`extractMember` traversal, root `tar` setuid, missing `--force-local`, no bomb cap, broken encrypted extract)
- **Severity**: `high` | **Category**: `security`, `parity` | **Status**: `verified`
- **Location**: `cpp/src/fs/archive_service.cpp:143-165, 180-204, 245, 255-300, 314-441`, `cpp/src/core/loaf_core.cpp:1160, 1214-1216`
- **Evidence**:
  1. `extractMember()` (`archive_service.cpp:365,387`) does `destDir / member` without rejecting absolute paths or `..` (`destDir / "/etc/passwd"` returns `/etc/passwd`!).
  2. `tar -xf` (confirmed live by `strace`) omits `--no-same-owner --no-same-permissions` (restores setuid/root ownership in Admin mode) and `--force-local` (archive names with `:` invoke `rsh`/`ssh`).
  3. No symlink-escape check after extract, no decompression bomb size/count cap, unbounded `stdout` buffering, `setsid()` + `proc.kill()` orphans `gzip`/`xz`/`zstd` children on cancel, partial archive left on compress fail, `extractMember` 7z passes `-p` (empty password!), `zip -r` omits `-y` and `--` before archive, `cpio`/`unzip`/`unrar`/`tar -I zstd` missing, `loaf_core.cpp:1160` produces `.zip_encrypted`, `loaf_core.cpp:1215` never emits `password_required`.
- **Suggested Fix**: Validate relative/canonical `member` inside `destDir`; add `--force-local --no-same-owner --no-same-permissions` to `tar`; audit extracted symlinks; cap uncompressed size & stdout; kill `-proc.processId()`; wire `NeedPassword` → `password_required` and map `zip_encrypted` → `.zip`.

### F-HI-06 — `CPortalService::finishRequest()` `UnregisterTree` D-Bus DoS + `queueOpen()` overwrites rapid invocations
- **Severity**: `high` | **Category**: `security`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/portal_service.cpp:356-392, 408-412, 663-664, 843`; `cpp/src/desktop/native_bridge.cpp:252-265`
- **Evidence**: `normalizeRequest` only checks `handle->starts_with('/')`; `finishRequest()` calls `bus.unregisterObject(handle, QDBusConnection::UnregisterTree)`. Passing `"/"` or `"/org/freedesktop/portal/desktop"` unregisters the entire FileChooser portal! Also `fileUriToPath()` allows `%00`, `resultsFromJson()` double-encodes `file://`, and `queueOpen()` overwrites single `mPendingPaths`/`mPendingMode` on rapid launches.
- **Suggested Fix**: Require `handle` to match `/org/freedesktop/portal/desktop/request/<sender>/<token>`, use `UnregisterNode`, cap `mPending`, reject `%00`, and queue pending opens in a FIFO list with allowlisted `mode`.

### F-HI-07 — `writeAtomic()` lacks `fsync()` & writes `0644`/`0666` perms; `CCustomIconStore` deletes arbitrary `/` paths
- **Severity**: `high` | **Category**: `security`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/core/util.cpp:193-225`, `cpp/src/desktop/icon_resolver.cpp:633-634, 685-686, 730-731`
- **Evidence**: Live migration run showed `config.json` rewritten with `-rw-rw-rw-` (`0666`, world-writable in sandbox umask; `0644` normally — leaking `sharePassword` and `visits.json`). `writeAtomic()` uses `std::ofstream` without `O_EXCL|O_NOFOLLOW`, `0600` mode, `fsync(fd)`, parent dir `fsync`, or `close()` error check. `CCustomIconStore` runs `if (old->starts_with('/')) std::filesystem::remove(*old, ec)` without verifying `*old` is inside `customIconsDir()`.
- **Suggested Fix**: Rewrite `writeAtomic()` with `open(..., O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC, 0600)` + `write` loop + `fsync` + checked `close` + `rename` + dir `fsync`; enforce canonical containment in `customIconsDir()` before deleting.

### F-HI-08 — File-ops TOCTOU, symlink, and cleanup defects
- **Severity**: `high` | **Category**: `security`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_operation_runner.cpp:97, 113, 140-151, 168-202, 245-253, 356-389`; `cpp/src/core/loaf_core.cpp:1061-1063`; `cpp/src/core/core_helpers.cpp:184`
- **Evidence**: `copyFile` omits `O_NOFOLLOW` and ignores `close()` error; `movePath` uses raw `::rename` (TOCTOU overwrite) + uncancellable $O(N)$ `measureDetailed()` after same-FS rename; `isInside(inner, outer)` only canonicalizes `parent_path()` (bypassed when `outer` is a symlink to dir → copy-into-self loop); `chmod(subdir, 0555)` breaks `removeTree` cleanup on failure; `create_file` follows dangling symlinks via `std::ofstream`; `stagingName`/`uniqueName` treat `EACCES`/`ENAMETOOLONG` as non-existent; xattrs/hardlinks/sparse holes not preserved on fallback.
- **Suggested Fix**: Use `O_NOFOLLOW` + `O_CREAT|O_EXCL`, check `close()`, use `renameNoReplace`, canonicalize `outer` fully in `isInside`, apply read-only dir modes post-order, check `errno == ENOENT`.

### F-HI-09 — Trash safety & external-mount symlink regressions
- **Severity**: `high` | **Category**: `correctness`, `parity` | **Status**: `verified`
- **Location**: `cpp/src/fs/trash_service.cpp:36-62, 156-182, 223-251, 366, 379, 457-495`
- **Evidence**: `reserveInfo` leaks 0-byte `.trashinfo` on `write()` failure; `trash()` uses raw `::rename` instead of `renameNoReplace`; `emptyIn()` wipes all `info/*` even when `removeTree(files/*)` fails (orphaning disk files); `trash_service.cpp:366` uses `std::filesystem::relative(abs, *topdir)` which resolves symlinks (breaking external-mount symlinks); `ownedRealDir` skips `0700` mode check; `decodePath` allows `%00`; `directorysizes` not updated; trashing a mountpoint itself creates `.Trash-$uid` inside it; 246–255 byte filenames fail `ENAMETOOLONG`.
- **Suggested Fix**: Unlink `infoPath` on write error, use `renameNoReplace`, remove `.trashinfo` per successfully deleted file, use lexical `strip_prefix` instead of `relative()`, enforce `0700`, reject `%00` and `abs == *topdir`.

### F-HI-10 — `CFilePaneModel` GUI-thread `fnmatchGlob` ReDoS, missing metadata generation guard, and omitted `Mtp` scan
- **Severity**: `high` | **Category**: `correctness`, `perf`, `memory` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:70-114, 894-918, 1104-1147`
- **Evidence**: Recursive `globMatchRec()` causes $O(2^N)$ GUI freeze on patterns like `*a*a*a*a*a*b`; `startMetadataExtraction()` has no generation token (stale dir overwrites current dir) and `mEntryMeta` is never cleared when extra columns turn off; `startScan()` omits `ELocationKind::Mtp` completely.
- **Suggested Fix**: Reuse the iterative linear-space glob matcher from `portal_service.cpp:241`; add generation check + clear `mEntryMeta` on nav/column clear; implement `ELocationKind::Mtp` scan branch.

### F-HI-11 — `CUndoStack` permanent deletion on copy-undo, partial-failure stack corruption, cyclic rename failure, GUI blocking
- **Severity**: `high` | **Category**: `correctness`, `threading` | **Status**: `verified`
- **Location**: `cpp/src/core/undo_stack.cpp:29-120`, `cpp/src/core/loaf_core.cpp:1124-1144`
- **Evidence**: Undoing `SUndoCopy` calls `removeTree(dst)` (permanent delete bypassing Trash, without checking if user edited `dst`); `entry` is popped before looping, so partial failure discards the whole entry; `SUndoRename` loops `renameNoReplace` instead of `batchRenamePairs` (fails cyclic `a <-> b`); `CLoafCore::undo()`/`redo()` run synchronously on the GUI thread.
- **Suggested Fix**: Run undo/redo asynchronously via `beginOp`/`endOp`, trash (or verify unchanged mtime/inode before removing) `SUndoCopy` targets, use `batchRenamePairs`, and preserve unexecuted items on partial failure.

### F-HI-12 — Synchronous GUI-thread blocking I/O & subprocesses (startup `gsettings`, `quickLook`, `setPermissions`, `gio`, `search` remote mounts)
- **Severity**: `high` | **Category**: `threading`, `perf`, `rules` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:156-174, 308-313, 429, 585, 1071, 1233-1242, 1324-1379, 1685`; `cpp/src/desktop/file_info_provider.cpp:223-336, 457-500`; `cpp/src/desktop/icon_resolver.cpp:283, 304`; `cpp/src/fs/search_service.cpp:25-50`
- **Evidence**: **`strace`-verified on startup**: `CLoafCore()` spawns 2 synchronous `gsettings` subprocesses (`color-scheme` and `icon-theme`) plus synchronous `exists()`/`is_directory()` on all GTK bookmarks & up to 200 visited dirs (hangs on offline NFS/SMB). `quickLook()` hangs GUI on FIFOs and runs sync archive listing; `setPermissions()` strips dir `+rx` before recursing (fails `EACCES`) on GUI thread; `gioSetIcon` blocks up to 6s on GUI thread; `CSearchService::excludedDevices()` calls `::lstat()` on every remote mount in `/proc/self/mounts` (hangs any search when an unrelated NFS/SMB mount is stale).
- **Suggested Fix**: Move startup probes (`gsettings`, bookmark/visit checks, `cloudflared` lookup), `quickLook`, `setPermissions` (post-order with `openat(O_NOFOLLOW)`+`fchmod`), `gioSetIcon`, and `create_from_template` off the GUI thread; parse `major:minor` from `/proc/self/mountinfo` in `excludedDevices()` without calling `lstat()`.

### F-HI-13 — Advertised subsystems stubbed out or unwired dead code (MTP, Games/Bookshelf, KDE Connect, rclone, Self-Update, Network/SMB, `secret-tool`, live i18n)
- **Severity**: `high` | **Category**: `parity`, `maintainability` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:245-250, 702, 1527-1657, 1728-1748`; `cpp/src/fs/file_pane_model.cpp:841-882`; `cpp/src/network/mtp_service.cpp`; `cpp/src/desktop/self_update_service.cpp`; `cpp/src/desktop/native_bridge.cpp:231`
- **Evidence**: `CMtpService`, `CSelfUpdateService`, `CMimeFilterMatcher`, `CDeviceWatcher`, and SMB/rclone parsers in `network_service.cpp:452-669` have **0 production callers**. `CLoafCore` stubs `preview_mtp`, `recent_games_json`, `rclone_context`/`rclone_action`, `ignore_smb_server`, `update_status_json`/`start_update`; `connect_network` & `unlock_drive` ignore `password`/`remember`; `set_language()` never calls `applyLanguage(..., mEngine)` (`languages.json` uses `"value"` vs code's `"code"`).
- **Suggested Fix**: Either wire these implemented services into `CLoafCore`/`CDriveManager`/`CFilePaneModel` to restore 0.5.1 parity, or explicitly remove unsupported features from UI, `README.md`, and dead-code modules.

### F-HI-14 — Five Rust 0.5.1 → C++ on-disk & IPC incompatibilities break user upgrades
- **Severity**: `high` | **Category**: `parity` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:158, 276, 321, 333, 376, 542, 563, 1849`; `cpp/src/desktop/native_bridge.cpp:279, 316`
- **Evidence**: (1) Rust stored sidebar order/hidden/overrides under `"placesConfig"` vs C++ `"hiddenPlaces"`/`"placeOrder"`; (2) Rust & C++'s own allowlist use `"pcName"` vs `loaf_core.cpp` `"pcCustomName"`; (3) Legacy `"smbProfiles"` → `"networkProfiles"` migration dropped; (4) `application/x-loaf-files` clipboard MIME changed from `file://` URIs to raw paths; (5) `pc` place path changed from `""` to `"pc://"`.
- **Suggested Fix**: Read/write `"placesConfig"` and `"pcName"` (migrating any C++-era keys), restore `smbProfiles` migration, and use `file://` URIs in `application/x-loaf-files`.

### F-HI-15 — Custom icons broken in FilePane (`get` vs `spec`), ListView column width bug, and invisible Type column
- **Severity**: `high` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:176-177, 349-352`, `qml/FilePane.qml:2437, 2585, 2599`
- **Evidence**: (1) `CustomIconRole` calls `CCustomIconStore::get(e.path)` (image file path) instead of `spec(e.path)` (JSON glyph spec), causing `JSON.parse()` `SyntaxError` at `FilePane.qml:2437` and hiding glyph icons; (2) `FilePane.qml:2585` reads `modelData.key` where `modelData` is a `string` (confirmed by `qmllint [missing-property]`), forcing all extra columns to 120px; (3) `FilePane.qml:2599` colors `"type"` with `theme.outlineAlpha(theme.outline)` → `"transparent"` when `showOutlines === false`.
- **Suggested Fix**: Return `CCustomIconStore::spec()` in `CustomIconRole` (and serve `get()` via `thumb_id`); pass `modelData` directly to `pane.colWidth(modelData)`; use `theme.textMuted` for the Type column.

### F-HI-16 — Bookshelf & Grouped Grid 100k-dir OOM and virtualization destruction + `selectAll()` JSON storm
- **Severity**: `high` | **Category**: `memory`, `lazy-load`, `perf` | **Status**: `verified`
- **Location**: `qml/FilePane.qml:33-36, 139, 356-415, 475, 498-505, 1788-2004, 2755-2779`
- **Evidence**: Bookshelf calls `JSON.parse(paneEngine.items_json_slice(0, paneEngine.item_count))` (~300 MB V4 heap on 100k dirs) and feeds all 100k items into an unvirtualized `Flow { Repeater }` (~3.5M items!). Grouped Grid rebuilds 100k-element JS tables on every width/data change and calls `JSON.parse(items_json_slice)` + `Repeater` inside every scrolled row delegate (defeating `reuseItems: true`). `selectAll()` round-trips 100k paths C++→JSON→JS→JSON→C++.
- **Suggested Fix**: Move selection set, grouped-grid row projection, and bookshelf partitioning into C++ `QAbstractListModel`s; never instantiate an unvirtualized `Repeater` over directory items.

### F-HI-17 — Never-unloaded `PCView` (with hidden 60fps `UsageBar` shaders) & `SettingsView` `warmTimer` retain +56 MiB / +3,988 QObjects
- **Severity**: `high` | **Category**: `lazy-load`, `memory`, `perf` | **Status**: `verified`
- **Location**: `qml/main.qml:32, 283, 3012, 4052, 4081`; `qml/components/UsageBar.qml:29-33`; `qml/SettingsView.qml:68-82`; `qml/settings/NetworkTab.qml:215-224`
- **Evidence**: **Verified live in Soak S3**: after 500 dialog/view open-close cycles + 2.5s cooldown, live count rose from `1,017 QObjects / 392 QQuickItems / 103.5 MiB` to **`5,005 QObjects (+3,988) / 2,011 QQuickItems (+1,619) / 159.5 MiB (+56.0 MiB)`**. `pcOpened` never resets (even right-clicking a sidebar drive permanently instantiates `PCView`), `UsageBar.qml:29` ticks `NumberAnimation on phase` without checking `root.visible`, and `SettingsView.qml:72` `warmTimer` forcibly loads all 11 tabs within 2.75s.
- **Suggested Fix**: Add an unload timer to `PCView` (and decouple sidebar drive menus from `pcView`), gate `UsageBar` and `NetworkTab` animations on `visible`, and remove `SettingsView`'s `warmTimer`.

### F-HI-18 — 100k-dir anon RSS (+83.6 MiB) never returned to OS + unbounded caches & expired share leak
- **Severity**: `high` | **Category**: `memory`, `lifetime` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:894-918`; `cpp/src/desktop/thumbnail_provider.cpp:245-383`; `cpp/src/desktop/icon_resolver.cpp:107, 488`; `cpp/src/core/loaf_core.cpp:1665-1692`
- **Evidence**: **Verified live in Soak S4**: opening a 100k-file dir raised anon RSS by `+83.6 MiB` (`151.0 → 234.6 MiB`); navigating away to an empty dir freed only `56 KB` (`234.5 MiB` retained). Similarly S7 retained `+12.5 MiB` after 10k files were deleted. Additionally, `~/.cache/thumbnails/` disk cache, `gIconCache`, `mEntryMeta`, and expired `CShareService` entries in `mActiveShares` (never listening to `shareStopped`) have no eviction/bounds.
- **Suggested Fix**: Call `malloc_trim(0)` (guarded `#ifdef __GLIBC__`) when leaving large directories (>5k entries) or hiding the window; cap thumbnail disk cache (LRU/MB), `gIconCache` (LRU, e.g. 2,048 entries), clear `mEntryMeta` on navigation, and connect `shareStopped` → erase + `deleteLater()`.

### F-HI-19 — Shader & custom scene-graph defects (premultiplied alpha, frozen `RoundedImage`, software backend bypass, `MaterialShapes` race, missing `geometryChange()`)
- **Severity**: `high` | **Category**: `graphics`, `threading` | **Status**: `verified`
- **Location**: `shaders/circular_progress.frag:40`; `qml/shaders/RoundedImage.qml:35-39`; `qml/Theme.qml:209-213`; `qml/components/UsageBar.qml:72`; `cpp/m3shapes/shapes.cpp:379-388`; `cpp/src/graphics/{qr_code_item,selection_overlay_item,throughput_graph_item}.{hpp,cpp}`
- **Evidence**:
  1. `circular_progress.frag:40` outputs straight `trackColor`/`activeColor` instead of premultiplied alpha (`vec4(c.rgb * c.a, c.a)`).
  2. `RoundedImage.qml:35` sets `ShaderEffectSource { live: false }` with no `scheduleUpdate()` on resize/cached source change (stretches inside animated `GameLaunchCarousel`).
  3. Setting `lowPowerSetting === "off"` under `QT_QUICK_BACKEND=software` activates `ShaderEffect`s; callers pass `!theme.animate` so "Reduce Motion" disables rounded corners and progress arcs.
  4. `MaterialShapes::get()` accesses unsynchronized `static std::unordered_map` from per-window render threads (`main.qml` + `PickerWindow.qml`).
  5. `CQrCodeItem`, `CSelectionOverlayItem`, `CThroughputGraphItem` omit `geometryChange()` → `update()`.
- **Suggested Fix**: Premultiply alpha in `circular_progress.frag`; call `scheduleUpdate()` on resize/source change in `RoundedImage`; gate shaders on `GraphicsInfo.api === GraphicsInfo.Software || theme.lowPower`; protect `MaterialShapes::get()` with a mutex (or `std::call_once` pre-built array); override `geometryChange()`.

### F-HI-20 — Additional security vulnerabilities (`scanAppDir` stack overflow, bookmark injection, `curl` arg/scheme injection, image decode DoS, URI/`..` traversal)
- **Severity**: `high` | **Category**: `security` | **Status**: `verified`
- **Location**: `cpp/src/desktop/desktop_integration.cpp:116-136, 1250-1257`; `cpp/src/core/loaf_core.cpp:1453-1469`; `cpp/src/desktop/self_update_service.cpp:79-142`; `cpp/src/desktop/thumbnail_provider.cpp:249, 317-326, 365, 386`; `cpp/src/network/network_service.cpp:225-271`; `cpp/src/network/mtp_service.cpp:302-313`
- **Evidence**: `scanAppDir()` follows symlink loops with no depth/inode guard; `renameBookmark()` allows `\r\n` injection; `run_custom_command("vlc %f", path)` passes literal `"%f"`; `CSelfUpdateService::installFile()` accepts `file://` and omits `--proto =https --` on bare `"curl"`; `CThumbnailProvider` sets no `QImageReader::setAllocationLimit()` or max dimensions; `CNetworkService::buildUri()` allows `@`/`/`/`?`/`#` injection and unbracketed IPv6; `CMtpService::sanitizeFilename("..")` returns `".."`.
- **Suggested Fix**: Guard `scanAppDir` with visited `(dev, ino)` + max depth; strip `\r\n` in bookmarks; expand `%f`/`%u`; enforce `https://` + `--proto =https --tlsv1.2 --` in `curl`; cap `QImageReader` allocation (32–64 MiB) & dimensions; validate hosts in `buildUri()`; reject `.`/`..` in `sanitizeFilename()`.

### F-HI-21 — QML AOT compilation (`qmlsc`) defeated across 60/63 files + 56/63 fail `qmlformat` + keyboard accessibility broken
- **Severity**: `high` | **Category**: `rules`, `perf`, `a11y` | **Status**: `verified`
- **Location**: `qml/` (60 of 63 files), `.qmllint.ini:12`, `qml/components/{LoafButton,LoafSwitch,LoafSlider,LoafSelect,TopIconButton}.qml`
- **Evidence**: Only 3/63 QML files declare `pragma ComponentBehavior: Bound`; 209 `property var`s + 2,431 unqualified lookups produce **4,144** `[compiler]` AOT failures when `CompilerWarnings` is enabled (contradicting `README.md:34`). `qmlformat` differs on **56/63** files. Across 24,543L of QML, there are **0 `KeyNavigation.*`**, **0 `FocusScope`**, and only **7 `activeFocusOnTab: true`**; primary custom controls inherit plain `Item` without Tab focus or keyboard activation.
- **Suggested Fix**: Make `Theme`/`AppSettings`/`KeymapRegistry`/`LoafFormat` singletons, enable `pragma ComponentBehavior: Bound`, replace `var` with typed properties, add `qmlformat` to `format_check`, and implement `activeFocusOnTab`, `Keys`, focus rings, and `Accessible` properties on all interactive controls.

### F-HI-22 — Test traceability inaccuracies, trivially-true tests, 2 surviving mutations, and zero coverage on high-risk runtime modules
- **Severity**: `high` | **Category**: `tests`, `maintainability` | **Status**: `verified`
- **Location**: `docs/porting-notes.md:40-50`, `cpp/tests/test_file_pane_model.cpp:54-64`, `cpp/tests/test_theme_engine.cpp`, `cpp/tests/test_trash_service.cpp`, `cpp/tests/test_folder_watcher.cpp`
- **Evidence**: Rust `2afbca6` has **167** tests (not 186); `docs/porting-notes.md` falsely claims `CThemeEngineTest (6)` (actually 4; 5/6 `theme.rs` tests dropped/replaced). `test_file_pane_model.cpp:54-64` never calls `set_picker_rules()` (missing `F-BLK-08`). Live mutation spot-checks: **M3** (skip `encodePath` in `.trashinfo`) and **M5** (skip `inotify_rm_watch` on `unwatch()`) **SURVIVED**. Zero unit tests exist for `CShareService`, `CNativeBridge`, `CThumbnailProvider`, `CLoafCore` async ops, `CDeviceWatcher`, or tab-close/shutdown teardown.
- **Suggested Fix**: Fix traceability table, replace trivial tests with real integration tests, add `.trashinfo` percent-encoding and `unwatch()` leak tests, and add unit suites for `CShareService`, `CNativeBridge`, `CThumbnailProvider`, `CUndoStack` (all op kinds), and lifecycle teardown.

---

## Medium Severity (18)

### F-MED-01 — `CFilePaneModel` behavioral & UX regressions vs. Rust `src/pane.rs`
- **Severity**: `medium` | **Category**: `parity` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:403, 436-447, 472-477, 747-783, 1046-1072, 1123-1147, 1171, 1198`
- **Evidence**: Breadcrumbs drop faded forward crumbs, Home shortening, GVfs labels, virtual-view crumbs, and archive parent crumbs; Trash is `readOnly = true`, unwatched, and shows trashed filename instead of original name; hidden files filtered out in Trash/Recent/Starred/Search; search buffered until scan finishes instead of streaming batches; `beginResetModel()` on >2000 diffs; `toggleShowHidden()` during search doesn't re-search; `kMaxHistory` unenforced in `goBack()`/`goForward()`/`restoreState()`; midnight rollover doesn't emit `dataChanged`; no archive cache; raw English error strings instead of `SMessage` keys.
- **Suggested Fix**: Stream search batches to the model, restore breadcrumb/Trash/virtual-view/archive-cache parity, emit localized `SMessage` errors, and enforce `kMaxHistory` uniformly.

### F-MED-02 — `CFileInfoProvider` metadata regressions, `mountOf()` prefix bug, and `isExecutable()` root false positive
- **Severity**: `medium` | **Category**: `parity`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/file_info_provider.cpp:130, 423-428, 600-678`; `cpp/src/core/util.cpp:51-56`; `cpp/src/core/loaf_core.cpp:1446-1451`
- **Evidence**: `itemInfo()` leaves `created_ts=0`, `modified=""`, `accessed=""`, `created="-"`; `extractBatch()` omits `statx` birth time, `QImageReader` dimensions, and `ffprobe`/`pdfinfo` fallbacks; `mountOf()` lacks path-boundary check (`/mnt/data2` matches `/mnt/data`); `isExecutable()` checks `st_mode & 0111` instead of `::access(..., X_OK) == 0`.
- **Suggested Fix**: Populate timestamps + `statx`/`QImageReader` fallbacks, add `/` boundary check in `mountOf()`, and use `::access(..., X_OK)`.

### F-MED-03 — Progress/result signaling defects on cancellation
- **Severity**: `medium` | **Category**: `correctness`, `threading` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:127-142, 800-876, 1264, 1779-1791`; `cpp/src/fs/file_operation_runner.cpp:250`; `cpp/src/fs/archive_service.cpp:312`; `cpp/src/fs/trash_service.cpp:467`
- **Evidence**: `CProgressMonitor::advance()` queues `updateOp` without checking `cancelled()`, emitting `operations_jsonChanged()` even after `endOp()`; cancelling `transfer()` between items reports success while mid-file cancel shows error toast `"cancelled"`; `start_dir_size`, `archive::list`, `trash::restore`, and `extractBatch` pass `[](){return false;}`.
- **Suggested Fix**: Guard `advance()` on `!cancelled()`, skip `publishOperations()` when `opId` is absent, distinguish cancelled from error/success, and thread cancellation flags through all async ops.

### F-MED-04 — Numeric undefined behavior, signed overflow, and unsigned underflow
- **Severity**: `medium` | **Category**: `correctness` | **Status**: `verified`
- **Location**: `cpp/src/fs/directory_scanner.cpp:256, 653`; `cpp/src/network/mtp_service.cpp:259, 287`; `cpp/src/desktop/drive_manager.cpp:72, 80, 327-328`; `cpp/src/desktop/file_info_provider.cpp:228-242, 379`; `cpp/src/graphics/qr_code_item.cpp:150-151`
- **Evidence**: Unchecked `double → uint64_t` casts (UB on negative/`nan`/`>= 2^64`), 32-bit `(year * 12 + mon)` signed overflow on extreme `time_t`, `usage->first - usage->second` unsigned underflow when `f_bavail > f_blocks`, missing `f_bsize` fallback when `f_frsize == 0`, `file_size()` error (`UINT64_MAX`) falsely setting `truncated = true`, negative `mQuietModules` divide-by-zero.
- **Suggested Fix**: Validate/clamp finite bounds before casting, widen year arithmetic to `int64_t`, guard subtraction and `!ec`, fall back to `f_bsize`, clamp `mQuietModules >= 0`.

### F-MED-05 — `CSettingsStore` out-of-order disk write race & silent wipe of corrupted `config.json`
- **Severity**: `medium` | **Category**: `threading`, `correctness` | **Status**: `verified`
- **Location**: `cpp/src/core/settings_store.cpp:140-155, 205-259`
- **Evidence**: Mutex is released before `writeAtomic(snapshot)` (concurrent writes can reorder and drop the newer value); parse failure silently returns an empty map so the next `set()` overwrites `config.json` with 1 key.
- **Suggested Fix**: Serialize disk writes under a write mutex and back up corrupt `config.json` to `config.json.corrupt` before resetting.

### F-MED-06 — Session save/restore loses state on crash, drops view/split focus, and lacks corruption/deleted-dir guards
- **Severity**: `medium` | **Category**: `correctness` | **Status**: `verified`
- **Location**: `qml/main.qml:854-897, 1104-1119, 1137-1176, 1240`, `cpp/src/fs/file_pane_model.cpp:728-761`
- **Evidence**: `saveSession()` only runs in `onClosing` (lost on crash/SIGTERM); mutates `tabs` before validating malformed JSON entries; doesn't fall back to ancestor/`$HOME` if a restored path was deleted; drops `t.view` and split `active === 1` focus.
- **Suggested Fix**: Debounce-save session on tab/nav changes, validate schema before mutating `tabs`, fall back on missing paths, and restore split focus after `pane1Loader` completes.

### F-MED-07 — `CDriveManager::unlock()` locale dependence, `eject()` root sync, and `/dev/mapper/*` symlink bugs
- **Severity**: `medium` | **Category**: `correctness` | **Status**: `verified`
- **Location**: `cpp/src/desktop/drive_manager.cpp:282-318, 445-527`
- **Evidence**: `unlock()` parses `udisksctl` English stdout (`rfind(" as ")`) without `LC_ALL=C` and uses `waitForFinished(-1)`; `mount()` fails on `/dev/disk/by-uuid/...`; `eject()` calls `syncFilesystem("/")` using stale `mDrives`; `setLabel()` builds UDisks2 object path from raw `filename()` and calls `systemBus().call()` synchronously on worker thread.
- **Suggested Fix**: Force `LC_ALL=C` with timeouts (or use UDisks2 D-Bus directly), canonicalize `/dev/` symlinks, re-query `listBlock()`, and remove `syncFilesystem("/")`.

### F-MED-08 — Eager UI components & background polling timers waste startup and idle resources
- **Severity**: `medium` | **Category**: `lazy-load`, `memory`, `perf` | **Status**: `verified`
- **Location**: `qml/main.qml:1380-1394, 1582-1595, 2911, 3027, 4215`; `qml/FilePane.qml:2696`; `qml/PropertiesDialog.qml:143`; `qml/components/LoafSelect.qml:130-134`; `qml/OperationsPanel.qml:72-95`
- **Evidence**: `--portal` eagerly instantiates `main.qml`'s full `pane0` (scanning `$HOME`), `Sidebar`, `OperationsPanel`, `Toast`, and 5 timers (incl. 5s `update_status_json()` and 15s `load_drives()` polling causing `+100 KB / 180s` idle RSS trickle in Soak S8); `bookshelfView`, `OperationsPanel`, `IconPickerDialog` inside `PropertiesDialog`, and every `LoafSelect`'s `LoafMenu` are eager; `shareDialogLoader` has no unload timer; `OperationsPanel` keeps hidden pill timers ticking while expanded.
- **Suggested Fix**: Wrap `bookshelfView`, `OperationsPanel`, `IconPickerDialog`, `PropertiesDialog` tabs, and `LoafSelect`'s menu in single-level `Loader`s; add 1.5s unload timer to `shareDialogLoader`; gate portal-only startup; replace 15s drive polling with `CDeviceWatcher` and pause background timers when hidden.

### F-MED-09 — Tab-close retains stale pane state, pooled `FileGridCard` timer leak, `DiscCard` regex churn, missing `sourceSize`
- **Severity**: `medium` | **Category**: `lifetime`, `memory` | **Status**: `verified`
- **Location**: `qml/main.qml:882`; `qml/components/FileGridCard.qml:30-31, 288`; `qml/components/DiscCard.qml:56-95`; `qml/components/GameLaunchCarousel.qml:181-191`; `qml/settings/AboutTab.qml:496-502`
- **Evidence**: Closing a file tab onto a PC/Settings tab skips `restore_state`, leaving `pane0` watching and holding the closed tab's directory; `GridView.onPooled` in `FileGridCard` doesn't stop `renameDelay`; `DiscCard` instantiates 39 `RegExp` objects per card; `GameLaunchCarousel` and `AboutTab` omit `sourceSize` on `RoundedImage` (decoding 460×460 avatars for 28×28 chips).
- **Suggested Fix**: Clear/unwatch `pane0` when no file tab is active, call `renameDelay.stop()` in `onPooled`, move game emblem regexes to C++, and set explicit `sourceSize`.

### F-MED-10 — Oversized QML god-components, 19 inline `Component {}` > 30L, 21 duplicate clusters, and leaf→feature coupling
- **Severity**: `medium` | **Category**: `qml-structure`, `maintainability` | **Status**: `verified`
- **Location**: `qml/main.qml` (5,625L), `qml/FilePane.qml` (3,233L), `qml/PCView.qml` (1,407L), `qml/Theme.qml` (1,261L), `qml/PropertiesDialog.qml` (1,050L), `qml/PickerWindow.qml` (969L), `qml/Sidebar.qml` (939L), `qml/SettingsView.qml` (695L), `qml/QuickLook.qml` (578L); `qml/components/{LoafSegmented.qml:45, LoafSlider.qml:22}`
- **Evidence**: Top 3 QML files represent 41.8% of the entire 24,543L QML tree; 19 anonymous `Component {}` blocks exceed 30L (up to 661L); 21 duplicate/diverged clusters (e.g., `PathBar`, `SearchBar`, 24× lazy loader boilerplate, 11× settings `matches()`, 4× `formatBytes`); leaf controls `LoafSegmented` and `LoafSlider` reach directly into `settingsView.isCompact`.
- **Suggested Fix**: Execute the phased `Loaf.*` sub-module & C++ extraction plan in [qml-decomposition.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/qml-decomposition.md).

### F-MED-11 — Build architecture bottleneck: 62 QML AOT `.cpp` files bundled into `libloaf_backend.a` + stale benchmark docs
- **Severity**: `medium` | **Category**: `build`, `perf` | **Status**: `verified`
- **Location**: `CMakeLists.txt:172-339`, `docs/porting-notes.md:34-38`
- **Evidence**: Because `loaf_backend` compiles both the C++ backend and all 62 QML AOT `.cpp` files into one static library linked by all 23 tests, clean debug build takes **652.04 s** (10m 52s, vs `47.47 s` claimed in `docs/porting-notes.md`), ASan takes **1,635.41 s** (27m 15s), and touching `loaf_core.cpp` takes **31.48 s** relinking 24 binaries. `docs/porting-notes.md` also names a non-existent `debug-pch` preset.
- **Suggested Fix**: Split pure C++ `loaf_core_lib` (linked by unit tests) from `loaf_qml_module` (linked only by `loaf`), cutting test/sanitizer build times by >80%, and refresh `docs/porting-notes.md` timings.

### F-MED-12 — C++ style & ownership rule violations (`<QtConcurrent/...>`, `m3shapes` `<Q...>`/`m_*`, 35 braced single-line `if`, 131 header bodies, raw `QRcode*`, pre-`QGuiApplication` translator)
- **Severity**: `medium` | **Category**: `rules`, `lifetime` | **Status**: `verified`
- **Location**: `cpp/src/{core/loaf_core.cpp:36, desktop/native_bridge.cpp:29, fs/size_totals.cpp:7, fs/file_pane_model.cpp:21}`; `cpp/m3shapes/{cubic.h:3-4, material_shape.cpp:3-6}`; `cpp/src/main.cpp:50`; `cpp/src/{network/share_service.cpp:32, graphics/qr_code_item.cpp:127}`; see [rule-violations.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/rule-violations.md)
- **Evidence**: 10 non-source Qt headers, 4 underscore-prefixed vars (`_stamp`, `_port`, `_name`, `_k`), 100+ `m_*` in `m3shapes`, 35 single-line braced `if`/`else`, 131 inline header bodies, 2 raw `QRcode*` allocs without RAII, and `main.cpp:50` calling `setApplicationLanguage()` before `QGuiApplication app(argc, argv);` (creating unparented `QTranslator` and failing initial install).
- **Suggested Fix**: Replace `<QtConcurrent/qtconcurrentrun.h>` / `<Q*>` with `"q*.h"`, move `setApplicationLanguage()` after `QGuiApplication`, wrap `QRcode*` in `unique_ptr<QRcode, decltype(&QRcode_free)>`, remove single-line `if` braces, and move bodies to `.cpp`.

### F-MED-13 — QML rule violations, `.qmllint.ini` blind spots, and `openBookshelfMenu` crash bug
- **Severity**: `medium` | **Category**: `rules`, `correctness` | **Status**: `verified`
- **Location**: `.qmllint.ini:12,28-30,34,53,56,79`, `qml/Theme.qml:3`, `qml/main.qml:3346`, `qml/PropertiesDialog.qml:711,947-950`, `qml/Sidebar.qml:682`
- **Evidence**: `.qmllint.ini` disables 8 checks (hiding 4,144 `[compiler]` warnings); `Theme.qml` uses `Item` instead of `QtObject`; 76 properties and 18 signal handlers appear after child items; 32/36 `Qt.callLater` lack why-comments; 5 `parent.parent` chains; `main.qml:3346` (`openBookshelfMenu`) calls `contextMenu.openAt(...)` directly instead of `window.openContextMenu(...)` (fails when `contextMenuLoader` is inactive).
- **Suggested Fix**: Fix `openBookshelfMenu` to use `openContextMenu()`, re-enable `CompilerWarnings`/`ImportFailure` in `.qmllint.ini` after singleton cleanup, convert `Theme.qml` to `QtObject`, and fix property order & `parent.parent` chains.

### F-MED-14 — Flatpak, dependency declarations, AppImage integrity, and Nix flake gaps
- **Severity**: `medium` | **Category**: `build`, `security` | **Status**: `verified`
- **Location**: `packaging/flatpak/io.github.m_uvex.loaf.yml`, `packaging/deb/control:6`, `packaging/build-appimage.sh:64-96`, `flake.nix:51`, `.github/workflows/nightly.yml:122-123`
- **Evidence**: Flatpak manifest omits `libqrencode` and GCC 16 and leaves portal D-Bus service in `/app`; `exiftool`, `cloudflared`, `kdeconnect-cli`, `zip`, `gsettings`, `lsblk`, `kio-extras` are missing from distro recipes while `deb/control` has spurious `qml6-module-qtquick-shapes`; `build-appimage.sh` downloads unpinned `continuous` tools without SHA256; `flake.nix` exposes unsupported Darwin systems and has no `checks` output; `nightly.yml:122` swallows tag push errors with `|| true`.
- **Suggested Fix**: Pin/verify AppImage tool digests, audit & sync runtime dependencies across all packaging recipes, restrict `flake.nix` to Linux systems and add `checks`, and fix Flatpak manifest.

### F-MED-15 — Rust / Cargo / `cxx-qt` remnants across 22+ files
- **Severity**: `medium` | **Category**: `build`, `maintainability` | **Status**: `verified`
- **Location**: `scripts/{dev-loaf,test_dev_loaf.py,__pycache__/*}`, `tests/check-*.py` (9 files), `tests/portal-close-stress.sh`, `install.sh:421-436`, `THIRD-PARTY-LICENSES.md:57-81`, `translations/loaf_{en_US,id_ID}.ts:8-9`, `qml/Theme.qml:315-325` (+ 25 `resolveRustMessage` calls), `docs/perf-benchmark.md`, `TODO.md:54,90`
- **Evidence**: Automated scan found 28 `cargo`/`rustc`/`Cargo.toml` matches, 3 `cxx-qt` matches, embedded `.qm` translations still saying `"Rust-based"`, and all 9 integration tests in `tests/` invoking `target/debug/loaf` / `cargo build`.
- **Suggested Fix**: Delete or port `scripts/dev-loaf` and `tests/check-*.py` to CMake (`build/debug/loaf`), strip Rust crates from `THIRD-PARTY-LICENSES.md` (and add `libqrencode`), update `.ts` strings, and rename `resolveRustMessage` → `resolveMessage`.

### F-MED-16 — C++26 GCC 16+ portability lock & `docs/porting-notes.md` feature inaccuracies
- **Severity**: `medium` | **Category**: `maintainability`, `build` | **Status**: `verified`
- **Location**: `CMakeLists.txt:28`, `cpp/src/core/reflection_util.hpp`, `cpp/src/core/message.cpp:41-49`, `docs/porting-notes.md:14, 20-23`
- **Evidence**: Hard GCC 16+ requirement exists solely for 2 reflection sites (`EMessageKey` 205-branch `template for` that still runtime-allocates wire strings + test-only `EErrorCode`) and 5 `contract_assert`s. `docs/porting-notes.md` falsely claims `pre`/`post` contracts, `std::inplace_vector`, and `QNetworkAccessManager` (all 0 occurrences).
- **Suggested Fix**: Either make reflection compute a `constexpr` lookup table / provide a C++23 fallback so distro compilers can build Loaf, and correct `docs/porting-notes.md` to match actual usage.

### F-MED-17 — C++ god-classes & helper duplication
- **Severity**: `medium` | **Category**: `maintainability`, `rules` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.{hpp,cpp}` (2,236L), `cpp/src/desktop/desktop_integration.{hpp,cpp}` (1,453L), `cpp/src/fs/file_pane_model.{hpp,cpp}` (1,593L), `cpp/src/desktop/portal_service.{hpp,cpp}` (890L)
- **Evidence**: `CLoafCore` carries 23 `Q_PROPERTY`s, ~100 `Q_INVOKABLE`s, and 28 signals spanning 15+ unrelated domains; `toLowerCopy` is duplicated 9×, `trimCopy` 4×, percent-encoding 3×, QR encoding 2×, `QtConcurrent` dispatch boilerplate 15×.
- **Suggested Fix**: Extract shared string/URI/QR helpers to `cpp/src/core/util.{hpp,cpp}` and split `CLoafCore` and `CDesktopIntegration` by domain (`CDriveController`, `CTransferController`, `CNetworkController`, `CAppRegistry`, `CXdgPlacesStore`).

### F-MED-18 — Low-power RAM detection omission, stubbed MIME lists, `UsageBar` co-instantiation, and `fontScale` text clipping
- **Severity**: `medium` | **Category**: `parity`, `lazy-load`, `a11y` | **Status**: `verified`
- **Location**: `cpp/src/core/loaf_core.cpp:50-53, 1405-1428`; `qml/components/UsageBar.qml:43-73`; `qml/components/{FileGridCard.qml:181, LoafButton.qml:30, LoafSwitch.qml:10, LoafSlider.qml:21}`; `qml/{OperationsPanel.qml:36, Toast.qml:40}`
- **Evidence**: Low-power detection omits `/proc/meminfo` `< 4 GiB` check; `used_mime_types()` returns a hardcoded 7-item list; `UsageBar` co-instantiates flat `Rectangle`s and `WavyUsageBar` via `visible:` instead of a `Loader`; fixed pixel heights clip text at `fontScale > 1.25`.
- **Suggested Fix**: Add `/proc/meminfo` check, scan `mimeapps.list` for `used_mime_types()`, switch `UsageBar` to a single `Loader`, and compute control heights from `Math.max(base, implicitTextHeight + padding)`.

---

## Low Severity (7)

### F-LOW-01 — Orphaned QML/C++/shader assets & dead Canvas JS
- **Severity**: `low` | **Category**: `maintainability`, `build` | **Status**: `verified`
- **Location**: `qml/components/LoafCard.qml`, `CMakeLists.txt:348-351` (`ripple_effect.frag`, `skeleton_shimmer.frag`, `slider_track.frag`, `soft_shadow.frag`), `cpp/src/graphics/throughput_graph_item.{hpp,cpp}`, `qml/FilePane.qml:1178-1181, 1395-1482`
- **Evidence**: Zero instantiations of `LoafCard`, `ThroughputGraph` (which also uses non-portable `setLineWidth(2.0F)`), and 4 baked `.frag` shaders; ~90 lines of dead `Canvas` loop-tracing JS remain in `FilePane.qml`.
- **Suggested Fix**: Remove orphaned files/shaders/dead JS (or wire them if intended).

### F-LOW-02 — Obsolete Qt 6.4 `SideRoundedRect` & redundant `Loader`s
- **Severity**: `low` | **Category**: `qml-structure`, `perf` | **Status**: `verified`
- **Location**: `qml/components/SideRoundedRect.qml`, `qml/main.qml:2282-2298, 2350-2366`, `qml/QuickLook.qml:84-147`, `qml/PCView.qml:945, 991`
- **Evidence**: Qt 6.12 `Rectangle` supports native `topLeftRadius`/`bottomLeftRadius`/`topRightRadius`/`bottomRightRadius` (avoiding 3 scene-graph nodes per control); `QuickLook` uses 8 always-active `Loader`s for resize handles; `PCView` wraps `DiscCard` delegates in always-active `Loader`s.
- **Suggested Fix**: Replace `SideRoundedRect` with native per-corner `Rectangle` radii and remove redundant always-active `Loader`s.

### F-LOW-03 — Documentation inaccuracies (`README.md`, `CONTRIBUTING.md`, `TODO.md`, `metainfo.xml`)
- **Severity**: `low` | **Category**: `maintainability` | **Status**: `verified`
- **Location**: `README.md:34, 36, 160, 178-199, 288, 309`, `CONTRIBUTING.md:38-146`, `TODO.md:123`, `packaging/flatpak/io.github.m_uvex.loaf.metainfo.xml:23-49`
- **Evidence**: Duplicate Runtime Dependencies sections in `README.md`, hardcoded `-j 2`, non-existent `debug-pch`, missing `-ts` on `lupdate`, stale wallpaper/AOT/MTP/cpio claims, broken `docs/background-opacity.md` link in `TODO.md`, missing `0.6.0` and out-of-order releases in `metainfo.xml`.
- **Suggested Fix**: Sync all docs and `metainfo.xml` with actual CMake presets and implemented features.

### F-LOW-04 — Build hygiene (`Qt6::Svg`, bloated PCH, `m3shapes_lib` excluded from checks, duplicate `.ts` messages)
- **Severity**: `low` | **Category**: `build` | **Status**: `verified`
- **Location**: `CMakeLists.txt:111, 262, 367-396, 436-442`, `cpp/pch/loaf_pch.hpp`, `translations/loaf_id_ID.ts:5372, 5388, 5937, 5958`
- **Evidence**: 0 C++ files use `Qt6::Svg`; 5 PCH headers are unused in `cpp/src/` and 7 are single-use; `m3shapes_lib` bypasses `-Wall -Werror`/ASan/`-fanalyzer`/`format_check`; `lrelease` warns about 2 duplicate messages in `loaf_id_ID.ts`.
- **Suggested Fix**: Remove unused `Qt6::Svg` link & unused PCH headers, apply `loaf_compile_options` to `m3shapes_lib`, and deduplicate `loaf_id_ID.ts`.

### F-LOW-05 — Test hermeticity & hygiene gaps
- **Severity**: `low` | **Category**: `tests` | **Status**: `verified`
- **Location**: `cpp/tests/{test_folder_watcher.cpp:30-44, test_desktop_integration.cpp:407, test_trash_service.cpp:85-121, test_theme_engine.cpp:67-89, test_core_skeleton.cpp:14, test_icon_resolver.cpp:46-55, test_drive_manager.cpp:158-162, test_archive_service.cpp:66,114, test_native_and_shapes.cpp:41-50, test_loaf_core.cpp:163-185}`
- **Evidence**: 1.9s wall-clock `qWait`s, non-RAII `setenv`/`unsetenv`, real `$HOME`/`lsblk`/`/usr/share/icons` dependence, global static caches persisting across slots, `QSKIP`/silent skips, trivially-true `listsThisMachine`, weakened `M3Shapes` bounds check, misnamed `undoRedoRenameAndCopyCycle`.
- **Suggested Fix**: Use `QSignalSpy::wait` with RAII env guards & isolated `QTemporaryDir` `XDG_*` fixtures; restore `M3Shapes` bounding-box checks.

### F-LOW-06 — Render-thread micro-inefficiencies & HiDPI shader AA softness
- **Severity**: `low` | **Category**: `perf`, `graphics` | **Status**: `verified`
- **Location**: `cpp/m3shapes/material_shape.cpp:395-510`; `cpp/src/graphics/{qr_code_item.cpp:137-188, selection_overlay_item.cpp:107-114}`; `shaders/{circular_progress,rounded_image,wavy_usage_bar}.frag`
- **Evidence**: `MaterialShape` runs $O(n^2)$ ear-clipping + 6 `std::vector` allocs per morph frame; `CQrCodeItem` deletes/recreates nodes & allocates ~500 vectors per update; `CSelectionOverlayItem` allocates a fresh `QSGGeometry`; shaders hardcode logical-pixel AA bands instead of `1.0 / dpr`.
- **Suggested Fix**: Reuse `QSGGeometry` via `allocate()`, pre-size scratch buffers, stop `m_anim` when hidden, and pass `dpr` uniform to fragment shaders.

### F-LOW-07 — Per-row `stat()` in `CFilePaneModel::data()` & $O(N \cdot M)$ trash lookup in `delete_items`
- **Severity**: `low` | **Category**: `perf` | **Status**: `verified`
- **Location**: `cpp/src/fs/file_pane_model.cpp:349-352`, `cpp/src/core/loaf_core.cpp:953`
- **Evidence**: `data(CustomIconRole)` locks `gCustomIconsMutex` and calls `std::filesystem::is_regular_file()` on the GUI thread per row; `delete_items()` calls `CTrashService::lookup()` → full `list()` per deleted file.
- **Suggested Fix**: Pre-populate custom icon spec on `SFileEntry` during background scan; batch/fast-path trash membership checks in `delete_items()`.

---

## Nits (3)

### F-NIT-01 — Non-past-tense QML signals in `InlineRename.qml`
- **Severity**: `nit` | **Category**: `rules` | **Status**: `verified`
- **Location**: `qml/components/InlineRename.qml:16-17`
- **Evidence**: `signal commit(string text)` and `signal cancel()` instead of `committed` / `cancelled`.
- **Suggested Fix**: Rename to `committed(string text)` and `cancelled()`.

### F-NIT-02 — Stale `.rs` comments & v0.2.0 packaging relics
- **Severity**: `nit` | **Category**: `maintainability` | **Status**: `verified`
- **Location**: `cpp/src/network/network_service.hpp:91,100`; `cpp/src/desktop/{desktop_integration.hpp:80,110, file_info_provider.hpp:59}`; `cpp/tests/test_{portal,mtp,network}_service.cpp`; `packaging/assets/install.sh:10`; `packaging/dist/SHA256SUMS`; `packaging/arch/.PKGINFO:6,8`
- **Evidence**: Comments cite removed `.rs` files; `packaging/assets/install.sh` echoes `v0.2.0`; `SHA256SUMS` holds `v0.2.0` hashes; `.PKGINFO` hardcodes builddate/size.
- **Suggested Fix**: Clean comments, drop stale `SHA256SUMS`, parameterize version/builddate/size in `build-packages.sh`.

### F-NIT-03 — Immortal `CNativeBridge` static allocation & dangling raw `mEngine` pointer at shutdown
- **Severity**: `nit` | **Category**: `lifetime` | **Status**: `verified`
- **Location**: `cpp/src/desktop/native_bridge.cpp:135-142`, `cpp/src/desktop/native_bridge.hpp:127`, `cpp/src/main.cpp:87-104`
- **Evidence**: `CNativeBridge::instance()` allocates `new CNativeBridge(nullptr)` never deleted on exit, and stores raw `QQmlApplicationEngine* mEngine` that dangles after `engine` leaves scope.
- **Suggested Fix**: Parent `CNativeBridge` to `QCoreApplication` (or use `std::unique_ptr` cleaned up on `aboutToQuit`) and store `QPointer<QQmlApplicationEngine> mEngine`.
