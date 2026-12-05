# Phase 9 — QML Component Decomposition Audit (Plan Only)

**Scope**: All **63 `.qml` files** under `qml/` (**24,543 total lines**, **21,491 non-blank/non-comment LoC**), currently registered flat under `URI Loaf` in `CMakeLists.txt:275-339`. Target layout uses **Qt 6 QML sub-modules (`Loaf.*`)** per user preference. **No QML files were modified.**

---

## 9.1 Complete Per-File Metrics Table (Sorted by LoC)

Thresholds (calibrated to distribution — 13 strong candidates >300 LoC, 14 candidates 151–300 LoC): **>150 LoC = `CAND`**, **>300 LoC = `STRONG`**, **nesting >5 = `DEPTH`**, **>12 properties = `PROPS`**, **inline `Component {}` >30L = `COMP>30`**, **JS function >10L = `FN>10`**.

| File | Lines | LoC | Depth | Types | Props | `var` | Sigs | Fns | MaxFn | CmpN | MaxCp | StLn | Imp | Flags | Call |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---|
| `qml/main.qml` | 5625 | 5144 | 12 | 41 | 137 | 39 | 0 | 161 | 263 | 23 | 582 | 135 | 5 | `STRONG,DEPTH,PROPS,COMP>30,FN>10` | **Split (C++ + QML)** |
| `qml/FilePane.qml` | 3233 | 2944 | 14 | 35 | 137 | 32 | 2 | 85 | 93 | 7 | 609 | 74 | 6 | `STRONG,DEPTH,PROPS,COMP>30,FN>10` | **Split (C++ + QML)** |
| `qml/PCView.qml` | 1407 | 1274 | 12 | 29 | 37 | 19 | 0 | 40 | 67 | 6 | 32 | 22 | 5 | `STRONG,DEPTH,PROPS,COMP>30,FN>10` | **Split (C++ + QML)** |
| `qml/Theme.qml` | 1261 | 1110 | 2 | 3 | 140 | 12 | 0 | 40 | 163 | 0 | 0 | 0 | 1 | `STRONG,PROPS,FN>10` | **Extract to C++ singletons + `QtObject` singleton** |
| `qml/PropertiesDialog.qml` | 1050 | 979 | 10 | 30 | 52 | 14 | 1 | 9 | 27 | 0 | 0 | 34 | 5 | `STRONG,DEPTH,PROPS,FN>10` | **Split (6 lazy tabs + Hero)** |
| `qml/PickerWindow.qml` | 969 | 854 | 9 | 27 | 24 | 8 | 1 | 14 | 81 | 1 | 36 | 11 | 5 | `STRONG,DEPTH,PROPS,COMP>30,FN>10` | **Split (C++ controller + reuse PathBar/SearchBar)** |
| `qml/Sidebar.qml` | 939 | 821 | 8 | 15 | 41 | 8 | 11 | 6 | 154 | 0 | 0 | 51 | 5 | `STRONG,DEPTH,PROPS,FN>10` | **Split (C++ SidebarModel + RailButton/Divider/Resize)** |
| `qml/SettingsView.qml` | 695 | 599 | 9 | 15 | 20 | 5 | 3 | 9 | 19 | 11 | 1 | 47 | 4 | `STRONG,DEPTH,PROPS,FN>10` | **Split (NavRail + NavButton; kill `warmTimer`)** |
| `qml/QuickLook.qml` | 578 | 519 | 5 | 17 | 18 | 1 | 0 | 15 | 47 | 1 | 27 | 0 | 4 | `STRONG,PROPS,FN>10` | **Split (C++ formatter + 3 lazy preview bodies)** |
| `qml/settings/AppearanceTab.qml` | 562 | 467 | 8 | 15 | 17 | 2 | 0 | 1 | 12 | 0 | 0 | 4 | 3 | `STRONG,DEPTH,PROPS,FN>10` | **Split (AccentPalettePicker + IconTintPicker)** |
| `qml/settings/AboutTab.qml` | 529 | 448 | 9 | 18 | 22 | 5 | 0 | 7 | 60 | 0 | 0 | 5 | 5 | `STRONG,DEPTH,PROPS,FN>10` | **Split (C++ ContributorsService + Hero/Chip)** |
| `qml/components/LoafMenu.qml` | 515 | 435 | 6 | 10 | 18 | 6 | 0 | 30 | 29 | 0 | 0 | 0 | 4 | `STRONG,DEPTH,PROPS,FN>10` | **Refactor positioning/submenu controller; cohesive popup** |
| `qml/settings/ShareTab.qml` | 395 | 335 | 9 | 13 | 9 | 2 | 0 | 2 | 12 | 0 | 0 | 0 | 4 | `STRONG,DEPTH,FN>10` | **Extract `ActiveSharesCard`** |
| `qml/IconPickerDialog.qml` | 326 | 296 | 8 | 17 | 18 | 4 | 1 | 2 | 20 | 0 | 0 | 4 | 5 | `CAND,DEPTH,PROPS,FN>10` | **Keep cohesive; wrap in `Loader` inside `PropertiesDialog`** |
| `qml/components/GameLaunchCarousel.qml` | 330 | 289 | 7 | 13 | 10 | 3 | 1 | 2 | 10 | 0 | 0 | 12 | 5 | `CAND,DEPTH` | **Share `CarouselCardHeader`; move to `Loaf.FilePane`** |
| `qml/components/DiscCard.qml` | 310 | 276 | 5 | 8 | 29 | 4 | 3 | 0 | 0 | 0 | 0 | 7 | 5 | `CAND,PROPS` | **Move 39 RegExps to C++; keep card layout intact** |
| `qml/settings/NetworkTab.qml` | 318 | 274 | 7 | 9 | 13 | 6 | 2 | 7 | 12 | 0 | 0 | 0 | 4 | `CAND,DEPTH,PROPS,FN>10` | **Move URI/subtitle formatters to C++; lazy `renamePrompt`** |
| `qml/components/FileGridCard.qml` | 290 | 265 | 5 | 12 | 32 | 5 | 0 | 0 | 0 | 2 | 16 | 2 | 4 | `CAND,PROPS` | **Typed API + share `FileThumbnailIcon`; move to `Loaf.FilePane`** |
| `qml/ShareLinkDialog.qml` | 275 | 242 | 5 | 12 | 8 | 3 | 0 | 6 | 16 | 0 | 0 | 0 | 5 | `CAND,FN>10` | **Share `ExpressiveSpinner`; cohesive dialog** |
| `qml/Messages.qml` | 221 | 218 | 1 | 1 | 0 | 0 | 0 | 2 | 211 | 0 | 0 | 0 | 1 | `CAND,FN>10` | **Move translation switch to C++ `LoafFormat` (`QCoreApplication::translate`)** |
| `qml/components/LoafMenuItem.qml` | 231 | 198 | 5 | 11 | 13 | 0 | 2 | 5 | 9 | 0 | 0 | 3 | 3 | `CAND,PROPS` | **Share `PopInBehavior`; cohesive control** |
| `qml/settings/ShortcutsTab.qml` | 208 | 190 | 8 | 8 | 9 | 3 | 0 | 2 | 12 | 0 | 0 | 0 | 3 | `CAND,DEPTH,FN>10` | **Move group catalog to C++ `KeymapRegistry`** |
| `qml/OperationsPanel.qml` | 206 | 186 | 6 | 13 | 6 | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | `CAND,DEPTH` | **Share `ExpressiveSpinner`; lazy-load in `main.qml`** |
| `qml/settings/DefaultAppsTab.qml` | 217 | 183 | 5 | 8 | 14 | 5 | 0 | 6 | 18 | 0 | 0 | 0 | 3 | `CAND,PROPS,FN>10` | **Keep (cohesive once `matches()` deduplicated)** |
| `qml/BatchRenameDialog.qml` | 196 | 182 | 4 | 11 | 12 | 3 | 0 | 3 | 34 | 0 | 0 | 0 | 4 | `CAND,FN>10` | **Move regex preview/validation to C++ `BatchRenameModel`** |
| `qml/components/LoafSegmented.qml` | 225 | 181 | 8 | 13 | 28 | 2 | 1 | 4 | 9 | 0 | 0 | 6 | 4 | `CAND,DEPTH,PROPS` | **Remove `settingsView` coupling + share `PopInBehavior`** |
| `qml/settings/BehaviorTab.qml` | 195 | 161 | 4 | 7 | 10 | 0 | 0 | 1 | 12 | 0 | 0 | 0 | 3 | `CAND,FN>10` | **Keep (flat declarative settings card; drop `matches()` dup)** |
| `qml/components/LoafPopup.qml` | 188 | 144 | 4 | 5 | 10 | 0 | 0 | 8 | 27 | 0 | 0 | 2 | 4 | `FN>10` | **Keep (fix `window` → `Window.window` clamping)** |
| `qml/settings/TextTab.qml` | 162 | 138 | 4 | 7 | 6 | 1 | 0 | 1 | 12 | 0 | 0 | 0 | 3 | `FN>10` | **Keep (drop `matches()` dup)** |
| `qml/settings/SettingCard.qml` | 163 | 138 | 6 | 10 | 10 | 0 | 0 | 0 | 0 | 0 | 0 | 14 | 3 | `DEPTH` | **Keep (cohesive card scaffold)** |
| `qml/components/LoafButtonGroup.qml` | 174 | 132 | 6 | 9 | 20 | 3 | 1 | 2 | 14 | 0 | 0 | 7 | 2 | `DEPTH,PROPS,FN>10` | **Keep (cohesive M3E group)** |
| `qml/components/LoafSlider.qml` | 158 | 128 | 5 | 5 | 12 | 0 | 1 | 1 | 13 | 0 | 0 | 7 | 3 | `FN>10` | **Keep (remove `settingsView` reach + add keyboard stepping)** |
| `qml/components/LoafSelect.qml` | 135 | 113 | 3 | 8 | 7 | 3 | 1 | 1 | 16 | 0 | 0 | 4 | 5 | `FN>10` | **Keep (lazy-load inner `LoafMenu`; fix `import ".."`)** |
| `qml/components/LoafSwitch.qml` | 135 | 111 | 5 | 9 | 4 | 0 | 1 | 4 | 8 | 0 | 0 | 7 | 3 | `-` | **Keep (share `PopInBehavior` + a11y)** |
| `qml/components/LoafButton.qml` | 138 | 111 | 3 | 6 | 13 | 0 | 3 | 0 | 0 | 0 | 0 | 3 | 3 | `PROPS` | **Keep (add a11y/Tab focus)** |
| `qml/components/LoafListRow.qml` | 134 | 109 | 4 | 8 | 14 | 0 | 2 | 0 | 0 | 0 | 0 | 2 | 4 | `PROPS` | **Keep** |
| `qml/settings/AccessibilityTab.qml` | 131 | 104 | 4 | 6 | 7 | 0 | 0 | 1 | 12 | 0 | 0 | 0 | 3 | `FN>10` | **Keep (drop `matches()` dup)** |
| `qml/components/LoafTooltip.qml` | 141 | 104 | 2 | 5 | 6 | 0 | 0 | 3 | 18 | 0 | 0 | 10 | 3 | `FN>10` | **Keep (use `Window.window`)** |
| `qml/settings/FilesTab.qml` | 124 | 100 | 4 | 7 | 6 | 0 | 0 | 2 | 12 | 0 | 0 | 7 | 3 | `FN>10` | **Keep (drop `matches()` dup)** |
| `qml/settings/ExperimentalTab.qml` | 106 | 90 | 4 | 6 | 5 | 0 | 0 | 4 | 12 | 0 | 0 | 15 | 3 | `FN>10` | **Keep (drop `matches()` dup)** |
| `qml/components/LoafTextPrompt.qml` | 100 | 83 | 3 | 6 | 5 | 0 | 2 | 2 | 4 | 0 | 0 | 1 | 4 | `-` | **Keep (use `LoafTextField` inside)** |
| `qml/ConflictDialog.qml` | 87 | 78 | 7 | 8 | 6 | 3 | 0 | 2 | 8 | 0 | 0 | 0 | 4 | `DEPTH` | **Keep (cohesive dialog)** |
| `qml/Toast.qml` | 84 | 72 | 3 | 7 | 2 | 0 | 0 | 2 | 9 | 0 | 0 | 2 | 4 | `-` | **Keep** |
| `qml/components/DriveCard.qml` | 77 | 65 | 2 | 3 | 10 | 2 | 1 | 1 | 15 | 0 | 0 | 0 | 4 | `FN>10` | **Drop `formatBytes` dup; move to `Loaf.App`** |
| `qml/components/RemoteCard.qml` | 75 | 63 | 2 | 3 | 9 | 2 | 1 | 1 | 15 | 0 | 0 | 0 | 4 | `FN>10` | **Drop `formatBytes` dup; move to `Loaf.App`** |
| `qml/components/LoafDialog.qml` | 78 | 62 | 4 | 5 | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 4 | `-` | **Keep** |
| `qml/components/UsageBar.qml` | 74 | 61 | 2 | 4 | 10 | 0 | 0 | 1 | 4 | 0 | 0 | 10 | 4 | `-` | **Use single `Loader` + gate animation on `visible`** |
| `qml/components/TopIconButton.qml` | 71 | 59 | 2 | 5 | 4 | 0 | 1 | 1 | 6 | 0 | 0 | 2 | 3 | `-` | **Keep (use `ThemedIcon` + Tab focus)** |
| `qml/settings/SettingRow.qml` | 73 | 56 | 4 | 3 | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | `-` | **Keep** |
| `qml/components/LoafRadio.qml` | 66 | 56 | 4 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 3 | `-` | **Keep** |
| `qml/components/InlineRename.qml` | 64 | 54 | 2 | 1 | 5 | 0 | 2 | 1 | 9 | 0 | 0 | 0 | 3 | `-` | **Keep (past-tense signals `committed`/`cancelled`)** |
| `qml/shaders/WavyUsageBar.qml` | 54 | 49 | 4 | 3 | 17 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | `PROPS` | **Keep (shader uniforms)** |
| `qml/components/SectionHeader.qml` | 61 | 49 | 4 | 5 | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | `-` | **Keep** |
| `qml/components/LoafCheckBox.qml` | 51 | 45 | 3 | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 3 | `-` | **Keep** |
| `qml/components/LoafCard.qml` | 52 | 41 | 2 | 3 | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 3 | `-` | **DELETE (0 references — orphan)** |
| `qml/shaders/RoundedImage.qml` | 45 | 40 | 3 | 3 | 12 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | `-` | **Keep (fix `live: false` texture freeze)** |
| `qml/LoafIcon.qml` | 49 | 39 | 3 | 4 | 7 | 0 | 0 | 0 | 0 | 1 | 11 | 0 | 1 | `-` | **Keep / absorb dual system-icon path** |
| `qml/shaders/CircularProgress.qml` | 39 | 34 | 3 | 2 | 12 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | `-` | **Keep (fix premul alpha)** |
| `qml/components/SideRoundedRect.qml` | 47 | 33 | 2 | 2 | 6 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | `-` | **DELETE (obsolete Qt 6.4 workaround in Qt 6.12)** |
| `qml/components/LoafTextField.qml` | 25 | 24 | 2 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 3 | `-` | **Keep (reuse in `LoafTextPrompt` & `ColumnPickerDialog`)** |
| `qml/components/LoafListGroup.qml` | 32 | 23 | 2 | 2 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 3 | `-` | **Keep** |
| `qml/components/LoafQrCode.qml` | 30 | 22 | 2 | 2 | 4 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | `-` | **Flag over-fragmentation (thin wrapper over `QrCodeView`)** |
| `qml/settings/SettingDivider.qml` | 14 | 12 | 1 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | `-` | **Flag over-fragmentation (12-line hairline `Rectangle`)** |

