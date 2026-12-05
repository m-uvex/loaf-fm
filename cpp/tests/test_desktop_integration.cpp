#include "../src/desktop/desktop_integration.hpp"
#include "../src/core/util.hpp"

#include "qprocess.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

using namespace loaf;

namespace {

    std::filesystem::path writeFile(const std::filesystem::path& dir, const std::string& name, std::string_view body) {
        std::filesystem::create_directories(dir);
        const auto    p = dir / name;
        std::ofstream out(p, std::ios::binary);
        out.write(body.data(), static_cast<std::streamsize>(body.size()));
        return p;
    }

} // namespace

class CDesktopIntegrationTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    void parsesEntriesAndRespectsTryexec();
    void execFieldCodes();
    void mimeMatching();
    void mimeappsClearRemovesOnlyThatDefault();
    void mimeappsEditKeepsOtherContent();
    void customCommands();
    void tokenizer();
    void terminalSelectionPrecedenceAndArgs();
    void terminalSpawnCapturesArgvAndCwd();
    void localizedUserDirs();
    void bookmarksRoundtripKeepsUnknownLines();
    void recentParseAndUpdate();
};

void CDesktopIntegrationTest::parsesEntriesAndRespectsTryexec() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());

    const auto                  p   = writeFile(d, "viewer.desktop",
                                                "[Desktop Entry]\nType=Application\nName=Viewer\nExec=viewer %U\n"
                                                                   "MimeType=image/png;image/*;\nNoDisplay=true\nIcon=viewer\n"
                                                                   "[Desktop Action x]\nName=Other\n");
    const auto                  app = CDesktopIntegration::parseDesktopFile(p, "viewer");
    QVERIFY(app.has_value());
    QCOMPARE(app->name, std::string("Viewer"));
    QVERIFY(app->noDisplay);
    const std::vector<std::string> expectedMimes{"image/png", "image/*"};
    QCOMPARE(app->mimes, expectedMimes);

    const auto gone = writeFile(d, "gone.desktop", "[Desktop Entry]\nType=Application\nName=Gone\nExec=gone\nTryExec=/definitely/not/here\n");
    QVERIFY(!CDesktopIntegration::parseDesktopFile(gone, "gone").has_value());

    const auto hidden = writeFile(d, "h.desktop", "[Desktop Entry]\nType=Application\nName=H\nExec=h\nHidden=true\n");
    QVERIFY(!CDesktopIntegration::parseDesktopFile(hidden, "h").has_value());

    const auto link = writeFile(d, "l.desktop", "[Desktop Entry]\nType=Link\nName=L\nURL=x\n");
    QVERIFY(!CDesktopIntegration::parseDesktopFile(link, "l").has_value());
}

void CDesktopIntegrationTest::execFieldCodes() {
    SDesktopApp app;
    app.id   = "x";
    app.name = "X App";
    app.exec = "x --title=\"%c\" %F --icon-flag %i --opt=%f";
    app.icon = "x-icon";
    app.path = "/usr/share/applications/x.desktop";

    const std::vector<std::filesystem::path> files{"/a b/c.txt", "/d.txt"};
    const auto                               argv = CDesktopIntegration::expandExec(app, files);
    QVERIFY(argv.size() >= 6);
    QCOMPARE(argv[0], std::string("x"));
    QCOMPARE(argv[1], std::string("--title=%c"));
    QCOMPARE(argv[2], std::string("/a b/c.txt"));
    QCOMPARE(argv[3], std::string("/d.txt"));
    QVERIFY(std::ranges::find(argv, std::string_view("--icon")) != argv.end());
    QVERIFY(std::ranges::find(argv, std::string_view("x-icon")) != argv.end());
    QCOMPARE(argv.back(), std::string("--opt=/a b/c.txt"));

    SDesktopApp uriApp = app;
    uriApp.exec        = "open %u";
    QCOMPARE(CDesktopIntegration::expandExec(uriApp, files)[1], std::string("file:///a%20b/c.txt"));

    SDesktopApp flatpak = app;
    flatpak.exec        = "/usr/bin/flatpak run --file-forwarding org.x @@u %U @@";
    const auto fpArgv   = CDesktopIntegration::expandExec(flatpak, {files[0]});
    QCOMPARE(fpArgv.back(), std::string("file:///a%20b/c.txt"));
}

