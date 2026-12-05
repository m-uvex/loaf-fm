# Phase 2 — Modern C++ (17/20/23/26) & Qt 6.12 Efficiency Audit

This report audits the entire `cpp/src/` tree (~23,564 lines across 75 files) for opportunities where C++17/20/23/26 features and Qt 6.12 idioms yield clearer, safer, or faster code — prioritizing the core performance hot paths:

> **Hot-path priority:** directory scanning → model population → icon/thumbnail resolution → delegate / `data()` calls.

Every C++26 and C++23 feature recommended below was **compiled and executed** with the project's actual GCC 16.2.0 flags (`-std=c++26 -freflection -fcontracts -fcontract-evaluation-semantic=enforce -Wall -Wextra -Wpedantic -Wshadow -Wnon-virtual-dtor -Woverloaded-virtual -Wformat=2 -Werror=return-type -lstdc++exp`) and Qt 6.12.0 headers before being recommended.

---

## 1. Verified Toolchain Feature Matrix (GCC 16.2.0 + Qt 6.12.0)

| Standard | Feature | Probe Status | Notes / Qt Interop |
|---|---|---|---|
| **C++26** | Static reflection on enums (`<meta>`, `^^Enum`, `enumerators_of`, `define_static_array`, `template for`) | **Usable (PASS)** | Must stay out of `moc`-processed headers & PCH; needs `-Wno-shadow` around `template for` (already done in `core/reflection_util.hpp`). |
| **C++26** | Static reflection on struct members (`nonstatic_data_members_of`, `p.[:m:]` splice) | **Usable (PASS)** | Works cleanly alongside Qt headers (`qobject.h`) inside `.cpp` files not parsed by `moc`. |
| **C++26** | `std::define_static_string` (compile-time wire strings from reflection) | **Usable (PASS)** | Compiled & ran `consteval` camelCase→snake_case enum table (`static_assert` verified). Ideal for `core/message.cpp` (204 `EMessageKey` wire keys). |
| **C++26** | `constexpr std::cos` / `std::sin` (`<cmath>`) | **Usable (PASS)** | Compiled & ran `consteval` unit-circle LUT for rounded-rect triangulation (`qr_code_item.cpp` / `selection_overlay_item.cpp`). |
| **C++26** | Contracts (`<contracts>`, `pre(...)`, `post(r : ...)`, `contract_assert(...)`) | **Usable (PASS)** | **Gotcha verified:** value parameters named in `post(...)` MUST be `const`. Never place `pre(...)` on `Q_INVOKABLE` slots (QML passes `-1`/empty during teardown) or in `moc`-parsed headers. |
| **C++26** | Pack indexing (`Ts...[0]`, `ts...[1]`) | **Usable (PASS)** | Compiles and runs cleanly. |
| **C++26** | Placeholder variable `_` (multiple `_` in same scope / structured bindings) | **Usable (PASS)** | Eliminates `(void)unused;` boilerplate. |
| **C++26** | `= delete("reason")` | **Usable (PASS)** | Cleaner diagnostics on non-copyable RAII guards (`CScopedFd`, `CScopedDir`, `CSizeLane`). |
| **C++26** | Structured binding as condition (`if (auto [x, y] = ...)`) & structured binding packs (`auto [a, ...rest]`) | **Usable (PASS)** | Compiles and runs cleanly. |
| **C++26** | `std::inplace_vector<T, N>` (`<inplace_vector>`) | **Usable (PASS)** | Zero-heap fixed-capacity vector; ideal for small bounded lists (`qpaTokens`, small path parts). |
| **C++26** | `std::views::concat` (`<ranges>`) | **Usable (PASS)** | Compiles and runs cleanly. |
| **C++26** | `std::optional` range support (`for (auto& x : opt)`) | **Usable (PASS)** | Compiles and runs cleanly. |
| **C++26** | `std::function_ref` & `std::copyable_function` (`<functional>`) | **Usable (PASS)** | Already used in `file_info_provider.hpp:68`; eliminates `std::function` heap allocs in callbacks. |
| **C++23** | `std::expected` (`TResult<T>`), deducing `this`, `if consteval`, `std::flat_map`, `std::flat_set`, `std::ranges::to`, `views::{enumerate,zip,chunk,adjacent,join_with}`, `ranges::{contains,find_last,fold_left}`, `std::print`/`std::format`, `std::move_only_function`, `std::to_underlying`, `std::unreachable`, `std::byteswap`, `std::generator` | **Usable (PASS)** | Full C++23 bundle compiled and executed cleanly on GCC 16.2.0. |
| **Qt 6.12** | `Qt::StringLiterals` (`u"..."_s`, `"..."_L1`, `"..."_ba`) + `QStringView` | **Usable (PASS)** | Use `using namespace Qt::StringLiterals;` inside `.cpp` files only (never in headers). |
| **Qt 6.12** | `std::format("{}", QString)` | **NOT usable (FAIL)** | Qt 6.12 does **not** specialize `std::formatter<QString>`. Formatting `QString` via `std::format` would force `.toStdString()` round-trips; keep `std::format` for `std::string`/`std::string_view` and use `QString::arg` / `QStringView` for Qt strings. |

---

## 2. Critical Safety & Correctness Bugs Discovered During Audit

*(Apply as dedicated bug-fix commits — separate from pure SRP moves and clarity cleanups.)*