---

## 9.2 Extract-to-C++ vs. Extract-to-QML Separation

### A. Business Logic That Must Move to C++ (`QML_SINGLETON` / `QML_ELEMENT` / `QAbstractListModel`)

| Current QML File & Lines | Current Responsibility in JS | Target C++ Type (Module) | Justification |
|---|---|---|---|
| `Theme.qml:7-91, 878-1261` (~450L) | 60+ persistent settings, JSON load/save, sidebar custom tabs/hidden drives/collapsed sections CRUD | `AppSettings` (`QML_SINGLETON`, `Loaf.Theme`) | Replaces 65 `on*Changed` JS handlers & `JSON.parse`/`stringify`; typed `Q_PROPERTY`s unlock `qmlsc` AOT. |
| `Theme.qml:93-204` (112L) | Default keybindings, `shortcutFor`, `setShortcut`, `keyEventToSequence`, `ShortcutsTab` group catalog | `KeymapRegistry` (`QML_SINGLETON`, `Loaf.Theme`) | Native `QKeySequence` conflict detection; single source of truth. |
| `Theme.qml:215-345`, `Messages.qml`, 3 card files | `formatBytes` (4× dup), `plural`, `relativeTime`, `absoluteTime`, `resolveRustMessage` | `LoafFormat` (`QML_SINGLETON`, `Loaf.Theme`) | Eliminates 4× `formatBytes` duplication and JS JSON message decoding. |
| `Theme.qml:437-759` (320L) | 8 dark/light palettes, wallpaper JSON resolver, `onColor()` luminance, `systemIcon()` | `ThemePalette` (`QML_SINGLETON`, extends `CThemeEngine`) | Avoids 300L JS palette literal & duplicates `CThemeEngine` math. |
| `main.qml:54-247` (194L) | `viewPrefsManager`: ancestor-climbing folder prefs + 500-dir LRU persistence | `ViewPrefsStore` (`QML_SINGLETON`, `Loaf.Theme`) | Pure path-hierarchy state machine + persistence. |
| `main.qml:854-1176` (320L) | Tab list, split snapshots, URI decoding, session save/restore | `TabSessionModel` (`QAbstractListModel`, `Loaf.App`) | Structured typed roles replace `property var tabs` + manual `tabsChanged()`. |
| `main.qml:3195-3697` (500L) | Context menu builders (`openItemMenu`, `openEmptyMenu`, `openWith`, `compress`, `rclone`, `kdeconnect`) | `ContextMenuBuilder` (`QML_SINGLETON`, `Loaf.App`) | Stops synchronous UI-thread JSON parsing of 6 data blobs per right-click. |
| `FilePane.qml:158-286` (130L) | List column widths, visibility catalog, persistence | `ColumnConfigModel` (`QML_ELEMENT`, `Loaf.FilePane`) | Keeps `pane0` and `pane1` column widths synchronized. |
| `FilePane.qml:356-409, 529-658, 1085-1389` (~450L + 90L dead Canvas) | Grouped-grid visual row projection, selection set, `SelectionOverlay` geometry | `CFilePaneModel` / `CSelectionOverlayItem` | Eliminates 100k-dir `JSON.parse(items_json_slice)` OOM & per-scroll JS churn (`F-HI-16`). |
| `Sidebar.qml:53-225` (172L) | Places/drives/custom-tabs/network flattening + string fingerprinting | `SidebarModel` (`QAbstractListModel`, `Loaf.App`) | Incremental row diffs kill scroll-jump & `Qt.callLater` focus hacks. |
| `QuickLook.qml:232-392` (160L) | 11-language regex syntax highlighter & Markdown-to-HTML parser | `QuickLookFormatter` in `CFileInfoProvider` worker | Eliminates UI-thread stalls on large source files. |
| `AboutTab.qml:78-220` (143L) | `XMLHttpRequest` GitHub REST client + N+1 `/users/{login}` fanout | `ContributorsService` (`QML_ELEMENT`, `Qt6::Network`) | Proper request cancellation on tab unload & shared cache. |
| `BatchRenameDialog.qml:28-82` (55L) | Regex/pattern preview & collision validator | `BatchRenameModel` (`QAbstractListModel`, `Loaf.Dialogs`) | Safe `QRegularExpression` + C++ unit testability. |
| `PickerWindow.qml:49-81, 148-176, 245-363` (~180L) | Portal request parser, save-extension rewrite, overwrite check, response builder | `PickerController` (`QML_ELEMENT`, backed by `CPortalService`) | Unit-testable portal protocol edge cases. |
| `DiscCard.qml:41-107` (67L) | 39-entry `RegExp` game emblem matcher per card instance | `CIconResolver::gameEmblemIcon()` | Eliminates 39 `RegExp` compilations per delegate. |

