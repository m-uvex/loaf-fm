#!/usr/bin/env python3
"""Open the device page of fake phones and check what each source shows.

Requires QtTest. Run after cargo build; optional first argument selects the
binary. adb, gdbus, kdeconnect-cli and the NectarLink API are all fakes that
serve files from a temporary folder, so no real phone is ever asked anything.
"""
import http.server
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

FAKE_TOOL = r'''#!/usr/bin/env python3
import json, os, subprocess, sys
from pathlib import Path
root = Path(os.environ["LOAF_DEVICE_TEST_ROOT"])
state = json.loads((root / "state.json").read_text())
tool, args = Path(sys.argv[0]).name, sys.argv[1:]
with (root / "calls.jsonl").open("a") as stream:
    stream.write(json.dumps([tool, *args]) + "\n")

if tool == "lsblk":
    print('{"blockdevices": []}')
elif tool == "adb":
    if args[0] == "devices":
        print("List of devices attached")
        if state["adb"] != "absent":
            print("FAKEUSB " + state["adb"] + " usb:1-1")
    elif args[:3] == ["-s", "FAKEUSB", "shell"]:
        script = args[3]
        if script.startswith("settings get"):
            print("Fake USB phone")
        elif script == "dumpsys battery":
            print("Current Battery Service state:\n  status: 3\n  level: 12")
        elif script.startswith("df "):
            print("Filesystem 1K-blocks Used Available Use% Mounted on")
            print("/dev/fuse 122880000 90000000 30720000 75% /storage/emulated")
            print("/dev/fuse 62500000 1500000 61000000 3% /storage/1A2B-3C4D")
        elif script == "ls /storage":
            print("1A2B-3C4D\nemulated\nself")
        elif script.startswith(("cd ", "stat ")):
            script = script.replace("/storage/1A2B-3C4D", str(root / "card")).replace("/sdcard", str(root / "phone"))
            sys.exit(subprocess.run(["sh", "-c", script]).returncode)
        else:
            sys.exit(1)
    else:
        sys.exit(1)
elif tool == "kdeconnect-cli":
    if "--get-mount-point" in args:
        print(root / "kde" if state["kde_mounted"] else "")
    elif "--mount" in args:
        state["kde_mounted"] = True
        (root / "state.json").write_text(json.dumps(state))
    else:
        sys.exit(1)
elif tool == "gdbus":
    joined = " ".join(args)
    paired = state["kde"] != "unpaired"
    if state["kde"] == "closed" or "org.kde.kdeconnect" not in joined:
        sys.exit(1)
    if "daemon.deviceNames" in joined:
        print("({'0a1b2c3d': 'Fake KDE tablet'},)" if paired else "(@a{ss} {},)")
    elif "daemon.devices" in joined:
        print("(['0a1b2c3d'],)" if state["kde"] == "online" else "(@as [],)")
    elif "device.battery" in joined:
        print("({'charge': <64>, 'isCharging': <false>},)")
    elif joined.endswith("device type"):
        print("(<'tablet'>,)")
    else:
        sys.exit(1)
else:
    sys.exit(1)
'''

PHONE_FILES = {
    "phone": ["DCIM/Camera/IMG_20260301_120000.jpg", "DCIM/Screenshots/Screenshot_20260228.png",
              "Download/boarding pass.pdf", "Documents/notes.txt", "Music/song.mp3"],
    "card": ["backup.zip"],
    "kde/storage/emulated/0": ["DCIM/Camera/IMG_20260214_090000.jpg", "Download/recipe.pdf"],
}


def make_phone_files(root):
    now = time.time()
    age = 0
    for base, files in PHONE_FILES.items():
        for name in files:
            path = root / base / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"x" * 2048)
            age += 3600
            os.utime(path, (now - age, now - age))


def nectarlink_api(root):
    """The two calls Loaf makes to NectarLink's Local API, answered from state.json."""
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def reply(self, body):
            data = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
            self.close_connection = True

        def do_GET(self):
            state = json.loads((root / "state.json").read_text())
            self.reply({"ok": True, "devices": state["nectarlink"]})

        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            with (root / "sent.jsonl").open("ab") as stream:
                stream.write(body + b"\n")
            self.reply({"ok": True})

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    folder = root / "data/Nectarlink"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "api-token.json").write_text(json.dumps({"port": server.server_port, "token": "fake"}))
    return server


def adb_server():
    """Loaf only runs adb when its server answers. A real one does as well: the
    adb command itself is the fake either way."""
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        listener.bind(("127.0.0.1", 5037))
        listener.listen(64)
    except OSError:
        pass
    return listener