| # | File:Line | Current Code | Proposed Fix | Category | Impact | Risk |
|---|---|---|---|---|---|---|
| **S1** | `cpp/src/network/share_service.cpp:232-236` | `for (auto it = mClients.begin(); it != mClients.end(); ++it) { if (it.key()) it.key()->abort(); } mClients.clear();` | `const auto clients = std::exchange(mClients, {}); for (auto it = clients.cbegin(); it != clients.cend(); ++it) if (it.key()) it.key()->abort();` | **Safety** | Fixes **UB / iterator invalidation** (`abort()` synchronously emits `disconnected` → `mClients.remove(socket)`). | Low |
| **S2** | `cpp/src/desktop/file_info_provider.cpp:292,392,454` | `CNativeBridge::instance()->mimeType(...)` called inside `quickLook()` on `interactiveThreadPool()` | Use local `QMimeDatabase{}.mimeTypeForFile(qPath)` (single call for both `name()` and `comment()`). | **Safety / Perf** | Fixes **cross-thread race** on unguarded `CNativeBridge::mMimeDb` + halves magic file reads in `itemInfo()`. | Low |
| **S3** | `cpp/src/desktop/native_bridge.cpp:679,697`, `cpp/src/fs/file_operation_runner.cpp:26-33`, `cpp/src/fs/trash_service.cpp:134,169,180,187` | `std::strerror(errno)` inside worker-thread functions | `std::generic_category().message(err)` / `std::system_category().message(err)` | **Safety** | Fixes **data race** on static `strerror` buffer across worker threads. | Low |
| **S4** | `cpp/src/desktop/mupdf_thumbnail_renderer.cpp:20,134` | Namespace-scope `std::array<std::mutex, FZ_LOCK_MAX> gMupdfLocks;` used by `thread_local CMupdfContext::~CMupdfContext()` | Function-local immortal `static auto* locks = new std::array<std::mutex, FZ_LOCK_MAX>();` | **Safety** | Fixes **static destruction order hazard** on worker thread exit. | Low |
| **S5** | `cpp/src/desktop/thumbnail_provider.hpp:23-41`, `.cpp:967-1008` | `CThumbnailRunnable : public QObject, public QRunnable` created on GUI thread, `autoDelete=true` on worker thread | Plain non-`QObject` `CThumbnailRunnable final : public QRunnable` posting via `QMetaObject::invokeMethod(mResponse, ..., Qt::QueuedConnection)` | **Safety / Perf** | Fixes **cross-thread `QObject` delete hazard**, removes per-request `QObject` alloc & MOC overhead. | Low |
| **S6** | `cpp/src/desktop/file_info_provider.cpp:134` | `if (target.starts_with(mp) && ...)` in `mountOf()` | Require `mp == "/" || target == mp || (target.size() > mp.size() && target[mp.size()] == '/')` | **Safety** | Fixes mount-prefix false match (`/mnt/ab` matching `/mnt/a`). | Low |
| **S7** | `cpp/src/desktop/icon_resolver.cpp:120-128` | Pass-2 `lookupIn`: inner `break` exits `kExtensions` but stays in `theme.roots` | Break out of both `ext` and `root` loops once matched at distance `dist`. | **Safety / Perf** | Fixes root-priority overwrite bug on cache misses. | Low |
| **S8** | `cpp/src/fs/archive_service.cpp:478,491` | `if (checkEc || (!ec && !isLexicallyInside(canonOut, canonDest)))` | Fail closed immediately if `canonical(destDir, ec)` fails before invoking archive tools. | **Safety** | Prevents silent bypass of path-escape check. | Low |
| **S9** | `cpp/src/desktop/ffmpeg_thumbnail_renderer.cpp:212-229,270-327` | Unwrapped `avformat_alloc_context()` across `encodeName`; decoder left in EOF state when `duration <= 0`; manual `av_packet_unref` on 3 paths | Move `encodeName` before alloc (or pre-open deleter), flush decoder after draining, skip `{0.15,0.45,0.70}` loop when `duration <= 0`, add RAII `SPacketUnrefGuard`. | **Safety / Perf** | Fixes broken thumbnails on durationless MKV/WebM/TS files and exception leak window. | Low |
| **S10** | `cpp/src/fs/folder_watcher.cpp:32,64,162-167` | `::read` breaks immediately on `EINTR`; creates `QSocketNotifier` even if all 3 `inotify_add_watch` fail | Retry on `errno == EINTR`; guard `QSocketNotifier` creation with `bool watched`. | **Safety** | Prevents dropped watch events on signal interrupts. | Low |
| **S11** | `cpp/src/network/mtp_service.cpp:20,265,266,294,299` | Uses `std::isfinite` without `#include <cmath>` | Add `#include <cmath>`. | **Compile time / Safety** | Fixes non-PCH build hygiene. | Low |
| **S12** | `cpp/src/network/share_service.cpp:104-110` | `volatile unsigned int diff; diff |= ...;` (deprecated in C++20/26) | Accumulate in `unsigned int diff`, sink via `volatile unsigned int sink = diff;` (or `diff = diff | ...`). | **Safety / Clarity** | Removes `-Wvolatile` deprecation while keeping constant-time comparison. | Low |
| **S13** | `cpp/src/desktop/portal_service.cpp:799-801`, `.hpp:116` | Ignores `bus.registerObject(...)` return value; raw `QObject* requestObject` | Check `registerObject`, unregister & return `false` on failure; use `QPointer<QObject>`. | **Safety** | Prevents dangling request pointer & silent D-Bus failure. | Low |
| **S14** | `cpp/src/core/settings_store.cpp:409` vs `loaf_core.cpp:465` | `filterLocalPlacesJson` accepts `"pc"` only if `path.isEmpty()`, but `CLoafCore` sets `"pc://"` | Accept `path.isEmpty() || path == "pc://"_L1`. | **Safety** | Stops admin mode from silently stripping "This PC" place. | Low |