### B. Duplicated & Diverged Subtree Clusters (21 Clusters)

| ID | Pattern | Exact Locations | Count | Consolidation Target |
|---|---|---|---:|---|
| D1 | Path bar (breadcrumbs + text input + Tab completion) | `main.qml:1807-2101`, `PickerWindow.qml:474-677` | 2 | `Loaf.Components/PathBar.qml` |
| D2 | Search/filter pill bar + debounce + clear | `main.qml:2105-2240`, `PickerWindow.qml:681-761` | 2 | `Loaf.Components/SearchBar.qml` |
| D3 | Lazy overlay `Loader` + `Connections(onClosed)` + 1.5s unload `Timer` | `main.qml` (18×), `FilePane.qml` (2×), `PCView.qml` (3×), `PickerWindow.qml` (1×) | **24** | `Loaf.Components/LazyOverlayLoader.qml` (root IS `Loader`, 0 extra `Item`) |
| D4 | `formatBytes(bytes)` | `Theme.qml:215`, `PCView.qml:292`, `DriveCard.qml:26`, `RemoteCard.qml:24` | 4 | C++ `LoafFormat.formatBytes()` |
| D5 | `systemIcon(name)` (2 copies missing `core.icon_theme` dep!) | `main.qml:494`, `PickerWindow.qml:190`, `TopIconButton.qml:22` | 3 | C++ `ThemePalette.systemIcon()` |
| D6 | Dual Phosphor `LoafIcon` vs. system `Image` renderer | `main.qml:1997`, `PickerWindow.qml:633`, `FilePane.qml:2476`, `FileGridCard.qml:99`, `Sidebar.qml:836`, `PropertiesDialog.qml:362`, `TopIconButton.qml:43`, `IconPickerDialog.qml:113,293` | **9** | `Loaf.Components/ThemedIcon.qml` |
| D7 | M3E 7-shape morphing `MaterialShape` spinner | `ShareLinkDialog.qml:105-126`, `OperationsPanel.qml:61-81` | 2 | `Loaf.Components/ExpressiveSpinner.qml` |
| D8 | Styled pill `ScrollBar` | `FilePane.qml` (5×), `PCView.qml:967-980` | **6** | `Loaf.Components/LoafScrollBar.qml` (root IS `ScrollBar`) |
| D9 | Rubber-band marquee selection + edge-scroll timer | `FilePane.qml:1614-1723, 1830-1940, 2233-2405` | 3 | `Loaf.FilePane/RubberBandSelection.qml` |
| D10 | Grouped section header (`Text` + hairline) | `FilePane.qml:1948-1971, 2175-2199` | 2 | `Loaf.FilePane/GroupSectionHeader.qml` |
| D11 | File icon + thumbnail + symlink/starred badge | `FileGridCard.qml:94-177`, `FilePane.qml:2472-2522` | 2 | `Loaf.FilePane/FileThumbnailIcon.qml` |
| D12 | Settings nav rail button (`tabItem` vs `aboutNavBtn` dup) | `SettingsView.qml:249-354, 366-448` | 2 | `Loaf.Settings/SettingsNavButton.qml` *(keep `SidebarRailButton` separate to avoid wide API!)* |
| D13 | Settings tab `matches(keywords)` | All 11 `qml/settings/*Tab.qml` | **11** | `Loaf.Settings/SettingsSearch.qml` (`pragma Singleton`) |
| D14 | Carousel card header (Cookie emblem + title + prev/next) | `GameLaunchCarousel.qml:47-118`, `FilePane.qml:2876-2950` | 2 | `Loaf.FilePane/CarouselCardHeader.qml` |
| D15 | Staggered `popIn`/`popOut`/`reset` menu animation | `LoafMenuItem.qml:42`, `LoafSegmented.qml:50`, `LoafSwitch.qml:26` | 3 | `Loaf.Components/PopInBehavior.qml` (`QtObject`, 0 SG nodes) |
| D16 | Raw `TextField` duplicating `LoafTextField` | `LoafTextPrompt.qml:52`, `FilePane.qml:3128` | 2 | Use `LoafTextField` directly |
| D17 | Color swatch dot row | `AppearanceTab.qml:373-415`, `IconPickerDialog.qml:169-205` | 2 | `Loaf.Components/ColorSwatchRow.qml` |
| D18 | Reorderable visibility list row (`dots-six-vertical` + eye toggle) | `main.qml:4734-4815, 5521-5598` | 2 | `Loaf.Dialogs/ReorderableToggleRow.qml` |
| D19 | Grid/List keyboard navigation handler | `main.qml:1421-1473`, `PickerWindow.qml:380-424` | 2 | `FilePane.handleNavigationKey(event)` |
| D20 | Asymmetric-corner 2-Rectangle hack | `SideRoundedRect.qml`, `main.qml:2282-2298, 2350-2366` | 3 | Native Qt 6.12 `Rectangle` per-corner radii |
| D21 | `PCView` Places/Frequent cards duplicated across Grid & Carousel | `PCView.qml:1016-1139, 1156-1223` | 4 | `PcPlaceCard` + `PcFrequentChip` |