void CDesktopIntegrationTest::mimeMatching() {
    QVERIFY(CDesktopIntegration::mimeCovers("image/*", "image/png"));
    QVERIFY(CDesktopIntegration::mimeCovers("image/jpg", "image/jpeg"));
    QVERIFY(!CDesktopIntegration::mimeCovers("image/*", "video/mp4"));
    QVERIFY(!CDesktopIntegration::mimeCovers("", "text/plain"));
}

void CDesktopIntegrationTest::mimeappsClearRemovesOnlyThatDefault() {
    const std::string src = "[Default Applications]\ntext/plain=a.desktop\nimage/png=b.desktop\n"
                            "[Added Associations]\ntext/plain=c.desktop\n";
    const std::string out = CDesktopIntegration::clearDefaultIn(src, "text/plain");
    QCOMPARE(out, std::string("[Default Applications]\nimage/png=b.desktop\n[Added Associations]\ntext/plain=c.desktop\n"));
}

void CDesktopIntegrationTest::mimeappsEditKeepsOtherContent() {
    const std::string src = "# keep me\n[Added Associations]\ntext/plain=a.desktop;\n\n"
                            "[Default Applications]\ntext/plain=old.desktop\nimage/png=v.desktop\ntext/plain=dup.desktop\n";
    const std::string out = CDesktopIntegration::setDefaultIn(src, "text/plain", "new.desktop");
    QVERIFY(out.find("# keep me") != std::string::npos);
    QVERIFY(out.find("text/plain=a.desktop;") != std::string::npos);
    QVERIFY(out.find("text/plain=new.desktop") != std::string::npos);
    QVERIFY(out.find("old.desktop") == std::string::npos);
    QVERIFY(out.find("dup.desktop") == std::string::npos);
    QVERIFY(out.find("image/png=v.desktop") != std::string::npos);

    const std::string added    = CDesktopIntegration::setDefaultIn(src, "video/mp4", "mpv.desktop");
    const std::size_t idxGroup = added.find("[Default Applications]");
    QVERIFY(idxGroup != std::string::npos);
    QVERIFY(added.find("video/mp4=mpv.desktop") > idxGroup);

    const std::string fresh = CDesktopIntegration::setDefaultIn("", "a/b", "c.desktop");
    QCOMPARE(fresh, std::string("[Default Applications]\na/b=c.desktop\n"));
}

void CDesktopIntegrationTest::customCommands() {
    QCOMPARE(CDesktopIntegration::commandScript("mpv"), std::string("mpv \"$1\""));
    QCOMPARE(CDesktopIntegration::commandScript("mpv %f --fs"), std::string("mpv \"$1\" --fs"));
    QCOMPARE(CDesktopIntegration::commandScript("ffmpeg -i \"%f\" o.mp4"), std::string("ffmpeg -i \"$1\" o.mp4"));
    QCOMPARE(CDesktopIntegration::commandScript("cat '%f'"), std::string("cat \"$1\""));
    QCOMPARE(CDesktopIntegration::commandScript("echo hi | wc"), std::string("echo hi | wc"));

    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());
    const auto                  evil = d / "x\"$(touch pwned)\"'`touch pwned2`'";

    QProcess                    proc;
    proc.setWorkingDirectory(tempDir.path());
    proc.start(QStringLiteral("sh"),
               {QStringLiteral("-c"), QString::fromStdString(CDesktopIntegration::commandScript("printf %s \"%f\"")), QStringLiteral("sh"), QString::fromStdString(evil.string())});
    QVERIFY(proc.waitForFinished(5000));
    QCOMPARE(proc.readAllStandardOutput().toStdString(), evil.string());
    QVERIFY(!std::filesystem::exists(d / "pwned"));
    QVERIFY(!std::filesystem::exists(d / "pwned2"));
}