DEFAULT_STATE = {
    "adb": "device",
    "kde": "online",
    "kde_mounted": False,
    "nectarlink": [
        {"id": "fakephone1", "name": "Fake Nectar phone", "platform": "android", "online": True,
         "link": "lan", "battery": {"level": 84, "charging": True}},
        {"id": "fakephone2", "name": "Fake away phone", "platform": "android", "online": False,
         "link": "offline", "battery": {"level": 40, "charging": False}},
    ],
}


def prepare(root, state=None):
    """Fills `root` with the fakes. Returns the environment to run Loaf in."""
    (root / "bin").mkdir(parents=True, exist_ok=True)
    for tool in ["lsblk", "adb", "kdeconnect-cli", "gdbus", "udisksctl", "qdbus", "qdbus6", "qdbus-qt6", "xdg-open"]:
        path = root / "bin" / tool
        path.write_text(FAKE_TOOL)
        path.chmod(0o755)
    (root / "state.json").write_text(json.dumps(state or DEFAULT_STATE))
    make_phone_files(root)
    (root / "home").mkdir(exist_ok=True)
    env = os.environ.copy()
    env.update(PATH=str(root / "bin") + os.pathsep + env.get("PATH", os.defpath),
               HOME=str(root / "home"), XDG_CONFIG_HOME=str(root / "config"),
               XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"),
               LOAF_DEVICE_TEST_ROOT=str(root))
    return env