---

## 9.3 Per-Candidate Extraction Plans (Major God-Components)

> Every extracted QML file declares `pragma ComponentBehavior: Bound`, typed/required camelCase properties (zero `var` where structured/primitive types exist), past-tense signals, zero `parent.parent` chains, and zero foreign-id lookups (`theme`, `core`, `window`, `settingsView`).

### 1. `qml/main.qml` (5,625L → **~420L** shell orchestrator)
- **Responsibilities split out**:
  - **C++**: `ViewPrefsStore`, `TabSessionModel`, `ContextMenuBuilder`.
  - **Chrome (`Loaf.App` / `Loaf.Components`)**: `MainToolbar.qml` (~210L, composing shared `PathBar` ~240L, `SearchBar` ~130L, `ViewModeSplitButton` ~95L), `TabStrip.qml` (~280L, **lazy seam**: `Loader { active: tabModel.count > 1 }`), `MainStage.qml` (~170L, owning `pane1Loader`, `settingsLoader`, `pcLoader` lazy seams), `FileDragController.qml` (~130L), `GlobalShortcuts.qml` (~160L, non-visual).
  - **Dialogs/Menus (`Loaf.Dialogs` — all single-level `LazyOverlayLoader` seams unloaded 1.5s after close)**: `QuickLookHost.qml` (~80L), `SearchSettingsMenu.qml` (~95L), `ViewOptionsMenu.qml` (~85L), `SymlinkDialog.qml` (~90L), `PasswordDialog.qml` (~105L), `NetworkDriveDialog.qml` (~140L), `ConfirmDialog.qml` (~65L, reused by `PickerWindow`!), `PlaceEditDialog.qml` (~50L), `CustomizeSidebarDialog.qml` (~90L shell + 4 lazy tabs `Sidebar{Places,CustomTabs,Drives,Network}Tab.qml` ~110L each), `CustomizeContextMenuDialog.qml` (~130L). Unify the 6 `LoafTextPrompt` loaders into 1 reusable prompt loader.
