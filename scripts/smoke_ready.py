#!/usr/bin/env python3
"""Responsive-startup gate: D-Bus is up and the QML event loop is turning.

Injects a heartbeat Timer into qml/main.qml via the LOAF_QML hook, launches the
app without --new-window (so it owns io.github.m_uvex.Loaf), and requires both
a Peer.Ping reply and at least three heartbeat ticks spanning one second. A UI
stuck in an event-loop-blocking QML loop fails even though the PID stays alive.
"""

import os
import pathlib
import subprocess
import sys
import tempfile
import time

SERVICE = "io.github.m_uvex.Loaf"
OBJECT = "/io/github/m_uvex/Loaf"
TICK = "LOAF_SMOKE_TICK"


def peer_ping() -> bool:
    """True when the app answers a D-Bus Peer.Ping on its public service."""
    try:
        result = subprocess.run(
            ["dbus-send", "--session", f"--dest={SERVICE}", "--type=method_call",
             "--print-reply", OBJECT, "org.freedesktop.DBus.Peer.Ping"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3,
        )
        return result.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def main() -> int:
    binary, startdir = sys.argv[1], sys.argv[2]
    root = pathlib.Path(__file__).resolve().parent.parent
    if not (root / "qml" / "main.qml").is_file():
        root = pathlib.Path.cwd()
    source = (root / "qml" / "main.qml").read_text().replace(
        "import app.loaf", "import app.loaf\nimport QtQuick", 1
    )
    probe = source.rsplit("}", 1)[0] + f"""
    Timer {{
        id: smokeHeartbeat; interval: 200; repeat: true; running: true
        onTriggered: console.log("{TICK}")
    }}
}}
"""
    with tempfile.TemporaryDirectory(prefix="loaf-smoke-") as tmp:
        sandbox = pathlib.Path(tmp)
        (sandbox / "main.qml").write_text(probe)
        os.symlink(root / "qml" / "components", sandbox / "components")
        env = os.environ.copy()
        env.update(
            QT_QPA_PLATFORM="offscreen",
            QT_QUICK_CONTROLS_STYLE="Basic",
            QT_FORCE_STDERR_LOGGING="1",
            LOAF_QML=str(sandbox / "main.qml"),
        )
        log = sandbox / "run.log"
        with open(log, "wb") as out:
            proc = subprocess.Popen(
                [binary, startdir], stdout=out, stderr=subprocess.STDOUT,
                env=env, start_new_session=True,
            )
            ticks = 0
            first = last = None
            replied = False
            deadline = time.monotonic() + 20
            try:
                while time.monotonic() < deadline and proc.poll() is None:
                    seen = log.read_text(errors="replace").count(TICK)
                    if seen > ticks:
                        now = time.monotonic()
                        if first is None:
                            first = now
                        last = now
                        ticks = seen
                    if not replied:
                        replied = peer_ping()
                    if replied and ticks >= 3 and last - first >= 1.0:
                        break
                    time.sleep(0.2)
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
        text = log.read_text(errors="replace")

    if not replied:
        print(text[-3000:])
        print(f"SMOKE FAILED: {SERVICE} did not reply to Peer.Ping", file=sys.stderr)
        return 1
    if ticks < 3 or last - first < 1.0:
        print(text[-3000:])
        print(
            f"SMOKE FAILED: {ticks} QML ticks (need at least 3 spanning 1 s)",
            file=sys.stderr,
        )
        return 1
    print(f"SMOKE OK: Peer.Ping replied; {ticks} ticks over {last - first:.1f}s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