---

## 3. Hot-Path Performance Findings (Measure Before & After with `QElapsedTimer`)

> Every performance change below MUST be benchmarked before and after (using `QElapsedTimer` micro-benchmarks in `cpp/tests/` or dedicated bench harnesses on 10k–100k file fixtures). Any item that does not show measurable gain is reclassified as **clarity** and kept in a separate commit.

### Hot Path A — Directory Scanning, Classification, Filtering & Sorting

| # | File:Line | Current Code | Proposed Code | Category | Expected Impact | Risk |
|---|---|---|---|---|---|---|
| **P1** | `fs/directory_scanner.cpp:151-217, 875-881` | `compareIntraBucket` & `compareGroupBuckets` call `checkedLocaltime()` (`localtime_r`), `extension()` (alloc), and `nameGroupLabel()` (UTF-8→QString→toUpper→UTF-8) on **every comparator call** ($O(N \log N)$). | Precompute a compact `SSortKey` vector of size $N$ (Schwartzian transform: `dateBucket`, `hasValidLocaltime`, `nameGroupRank`, `extView`) + enum-typed `SSortSpec` once before `std::ranges::sort`. | **Performance** | **High** (5–10× faster sort on 10k–100k dirs; cuts ~260k `localtime_r` → 10k & zero comparator allocs). | Low |
| **P2** | `fs/directory_scanner.cpp:419-557` | `classify()` allocates `std::string ext = extension(name)`, linearly scans 3 ext arrays (32+12+11), then looks up runtime `std::flat_map`. | Stack-lowercase ext into `std::array<char, 16>` (fallback only if >16) + single `consteval`-sorted `std::array<std::pair<std::string_view, SClassifyResult>, N>` + `std::ranges::lower_bound` (and sorted `constexpr` media arrays with `binary_search`). | **Performance / Compile time** | **Medium–High** (runs on every scanned file; 0 heap allocs, ~7 comparisons vs up to 57). | Low |
| **P3** | `fs/directory_scanner.cpp:883-906, 219-243` | `visible()` re-parses `parseSizeFilter(filterLower)` per file; `globMatch` allocates 2 `QString`s per file; `lowerFilter` always converts to `QString`. | Pre-compile `SCompiledFilter` once outside loop; unify `globMatch` with UTF-8 zero-alloc `fnmatchGlob`; add ASCII fast path to `lowerFilter`. | **Performance** | **Medium–High** (eliminates per-row filter re-parse & Qt allocs during live typing). | Low |
| **P4** | `fs/directory_scanner.cpp:722-779` | `dateGroupInfo()` calls `dateBucketKey()` AND `dateGroupLabel()` (2× `localtime_r` + duplicate civil math). | Single `computeDateBucket(mtime, ctx)` computing civil diff + `std::tm` once. | **Performance / Clarity** | **Medium** (halves `localtime_r` calls). | Low |
| **P5** | `desktop/portal_service.cpp:306-316` & `desktop/mime_matcher.cpp:5-24` | `SFilter::matches` allocates `toLowerCopy(fileName)` and takes `std::function` on every file in `rebuildVisibleRows`; `CMimeMatcher` calls `target.name()` per file. | Case-insensitive `globMatch` with zero alloc + `std::function_ref` overload; store pre-validated `QStringList mAcceptedNames` in `CMimeMatcher`. | **Performance** | **High** in file-picker directories with thousands of files. | Low |
| **P6** | `fs/file_pane_model.cpp:1969-1970, 1886-1981` | Archive scan copies `SFileEntry` into `make_shared` (`L1970`); scans make 10k separate `std::make_shared<const SFileEntry>` heap allocs. | Immediately fix `L1970` with `std::move(e)`. Longer-term (separate measured commit): `std::shared_ptr<const std::vector<SFileEntry>>` backing + index vector. | **Performance** | **High** (cuts 10k allocs/scan & improves cache locality). | Low (move) / Med (backing) |
| **P7** | `fs/directory_scanner.cpp:608, 925, 937` & `fs/file_pane_model.cpp:400, 966, 1000, 1369, 1574, 1677` | Missing `.reserve()` on scan/diff/selection vectors & `std::unordered_set<std::string>` copying every path/name. | Add `.reserve(...)` and use `std::unordered_set<std::string_view>` / transparent `SStringHash` for temporary & membership lookups. | **Performance** | **Medium** (eliminates rehashes & key string copies). | Low |

### Hot Path B — Model Population, `data()`, Signals & Delegates