- **Risks & Verification**: Replacing ambient `window.`/`core.` lookups requires passing explicit signals up to `main.qml` and singletons (`Theme`, `AppSettings`, `KeymapRegistry`); verify global keyboard shortcuts, drag-and-drop across panes/tabs, and portal-only startup (`--portal`) with `qmllint` + Soak S2/S3.

### 2. `qml/FilePane.qml` (3,233L → **~350L** pane coordinator)
- **Responsibilities split out**:
  - **C++**: `ColumnConfigModel`, selection set + grouped-grid projection + `SelectionOverlay` geometry in `CFilePaneModel`/`CSelectionOverlayItem`, shared midnight rollover signal in `CLoafCore` (removes per-pane 15s `midnightTimer`), delete ~90L dead Canvas JS.
  - **QML (`Loaf.FilePane`)**: `FilePaneHeader.qml` (~170L), `RubberBandSelection.qml` (~130L, 3× reuse), `GroupSectionHeader.qml` (~28L, 2× reuse), `FileThumbnailIcon.qml` (~110L, 2× reuse), `FileGridView.qml` (~170L, **lazy seam**), `FileGroupedGridView.qml` (~180L, **lazy seam**), `FileListHeader.qml` (~120L), `FileListRow.qml` (~220L, replaces 279L inline delegate), `FileListView.qml` (~180L, **lazy seam**), `BookshelfShelfRow.qml` (~195L) + `FileBookshelfView.qml` (~160L, **NEW lazy seam** — removes 400L eager view from Grid/List panes!), `ColumnPickerDialog.qml` (~115L, **lazy seam**), `CarouselCardHeader.qml` (~110L, 2× reuse).
  - **Refactor `FileGridCard.qml` (290L → ~190L)**: Drop 4 `var` props (`viewPane`, `hostWindow`, `engineModel`, `fileDragManager`), emit typed signals, stop `renameDelay` in `GridView.onPooled`.
- **Risks & Verification**: Maintain `reuseItems: true` delegate cleanliness, `pragma ComponentBehavior: Bound` required model roles, and verify 100k-dir scroll & marquee selection (Soak S4 + `QAbstractItemModelTester`).

### 3. `qml/Theme.qml` (1,261L → **~220L** `pragma Singleton` `QtObject`)
- Move settings (`AppSettings`), shortcuts (`KeymapRegistry`), formatters (`LoafFormat`), and palettes (`ThemePalette`) to C++ `QML_SINGLETON`s in `Loaf.Theme`. Convert `Theme.qml` root from `Item { visible: false }` to `QtObject` with `pragma Singleton`; replace `GraphicsInfo.api` inside `Theme.qml` with `NativeBridge.softwareRendering` (since `GraphicsInfo` only attaches to `Item`/`Window`).

### 4. `qml/PCView.qml` (1,407L → **~200L** dashboard coordinator, **unload-on-hide lazy seam**)
- Extract `PcHeroHeader.qml` (~130L), `PcCustomizePanel.qml` (~120L, **lazy seam**), `PcGamesSection.qml` (~120L, single `Loader` for grid vs carousel, drop redundant per-card `Loader`), `PcPlacesSection.qml` (~130L), `PcFrequentSection.qml` (~95L), `PcNetworkSection.qml` (~75L). Move drive/PC context menu building to `ContextMenuBuilder` so right-clicking a sidebar drive never triggers `pcOpened = true`! Move `DriveCard`/`RemoteCard` to `Loaf.App`.