TEST_QML = r'''
TestCase { id: pageTest; when: false }
function check(condition, message) { if (!condition) throw new Error(message); }
function waitFor(predicate, message) {
    for (var i = 0; i < 900 && !predicate(); ++i) pageTest.wait(10);
    check(predicate(), message);
}
function setState(change) {
    var xhr = new XMLHttpRequest();
    var file = "file://" + core.get_setting("devicesTestRoot") + "/state.json";
    xhr.open("GET", file, false); xhr.send();
    var state = JSON.parse(xhr.responseText);
    change(state);
    xhr = new XMLHttpRequest();
    // A synchronous PUT to a file returns without writing it.
    xhr.open("PUT", file, true); xhr.send(JSON.stringify(state));
    waitFor(function() { return xhr.readyState === XMLHttpRequest.DONE; }, "State not written");
}
function entryNamed(name) {
    return sidebar.drives.find(function(d) { return theme.resolveRustMessage(d.name) === name; });
}
function openFromSidebar(name, inNewTab) {
    waitFor(function() { return !!entryNamed(name); }, "Not in the sidebar: " + name);
    sidebar.driveClicked(entryNamed(name), !!inNewTab);
    check(window.activeView === "device", "Sidebar did not open the page of " + name);
    check(window.deviceTitle === name, "Wrong page: " + window.deviceTitle);
    check(sidebar.activeId === "device:" + entryNamed(name).device, "Sidebar highlight missing for " + name);
    waitFor(function() { return page().status && page().drive.device === entryNamed(name).device; }, "No status for " + name);
    return page();
}
function page() { return deviceLoader.item; }
// The sidebar's rows from the top down to the first folder, dividers as "-".
function sidebarTop() {
    var rows = sidebar.entries.map(function(e) { return e.kind === "section" ? "-" : e.kind === "pc" ? "PC" : theme.resolveRustMessage(e.name); });
    return rows.slice(0, sidebar.entries.findIndex(function(e) { return e.kind === "recent"; })).join(" | ");
}
function visibleItems(item, matches, found) {
    if (!item || item.visible === false)
        return found;
    if (matches(item))
        found.push(item);
    var children = item.children || [];
    for (var i = 0; i < children.length; ++i)
        visibleItems(children[i], matches, found);
    return found;
}
function infoCards() { return visibleItems(page(), function(i) { return i.neededWidth !== undefined; }, []); }
// One row per card, no text under a bar or button, and no gap at a row's end.
function checkCards(when, count) {
    pageTest.wait(300);
    var cards = infoCards();
    check(cards.length === count, when + ": cards " + cards.length);
    cards.forEach(function(card, i) {
        check(card.height > 40 && card.height < 90 && card.height === cards[0].height, when + ": card height " + card.height);
        var next = cards[i + 1];
        if (!next || next.y > card.y)
            check(Math.abs(card.x + card.width - card.parent.width) < 1.5, when + ": row " + i + " ends early");
        else
            check(next.x >= card.x + card.width, when + ": cards overlap");
        var texts = visibleItems(card, function(t) { return t.text === card.title || t.text === card.subtitle; }, []);
        var extras = visibleItems(card, function(x) { return x.clampedValue !== undefined || x.variant !== undefined; }, []);
        check(texts.length === 2 && extras.length === 1, when + ": card content");
        var left = extras[0].mapToItem(card, 0, 0).x;
        check(left + extras[0].width <= card.width - 12, when + ": " + card.title + " sticks out");
        texts.forEach(function(t) {
            check(t.mapToItem(card, 0, 0).x + t.width <= left, when + ": text runs into the " + card.title + " control");
        });
    });
}
function placeIds() { return page().places.map(function(p) { return p.id; }).join(" "); }
function noticeTitle() { return page().notice ? page().notice.title : ""; }

Timer {
    interval: 300
    running: true
    onTriggered: {
        try {
            waitFor(function() { return sidebar.drives.length === 4; }, "Fake phones missing");
            var all = sidebarTop().split(" | ");
            check(all.length === 7 && all[0] === "-" && all[1] === "PC" && all[6] === "-", "Devices should follow This PC: " + sidebarTop());
            check(all.slice(2, 6).sort().join() === "Fake KDE tablet,Fake Nectar phone,Fake USB phone,Fake away phone", "Devices: " + sidebarTop());
            check(!sidebar.entries.some(function(e) { return e.sectionKey === "drives"; }), "Drives divider without a drive");
            theme.setDriveHiddenInSidebar(entryNamed("Fake KDE tablet").device, true);
            check(sidebarTop().indexOf("KDE") < 0, "Hidden device still shown");
            theme.setDriveHiddenInSidebar(entryNamed("Fake KDE tablet").device, false);
            check(sidebarTop().indexOf("KDE") > 0, "Device did not come back");
            console.log("DEVICE_CASE sidebar order");

            var p = openFromSidebar("Fake USB phone");
            waitFor(function() { return p.filesState === "ready"; }, "USB phone folders did not load");
            check(placeIds() === "camera screenshots downloads documents music storage", "USB places: " + placeIds());
            check(p.battery.level === 12 && !p.battery.charging, "USB battery");
            check(p.storages.length === 2 && p.storages[0].total === 122880000 * 1024, "USB storage");
            check(p.recent.length === 4 && p.recent[0].name === "IMG_20260301_120000.jpg", "USB newest files");
            check(p.canSend && p.notice === null, "USB actions");
            var width = window.width;
            [1500, 1280, 1000, 700, 520].forEach(function(w) {
                window.width = w;
                checkCards("Window of " + w, 4);
            });
            window.width = width;
            p.openPlace(p.places[2].path);
            waitFor(function() { return engine.item_count === 1 && !engine.loading; }, "Downloads did not open");
            check(window.activeView === "files" && engine.location_kind === "mtp", "Place left the wrong view");
            console.log("DEVICE_CASE usb debugging");

            p = openFromSidebar("Fake KDE tablet");
            waitFor(function() { return p.filesState === "mount"; }, "KDE Connect should offer to mount");
            check(p.kindName === "Tablet" && p.battery.level === 64, "KDE Connect kind and battery");
            check(p.places.length === 0 && p.recent.length === 0, "Another phone's folders stayed");
            p.mountFiles();
            waitFor(function() { return p.filesState === "ready"; }, "KDE Connect folders did not load after mounting");
            check(window.activeView === "device", "Mounting left the page");
            check(placeIds() === "camera downloads" && p.recent.length === 2, "KDE Connect places: " + placeIds());
            console.log("DEVICE_CASE kde connect");

            p = openFromSidebar("Fake Nectar phone");
            waitFor(function() { return p.filesState === "off"; }, "NectarLink without a folder should say so");
            check(p.battery.level === 84 && p.battery.charging, "NectarLink battery");
            check(p.storages.length === 0, "NectarLink has no storage to report");
            check(p.canSend, "NectarLink should send");
            p = openFromSidebar("Fake away phone");
            waitFor(function() { return p.deviceState === "offline"; }, "Away phone should be offline");
            check(p.battery === null && !p.canSend && noticeTitle() === "Fake away phone is offline", "Offline page");
            console.log("DEVICE_CASE nectarlink");

            setState(function(s) { s.nectarlink[1].link = "connecting"; });
            p.refresh();
            waitFor(function() { return p.deviceState === "connecting"; }, "Connecting not shown");
            check(p.notice.busy === true, "Connecting should look busy");
            setState(function(s) { s.nectarlink[1].online = true; s.nectarlink[1].link = "relay"; });
            p.refresh();
            waitFor(function() { return p.online && p.filesState === "off"; }, "Coming online did not refresh the page");
            setState(function(s) { s.nectarlink.pop(); });
            p.refresh();
            waitFor(function() { return p.deviceState === "unpaired"; }, "Unpairing not shown");
            check(window.deviceTitle === "Fake away phone", "Name lost after unpairing");
            console.log("DEVICE_CASE connection changes");

            p = openFromSidebar("Fake USB phone");
            setState(function(s) { s.adb = "unauthorized"; });
            p.refresh();
            waitFor(function() { return p.deviceState === "unauthorized"; }, "Unauthorized not shown");
            setState(function(s) { s.adb = "absent"; });
            p.refresh();
            waitFor(function() { return p.deviceState === "unplugged"; }, "Unplugged not shown");
            check(p.places.length === 0 && p.storages.length === 0 && p.battery === null, "Unplugged phone kept its data");
            waitFor(function() { return sidebarTop().indexOf("USB") < 0; }, "Unplugged phone still in the sidebar");
            setState(function(s) { s.adb = "device"; });
            p.refresh();
            waitFor(function() { return sidebarTop().indexOf("Fake USB phone") > 0; }, "Plugging in did not add it below This PC");
            waitFor(function() { return sidebar.activeId === "device:" + entryNamed("Fake USB phone").device; }, "Highlight lost after plugging in");
            console.log("DEVICE_CASE unplug");

            var tabs = window.tabs.length;
            openFromSidebar("Fake Nectar phone", true);
            check(window.tabs.length === tabs + 1, "Middle click did not open a tab");
            window.switchTab(window.currentTab - 1);
            check(window.activeView === "device" && window.deviceTitle === "Fake USB phone", "Tab forgot its device");
            window.openPc();
            check(window.activeView === "pc", "This PC did not replace the page");
            sidebar.driveClicked(entryNamed("Fake Nectar phone"), false);
            check(window.tabs.length === tabs + 1 && window.deviceTitle === "Fake Nectar phone", "An open page was not reused");
            page().send(["/tmp/loaf-device-page-fake.txt"]);
            pageTest.wait(1200);
            window.openPc();
            setState(function(s) { s.adb = "absent"; s.kde = "unpaired"; s.nectarlink = []; });
            core.load_drives();
            waitFor(function() { return sidebar.drives.length === 0; }, "Phones did not go away");
            check(sidebarTop() === "- | PC", "Something stayed below This PC: " + sidebarTop());
            console.log("DEVICE_PAGE_ALL_PASS");
        } catch (error) { console.error("DEVICE_PAGE_FAIL", error.message); }
        Qt.quit();
    }
}
'''