| # | File:Line | Current Code | Proposed Code | Category | Expected Impact | Risk |
|---|---|---|---|---|---|---|
| **P8** | `fs/file_pane_model.cpp:636-668` | `data()` allocates `QString` from `std::string`, formats `SizeStrRole`, runs `std::filesystem::path(e.path).parent_path()`, runs `QByteArray::fromStdString(...).toHex()` (5 allocs), and calls `localtime_r` (`DateGroupRole`/`GroupLabelRole`) on **every delegate read**. | Intern static `QString`s for `icon`/`systemIcon`/`category`; slice `parentPath` via `string_view::rfind('/')`; stack hex-encode `thumbId` (1 alloc); early-out `SelectedRole`/`StarredRole` when set empty; cache formatted row `QString`s invalidated on row/date/sort change. | **Performance** | **High** (scroll smoothness & allocator churn in large directories). | Low–Med |
| **P9** | `fs/file_pane_model.cpp:2075-2079, 1858-1859, 1902, 2011, 1547-1569` | `applyVisibleDiff` emits 1 `dataChanged(idx, idx)` per updated row; unconditional `error_textChanged()`, `directory_size_*Changed()`, `selection_size_*Changed()`; `CGroupedRowsModel::rebuild` always calls `beginResetModel()`. | Coalesce contiguous `SChangeUpdate`s into ranged `dataChanged(first, last)`; guard property signals on actual change; skip `beginResetModel()` when `nextRows == mRows`. | **Performance** | **Medium** (eliminates QML signal storms on live refreshes). | Low |
| **P10** | `fs/file_pane_model.cpp:372-377, 670-694` & `ui/batch_rename_model.cpp:90-95` | `roleNames()` rebuilds a fresh `QHash<int, QByteArray>` on every call. | `static const QHash<int, QByteArray> kRoles = { ... }; return kRoles;` | **Performance** | **Low–Med** (O(1) implicit-shared return). | Low |
| **P11** | `fs/file_pane_model.cpp:1542-1570` | `setSelectedSizePaths()` runs synchronous `::lstat()` loop on the **UI thread**! | Look up sizes from `mVisibleRows` in-memory first; only fall back to async worker `::lstat` for paths outside `mVisibleRows`. | **Performance / Safety** | **High** (eliminates UI freeze on slow/FUSE/network mounts). | Low–Med |
| **P12** | `ui/batch_rename_model.cpp:184-192, 203-204, 22-63` | Per keystroke: 4 `toStdString()` + 4 `std::filesystem::path` constructions + 2 `parent_path()` per row; emits `dataChanged` without `roles` vector (re-binds immutable `originalPath`/`originalName`). | Cache `QString parentDir, baseName, extName` in `SPreviewRow`; build `targetKey` once in `QHash<QString, int>`; hoist regex/ext checks out of row loop; pass `static const QList<int> kPreviewRoles` to `dataChanged`. | **Performance** | **High** during live typing in Batch Rename with hundreds of files. | Low |
| **P13** | `fs/file_pane_model.hpp:465,468,470` | `mSelectedPaths`, `mStarredPaths`, `mEntryMeta` allocate temporary `std::string` on every lookup; inner `mEntryMeta` map (1–5 cols) uses node-based `unordered_map`. | Transparent `SStringHash`/`std::equal_to<>` on outer sets/maps + `std::flat_map<std::string, std::string>` for inner `mEntryMeta`. | **Performance** | **Medium** (zero alloc on `is_selected`/`entry_meta` probes). | Low |

### Hot Path C — Icon Resolution (`desktop/icon_resolver.cpp`)

| # | File:Line | Current Code | Proposed Code | Category | Expected Impact | Risk |
|---|---|---|---|---|---|---|
| **P14** | `desktop/icon_resolver.cpp:71-96, 480-487` | `SIconCacheKey{std::string(theme), std::string(name), size}` allocates **2 `std::string`s on every LRU cache hit**. | Heterogeneous transparent lookup with `SIconCacheKeyView{string_view, string_view, uint32_t}` + golden-ratio hash mix; allocate owning key only on miss. | **Performance** | **High** (0 heap allocs on icon cache hits). | Low |
| **P15** | `desktop/icon_resolver.cpp:90-91, 140, 419-451` | `loadTheme()` returns `std::optional<SIconTheme>` **by value**, deep-copying 100–400 `SIconSubDir` structs on every `lookupChain` step! | Store `std::shared_ptr<const SIconTheme>` guarded by `std::shared_mutex` + transparent hash; `lookupChain`/`themeIconNames` share the pointer without copying. | **Performance** | **High** (eliminates hundreds of heap allocs per icon miss & reduces lock contention). | Low |
| **P16** | `desktop/icon_resolver.cpp:101-133, 491-498` | `lookupIn` calls `std::format("{}.{}", name, ext)` inside triple-nested loop; `resolve` resets `visited` and scans `"hicolor"` **twice** per miss; `SIconSubDir::kind` string-compared in hot loop. | Precompute 3 candidate filenames outside loops; hoist `visited` across `{theme, "hicolor"}`; parse `EIconDirType` enum (`Fixed`/`Scalable`/`Threshold`) in `parseIndex`. | **Performance** | **High** on cache misses (~2× fewer `stat()` calls on missing icons). | Low |
| **P17** | `desktop/icon_resolver.cpp:320-388, 544-552, 691-693` | `parseIndex` uses `std::istringstream` + `std::stoul` try/catch; `installedThemes()` reads `index.theme` **3×** per theme & allocates `toLowerCopy` in sort; `CCustomIconStore` spawns **2 concurrent `gio` subprocesses** on `interactiveThreadPool()`. | Zero-copy `string_view` line scan + `std::from_chars` + `dirs.reserve()`; single-pass `index.theme` read + zero-alloc sort; coalesce `gio` into 1 sequential task on `bulkThreadPool()`. | **Performance / Safety** | **Medium–High** (3× less disk I/O in Settings/Icon Picker; prevents pool starvation). | Low |

### Hot Path D — Thumbnail Pipeline (`desktop/thumbnail_provider.cpp`, `ffmpeg_thumbnail_renderer.cpp`, `mupdf_thumbnail_renderer.cpp`)