### 5. `qml/PropertiesDialog.qml` (1,050L → **~180L** dialog shell)
- Extract `PropertiesStatTile.qml` (~65L), `PropertiesInfoRow.qml` (~55L), `PropertiesHeroCard.qml` (~190L), and **6 lazy-loaded tabs** via a single `Loader` (`Properties{Overview,Storage,Details,Permissions,OpenWith,Checksums}Tab.qml`, 60–140L each — cuts initial open item count by ~75%!), fix `parent.parent` at lines 711/947-950, and wrap `IconPickerDialog` in `LazyOverlayLoader`.

### 6. `qml/PickerWindow.qml` (969L → **~260L** portal window)
- Extract C++ `PickerController`, reuse `PathBar`, `SearchBar`, `ConfirmDialog`, and `FilePane.handleNavigationKey()`, and extract `PickerFooter.qml` (~130L).

### 7. `qml/Sidebar.qml` (939L → **~220L** rail container)
- Extract C++ `SidebarModel`, `SidebarRailButton.qml` (~190L), `SidebarSectionDivider.qml` (~75L, fixing `parent.parent` at line 682), and `SidebarResizeHandle.qml` (~55L).

### 8. `qml/SettingsView.qml` (695L → **~210L**) & `qml/settings/*`
- Remove `warmTimer`; extract `SettingsNavButton.qml` (~95L), `SettingsNavRail.qml` (~145L), `SettingsSearch.qml` singleton; pass typed `SettingsLayout` instead of foreign `settingsView` ID (42 sites); remove `settingsView` from `LoafSegmented` & `LoafSlider`; split `AppearanceTab` (`AccentPalettePicker`, `IconTintPicker`), `AboutTab` (C++ `ContributorsService` + `AboutHeroCard` + `ContributorChip`), `ShareTab` (`ActiveSharesCard`), `NetworkTab` (C++ formatters + lazy `renamePrompt`), `ShortcutsTab` (C++ `KeymapRegistry`).

### 9. `qml/QuickLook.qml` (578L → **~170L**)
- Move syntax highlighting/Markdown to C++ `QuickLookFormatter`; replace 8 resize `Loader`s with a `Repeater` over an inline `component ResizeEdge`; load `QuickLook{Image,Text,Fallback}View.qml` (~40–45L each) via **one** `Loader`.

---

## 9.4 Over-Fragmentation Guard

- **Splits explicitly REJECTED**:
  - Do **not** merge `SidebarRailButton` and `SettingsNavButton` (different concerns: DropArea + broom hover + middle-click vs. search match badge — merging creates a wide, brittle API).
  - Do **not** split flat declarative settings tabs (`BehaviorTab`, `TextTab`, `AccessibilityTab`, `FilesTab`, `ExperimentalTab`, `DefaultAppsTab`) once `matches()` is deduplicated.
  - Do **not** wrap `LazyOverlayLoader` or `LoafScrollBar` in an extra `Item` container (root must be `Loader` / `ScrollBar` directly to add 0 scene-graph nodes).
  - Do **not** split `LoafPopup`, `LoafDialog`, `LoafButton`, `LoafSwitch`, `LoafSlider`, `ConflictDialog`, or `Toast`.
- **Current tree over-fragmentation / orphans flagged**:
  - `qml/components/LoafCard.qml` (52L): **0 references** — orphan; delete.
  - `qml/components/SideRoundedRect.qml` (47L): obsolete Qt 6.4 hack; delete in favor of native Qt 6.12 `Rectangle` per-corner radii.
  - `qml/settings/SettingDivider.qml` (14L): trivial 12-line hairline `Rectangle`; inline or keep as thin primitive only if styling stays centralized.
  - `qml/components/LoafQrCode.qml` (30L): thin pass-through wrapper around `QrCodeView` (used once in `ShareLinkDialog.qml`).

---

## 9.5 Proposed Target Sub-Module Tree (`Loaf.*`) & Ordered Work Packages

Dependency direction is strictly acyclic: **`Loaf.Theme` → `Loaf.Shaders` → `Loaf.Components` → `{Loaf.FilePane, Loaf.Dialogs, Loaf.Settings}` → `Loaf.App` → `Loaf` (entry)**. Leaf modules NEVER import feature modules.

