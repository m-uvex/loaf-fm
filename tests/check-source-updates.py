#!/usr/bin/env python3
"""Headless QtTest UI verification for source-preserving Loaf update buttons.

Build first (`cargo build`); optional first argument selects the binary.
Runs only against disposable temporary Git checkouts and a controlled fake
`scripts/update-loaf` helper. Never touches the real repository or personal checkout.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

FAKE_UPDATE_LOAF = r'''#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path


def get_pid_start_ticks(pid: int):
    try:
        raw = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    rparen = raw.rfind(")")
    if rparen < 0:
        return None
    fields = raw[rparen + 2 :].split()
    if len(fields) <= 19:
        return None
    try:
        return int(fields[19])
    except ValueError:
        return None


def atomic_write_json(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f".{path.name}.tmp.{os.getpid()}"
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def run_worker(channel: str, source_root: Path) -> int:
    launcher_dir = source_root / "target" / "dev-launcher"
    status_path = launcher_dir / "update-status.json"
    mode_path = launcher_dir / "fixture-mode.json"
    modes = json.loads(mode_path.read_text(encoding="utf-8"))
    idx_path = launcher_dir / "worker-seq.txt"
    seq = int(idx_path.read_text(encoding="utf-8")) if idx_path.is_file() else 0
    idx_path.write_text(str(seq + 1), encoding="utf-8")
    scenario = modes[seq] if seq < len(modes) else modes[-1]
    op_id = f"op-{seq + 1}-{os.getpid()}"
    pid = os.getpid()
    ticks = get_pid_start_ticks(pid)

    def write_status(state: str, stage: str, message: str, conflicts=None, backup=None):
        atomic_write_json(
            status_path,
            {
                "state": state,
                "channel": channel,
                "stage": stage,
                "message": message,
                "conflicts": conflicts or [],
                "backup": backup,
                "operation_id": op_id,
                "pid": pid,
                "pid_start_ticks": ticks,
                "original_head": "0000000000000000000000000000000000000000",
                "original_branch": "main",
                "candidate_path": None,
                "target_commit": "1111111111111111111111111111111111111111",
            },
        )

    if scenario == "fast_die_before_status":
        print("Error: simulated preflight failure before status", flush=True)
        return 1

    if scenario == "slow_success":
        write_status("running", "fetch", f"Fetching latest {channel} from upstream.")
        time.sleep(0.7)
        write_status("running", "build", "Building merged candidate source.")
        time.sleep(0.25)
        # Exercise atomic replacement of the running cached binary.
        target_bin = launcher_dir / "loaf"
        tmp_bin = launcher_dir / f".loaf.tmp.{os.getpid()}"
        shutil.copy2(target_bin, tmp_bin)
        os.replace(tmp_bin, target_bin)
        write_status(
            "succeeded",
            "complete",
            f"Updated from {channel} v1.2.3 with local changes preserved; new build is ready for the next launch.",
        )
        return 0

    if scenario == "conflict_error":
        write_status("running", "merge", "Merging upstream changes.")
        time.sleep(0.2)
        write_status(
            "failed",
            "merge",
            "Merge conflict in candidate worktree (<b>src/main.rs</b>, docs/notes.md).",
            conflicts=["<b>src/main.rs</b>", "docs/notes.md"],
            backup={
                "source_root": str(source_root),
                "stash_oid": "deadbeef1234",
                "stash_marker": f"loaf-update:{op_id}",
                "journal_path": str(source_root / ".git" / "loaf-updater-journal.json"),
            },
        )
        return 1

    if scenario == "reopen_worker":
        write_status("running", "build", "Building merged candidate source in background.")
        time.sleep(1.2)
        write_status(
            "succeeded",
            "complete",
            "Updated from release v9.9.9 with local changes preserved; new build is ready for the next launch.",
        )
        return 0

    print(f"Error: unknown fixture scenario {scenario}", flush=True)
    return 1


def main() -> int:
    import argparse

    parser = argparse.ArgumentParser()
    parser.add_argument("--channel", required=True)
    parser.add_argument("--source-root", required=True)
    parser.add_argument("--detach", action="store_true")
    parser.add_argument("--worker", action="store_true")
    args = parser.parse_args()

    source_root = Path(args.source_root).resolve()
    launcher_dir = source_root / "target" / "dev-launcher"
    launcher_dir.mkdir(parents=True, exist_ok=True)
    log_path = launcher_dir / "update.log"

    if args.detach:
        inv_path = launcher_dir / "invocations.jsonl"
        with inv_path.open("a", encoding="utf-8") as f:
            f.write(
                json.dumps(
                    {
                        "channel": args.channel,
                        "source_root": str(source_root),
                        "argv": sys.argv[1:],
                    }
                )
                + "\n"
            )
        with log_path.open("a", encoding="utf-8") as log_f:
            proc = subprocess.Popen(
                [
                    sys.executable,
                    str(Path(__file__).resolve()),
                    "--channel",
                    args.channel,
                    "--source-root",
                    str(source_root),
                    "--worker",
                ],
                cwd=str(source_root),
                stdin=subprocess.DEVNULL,
                stdout=log_f,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                close_fds=True,
            )
        print(json.dumps({"detached_pid": proc.pid, "log_path": str(log_path)}), flush=True)
        return 0

    return run_worker(args.channel, source_root)


if __name__ == "__main__":
    sys.exit(main())
'''


QML_COMMON = r"""
TestCase { id: updateTest; when: false }
function uCheck(ok, msg) { if (!ok) throw new Error(msg); }
function uWait(pred, msg, timeout) {
    for (var i = 0; i < (timeout || 6000) / 20 && !pred(); ++i) updateTest.wait(20);
    uCheck(pred(), msg);
}
function uFind(item, pred) {
    if (!item) return null;
    if (pred(item)) return item;
    var kids = item.children || [];
    for (var i = 0; i < kids.length; ++i) {
        var f = uFind(kids[i], pred);
        if (f) return f;
    }
    return null;
}
function uFindAll(item, pred, out) {
    out = out || [];
    if (!item) return out;
    if (pred(item)) out.push(item);
    var kids = item.children || [];
    for (var i = 0; i < kids.length; ++i) uFindAll(kids[i], pred, out);
    return out;
}
function uHasText(item, needle) {
    return !!uFind(item, function(node) {
        return node.visible && typeof node.text === "string" && node.text.indexOf(needle) !== -1;
    });
}
function uOpenSettings() {
    var settingsBtn = uFind(sidebar, function(node) {
        return node.accessibleName === qsTr("Settings") && typeof node.clicked === "function";
    });
    uCheck(settingsBtn, "Sidebar Settings button missing");
    updateTest.mouseClick(settingsBtn, settingsBtn.width / 2, settingsBtn.height / 2, Qt.LeftButton);
    uWait(function() { return window.activeView === "settings" && settingsLoader.item; }, "Settings view did not open");
    updateTest.wait(100);
}
function uClickNavTab(tabName) {
    var sv = settingsLoader.item;
    var item = uFind(sv, function(node) {
        return node.visible && typeof node.text === "string" && node.text === tabName;
    });
    if (item && item.parent) {
        var p = item.mapToItem(sv, item.width / 2, item.height / 2);
        updateTest.mouseClick(sv, p.x, p.y, Qt.LeftButton);
        updateTest.wait(120);
        return;
    }
    // Compact mode hides nav labels; fall back to clicking the About/Experimental nav item by accessibleName or index.
    var alt = uFind(sv, function(node) {
        return node.accessibleName === tabName || (node.modelData && node.modelData.name === tabName);
    });
    uCheck(alt, "Settings nav tab not found: " + tabName);
    updateTest.mouseClick(alt, alt.width / 2, alt.height / 2, Qt.LeftButton);
    updateTest.wait(120);
}
function uFindButton(label) {
    var sv = settingsLoader.item;
    var btn = uFind(sv, function(node) {
        return node.visible && node.text === label && typeof node.clicked === "function";
    });
    uCheck(btn, "Button not found: " + label);
    var ancestor = btn.parent;
    while (ancestor) {
        if (typeof ancestor.contentY === "number" && typeof ancestor.contentHeight === "number"
                && ancestor.contentItem && ancestor.height > 0) {
            var top = btn.mapToItem(ancestor.contentItem, 0, 0).y;
            var origin = ancestor.originY || 0;
            var target = ancestor.contentY;
            if (top < target + 12) target = top - 12;
            else if (top + btn.height > target + ancestor.height - 12)
                target = top + btn.height - ancestor.height + 12;
            ancestor.contentY = Math.max(origin, Math.min(Math.max(origin,
                origin + ancestor.contentHeight - ancestor.height), target));
        }
        ancestor = ancestor.parent;
    }
    updateTest.wait(50);
    return btn;
}
"""


QML_SUPPORTED = QML_COMMON + r"""
Timer {
    interval: 120; running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            window.width = 1100; window.height = 760;
            uOpenSettings();
            uWait(function() {
                var d = JSON.parse(core.update_details_json || "{}");
                return d.checked === true;
            }, "Initial update check did not complete");
            uCheck(core.update_supported === true, "Expected update_supported === true");

            // 1. Create two extra same-process LoafCore subscribers to verify multi-subscriber fanout,
            //    duplicate-start rejection during busy, and safe subscriber destruction.
            var secondCore = Qt.createQmlObject('import app.loaf; LoafCore {}', window, "secondCore");
            var thirdCore = Qt.createQmlObject('import app.loaf; LoafCore {}', window, "thirdCore");
            uWait(function() {
                var d2 = JSON.parse(secondCore.update_details_json || "{}");
                var d3 = JSON.parse(thirdCore.update_details_json || "{}");
                return d2.checked === true && d3.checked === true;
            }, "Secondary LoafCore subscribers did not initialize");
            uCheck(secondCore.update_supported === true && thirdCore.update_supported === true,
                "Secondary subscribers did not observe update_supported");

            // About tab: click "Update to latest release", verify busy disables both buttons,
            // verify both extra subscribers observe busy + progress, destroy one mid-run,
            // attempt duplicate start from secondCore, and wait for completion across survivors.
            uClickNavTab(qsTr("About Loaf"));
            uWait(function() { return uHasText(settingsLoader.item, "Update to latest release"); }, "About update button not rendered");
            var releaseBtn = uFindButton("Update to latest release");
            uCheck(releaseBtn.enabled, "Release update button should be enabled");
            uCheck(releaseBtn.Accessible.name.indexOf("Update to latest release") !== -1, "Release button Accessible.name missing");
            updateTest.mouseClick(releaseBtn, releaseBtn.width / 2, releaseBtn.height / 2, Qt.LeftButton);

            uWait(function() {
                return core.update_busy === true && secondCore.update_busy === true && thirdCore.update_busy === true;
            }, "update_busy did not reach all same-process subscribers");
            uCheck(!releaseBtn.enabled, "Release button must be disabled while busy");
            uWait(function() {
                return secondCore.update_status.indexOf("Fetching") !== -1 || secondCore.update_status.indexOf("Building") !== -1;
            }, "Progress did not fan out to second LoafCore subscriber");

            // Destroy thirdCore mid-update and request another update via secondCore while busy.
            thirdCore.destroy();
            updateTest.wait(40);
            secondCore.start_source_update("main");

            uClickNavTab(qsTr("Experimental"));
            uWait(function() { return uHasText(settingsLoader.item, "Update from main"); }, "Experimental update button not rendered");
            var mainBtn = uFindButton("Update from main");
            uCheck(!mainBtn.enabled, "Main button must also be disabled while release update is busy");
            uCheck(uHasText(settingsLoader.item, "unfinished"), "Explicit unfinished-changes warning missing on Experimental tab");
            // Clicking disabled main button must not trigger another update.
            updateTest.mouseClick(mainBtn, mainBtn.width / 2, mainBtn.height / 2, Qt.LeftButton);

            uWait(function() { return !core.update_busy && !secondCore.update_busy; }, "Slow release update did not finish across subscribers", 8000);
            uCheck(secondCore.update_status.indexOf("ready for the next launch") !== -1,
                "Second subscriber missed completion status: " + secondCore.update_status);
            uCheck(uHasText(settingsLoader.item, "ready for the next launch"), "Expected ready-for-next-launch status");
            uClickNavTab(qsTr("About Loaf"));
            uCheck(uHasText(settingsLoader.item, "ready for the next launch"), "About tab missing ready-for-next-launch status");
            secondCore.destroy();

            // 2. Fast die before status: previous status is still "succeeded", must NOT accept stale success!
            uClickNavTab(qsTr("Experimental"));
            mainBtn = uFindButton("Update from main");
            uWait(function() { return mainBtn.enabled; }, "Main button did not re-enable");
            updateTest.mouseClick(mainBtn, mainBtn.width / 2, mainBtn.height / 2, Qt.LeftButton);
            uWait(function() { return core.update_busy || core.update_status.indexOf("simulated preflight failure") !== -1; },
                "Fast-die failure did not update state", 5000);
            uWait(function() { return !core.update_busy; }, "Fast-die update left busy stuck");
            uCheck(core.update_status.indexOf("simulated preflight failure") !== -1,
                "Expected log error from fast-die helper, got: " + core.update_status);
            uCheck(core.update_status.indexOf("ready for the next launch") === -1,
                "Stale success leaked into fast-die failure");

            // 3. Conflict + backup recovery details via real click on "Update from main",
            //    including markup-looking filename rendered literally with Text.PlainText.
            mainBtn = uFindButton("Update from main");
            updateTest.mouseClick(mainBtn, mainBtn.width / 2, mainBtn.height / 2, Qt.LeftButton);
            uWait(function() { return !core.update_busy && uHasText(settingsLoader.item, "<b>src/main.rs</b>"); },
                "Literal markup-looking conflict filename not shown after main update failure", 6000);
            var conflictNode = uFind(settingsLoader.item, function(node) {
                return node.visible && typeof node.text === "string"
                    && node.text.indexOf("Conflicting paths:") !== -1
                    && node.text.indexOf("<b>src/main.rs</b>") !== -1;
            });
            uCheck(conflictNode && conflictNode.textFormat === Text.PlainText,
                "Conflict text must use Text.PlainText");
            uCheck(uHasText(settingsLoader.item, "docs/notes.md"), "Second conflict filename missing");
            uCheck(uHasText(settingsLoader.item, "deadbeef1234"), "Backup stash OID missing");
            uCheck(uHasText(settingsLoader.item, "loaf-updater-journal.json"), "Recovery journal path missing");

            // 4. Compact layout check (640x420): warning, buttons, conflicts, backup remain visible & non-zero.
            window.width = 640; window.height = 420;
            updateTest.wait(150);
            uCheck(settingsLoader.item.isCompact === true, "SettingsView did not enter compact mode");
            mainBtn = uFindButton("Update from main");
            uCheck(mainBtn.width > 40 && mainBtn.height > 20, "Main button collapsed in compact mode");
            uCheck(uHasText(settingsLoader.item, "unfinished"), "Unfinished-changes warning hidden in compact mode");
            uCheck(uHasText(settingsLoader.item, "<b>src/main.rs</b>"), "Conflict details hidden in compact mode");
            uCheck(uHasText(settingsLoader.item, "deadbeef1234"), "Backup details hidden in compact mode");

            // 5. Search matching check.
            window.width = 1100; window.height = 760;
            updateTest.wait(100);
            searchInput.forceActiveFocus();
            searchInput.text = "release";
            updateTest.wait(150);
            uCheck(settingsLoader.item.getTabMatchCount("about") > 0, "Search 'release' did not match About tab");
            searchInput.text = "main";
            updateTest.wait(150);
            uCheck(settingsLoader.item.getTabMatchCount("experimental") > 0, "Search 'main' did not match Experimental tab");
            searchInput.text = "";
            updateTest.wait(100);

            console.log("SOURCE_UPDATES_SUPPORTED_UI_PASS");
            Qt.quit();
        } catch (err) {
            console.log("SOURCE_UPDATES_UI_FAIL:", err.message || err);
            Qt.exit(1);
        }
    }
}
"""


QML_UNSUPPORTED = QML_COMMON + r"""
Timer {
    interval: 120; running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            window.width = 1000; window.height = 700;
            uOpenSettings();
            uWait(function() {
                var d = JSON.parse(core.update_details_json || "{}");
                return d.checked === true;
            }, "Initial update check did not complete");
            uCheck(core.update_supported === false, "Expected update_supported === false");

            uClickNavTab(qsTr("About Loaf"));
            var releaseBtn = uFindButton("Update to latest release");
            uCheck(!releaseBtn.enabled, "Release button must be disabled when unsupported");
            uCheck(uHasText(settingsLoader.item, "dev-loaf"), "Unsupported guidance missing on About tab");
            updateTest.mouseClick(releaseBtn, releaseBtn.width / 2, releaseBtn.height / 2, Qt.LeftButton);

            uClickNavTab(qsTr("Experimental"));
            var mainBtn = uFindButton("Update from main");
            uCheck(!mainBtn.enabled, "Main button must be disabled when unsupported");
            uCheck(uHasText(settingsLoader.item, "dev-loaf"), "Unsupported guidance missing on Experimental tab");

            console.log("SOURCE_UPDATES_UNSUPPORTED_UI_PASS");
            Qt.quit();
        } catch (err) {
            console.log("SOURCE_UPDATES_UI_FAIL:", err.message || err);
            Qt.exit(1);
        }
    }
}
"""


QML_REOPEN_ACTIVE = QML_COMMON + r"""
Timer {
    interval: 120; running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            window.width = 1000; window.height = 700;
            uOpenSettings();
            uClickNavTab(qsTr("About Loaf"));
            uWait(function() { return core.update_busy === true; }, "Reopened window did not attach to active worker");
            var releaseBtn = uFindButton("Update to latest release");
            uCheck(!releaseBtn.enabled, "Button must be disabled while attached to reopened active worker");
            uWait(function() { return !core.update_busy; }, "Reopened active worker did not finish", 6000);
            uCheck(uHasText(settingsLoader.item, "ready for the next launch"), "Reopened active worker completion text missing");
            console.log("SOURCE_UPDATES_REOPEN_ACTIVE_PASS");
            Qt.quit();
        } catch (err) {
            console.log("SOURCE_UPDATES_UI_FAIL:", err.message || err);
            Qt.exit(1);
        }
    }
}
"""


QML_REOPEN_RECOVERY = QML_COMMON + r"""
Timer {
    interval: 120; running: true
    onTriggered: {
        try {
            theme.reduceMotionSetting = true;
            window.width = 1000; window.height = 700;
            uOpenSettings();
            uClickNavTab(qsTr("About Loaf"));
            uWait(function() {
                var d = JSON.parse(core.update_details_json || "{}");
                return d.checked === true;
            }, "Initial update check did not complete");
            uCheck(core.update_busy === false, "Dead worker must not leave update_busy === true");
            uCheck(core.update_status.indexOf("ready for the next launch") === -1, "Must not invent success for dead worker");
            uCheck(uHasText(settingsLoader.item, "cafe9999"), "Recovery stash OID not shown on reopen");
            uCheck(uHasText(settingsLoader.item, "loaf-updater-journal.json"), "Recovery journal path not shown on reopen");
            console.log("SOURCE_UPDATES_REOPEN_RECOVERY_PASS");
            Qt.quit();
        } catch (err) {
            console.log("SOURCE_UPDATES_UI_FAIL:", err.message || err);
            Qt.exit(1);
        }
    }
}
"""


def write_probe_qml(root: Path, sandbox: Path, injected_qml: str) -> Path:
    source = (root / "qml/main.qml").read_text(encoding="utf-8")
    source = source.replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
    source = source.rsplit("}", 1)[0] + injected_qml + "}\n"
    probe = sandbox / "main.qml"
    probe.write_text(source, encoding="utf-8")
    comp_link = sandbox / "components"
    if not comp_link.exists():
        os.symlink(root / "qml/components", comp_link)
    return probe


def make_fixture_checkout(sandbox: Path, binary: Path) -> tuple[Path, Path]:
    checkout = sandbox / "checkout"
    checkout.mkdir(parents=True)
    subprocess.run(["git", "init", "-b", "main"], cwd=checkout, check=True, capture_output=True)
    subprocess.run(["git", "config", "user.name", "Loaf Test"], cwd=checkout, check=True, capture_output=True)
    subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=checkout, check=True, capture_output=True)
    (checkout / "README.md").write_text("fixture\n", encoding="utf-8")
    subprocess.run(["git", "add", "README.md"], cwd=checkout, check=True, capture_output=True)
    subprocess.run(["git", "commit", "-m", "init"], cwd=checkout, check=True, capture_output=True)

    scripts_dir = checkout / "scripts"
    scripts_dir.mkdir(parents=True)
    (scripts_dir / "dev-loaf").write_text("#!/usr/bin/env python3\n", encoding="utf-8")
    (scripts_dir / "dev-loaf").chmod(0o755)
    helper = scripts_dir / "update-loaf"
    helper.write_text(FAKE_UPDATE_LOAF, encoding="utf-8")
    helper.chmod(0o755)

    launcher_dir = checkout / "target" / "dev-launcher"
    launcher_dir.mkdir(parents=True)
    cached_bin = launcher_dir / "loaf"
    shutil.copy2(binary, cached_bin)
    cached_bin.chmod(0o755)
    return checkout, cached_bin


def run_loaf_probe(
    root: Path,
    sandbox: Path,
    exe: Path,
    injected_qml: str,
    pass_marker: str,
    source_root: Path | None,
) -> str:
    probe = write_probe_qml(root, sandbox, injected_qml)
    cfg_dir = sandbox / "config" / "loaf"
    cfg_dir.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.pop("LOAF_SOURCE_ROOT", None)
    if source_root is not None:
        env["LOAF_SOURCE_ROOT"] = str(source_root)
    env.update(
        XDG_CONFIG_HOME=str(sandbox / "config"),
        XDG_CACHE_HOME=str(sandbox / "cache"),
        XDG_DATA_HOME=str(sandbox / "data"),
        PYTHONDONTWRITEBYTECODE="1",
        QT_QPA_PLATFORM="offscreen",
        QT_QUICK_CONTROLS_STYLE="Basic",
        QT_FORCE_STDERR_LOGGING="1",
        LOAF_QML=str(probe),
    )
    res = subprocess.run([str(exe), "--new-window"], env=env, capture_output=True, text=True, timeout=30)
    output = res.stdout + res.stderr
    if res.returncode != 0 or pass_marker not in output or "SOURCE_UPDATES_UI_FAIL" in output or "ReferenceError:" in output:
        raise AssertionError(f"Probe failed ({pass_marker}), rc={res.returncode}:\n{output}")
    return output


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    binary = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / "target/debug/loaf"
    if not binary.is_file():
        raise FileNotFoundError(f"Missing binary: {binary} (run cargo build first)")

    # 1. Supported interactive flow
    with tempfile.TemporaryDirectory(prefix="loaf-updates-ui-sup-") as tmp:
        sandbox = Path(tmp)
        checkout, cached_bin = make_fixture_checkout(sandbox, binary)
        launcher_dir = checkout / "target" / "dev-launcher"
        (launcher_dir / "fixture-mode.json").write_text(
            json.dumps(["slow_success", "fast_die_before_status", "conflict_error"]), encoding="utf-8"
        )
        out = run_loaf_probe(root, sandbox, cached_bin, QML_SUPPORTED, "SOURCE_UPDATES_SUPPORTED_UI_PASS", checkout)
        invocations = [
            json.loads(line)
            for line in (launcher_dir / "invocations.jsonl").read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]
        assert [c["channel"] for c in invocations] == ["release", "main", "main"], invocations
        assert all(Path(c["source_root"]).resolve() == checkout.resolve() for c in invocations), invocations
        print([l for l in out.splitlines() if "SOURCE_UPDATES_" in l][0])

    # 2. Unsupported setup (no LOAF_SOURCE_ROOT)
    with tempfile.TemporaryDirectory(prefix="loaf-updates-ui-unsup-") as tmp:
        sandbox = Path(tmp)
        out = run_loaf_probe(root, sandbox, binary, QML_UNSUPPORTED, "SOURCE_UPDATES_UNSUPPORTED_UI_PASS", None)
        print([l for l in out.splitlines() if "SOURCE_UPDATES_" in l][0])

    # 3. Reopen while worker is running
    with tempfile.TemporaryDirectory(prefix="loaf-updates-ui-reopen-") as tmp:
        sandbox = Path(tmp)
        checkout, cached_bin = make_fixture_checkout(sandbox, binary)
        launcher_dir = checkout / "target" / "dev-launcher"
        (launcher_dir / "fixture-mode.json").write_text(json.dumps(["reopen_worker"]), encoding="utf-8")
        proc = subprocess.Popen(
            [
                sys.executable,
                str(checkout / "scripts" / "update-loaf"),
                "--channel",
                "release",
                "--source-root",
                str(checkout),
                "--worker",
            ],
            cwd=str(checkout),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            # Wait briefly until status file is written by the running worker.
            deadline = time.time() + 5.0
            status_path = launcher_dir / "update-status.json"
            while time.time() < deadline and not status_path.is_file():
                time.sleep(0.05)
            assert status_path.is_file(), "Reopen worker did not write initial running status"
            out = run_loaf_probe(root, sandbox, cached_bin, QML_REOPEN_ACTIVE, "SOURCE_UPDATES_REOPEN_ACTIVE_PASS", checkout)
            print([l for l in out.splitlines() if "SOURCE_UPDATES_" in l][0])
        finally:
            proc.wait(timeout=5)

    # 4. Reopen with dead PID & recovery journal
    with tempfile.TemporaryDirectory(prefix="loaf-updates-ui-recov-") as tmp:
        sandbox = Path(tmp)
        checkout, cached_bin = make_fixture_checkout(sandbox, binary)
        launcher_dir = checkout / "target" / "dev-launcher"
        journal_path = checkout / ".git" / "loaf-updater-journal.json"
        journal_path.write_text(
            json.dumps(
                {
                    "operation_id": "dead-op-1",
                    "channel": "release",
                    "source_root": str(checkout),
                    "original_branch": "main",
                    "original_head": "0000000000000000000000000000000000000000",
                    "target_commit": "1111111111111111111111111111111111111111",
                    "stash_marker": "loaf-update:dead-op-1",
                    "stash_oid": "cafe9999",
                    "recovery_stage": "restoring",
                }
            ),
            encoding="utf-8",
        )
        (launcher_dir / "update-status.json").write_text(
            json.dumps(
                {
                    "state": "running",
                    "channel": "release",
                    "stage": "restore",
                    "message": "Restoring preserved local changes and staging.",
                    "conflicts": [],
                    "backup": {
                        "source_root": str(checkout),
                        "stash_oid": "cafe9999",
                        "stash_marker": "loaf-update:dead-op-1",
                        "journal_path": str(journal_path),
                    },
                    "operation_id": "dead-op-1",
                    "pid": 99999999,
                    "pid_start_ticks": 1234567,
                    "original_head": None,
                    "original_branch": None,
                    "candidate_path": None,
                    "target_commit": None,
                }
            ),
            encoding="utf-8",
        )
        out = run_loaf_probe(root, sandbox, cached_bin, QML_REOPEN_RECOVERY, "SOURCE_UPDATES_REOPEN_RECOVERY_PASS", checkout)
        print([l for l in out.splitlines() if "SOURCE_UPDATES_" in l][0])

    print("ALL SOURCE UPDATES UI CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