| # | File:Line | Current Code | Proposed Code | Category | Expected Impact | Risk |
|---|---|---|---|---|---|---|
| **P18** | `desktop/thumbnail_provider.cpp:391-406` | `runStreamingPngRead` computes 64-bit `(sx * dstW) / srcW` inside inner pixel loop (`W × H` = up to 12M divisions per PNG!). | Precompute `std::vector<std::uint16_t> xMap(srcW)` once before `sy` loop + hoist raw `accumBuffer.data()`/`countBuffer.data()` pointers. | **Performance** | **Very High** (~3000× fewer 64-bit divisions on large PNGs + auto-vectorizable). | Low |
| **P19** | `desktop/thumbnail_provider.cpp:932-948` | `parseThumbId` (GUI thread) creates 4 temporary `QString`/`QByteArray`s via `left`/`mid`/`toLatin1`/`fromHex`. | Parse with `QStringView` (`first`/`sliced`) + single pre-sized `decodeHexAscii(QStringView)`. | **Performance** | **High** (runs on GUI thread for every visible thumbnail). | Low |
| **P20** | `desktop/thumbnail_provider.cpp:564-577, 666-670, 698-707` | `glibFileUri` calls `std::strchr` per byte & 3 `QByteArray` allocs per escaped byte; `mtime` converted `int64→QString→QByteArray`; cancelled waiter still reads disk cache (`:698-707`). | `constexpr std::array<bool, 256> kSafeTable` + `kHex` lookup + `out.reserve()`; format `mtime` on stack with `std::to_chars`; check `if (stopped()) return;` after waiter wakes. | **Performance** | **High** (eliminates allocations on every disk-cache probe & wasted I/O on scroll). | Low |
| **P21** | `desktop/thumbnail_provider.cpp:891-913, 525-526, 847-848` | `rounded(out.copy(...))` allocates an intermediate cropped `QImage`; row-by-row `scanLine(y)` detach check in `memcpy`. | Apply `QTransform::fromTranslate(-cropX, -cropY)` directly on `QBrush` in `rounded()` (skip `out.copy()`); single `memcpy` via `bits()`/`constBits()` when strides match. | **Performance** | **Medium** (halves pixel-buffer allocs on rounded grid thumbnails). | Low |
| **P22** | `desktop/ffmpeg_thumbnail_renderer.cpp:154-186` | `decodeAttachedPicture` decodes full-res album art before scaling; `sws_getContext` recreated per probe frame; 90°/180°/270° rotation uses `Qt::SmoothTransformation`. | Use `QBuffer` + `QImageReader::setScaledSize()` (DCT downscaling); reuse `SwsContext` via `sws_getCachedContext`; use `Qt::FastTransformation` for exact 90° rotations. | **Performance** | **High** for audio/video folders. | Low |

### Hot Path E — Other High-Value Performance Findings