void CDesktopIntegrationTest::tokenizer() {
    const std::vector<std::string> expected{"a", "b c", "d e", "", "f"};
    QCOMPARE(CDesktopIntegration::tokenize("a \"b c\" d\\ e '' f"), expected);
    const std::vector<std::string> unclosed{"a", "unclosed"};
    QCOMPARE(CDesktopIntegration::tokenize("a \"unclosed"), unclosed);
    const std::vector<std::string> trailing{"a", "trailing"};
    QCOMPARE(CDesktopIntegration::tokenize("a trailing\\"), trailing);

    const auto strictOk = CDesktopIntegration::tokenizeStrict("a \"b c\" d\\ e '' f");
    QVERIFY(strictOk.has_value());
    QCOMPARE(*strictOk, expected);
    QVERIFY(!CDesktopIntegration::tokenizeStrict("a \"unclosed").has_value());
    QVERIFY(!CDesktopIntegration::tokenizeStrict("a trailing\\").has_value());
    QVERIFY(!CDesktopIntegration::tokenizeStrict("   ").has_value());
}

void CDesktopIntegrationTest::terminalSelectionPrecedenceAndArgs() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());

    const auto                  fakeWhich = [](std::string_view name) -> std::optional<std::filesystem::path> {
        if (name == "konsole")
            return "/bin/konsole";
        if (name == "kitty")
            return "/bin/kitty";
        if (name == "alacritty")
            return "/bin/alacritty";
        if (name == "xdg-terminal-exec")
            return "/bin/xdg-terminal-exec";
        if (name == "wezterm")
            return "/bin/wezterm";
        if (name == "gnome-terminal")
            return "/bin/gnome-terminal";
        if (name == "kgx")
            return "/bin/kgx";
        if (name == "ghostty")
            return "/bin/ghostty";
        if (name == "xfce4-terminal")
            return "/bin/xfce4-terminal";
        if (name == "tilix")
            return "/bin/tilix";
        if (name == "custom-term")
            return "/usr/local/bin/custom-term";
        if (name == "/opt/My Term/kitty")
            return "/opt/My Term/kitty";
        return std::nullopt;
    };

    const auto fakeNoXdg = [](std::string_view name) -> std::optional<std::filesystem::path> {
        if (name == "konsole")
            return "/bin/konsole";
        if (name == "kitty")
            return "/bin/kitty";
        if (name == "/opt/My Term/kitty")
            return "/opt/My Term/kitty";
        return std::nullopt;
    };

    // 1. Konsole must not win over configured Kitty in kdeglobals.
    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=kitty -1\n");
    auto res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/kitty"));
    QCOMPARE(res->args, (std::vector<std::string>{"-1"}));
    auto [openBin, openArgs] = res->forOpenIn("/home/user/my dir");
    QCOMPARE(openBin, std::filesystem::path("/bin/kitty"));
    QCOMPARE(openArgs, (std::vector<std::string>{"-1", "-d", "/home/user/my dir"}));

    // 2. TERMINAL override beats xdg-terminal-exec and desktop config.
    res = CDesktopIntegration::resolveTerminalWith("custom-term --flag 'with space'", "KDE", fakeWhich, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/usr/local/bin/custom-term"));
    QCOMPARE(res->args, (std::vector<std::string>{"--flag", "with space"}));
    QCOMPARE(res->execFlag, (std::vector<std::string>{"-e"}));
    auto [cmdBin, cmdArgs] = res->forCommand();
    QCOMPARE(cmdBin, std::filesystem::path("/usr/local/bin/custom-term"));
    QCOMPARE(cmdArgs, (std::vector<std::string>{"--flag", "with space", "-e"}));

    // Saved preference beats env and desktop settings.
    res = CDesktopIntegration::resolveTerminalWithPreference("kitty", "custom-term --flag", "KDE", fakeWhich, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/kitty"));
    QCOMPARE(res->forOpenIn("/tmp").second, (std::vector<std::string>{"-d", "/tmp"}));

    // Unavailable saved preference is not silently replaced.
    QVERIFY(!CDesktopIntegration::resolveTerminalWithPreference("missing-terminal", std::nullopt, "KDE", fakeWhich, d).has_value());

    // 3. xdg-terminal-exec beats desktop config when no TERMINAL override.
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeWhich, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/xdg-terminal-exec"));
    QCOMPARE(res->forOpenIn("/tmp/test dir").second, (std::vector<std::string>{"--dir=/tmp/test dir"}));

    // Explicit TERMINAL="xdg-terminal-exec".
    res = CDesktopIntegration::resolveTerminalWith("xdg-terminal-exec", "KDE", fakeWhich, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->forOpenIn("/tmp").second, (std::vector<std::string>{"--dir=/tmp"}));

    // 4. Stale executable in desktop preference falls back to installed terminal.
    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=nonexistent-term --opt\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/konsole"));
    QCOMPARE(res->forOpenIn("/tmp").second, (std::vector<std::string>{"--workdir", "/tmp"}));

    // 5. Malformed preference strings fall back safely.
    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=kitty \"unclosed\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/konsole"));

    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=kitty trailing\\\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/konsole"));

    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=\"   \"\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/konsole"));

    // 6. Shell metacharacters are treated as data.
    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=kitty -T \"`touch pwned`\" $(uname)\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/kitty"));
    QCOMPARE(res->args, (std::vector<std::string>{"-T", "`touch pwned`", "$(uname)"}));
    QVERIFY(!std::filesystem::exists(d / "pwned"));

    // 7. No terminal installed returns nullopt.
    const auto fakeNone = [](std::string_view) -> std::optional<std::filesystem::path> { return std::nullopt; };
    QVERIFY(!CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNone, d).has_value());

    // 8. Non-directory rejected by openTerminalIn.
    const auto nonDir  = writeFile(d, "file.txt", "content");
    const auto openErr = CDesktopIntegration::openTerminalIn(nonDir);
    QVERIFY(!openErr.has_value());
    QCOMPARE(openErr.error().code, EErrorCode::NotFound);

    // 9. Terminal=true desktop app wrapping.
    SDesktopApp app;
    app.id                 = "term-cli";
    app.name               = "CLI App";
    app.exec               = "cli-tool --opt %f";
    app.terminal           = true;
    app.path               = "/usr/share/applications/term-cli.desktop";
    auto [termBin, prefix] = res->forCommand();
    std::vector<std::string> full{termBin.string()};
    full.insert(full.end(), prefix.begin(), prefix.end());
    auto appArgv = CDesktopIntegration::expandExec(app, {"/tmp/doc.txt"});
    full.insert(full.end(), appArgv.begin(), appArgv.end());
    QCOMPARE(full, (std::vector<std::string>{"/bin/kitty", "-T", "`touch pwned`", "$(uname)", "cli-tool", "--opt", "/tmp/doc.txt"}));

    // 10. Quoted executable path with spaces.
    writeFile(d, "kdeglobals", "[General]\nTerminalApplication=\"/opt/My Term/kitty\" -1\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/opt/My Term/kitty"));
    QCOMPARE(res->args, (std::vector<std::string>{"-1"}));

    // 11. Unsectioned XFCE helpers.rc support.
    writeFile(d / "xfce4", "helpers.rc", "TerminalEmulator=kitty -1\n");
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "XFCE", fakeNoXdg, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->bin, std::filesystem::path("/bin/kitty"));
    QCOMPARE(res->args, (std::vector<std::string>{"-1"}));

    // 12. WezTerm start --cwd without duplicating start.
    const auto fakeWez = [](std::string_view name) -> std::optional<std::filesystem::path> {
        return name == "wezterm" ? std::optional<std::filesystem::path>("/bin/wezterm") : std::nullopt;
    };
    res = CDesktopIntegration::resolveTerminalWith(std::nullopt, "", fakeWez, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->forOpenIn("/tmp/my folder").second, (std::vector<std::string>{"start", "--cwd", "/tmp/my folder"}));

    res = CDesktopIntegration::resolveTerminalWith("wezterm start --some-flag", "", fakeWhich, d);
    QVERIFY(res.has_value());
    QCOMPARE(res->forOpenIn("/tmp/my folder").second, (std::vector<std::string>{"start", "--some-flag", "--cwd", "/tmp/my folder"}));
    QCOMPARE(res->forCommand().second, (std::vector<std::string>{"start", "--some-flag", "--"}));

    // 13. Other terminals working-directory arguments.
    const auto singleWhich = [](std::string target) {
        return [target](std::string_view name) -> std::optional<std::filesystem::path> {
            return name == target ? std::optional<std::filesystem::path>("/bin/" + target) : std::nullopt;
        };
    };
    QCOMPARE(CDesktopIntegration::resolveTerminalWith(std::nullopt, "", singleWhich("gnome-terminal"), d)->forOpenIn("/tmp").second,
             (std::vector<std::string>{"--working-directory=/tmp"}));
    QCOMPARE(CDesktopIntegration::resolveTerminalWith(std::nullopt, "", singleWhich("kgx"), d)->forOpenIn("/tmp").second, (std::vector<std::string>{"--working-directory=/tmp"}));
    QCOMPARE(CDesktopIntegration::resolveTerminalWith(std::nullopt, "", singleWhich("ghostty"), d)->forOpenIn("/tmp").second,
             (std::vector<std::string>{"--working-directory=/tmp"}));
    QCOMPARE(CDesktopIntegration::resolveTerminalWith(std::nullopt, "", singleWhich("xfce4-terminal"), d)->forOpenIn("/tmp").second,
             (std::vector<std::string>{"--working-directory=/tmp"}));
    QCOMPARE(CDesktopIntegration::resolveTerminalWith(std::nullopt, "", singleWhich("tilix"), d)->forOpenIn("/tmp").second, (std::vector<std::string>{"-w", "/tmp"}));
}

