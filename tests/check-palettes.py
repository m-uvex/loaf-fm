#!/usr/bin/env python3
"""Run after cargo build. Requires QtTest. Set LOAF_TEST_IMAGES for screenshots."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

QML = r'''
TestCase { id: test; when: false }
Timer { interval: 400; running: true; onTriggered: {
    try {
        function check(ok, msg) { if (!ok) throw new Error(msg); }
        function until(predicate, msg) {
            for (let n = 0; n < 200 && !predicate(); n++) test.wait(25);
            check(predicate(), msg);
        }
        function snap(name) {
            test.wait(600);
            if (ARTIFACTS) test.grabImage(window.contentItem.parent).save(ARTIFACTS + "/" + name + ".png");
        }
        function find(item, name) {
            if (item.objectName === name) return item;
            for (let i = 0; i < item.children.length; i++) {
                const found = find(item.children[i], name);
                if (found) return found;
            }
            return null;
        }
        const colorOf = (c) => c.toString().toLowerCase();
        window.width = 1200;
        window.height = 900;
        theme.themeMode = "dark";

        theme.accentName = "nord";
        check(colorOf(theme.background) === "#2e3440", "nord background " + theme.background);
        check(colorOf(theme.danger) === "#e8a191", "error colour");
        check(theme.paletteCatalog.errors.length === 1, "broken file reported");
        check(theme.paletteCatalog.errors[0].line === 5, "broken file line");

        theme.accentName = "night";
        check(colorOf(theme.primary) === "#ff79c6", "user palette");
        theme.themeMode = "light";
        check(theme.shownPalette === "wallpaper" && theme.accentName === "night", "dark-only in light");
        theme.themeMode = "dark";

        window.openSettings();
        let files = null;
        until(() => (files = find(window.contentItem, "paletteFiles")) !== null, "palette section");
        snap("palettes-picker");

        files.newPalette();
        until(() => files.paletteEditor.opened, "editor open");
        snap("palette-editor-simple");
        files.paletteEditor.tab = "advanced";
        snap("palette-editor-advanced");
        files.paletteEditor.close();

        const reply = JSON.parse(core.palette_save("", JSON.stringify({
            name: "Harness", dark: { primary: "#00ff88" } })));
        check(reply.value === "harness", "saved " + JSON.stringify(reply));
        theme.accentName = "harness";
        check(colorOf(theme.primary) === "#00ff88", "saved palette applies");

        // Deleting the chosen palette returns to the one before it.
        core.palette_delete("harness");
        until(() => theme.accentName === "night", "fallback, got " + theme.accentName);
        console.log("PALETTES_PASS");
    } catch (e) { console.error("PALETTES_FAILURE", e, e.stack); }
    Qt.quit();
} }
'''

NIGHT = '''loaf = 1
kind = "palette"
name = "Night Bloom"
base = "catppuccin"
[dark]
primary = "#ff79c6"
'''
BROKEN = '''loaf = 1
kind = "palette"
name = "Broken"
[dark]
primary = "pink"
'''

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as tmp:
    sandbox = Path(tmp)
    (sandbox / "folder").mkdir()
    for item in (root / "qml").iterdir():
        if item.name != "main.qml":
            (sandbox / item.name).symlink_to(item)
    source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
    harness = QML.replace("ARTIFACTS", json.dumps(os.getenv("LOAF_TEST_IMAGES", "")))
    (sandbox / "main.qml").write_text(source.rsplit("}", 1)[0] + harness + "}\n")
    env = dict(os.environ, LOAF_QML=str(sandbox / "main.qml"), QT_QPA_PLATFORM="offscreen",
               QT_QUICK_BACKEND="software", QT_FORCE_STDERR_LOGGING="1", QT_LOGGING_RULES="")
    for key in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
        (sandbox / key).mkdir()
        env[key] = str(sandbox / key)
    palettes = sandbox / "XDG_DATA_HOME/loaf/palettes"
    palettes.mkdir(parents=True)
    (palettes / "night.loaf").write_text(NIGHT)
    (palettes / "broken.loaf").write_text(BROKEN)
    result = subprocess.run([str(root / "target/debug/loaf"), "--new-window", str(sandbox / "folder")],
                            env=env, capture_output=True, text=True, timeout=60)
    output = result.stdout + result.stderr
    print(output)
    assert result.returncode == 0 and "PALETTES_PASS" in output
    assert not any(msg in output for msg in ("Binding loop", "ReferenceError:", "TypeError:", "Unable to assign"))