| # | File:Line | Current Code | Proposed Code | Category | Expected Impact | Risk |
|---|---|---|---|---|---|---|
| **P23** | `core/loaf_core.cpp:2024-2077` | `loadNetworkProfiles()` / `saveNetworkProfiles()` run live `findMountPoint` + `statvfsMount` on the **GUI thread** at startup and on every save. | Split pure `profileConfigToJson(p)` for config persistence; probe mounts/usage asynchronously off the UI thread. | **Performance / Safety** | **High** (prevents GUI freeze on stale SMB/WebDAV mounts). | Medium |
| **P24** | `fs/trash_service.cpp:475-481` & `core/loaf_core.cpp:2009` | `CTrashService::lookup()` scans all mounts & parses every `.trashinfo` inside per-file loops ($O(N \times M)$); `refreshTrashEmpty()` calls `list().empty()`. | Direct O(1) `.trashinfo` probe in `lookup()` (fallback to `list()` on miss); add `CTrashService::isEmpty()` short-circuiting on first entry. | **Performance** | **High** on large trashes. | Low |
| **P25** | `desktop/desktop_integration.cpp:60-74, 534-579, 606-618, 903-926` | `splitLines` copies every line twice; `parseDesktopFile` uses `unordered_map<string,string>`; `allApps()` copies full vector under lock; `availableTerminalOptionsJson` calls `tokenize()` $12 \times N$ times. | Zero-copy `forEachLine` + `trimView`; `std::flat_map<std::string_view, std::string_view>` in `parseDesktopFile`; `shared_ptr<const vector<SDesktopApp>>` cache; pre-extract app basenames once. | **Performance** | **High** (faster startup & Open-With/Settings load). | Low |
| **P26** | `desktop/portal_service.cpp:837-845` | `CPortalService::start` performs a **triple JSON serialize/parse round-trip**. | Return `QJsonObject` from `buildRequestObject()` → `normalizeRequest(const QJsonObject&)` → single `toJson()`. | **Performance / Clarity** | **High** per portal dialog open. | Low |
| **P27** | `desktop/file_info_provider.cpp:602-653` | `populateFromExifObject` eagerly extracts all 28 Exif JSON fields before checking `want.contains(key)`. | Check `want.contains(key)` (with `std::flat_set<std::string_view>`) **before** reading `obj`. | **Performance** | **High** (~10× less work in ExifTool batches). | Low |
| **P28** | `desktop/theme_engine.cpp:121-126, 347-436` | `normalizeWallpaperColors` eagerly computes ~50 `hslToRgb` + `toHex` fallbacks even when JSON hits; `channelLum` calls `std::pow` up to 75× per contrast check. | Lazy fallback callable + short-circuit JSON lookup; 256-entry `channelLum` LUT. | **Performance** | **High** on theme/wallpaper reloads. | Low |
| **P29** | `graphics/qr_code_item.cpp:19-52, 190-192` & `selection_overlay_item.cpp:17-50, 103` | `appendRoundedRect` heap-allocates `std::vector ring` + calls `std::cos`/`std::sin` ~24× per module (~500 allocs + ~10k trig calls per QR repaint); unreserved vertex vectors; no equality guards on `setMatrix`/`setRectangles`. | Stack `std::array` + precomputed unit-circle cos/sin LUT + `.reserve()` on vertex buffers + equality guards + `std::ranges::copy`. | **Performance** | **High** on QR & selection overlay repaints. | Low |
| **P30** | `ui/loaf_format.cpp:43-87, 110-209, 297-315` | `keywordsForLanguage` rebuilds `unordered_set` per QuickLook call; `highlightCode` calls `.mid()` + `.toStdString()` per token; `substitute()` uses regex. | `constexpr` sorted `std::array<QLatin1StringView, N>` + `binary_search`; `QStringView` + `globalMatchView` + `QStringTokenizer`; zero-regex `substitute()`. | **Performance** | **High** on QuickLook code/Markdown & localization formatting. | Low |
| **P31** | `ui/keymap_registry.cpp:109-175, 235-240` | `mOverrides` stores `std::string`, causing ~80 `QString↔std::string` round-trips per `findConflict()`; `defaultsMap()` rebuilt every call. | Store `QHash<QString, QString> mOverrides`, `QLatin1StringView` defaults, cache `static const QVariantMap kDefaults`, skip unchanged `setShortcut()`. | **Performance** | **Medium–High** in Shortcuts settings tab. | Low |
| **P32** | `ui/theme_palette.cpp:82-120, 158-205` | 34 manual `toVariantMap` inserts rebuilt on every call + `accentName.toStdString()`; `wpLookup` extracts `dark`/`light` sub-objects 34×. | Cache 7 static `QVariantMap`s once; hoist `darkObj`/`lightObj` once; table-drive 17 wallpaper tokens; use `QLatin1StringView` fields. | **Performance** | **Medium** on startup & theme switches. | Low |
| **P33** | `fs/search_service.cpp:76, 95, 134, 140` | `buf.substr(0, checkLen)` copies **8 KiB per content-searched file**; `std::set` for `visitedDirs`; `steady_clock::now()` on every non-matching file. | `std::string_view(buf).substr(...)`; `unordered_set` with `SDevInoHash`; hoist `dirStr` and guard `steady_clock::now()` behind `if (!batch.empty())`. | **Performance** | **High** on large content/filename searches. | Low |
| **P34** | `core/settings_store.cpp:31-35, 148-457` | `std::map<std::string, ...>` allocates `std::string` on every `get()`; linear 68-key `kAllowlist`; 6 `QByteArray` copies before `fromJson`; double JSON round-trip in `filterAdminSettings`. | Transparent `std::less<>` on maps; `constexpr` sorted `kAllowlist` + `binary_search`; `QByteArray::fromRawData`; extract `filterLocalPlacesArray(const QJsonArray&)`; `nth_element` in `recordVisit`. | **Performance** | **Medium** (hot across entire app). | Low |
| **P35** | `network/share_service.cpp:285, 305-345, 411` & `network/mtp_service.cpp:354-440` | Share allocates `std::map` of all HTTP headers when only `x-loaf-password` is read + zero-initializes 64 KiB read buffer per chunk; MTP calls `listDevices` D-Bus IPC **twice** per open. | Parse `x-loaf-password` directly over `string_view`; leave read buffer uninitialized; return device paths from `findKmtpService()`. | **Performance** | **Medium** (eliminates blocking D-Bus round-trip & download memset). | Low |
| **P36** | `fs/archive_service.cpp:112, 592, 598`, `network/network_service.cpp:363-705`, `fs/trash_service.cpp:322-341` | Copies up to **64 MiB** stdout / full `/proc/self/mounts` / `.trashinfo` into `std::istringstream` + per-line inner `istringstream`. | Zero-copy `std::string_view` line/token scanners + `std::from_chars`; drop `<sstream>`. | **Performance / Compile time** | **High** on large archives & mount scans. | Low |

---

## 4. Modern C++ Opportunities by Standard (Clarity, Safety & Compile Time)

### C++26
1. **Static Reflection (`<meta>`, `reflection_util.hpp`)**:
   - **`core/message.cpp:15-52`**: Replace runtime `identifierToWireKey(enumToString(key))` heap allocation on every call with a `consteval` table of all 204 `EMessageKey` wire strings via `std::define_static_string` (O(1) `std::string_view`, zero alloc — verified PASS on GCC 16.2.0).
   - **`ui/theme_palette.cpp:82-120`**: Replace 34 manual `QVariantMap::insert` lines in `toVariantMap(const SPaletteDef&)` with `template for (constexpr auto mem : std::define_static_array(std::meta::nonstatic_data_members_of(^^SPaletteDef, ...)))` (isolated in `.cpp`, no `moc`).
   - **`desktop/theme_engine.cpp:437-465`**: Replace 17-parameter `makeMap` lambda with `struct SPaletteScheme` + C++26 struct-member reflection serialization to `QJsonObject`.
   - **`fs/file_pane_model.cpp:696-707`**: Replace 12-line `locationKind()` enum switch with `enumToString(mLocation.kind)` (in `.cpp`, isolated from `moc`).
2. **Contracts (`pre` / `post` / `contract_assert`)**:
   - Add `pre(...)` / `contract_assert(...)` ONLY on internal non-`Q_OBJECT` C++ invariants:
     - `fs/file_pane_model.cpp:2063` (`applyVisibleDiff` bounds)
     - `desktop/thumbnail_provider.cpp:334,412` (`pre(targetSize > 0)`)
     - `desktop/ffmpeg_thumbnail_renderer.cpp:112,139` (`pre(stream != nullptr)`, `contract_assert(Format_RGBA8888)`)
     - `desktop/theme_engine.cpp:313` (`pre(minContrast >= 1.0F)`)
     - `core/core_helpers.cpp:249` (`pre(!pkexec.empty() && !exe.empty())`)
