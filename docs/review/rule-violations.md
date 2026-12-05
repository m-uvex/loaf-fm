# Phase 3 — Rules Compliance Audit & Re-Runnable Commands

Automated and manual rule checks across `cpp/src/`, `cpp/m3shapes/`, `cpp/pch/`, `cpp/tests/`, and `qml/`. Every automatable check includes an exact command you can re-run from the repository root.

---

## 3.1 C++ / Qt Style & Architecture Rules

| Rule | Count | Status | Representative Locations | Re-Runnable Command |
|---|---:|---|---|---|
| `clang-format` per `.clang-format` (`cpp/src`, `cpp/pch`, `cpp/tests`) | **0** | **PASS** *(note: `cpp/m3shapes` excluded from `format_check`)* | — | `cmake --build --preset debug --target format_check` |
| Qt includes via source header (`"q*.h"`, no `<Q*>` or `<Qt*/...>`) | **10** | **FAIL** (`F-MED-12`) | `cpp/src/core/loaf_core.cpp:36`, `cpp/src/fs/file_pane_model.cpp:21` (`<QtConcurrent/qtconcurrentrun.h>` ×4); `cpp/m3shapes/cubic.h:3-4` (`<QPointF>`,`<QRectF>`); `cpp/m3shapes/material_shape.cpp:3-6` (`<QQuickWindow>`..`<QSGVertexColorMaterial>`) | `grep -rnE '#include[[:space:]]+<Q[A-Za-z0-9_/\.]+>' cpp/` |
| PCH header (`cpp/pch/loaf_pch.hpp`) has no `<Q*>` or project headers | **0** | **PASS** *(5 unused + 7 single-use headers flagged in `F-LOW-04`)* | — | `grep -rnE '#include[[:space:]]+(<Q|"\.\.)' cpp/pch/` |
| Project headers via relative includes (no `"src/..."` / `"cpp/..."`) | **0** | **PASS** | — | `grep -rnE '#include[[:space:]]+"(src\|cpp)/' cpp/` |
| Single-line `if`/`else` without braces (not `do`/`while`) | **35** | **FAIL** (`F-MED-12`) | 21 in `cpp/src/` (`desktop_integration.cpp:547`, `icon_resolver.cpp:339`, `loaf_core.cpp:828,834`, `startup.cpp:214,268,279`); 14 in `cpp/m3shapes/` (`float_mapping.cpp` ×6, `rounded_polygon.cpp` ×4) | `gawk '/^[[:space:]]*(if\|else if\|else)[[:space:]]*(\([^)]*\))?[[:space:]]*\{[[:space:]]*$/{s1=$0;l1=FNR;if(getline s2>0&&getline s3>0&&s2!~/^[[:space:]]*$/&&s2!~/[{}]/&&s2~/;[[:space:]]*$/&&s3~/^[[:space:]]*\}[[:space:]]*$/)print FILENAME":"l1":"s1" \| "s2}' $(find cpp/src cpp/m3shapes -name '*.hpp' -o -name '*.cpp' -o -name '*.h')` |
| Function bodies minimized in headers | **131** | **FAIL** (`F-MED-12`) | `file_pane_model.hpp` (36), `loaf_core.hpp` (23), `m3shapes/material_shape.h` (10), `m3shapes/feature.h` (9), `m3shapes/cubic.h` (9) | `grep -rnE '\{[[:space:]]*$|return[[:space:]].*;\s*\}' cpp/src/ cpp/m3shapes/ --include='*.hpp' --include='*.h' \| wc -l` |
| `C`/`S`/`I` type prefixes & `mVariable` members (no `m_*` or leading/trailing `_`) | **4** in `cpp/src`+`tests`; **100+** in `m3shapes` | **FAIL** (`F-MED-12`) | `desktop_integration.cpp:1304` (`_stamp`), `network_service.cpp:218` (`_port`), `test_icon_resolver.cpp:47` (`_name`), `test_network_service.cpp:137` (`_k`); `cpp/m3shapes/` (`MaterialShape`, `Cubic`, `m_points`, `m_cubics`, …); plus 137 legacy `snake_case` `Q_INVOKABLE`s on `CLoafCore`/`CFilePaneModel` | `grep -rnE '\b_[a-zA-Z0-9]+\b\|\bm_[a-zA-Z0-9]+\b' cpp/src/ cpp/m3shapes/ cpp/tests/` |
| No `using namespace std;` | **0** | **PASS** | — | `grep -rnE 'using[[:space:]]+namespace[[:space:]]+std' cpp/` |
| No `_` placeholder | **0** | **PASS** | — | `grep -rnE '\b_\b' cpp/src/` |
| No uninitialized primitive members | **0** | **PASS** | — | Manual header review across `cpp/src/` |
| No unjustified `malloc`/`free`/`calloc`/`realloc` | **0** | **PASS** | — | `grep -rnE '\b(malloc\|calloc\|realloc\|free)\s*\(' cpp/src/` |
| C APIs wrapped in RAII | **2** | **FAIL** (`F-MED-12`) | Raw `QRcode*` + manual `QRcode_free` in `share_service.cpp:32-39` and `qr_code_item.cpp:127-134` (`CScopedFd` is compliant) | `grep -rn 'QRcode_encode' cpp/src/` |
| `QML_ELEMENT` / `QML_NAMED_ELEMENT` / `QML_SINGLETON` only (no `qmlRegisterType` / context properties) | **0** | **PASS** | — | `grep -rnE '\b(qmlRegisterType\|qmlRegisterSingletonType\|setContextProperty)\b' cpp/src/` |
| Every `Q_PROPERTY` has `NOTIFY` unless `CONSTANT` | **0** | **PASS** | — | `gawk '/Q_PROPERTY\(/{if($0!~/NOTIFY/&&$0!~/CONSTANT/)print FILENAME":"FNR":"$0}' $(find cpp/src cpp/m3shapes -name '*.hpp' -o -name '*.h')` |
| No blocking calls on UI thread or QML-invoked slots | **12** `waitFor*` + sync I/O | **FAIL** (`F-HI-12`, `F-HI-11`) | `CLoafCore()` 2× `gsettings` + bookmark/200-visit `stat()`, `undo()`/`redo()`, `quick_look()`, `set_permissions()`, `create_from_template()`, `gioSetIcon` (`icon_resolver.cpp:283,304`), `stopShare()` (`share_service.cpp:128`) | `grep -rnE '\b(waitForFinished\|waitForReadyRead\|waitForConnected\|QEventLoop\|QThread::(m\|u)?sleep)\b' cpp/src/` |
| GCC warnings (`-Wall -Wextra -Wpedantic -Wshadow -Werror`) | **1** | **FAIL** (`F-BLK-10`) | `cpp/src/graphics/throughput_graph_item.cpp:53:26` (`-Wshadow` on `d`) | `cmake --build --preset ci` |