void CDesktopIntegrationTest::terminalSpawnCapturesArgvAndCwd() {
    QTemporaryDir tempDir;
    QVERIFY(tempDir.isValid());
    const std::filesystem::path d(tempDir.path().toStdString());
    const auto                  binDir     = d / "bin";
    const auto                  captureLog = d / "capture.log";
    const auto                  fakeTerm   = writeFile(binDir, "my-fake-term",
                                                       "#!/bin/sh\n"
                                                                          "out=\"$1\"\n"
                                                                          "shift\n"
                                                                          "tmp=\"${out}.tmp.$$\"\n"
                                                                          "echo \"CWD: $(pwd)\" > \"$tmp\"\n"
                                                                          "for a in \"$@\"; do\n"
                                                                          "  echo \"ARG: $a\" >> \"$tmp\"\n"
                                                                          "done\n"
                                                                          "echo \"DONE\" >> \"$tmp\"\n"
                                                                          "mv \"$tmp\" \"$out\"\n");
    std::filesystem::permissions(fakeTerm,
                                 std::filesystem::perms::owner_all | std::filesystem::perms::group_read | std::filesystem::perms::group_exec | std::filesystem::perms::others_read |
                                     std::filesystem::perms::others_exec);

    const auto targetDir = d / "folder with spaces & $symbols; 'quotes'";
    std::filesystem::create_directories(targetDir);

    writeFile(d, "kdeglobals", std::string("[General]\nTerminalApplication=\"") + fakeTerm.string() + "\" \"" + captureLog.string() + "\" --custom-arg \"val with space\"\n");

    const auto whichFn = [&](std::string_view name) -> std::optional<std::filesystem::path> {
        if (name == fakeTerm.string() || name == "my-fake-term")
            return fakeTerm;
        return std::nullopt;
    };

    const auto resolved = CDesktopIntegration::resolveTerminalWith(std::nullopt, "KDE", whichFn, d);
    QVERIFY(resolved.has_value());
    const auto [bin, args] = resolved->forOpenIn(targetDir);
    QStringList qArgs;
    for (const auto& a : args)
        qArgs << QString::fromStdString(a);
    const bool spawnRes = spawnDetached(QString::fromStdString(bin.string()), qArgs, QString::fromStdString(targetDir.string()));
    QVERIFY(spawnRes);

    std::string captured;
    for (int i = 0; i < 60; ++i) {
        std::ifstream in(captureLog);
        if (in.is_open()) {
            std::ostringstream ss;
            ss << in.rdbuf();
            if (ss.str().find("DONE\n") != std::string::npos) {
                captured = ss.str();
                break;
            }
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    QVERIFY(!captured.empty());

    std::vector<std::string> lines;
    std::istringstream       ss(captured);
    std::string              line;
    while (std::getline(ss, line))
        lines.push_back(line);

    QCOMPARE(lines.size(), std::size_t{4});
    QCOMPARE(lines[0], std::string("CWD: ") + targetDir.string());
    QCOMPARE(lines[1], std::string("ARG: --custom-arg"));
    QCOMPARE(lines[2], std::string("ARG: val with space"));
    QCOMPARE(lines[3], std::string("DONE"));
}

void CDesktopIntegrationTest::localizedUserDirs() {
    const std::filesystem::path home("/home/anna");
    const std::string           content = "# comment\n"
                                          "XDG_PICTURES_DIR=\"$HOME/Bilder\"\n"
                                          "XDG_MUSIC_DIR=\"/data/Musik\"\n"
                                          "XDG_PUBLICSHARE_DIR=\"$HOME/\"\n"
                                          "XDG_VIDEOS_DIR=\"$HOME/Videos\"\n"
                                          "bogus\n";
    const auto                  dirs    = CDesktopIntegration::parseUserDirs(content, home);
    QCOMPARE(dirs.size(), std::size_t{3});
    QVERIFY(std::ranges::find(dirs, std::make_pair(std::string("PICTURES"), std::filesystem::path("/home/anna/Bilder"))) != dirs.end());
    QVERIFY(std::ranges::find(dirs, std::make_pair(std::string("MUSIC"), std::filesystem::path("/data/Musik"))) != dirs.end());
    QVERIFY(std::ranges::none_of(dirs, [](const auto& p) { return p.first == "PUBLICSHARE"; }));
}

void CDesktopIntegrationTest::bookmarksRoundtripKeepsUnknownLines() {
    const std::string src  = "file:///home/a/My%20Stuff Stuff\nsftp://host/x\nfile:///tmp\n";
    const auto        list = CDesktopIntegration::parseBookmarks(src);
    QCOMPARE(list.size(), std::size_t{3});
    QCOMPARE(list[0].path(), std::optional<std::filesystem::path>("/home/a/My Stuff"));
    QCOMPARE(list[0].displayName(), std::string("Stuff"));
    QCOMPARE(list[2].displayName(), std::string("tmp"));
    QVERIFY(!list[1].path().has_value());
    QCOMPARE(CDesktopIntegration::formatBookmarks(list), src);
}

void CDesktopIntegrationTest::recentParseAndUpdate() {
    const std::string base   = CDesktopIntegration::addRecentIn("", "/a/one.txt", "text/plain", "2026-01-01T00:00:00Z");
    const std::string two    = CDesktopIntegration::addRecentIn(base, "/a/t&o.txt", "text/plain", "2026-01-02T00:00:00Z");
    const std::string again  = CDesktopIntegration::addRecentIn(two, "/a/one.txt", "text/plain", "2026-01-03T00:00:00Z");
    const auto        parsed = CDesktopIntegration::parseRecent(again);
    QCOMPARE(parsed.size(), std::size_t{2});
    QCOMPARE(parsed[0].first, std::filesystem::path("/a/one.txt"));
    QCOMPARE(parsed[0].second, std::string("2026-01-03T00:00:00Z"));
    QCOMPARE(parsed[1].first, std::filesystem::path("/a/t&o.txt"));
    QVERIFY(again.find("</xbel>") != std::string::npos);
}

QTEST_MAIN(CDesktopIntegrationTest)
#include "test_desktop_integration.moc"