def main():
    root = Path(__file__).resolve().parents[1]
    binary = str(Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / "target/debug/loaf")
    with tempfile.TemporaryDirectory(prefix="loaf-device-page-") as directory:
        sandbox = Path(directory)
        env = prepare(sandbox)
        config = sandbox / "config/loaf/config.json"
        config.parent.mkdir(parents=True)
        config.write_text(json.dumps({"devicesTestRoot": directory}))
        source = (root / "qml/main.qml").read_text().replace("import app.loaf", "import app.loaf\nimport QtTest", 1)
        shutil.copytree(root / "qml", sandbox / "qml")
        (sandbox / "qml/main.qml").write_text(source.rsplit("}", 1)[0] + TEST_QML + "}\n")
        env.update(QT_QPA_PLATFORM=os.environ.get("QT_QPA_PLATFORM", "offscreen"), QT_QUICK_CONTROLS_STYLE="Basic",
                   QT_FORCE_STDERR_LOGGING="1", QT_LOGGING_RULES="qml.debug=true", QML_XHR_ALLOW_FILE_READ="1", QML_XHR_ALLOW_FILE_WRITE="1",
                   LOAF_QML=str(sandbox / "qml/main.qml"))
        api, listener = nectarlink_api(sandbox), adb_server()
        try:
            result = subprocess.run([binary, "--new-window"], env=env, capture_output=True, text=True, timeout=120)
        finally:
            api.shutdown()
            listener.close()
        output = result.stdout + result.stderr
        assert "DEVICE_PAGE_ALL_PASS" in output and "DEVICE_PAGE_FAIL" not in output, output
        for problem in ["ReferenceError", "TypeError", "Binding loop", "Unable to assign"]:
            assert not any(problem in line and "DeviceView" in line for line in output.splitlines()), output
        sent = [json.loads(line) for line in (sandbox / "sent.jsonl").read_text().splitlines()]
        assert sent == [{"device": "fakephone1", "paths": ["/tmp/loaf-device-page-fake.txt"]}], sent
        calls = (sandbox / "calls.jsonl").read_text()
        assert not any(word in calls for word in ['"push"', '"--share"', "rm -rf"]), "The page changed something on a phone"
        print("DEVICE_PAGE_ALL_PASS")


if __name__ == "__main__":
    main()