```text
qml/
├── theme/                  # URI Loaf.Theme (C++ singletons: AppSettings, KeymapRegistry, LoafFormat, ThemePalette)
│   └── Theme.qml           # pragma Singleton QtObject (~220L visual tokens + FontLoaders)
├── shaders/                # URI Loaf.Shaders
│   ├── CircularProgress.qml
│   ├── RoundedImage.qml
│   └── WavyUsageBar.qml
├── components/             # URI Loaf.Components (zero app/settings/window coupling!)
│   ├── ColorSwatchRow.qml  [NEW]
│   ├── ExpressiveSpinner.qml [NEW]
│   ├── InlineRename.qml
│   ├── LazyOverlayLoader.qml [NEW]
│   ├── LoafButton.qml
│   ├── LoafButtonGroup.qml
│   ├── LoafCheckBox.qml
│   ├── LoafDialog.qml
│   ├── LoafIcon.qml / ThemedIcon.qml
│   ├── LoafListGroup.qml
│   ├── LoafListRow.qml
│   ├── LoafMenu.qml
│   ├── LoafMenuItem.qml
│   ├── LoafPopup.qml
│   ├── LoafRadio.qml
│   ├── LoafScrollBar.qml   [NEW]
│   ├── LoafSegmented.qml
│   ├── LoafSelect.qml
│   ├── LoafSlider.qml
│   ├── LoafSwitch.qml
│   ├── LoafTextField.qml
│   ├── LoafTextPrompt.qml
│   ├── LoafTooltip.qml
│   ├── PathBar.qml         [NEW]
│   ├── PopInBehavior.qml   [NEW]
│   ├── SearchBar.qml       [NEW]
│   ├── SectionHeader.qml
│   ├── TopIconButton.qml
│   └── UsageBar.qml
├── filepane/               # URI Loaf.FilePane
│   ├── BookshelfShelfRow.qml [NEW]
│   ├── CarouselCardHeader.qml [NEW]
│   ├── ColumnPickerDialog.qml [NEW]
│   ├── DiscCard.qml
│   ├── FileBookshelfView.qml [NEW]
│   ├── FileGridCard.qml
│   ├── FileGridView.qml    [NEW]
│   ├── FileGroupedGridView.qml [NEW]
│   ├── FileListHeader.qml  [NEW]
│   ├── FileListRow.qml     [NEW]
│   ├── FileListView.qml    [NEW]
│   ├── FilePane.qml        (~350L)
│   ├── FilePaneHeader.qml  [NEW]
│   ├── FileThumbnailIcon.qml [NEW]
│   ├── GameLaunchCarousel.qml
│   ├── GroupSectionHeader.qml [NEW]
│   └── RubberBandSelection.qml [NEW]
├── dialogs/                # URI Loaf.Dialogs
│   ├── BatchRenameDialog.qml
│   ├── ConfirmDialog.qml   [NEW]
│   ├── ConflictDialog.qml
│   ├── CustomizeContextMenuDialog.qml [NEW]
│   ├── CustomizeSidebarDialog.qml [NEW] + Sidebar{Places,CustomTabs,Drives,Network}Tab.qml
│   ├── IconPickerDialog.qml
│   ├── NetworkDriveDialog.qml [NEW]
│   ├── PasswordDialog.qml  [NEW]
│   ├── PlaceEditDialog.qml [NEW]
│   ├── PropertiesDialog.qml (~180L) + Properties{HeroCard,StatTile,InfoRow,{Overview,Storage,Details,Permissions,OpenWith,Checksums}Tab}.qml
│   ├── QuickLook.qml (~170L) + QuickLook{Host,ImageView,TextView,FallbackView}.qml
│   ├── ReorderableToggleRow.qml [NEW]
│   ├── SearchSettingsMenu.qml [NEW]
│   ├── ShareLinkDialog.qml
│   ├── SymlinkDialog.qml   [NEW]
│   └── ViewOptionsMenu.qml [NEW]
├── settings/               # URI Loaf.Settings
│   ├── SettingsSearch.qml  [NEW, pragma Singleton]
│   ├── SettingsNavButton.qml [NEW]
│   ├── SettingsNavRail.qml [NEW]
│   ├── SettingsView.qml    (~210L)
│   ├── SettingCard.qml / SettingRow.qml / SettingDivider.qml
│   └── *Tab.qml + AccentPalettePicker.qml / IconTintPicker.qml / AboutHeroCard.qml / ContributorChip.qml / ActiveSharesCard.qml
└── app/                    # URI Loaf.App + entry Loaf/main.qml
    ├── FileDragController.qml [NEW]
    ├── GlobalShortcuts.qml [NEW]
    ├── MainStage.qml       [NEW]
    ├── MainToolbar.qml     [NEW]
    ├── OperationsPanel.qml
    ├── PCView.qml (~200L) + Pc{HeroHeader,CustomizePanel,GamesSection,PlacesSection,FrequentSection,NetworkSection}.qml + DriveCard.qml + RemoteCard.qml
    ├── PickerWindow.qml (~260L) + PickerFooter.qml [NEW]
    ├── Sidebar.qml (~220L) + Sidebar{RailButton,SectionDivider,ResizeHandle}.qml
    ├── TabStrip.qml        [NEW]
    ├── Toast.qml
    ├── ViewModeSplitButton.qml [NEW]
    └── main.qml            (~420L)
```

### Ordered QML Decomposition Work Packages
1. **WP-QML-1 (Unlock — C++ Singletons & Leaf Decoupling)**: Create `Loaf.Theme` singletons (`AppSettings`, `KeymapRegistry`, `LoafFormat`, `ThemePalette`, `Theme.qml` `QtObject`); remove `settingsView`/`window` coupling from `LoafSegmented`, `LoafSlider`, `LoafTooltip`, `LoafPopup`; delete orphans `LoafCard.qml` & `SideRoundedRect.qml`. *(Unlocks `pragma ComponentBehavior: Bound` & `qmlsc` AOT across all 63 files.)*
2. **WP-QML-2 (High-Reuse Duplicate Clusters)**: Extract `LazyOverlayLoader`, `LoafScrollBar`, `ThemedIcon`, `ExpressiveSpinner`, `PopInBehavior`, `PathBar`, `SearchBar`, `SettingsSearch`.
3. **WP-QML-3 (`PropertiesDialog` & `QuickLook` Lazy Splits)**: Split 6 lazy `PropertiesDialog` tabs + lazy `IconPickerDialog` + `QuickLook` C++ formatter & 3 lazy views.
4. **WP-QML-4 (`SettingsView` & `PCView` Decomposition + Unload)**: Kill `warmTimer`, split `SettingsNavRail`/`AppearanceTab`/`AboutTab` (C++ `ContributorsService`), split `PCView` sections and add unload-on-hide + decouple sidebar drive menus.
5. **WP-QML-5 (`FilePane` God-Component Split + C++ Models)**: Move selection/grouped-grid/column-config to C++ and extract `FileGridView`, `FileGroupedGridView`, `FileListView`, `FileListRow`, lazy `FileBookshelfView`, `RubberBandSelection`, `FileThumbnailIcon`, `FilePaneHeader`, `ColumnPickerDialog`.
6. **WP-QML-6 (`Sidebar`, `PickerWindow`, & `main.qml` Shell Decomposition)**: Extract `SidebarModel` + `TabSessionModel` + `ContextMenuBuilder` + `PickerController` + `MainToolbar` + `TabStrip` + `MainStage` + 10 extracted `Loaf.Dialogs` modals.
7. **WP-QML-7 (AOT & `qmllint`/`qmlformat` Enforcement)**: Enable `pragma ComponentBehavior: Bound`, eliminate remaining `property var`s, run `qmlformat`, re-enable `CompilerWarnings` in `.qmllint.ini`, and gate CI on 0 `all_qmllint` warnings.

---