3. **Placeholder `_`**:
   - `core/settings_store.cpp:290`, `core/startup.cpp:110`, `core/util.cpp:305,320`, `network/network_service.cpp:201`, `fs/size_totals.cpp:144` — replace `(void)unused;` with `_`.
4. **`= delete("reason")`**:
   - `core/util.hpp:30-31` (`CScopedFd`), `fs/directory_scanner.cpp:31-32` (`CScopedDir`), `fs/size_totals.hpp:51-52` (`CSizeLane`), `desktop/thumbnail_renderer.hpp` (`IThumbnailRenderer`).
5. **`std::inplace_vector<T, N>`**:
   - `core/startup.cpp:40-53` (`qpaTokens`: 1–3 items → `std::inplace_vector<std::string_view, 8>`).
6. **`std::function_ref`**:
   - `desktop/drive_manager.hpp:42-43` (`UsageFn`, `RemovableFn`), `desktop/portal_service.hpp:48` (`SFilter::matches` overload), `fs/pane_data_loader` cancellation callback.

### C++23
1. **`std::expected` / `TResult<T>` Consistency Audit (vs `core/error.hpp`)**:
   - **Currently well-adopted** in: `fs/file_operation_runner`, `fs/trash_service`, `fs/archive_service`, `desktop/drive_manager`, `network/network_service`, `network/mtp_service`, `core/startup`, `core/util::writeAtomic`.
   - **Mixed / inconsistent styles found** (candidates to unify where internal C++ callers benefit, without breaking QML `Q_INVOKABLE` return types):
     - `core/undo_stack.cpp:65,162`: returns `std::expected<SMessage, std::string>` instead of `TResult<SMessage>` (or `SError`).
     - `core/util.cpp:132` (`runCapture`): returns `SCommandResult{ok, exitCode, stdout, stderr}` — appropriate for subprocess capture (keep).
     - `desktop/portal_service.cpp:419` (`normalizeRequest`): returns `std::expected<QJsonObject, std::string>` — fine or align to `TResult<QJsonObject>`.
     - `desktop/desktop_integration.cpp:729,755,1233-1280`: returns `bool` (swallowing I/O errors) for `setDefaultApp`/`addBookmark`/`removeBookmark` — can return `TResult<void>` on extracted classes while facade adapts to `bool` if needed.
     - `desktop/file_info_provider.cpp:491` (`setPermissions`): returns `std::optional<std::string>` error message instead of `TResult<void>`.
2. **Deducing `this`**:
   - `core/message.hpp:244-250` (collapses 6 duplicated `&`/`&&` builder overloads into 3 templates).
   - `desktop/native_bridge.cpp:152-177` (replaces per-wheel-tick `std::function` in recursive `findFlickableAt` lambda).
3. **`std::flat_map` / `std::flat_set` (small hot/static lookups only)**:
   - `desktop/desktop_integration.cpp:534` (`parseDesktopFile`: `std::flat_map<std::string_view, std::string_view>`).
   - `core/loaf_core.cpp:416,435,1744,1793,1815` (small sets of 0–10 hidden/ignored IDs).
   - `fs/file_pane_model.hpp:470` (inner per-file metadata map of 1–5 columns).
   - `desktop/file_info_provider.cpp:666` (`want` set of 1–10 extra columns).
4. **`std::ranges::contains`, `std::string_view::contains`, `std::views::enumerate`, `std::unreachable`**:
   - `core/util.cpp:224`, `core/core_helpers.cpp:30,151,153`, `desktop/drive_manager.cpp:349`, `desktop/icon_resolver.cpp:314`, `desktop/theme_engine.cpp:256`, `fs/file_pane_model.cpp:271,706,1249,1831`.

### C++20
1. **`constexpr` sorted lookup tables + `static_assert(std::ranges::is_sorted(...))` + `binary_search`/`lower_bound`**:
   - `fs/directory_scanner.cpp:419-557` (file classification + media extensions).
   - `desktop/file_info_provider.cpp:188-225` (`previewLanguage`, CC 70 → 3!).
   - `ui/loaf_format.cpp:43-87` (QuickLook syntax keywords).
   - `desktop/desktop_integration.cpp:241-285` (12 built-in terminals).
   - `core/settings_store.cpp:37-106` (68-key admin allowlist).
   - `fs/trash_service.cpp:308-315` (27-entry virtual FS list).
   - `fs/archive_service.cpp:168-191` (15 archive suffixes).
2. **`std::span` / `std::string_view` / `QStringView`**:
   - `fs/file_pane_model.hpp:111` (`CGroupedRowsModel::rebuild`), `core/startup.cpp:261`, `desktop/thumbnail_renderer.hpp:24` (`supportsMime(QStringView)`), `ui/loaf_format.cpp:110-315`, `desktop/native_bridge.cpp:736` (`QStringView::sliced`).
3. **Designated initializers, `<=>`, `std::erase_if`, `std::numbers::pi_v<float>`, `std::ranges::upper_bound` with projection**:
   - `fs/directory_scanner.cpp:96-102` (`0 <=> ord`), `fs/directory_scanner.cpp:573,640`, `core/loaf_core.cpp:1840`, `core/startup.cpp:304`, `core/settings_store.cpp:432` (`std::erase_if`), `graphics/{qr_code_item,selection_overlay_item}.cpp` (`std::numbers::pi_v<float>`), `fs/file_pane_model.cpp:446`.