---

## 3.2 QML Rules & Tooling Blind Spots

| Rule | Count | Status | Representative Locations | Re-Runnable Command |
|---|---:|---|---|---|
| `qmlformat` per `.qmlformat.ini` | **56 / 63** | **FAIL** (`F-HI-21`) | 56 QML files differ from `qmlformat` output (not checked by `format_check` target!) | `for f in $(find qml -name '*.qml' \| sort); do diff -q "$f" <(qmlformat "$f") >/dev/null \|\| echo "$f"; done \| wc -l` |
| `qmllint` (`all_qmllint`) clean | **2,477** (exit **255**) | **FAIL** (`F-BLK-10`) | `2,429` `[unqualified]`, `39` `[missing-property]`, `2` `[id-shadows-member]` (`GameLaunchCarousel.qml:48,124`), `2` `[attached-property-reuse]` (`LoafSlider.qml:137`, `FilePane.qml:3176`), `2` `[Quick.layout-positioning]` (`OperationsPanel.qml:56`), `3` var-hoist | `cmake --build --preset debug --target all_qmllint` |
| **Tooling Blind Spot**: `.qmllint.ini` disabled checks | **8** disabled categories | **FAIL** (`F-MED-13`, `F-HI-21`) | `.qmllint.ini:12,28-30,34,53,56,79` disables `CompilerWarnings`, `ImportFailure`, `FunctionUsedBeforeDeclaration`, `LintPluginWarnings`, `Quick.AttachedPropertyReuse`, `Quick.ControlsAttachedPropertyReuse`, `Void` — hiding **4,144 `[compiler]` AOT failures**! | `grep -n '=disable' .qmllint.ini` |
| `pragma ComponentBehavior: Bound` | **60 / 63** missing | **FAIL** (`F-HI-21`) | Only `qml/shaders/{WavyUsageBar,CircularProgress,RoundedImage}.qml` declare it | `for f in $(find qml -name '*.qml' \| sort); do grep -q 'pragma ComponentBehavior: Bound' "$f" \|\| echo "$f"; done \| wc -l` |
| Typed properties (avoid `property var`) | **209** | **FAIL** (`F-HI-21`) | `main.qml` (39), `FilePane.qml` (32), `PCView.qml` (19), `PropertiesDialog.qml` (14), `Theme.qml` (12), `Sidebar.qml` (8), `PickerWindow.qml` (8) | `grep -rnE '\bproperty[[:space:]]+var\b' qml/ \| wc -l` |
| Inline `Component {}` > 30 lines / one component per file | **19** anon + **4** named | **FAIL** (`F-MED-10`) | `main.qml:4681` (661L), `FilePane.qml:2040` (654L), `FilePane.qml:1787` (223L), `Sidebar.qml:746` (`RailButton` 193L), `PropertiesDialog.qml:175,227,286` | See `qml-metrics.sh` in [qml-decomposition.md](file:///home/myamusashi/Projects/loaf-fm/docs/review/qml-decomposition.md) |
| No business logic in QML (`JSON.parse`, parsers, XHR, geometry) | **94** `JSON.parse` + 15 C++ candidates | **FAIL** (`F-MED-10`, `F-HI-16`) | `FilePane.qml:139` (100k-dir `JSON.parse`), `QuickLook.qml:232-392` (Markdown/syntax highlighter), `AboutTab.qml:78-220` (`XMLHttpRequest`), `main.qml:54-247, 854-1176, 3195-3697` | `grep -rn 'JSON\.parse' qml/ \| wc -l` |
| `Qt.callLater` must have a why-comment | **32 / 36** unexplained | **FAIL** (`F-MED-13`) | `SettingsView.qml:133,134,246,247`, `FilePane.qml:83,85,454`, `LoafMenu.qml:287`, `InlineRename.qml:53`, `LoafButtonGroup.qml:27` | `grep -rn 'Qt\.callLater' qml/` |
| Declaration order (`id` → properties → signal handlers → children) | **76** props + **18** handlers | **FAIL** (`F-MED-13`) | `main.qml` (33 props, 4 handlers), `FilePane.qml` (28 props, 5 handlers), `Sidebar.qml` (4 handlers), `AboutTab.qml` (4 props) | Audited via brace-depth AST pass |
| `QtObject` for non-UI holders | **1** violation | **FAIL** (`F-MED-13`) | `qml/Theme.qml:3` uses `Item { visible: false }` instead of `QtObject` | `head -n 5 qml/Theme.qml qml/Messages.qml` |
| No `parent.parent` chains | **5** | **FAIL** (`F-MED-13`) | `Sidebar.qml:682`, `PropertiesDialog.qml:711, 947, 949, 950` | `grep -rn 'parent\.parent' qml/` |
| Past-tense signal names | **2** | **NIT** (`F-NIT-01`) | `qml/components/InlineRename.qml:16-17` (`commit`, `cancel`) | `grep -rnE '^[[:space:]]*signal[[:space:]]+' qml/` |
| No nested `Loader` chains / redundant always-active `Loader`s | **65** `Loader`s (multiple chains) | **FAIL** (`F-MED-08`, `F-LOW-02`) | `pane1Loader` → `FilePane` → view `Loader`s; `QuickLook.qml:84-147` (8 always-active resize `Loader`s); `PCView.qml:945,991` (`Loader` inside `DiscCard` delegates) | `grep -rnE '^[[:space:]]*Loader[[:space:]]*\{' qml/ \| wc -l` |
| Import style (`<ModuleURI>.<path>` unless same dir) | **9** relative/mixed | **FAIL** (`F-MED-10`) | `LoafSelect.qml:5` (`import ".."`), 8 files mixing `import Loaf` with `import "components"` / `import "../shaders"` | `grep -rnE '^import[[:space:]]+"' qml/` |
| No underscore-prefixed QML `id`s or `property` names | **0** | **PASS** | — | `grep -rnE '(id:[[:space:]]*_\|property[[:space:]]+[A-Za-z0-9_<>]+[[:space:]]+_)' qml/` |
