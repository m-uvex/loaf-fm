#!/usr/bin/env python3
"""Exercise the administrator handoff without requiring privilege escalation."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
QML = r'''
TestCase { id: adminTest; when: false }
function adminCheck(ok, message) { if (!ok) throw new Error(message); }
function adminWait(predicate, message) {
    var start = Date.now();
    while (!predicate() && Date.now() - start < 5000) adminTest.wait(20);
    adminCheck(predicate(), message);
}
function adminFind(item, predicate) {
    if (!item) return null;
    if (predicate(item)) return item;
    var children = item.children || [];
    for (var i = 0; i < children.length; ++i) {
        var found = adminFind(children[i], predicate);
        if (found) return found;
    }
    return null;
}
Timer { interval: 180; running: true; onTriggered: {
    try {
        adminCheck(!nativeBridge.isAdmin, "LOAF_ADMIN spoofed real UID status");
        adminCheck(core.imported_admin_font_family() === "", "Non-root imported a privileged snapshot");
        theme.reduceMotionSetting = true;
        theme.lowPowerSetting = "on";
        theme.panelOpacity = 0.67;
        theme.fontChoice = "system";
        theme.customFontFamily = "Unused Previous Custom Font";
        core.wallpaper_colors_json = JSON.stringify({dark: {primary: "#c7b3ef"}, light: {primary: "#453260"}});
        adminWait(function() { return !pane0.engine.loading; }, "Fixture did not load");
        adminCheck(theme.panelOpacity === 0.67, "Non-root imported spoofed opacity");
        console.log("ADMIN_EXPECTED:" + JSON.stringify({family: theme.fontFamily, factor: theme.systemFontFactor,
            palette: core.wallpaper_colors_json, system_dark: core.is_dark}));
        toastItem.dismiss();
        adminTest.mouseClick(pane0, 240, 240, Qt.RightButton);
        adminWait(function() { return contextMenuLoader.item && contextMenuLoader.item.visible; }, "Context menu missing");
        var menu = contextMenuLoader.item;
        var action;
        adminWait(function() {
            action = adminFind(menu.contentItem, function(n) {
                return n.text === qsTr("Open as Administrator") && typeof n.triggered === "function";
            });
            return !!action;
        }, "Administrator action missing for non-root user");
        adminTest.mouseClick(action, action.width / 2, action.height / 2, Qt.LeftButton);
        adminWait(function() { return toastItem.visible && toastItem.message.indexOf(expectedError) >= 0; },
            "Authentication exit was not reported: " + toastItem.message);
        console.log("ADMIN_HANDOFF_UI_PASS"); Qt.quit();
    } catch(e) { console.log("ADMIN_HANDOFF_UI_FAIL:" + e); Qt.exit(1); }
} }
'''


def run_case(binary, sandbox, exit_code, expected_executable=None):
    fixture = sandbox / 'café folder 日本語'
    fixture.mkdir()
    config = sandbox / 'config' / 'loaf'
    config.mkdir(parents=True)
    (config / 'config.json').write_text(json.dumps(dict(restoreSession='false', autoUpdate='false',
        sharePassword='not-real-secret', sgdbApiKey='not-real-secret', fontChoice='system',
        sidebarCustomTabs=json.dumps([dict(id='test', name='Test', items=[
            dict(id='local', name='Fixture', path=str(fixture)),
            dict(id='remote', name='Remote', path='smb://test:not-real-secret@host/share')])]))))
    fake_dir = sandbox / 'bin'
    fake_dir.mkdir()
    capture = sandbox / 'argv.json'
    fake = fake_dir / 'pkexec'
    fake.write_text('#!' + sys.executable + '\nimport json,os,sys\nfrom pathlib import Path\n'
                    'Path(os.environ["ADMIN_CAPTURE"]).write_text(json.dumps(sys.argv[1:]))\n'
                    'raise SystemExit(int(os.environ["ADMIN_EXIT"]))\n')
    fake.chmod(0o755)
    for entry in (ROOT / 'qml').iterdir():
        if entry.name != 'main.qml':
            (sandbox / entry.name).symlink_to(entry)
    source = (ROOT / 'qml' / 'main.qml').read_text().replace('import app.loaf', 'import app.loaf\nimport QtTest', 1)
    injected = 'property string expectedError: ' + json.dumps('cancelled' if exit_code == 126 else 'failed') + '\n' + QML
    probe = sandbox / 'main.qml'
    probe.write_text(source.rsplit('}', 1)[0] + injected + '}\n')
    env = os.environ.copy()
    env.update(LOAF_QML=str(probe), LOAF_ADMIN='1', LOAF_ADMIN_SETTINGS=json.dumps(dict(version=1,
        settings=dict(panelOpacity='0.13'), font_family='Spoofed Font')),
        QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software', QT_QUICK_CONTROLS_STYLE='Basic', QT_FORCE_STDERR_LOGGING='1',
        XDG_CONFIG_HOME=str(sandbox/'config'), XDG_CACHE_HOME=str(sandbox/'cache'), XDG_DATA_HOME=str(sandbox/'data'),
        PATH=str(fake_dir) + os.pathsep + env.get('PATH', ''), ADMIN_CAPTURE=str(capture), ADMIN_EXIT=str(exit_code))
    proc = subprocess.run([str(binary), '--new-window', '--verbose', str(fixture)], env=env,
                          capture_output=True, text=True, timeout=15)
    output = proc.stdout + proc.stderr
    print(output, end='')
    assert proc.returncode == 0 and 'ADMIN_HANDOFF_UI_PASS' in output, f'exit={proc.returncode}\n{output}'
    assert not any(s in output for s in ['ADMIN_HANDOFF_UI_FAIL', 'ReferenceError:', 'TypeError:']), output
    args = json.loads(capture.read_text())
    assert args[-3:] == [str(Path(expected_executable or binary).resolve()), '--new-window', str(fixture)], args
    assignments = dict(a.split('=', 1) for a in args[1:-3])
    assert not set(assignments) & {'HOME', 'XDG_CONFIG_HOME', 'QT_PLUGIN_PATH', 'LOAF_QML', 'QML_IMPORT_PATH'}
    snapshot = json.loads(assignments['LOAF_ADMIN_SETTINGS'])
    expected = json.loads(next(line.split('ADMIN_EXPECTED:', 1)[1] for line in output.splitlines() if 'ADMIN_EXPECTED:' in line))
    assert snapshot['font_family'] == expected['family'] != 'Unused Previous Custom Font'
    assert snapshot['font_factor'] == expected['factor']
    assert snapshot['wallpaper_colors_json'] == expected['palette']
    assert snapshot['system_dark'] == expected['system_dark']
    assert snapshot['settings']['panelOpacity'] == '0.67'
    assert 'not-real-secret' not in json.dumps(snapshot)
    custom_tabs = json.loads(snapshot['settings']['sidebarCustomTabs'])
    assert len(custom_tabs) == 1 and custom_tabs[0]['items'] == [dict(id='local', name='Fixture', path=str(fixture))]
    places = json.loads(snapshot['places_json'])
    assert {'pc', 'recent', 'starred', 'trash'} <= {p['id'] for p in places}
    assert all(p.stat().st_uid == os.geteuid() for p in config.iterdir())
    return snapshot


def main():
    if os.geteuid() == 0:
        raise SystemExit('Run this non-root handoff test as an ordinary user; it deliberately asserts non-elevation.')
    binary = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT/'target/debug/loaf'
    with tempfile.TemporaryDirectory(prefix='loaf-admin-ui-') as directory:
        for code in (126, 127):
            sandbox = Path(directory)/str(code)
            sandbox.mkdir()
            run_case(binary, sandbox, code)
    print('ALL_ADMIN_HANDOFF_UI_PASS')


if __name__ == '__main__':
    main()