## 9.6 Re-Runnable QML Metrics Script

```bash
#!/usr/bin/env bash
# Run from repo root: bash docs/review/qml-metrics.sh (or copy to scratch)
set -euo pipefail
printf "%-38s %5s %5s %5s %5s %5s %4s %4s %4s %5s %5s %5s %4s %4s %s\n" \
    "File" "Lines" "LoC" "Depth" "Types" "Props" "VarP" "Sigs" "Fns" "MaxFn" "CmpN" "MaxCp" "StLn" "Imp" "Flags"
gawk '
function strip_comments(line,    out, i, c, n, in_str, str_ch, nxt, prev) {
    out = ""; n = length(line); in_str = 0; str_ch = ""
    for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (in_block_comment) {
            if (c == "*" && i < n && substr(line, i+1, 1) == "/") { in_block_comment = 0; i++ }
            continue
        }
        if (in_str) {
            out = out c
            if (c == "\\" && i < n) { i++; out = out substr(line, i, 1) }
            else if (c == str_ch) in_str = 0
            continue
        }
        if (c == "\"" || c == "\x27") { in_str = 1; str_ch = c; out = out c; continue }
        if (c == "/" && i < n) {
            nxt = substr(line, i+1, 1); prev = (i > 1) ? substr(line, i-1, 1) : ""
            if (prev == "\\") { out = out c; continue }
            if (nxt == "/") break
            if (nxt == "*") { in_block_comment = 1; i++; continue }
        }
        out = out c
    }
    return out
}
function reset_file(fname) {
    cur_file = fname; total_lines = loc = in_block_comment = brace_depth = item_depth = max_item_depth = 0
    delete item_stack; delete types; type_count = props = var_props = sigs = fns = fn_over_10 = max_fn_lines = 0
    in_fn = fn_start_depth = fn_lines = comp_count = comp_over_30 = max_comp_lines = in_comp = comp_start_depth = comp_lines = 0
    state_block_lines = in_state_block = state_start_depth = imports = 0
}
function emit_file(    flags) {
    if (cur_file == "") return
    flags = ""
    if (loc > 300) flags = flags "STRONG,"
    else if (loc > 150) flags = flags "CAND,"
    if (max_item_depth > 5) flags = flags "DEPTH,"
    if (props > 12) flags = flags "PROPS,"
    if (comp_over_30 > 0) flags = flags "COMP>30,"
    if (fn_over_10 > 0) flags = flags "FN>10,"
    if (flags == "") flags = "-"; else sub(/,$/, "", flags)
    printf "%05d %-38s %5d %5d %5d %5d %5d %4d %4d %4d %5d %5d %5d %4d %4d %s\n", \
        loc, cur_file, total_lines, loc, max_item_depth, type_count, props, var_props, sigs, fns, max_fn_lines, comp_count, max_comp_lines, state_block_lines, imports, flags
}
FNR == 1 { emit_file(); reset_file(FILENAME) }
{
    total_lines++; clean = strip_comments($0); trimmed = clean; gsub(/^[ \t]+|[ \t]+$/, "", trimmed)
    if (trimmed == "") next
    loc++
    if (trimmed ~ /^import[ \t]+/) imports++
    if (trimmed ~ /^(readonly[ \t]+|required[ \t]+|default[ \t]+)*property[ \t]+/) { props++; if (trimmed ~ /property[ \t]+var[ \t]+/) var_props++ }
    if (trimmed ~ /^signal[ \t]+/) sigs++
    if (trimmed ~ /^function[ \t]+/) { fns++; if (!in_fn) { in_fn = 1; fn_start_depth = brace_depth; fn_lines = 0 } }
    if (trimmed ~ /(^|[ \t:])Component[ \t]*\{/) { comp_count++; if (!in_comp) { in_comp = 1; comp_start_depth = brace_depth; comp_lines = 0 } }
    if (!in_state_block && (trimmed ~ /^states[ \t]*:/ || trimmed ~ /^transitions[ \t]*:/ || trimmed ~ /^Behavior[ \t]+on[ \t]+/ || trimmed ~ /^Connections[ \t]*\{/)) { in_state_block = 1; state_start_depth = brace_depth }
    if (match(trimmed, /^([A-Z][A-Za-z0-9_.]*)[ \t]*\{/, m)) { if (!(m[1] in types)) { types[m[1]] = 1; type_count++ } }
    n = length(clean); in_s = 0; sc = ""; opens = closes = 0
    is_qml = (trimmed ~ /^([A-Z][A-Za-z0-9_.]*|[a-zA-Z0-9_]+[ \t]*:[ \t]*[A-Z][A-Za-z0-9_.]*)[ \t]*\{/)
    for (i = 1; i <= n; i++) {
        ch = substr(clean, i, 1)
        if (in_s) { if (ch == "\\" && i < n) i++; else if (ch == sc) in_s = 0; continue }
        if (ch == "\"" || ch == "\x27") { in_s = 1; sc = ch; continue }
        if (ch == "{") { brace_depth++; opens++; if (opens == 1 && is_qml) { item_depth++; item_stack[brace_depth] = 1; if (item_depth > max_item_depth) max_item_depth = item_depth } else item_stack[brace_depth] = 0 }
        else if (ch == "}") { if (item_stack[brace_depth] == 1) item_depth--; item_stack[brace_depth] = 0; brace_depth--; closes++ }
    }
    if (in_fn) { fn_lines++; if (brace_depth <= fn_start_depth && (opens > 0 || closes > 0)) { if (fn_lines > max_fn_lines) max_fn_lines = fn_lines; if (fn_lines > 10) fn_over_10++; in_fn = 0 } }
    if (in_comp) { comp_lines++; if (brace_depth <= comp_start_depth && (opens > 0 || closes > 0)) { if (comp_lines > max_comp_lines) max_comp_lines = comp_lines; if (comp_lines > 30) comp_over_30++; in_comp = 0 } }
    if (in_state_block) { state_block_lines++; if (brace_depth <= state_start_depth && trimmed !~ /\[$/) { if (trimmed ~ /\]$/ || closes > 0) in_state_block = 0 } }
}
END { emit_file() }
' $(find qml -name '*.qml' | sort) | sort -rn | cut -d' ' -f2-
```