### C++17 & Qt 6.12 Hygiene
1. **`std::visit(SOverloaded{...}, variant)`**: Replace `std::get_if` chains in `core/undo_stack.cpp:65-246`, `core/message.cpp:121-128`, `fs/directory_scanner.cpp:385-395`, `fs/file_pane_model.cpp:2063-2080`.
2. **`std::from_chars`**: Replace `std::stoul` try/catch and locale-dependent `QString::toDouble` in `desktop/icon_resolver.cpp:355`, `fs/search_service.cpp:56`, `desktop/native_bridge.cpp:433`.
3. **`[[nodiscard]]`**: Add to pure query methods & `CScopedFd::release()` across `file_pane_model.hpp`, `loaf_core.hpp`, `settings_store.hpp`, `native_bridge.hpp`, `keymap_registry.hpp`, `loaf_format.hpp`, `batch_rename_model.hpp`, `util.hpp`.
4. **`Qt::StringLiterals` (`u"..."_s`, `"..."_L1`, `"..."_ba`)** inside `.cpp` files (~400+ sites of `QStringLiteral`/`QLatin1StringView`/`QLatin1Char`), and **`QByteArray::fromRawData`** before immediate `QJsonDocument::fromJson(...)` (~20 sites).
5. **Drop unused headers** (compile-time hygiene):
   - `fs/directory_scanner.hpp:12` (`<set>`)
   - `fs/folder_watcher.hpp:7` (`qstring.h`)
   - `core/loaf_core.hpp:10,18` (`qqmlintegration.h`, `<unordered_map>`), `.cpp:29,31` (`qmetaobject.h`, `qpointer.h`)
   - `core/undo_stack.hpp:5` (`message.hpp`), `core/core_helpers.hpp:7` (`qstringlist.h`), `core/util.cpp:15` (`<fstream>`)
   - `desktop/native_bridge.hpp:5-6,16` (`qjsonarray.h`, `qjsonobject.h`, `<memory>`), `.cpp:31` (`qthreadpool.h`)
   - `desktop/mupdf_thumbnail_renderer.cpp:5` (`<stdckdint.h>`)
   - `fs/file_operation_runner.cpp:6` (`<algorithm>`), `fs/search_service.cpp:5` (`qstring.h`)
   - `graphics/{qr_code_item,selection_overlay_item}.hpp:4` (`qqmlintegration.h`)
   - Drop `<sstream>` across 6+ `.cpp` files once zero-copy `string_view` parsers replace `istringstream`/`ostringstream`.

---

## 5. Where Newer C++ Features Would Be a Regression (Honest Warnings — Do NOT Apply!)

1. **Adding `<meta>` or `<ranges>` to `cpp/pch/loaf_pch.hpp`**:
   - `<meta>` MUST NOT enter PCH or any `moc`-processed header (`moc` cannot parse `^^`/`template for`, and GCC 16 `template for` triggers `-Wshadow`).
   - `<ranges>` is heavy (~40k+ lines of template machinery); adding it to PCH increases PCH generation and parse footprint across all 69 QML AOT TUs that don't use `<ranges>`. Include `<ranges>` only in the `.cpp` files that need it.
2. **C++26 `pre(...)` contracts on `Q_INVOKABLE` slots or untrusted inputs**:
   - Dev/CI presets run `-fcontract-evaluation-semantic=enforce` (abort on violation). QML delegates routinely pass `-1` indices or empty paths during teardown/recycling, and config/IPC/portal JSON is untrusted external input. Keep defensive checks at QML/IPC boundaries.
3. **`std::flat_map` / `std::flat_set` on large dynamic sets**:
   - Do **NOT** replace `mSelectedPaths`, `mStarredPaths`, `mEntryMeta` outer map, `diffImpl`'s `pendingOld`, or `search_service`'s `visitedDirs` (thousands of elements with frequent single-element inserts/erases) with flat containers — $O(N)$ shifts will regress performance badly.
4. **Lazy `std::views::filter | std::views::transform | std::ranges::to<std::vector>()` in hot loops (`scan`, `rebuildVisibleRows`)**:
   - `views::filter` breaks `sized_range`, defeating `vector::reserve()` and causing repeated heap reallocations plus slower compile times and harder GDB stepping.
5. **`std::format` for `QString`-bound formatting**:
   - Verified NOT supported directly (`std::formatter<QString>` does not exist in Qt 6.12); forcing `std::format` + `QString::fromStdString` adds a `std::string` alloc + UTF-8→UTF-16 transcode vs direct `QString`/`QStringView` building.
6. **C++20/26 RAII guards inside `setjmp`/`longjmp` or MuPDF `fz_try` blocks**:
   - In `thumbnail_provider.cpp` (libpng `setjmp`) and `mupdf_thumbnail_renderer.cpp` (`fz_try`), `longjmp` skips C++ stack unwinding! Keep all RAII guards and owning state strictly in caller frames outside `setjmp`/`fz_try`.
7. **Unifying `glibFileUri` with `portal::pathToFileUri` or `CTrashService::encodePath`**:
   - Freedesktop Thumbnail Managing Standard mandates exact GLib safe characters (`-_.!~*'()/&=:@+$,`) for MD5 cache keys; altering escaping breaks cross-app thumbnail cache compatibility.
8. **Replacing `std::string` with `QString` everywhere OR vice versa**:
   - Keep filesystem/POSIX/D-Bus/core logic in UTF-8 `std::string`/`std::string_view`, and keep QML-bound/UI-model cached strings (`KeymapRegistry::mOverrides`, `BatchRenameModel` rows, `FilePaneModel` cached display strings) in `QString`/`QLatin1StringView` so conversions happen once at the boundary, never inside loops.
