#include "../src/core/core_helpers.hpp"
#include "../src/core/settings_store.hpp"
#include "../src/core/undo_stack.hpp"
#include "../src/core/util.hpp"

#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <algorithm>
#include <fstream>

namespace loaf {

    class CLoafCoreTest : public QObject {
        Q_OBJECT

      private slots:
        void fileOperationsAcceptOnlyLocalPaths();
        void restoreAndTransferMessagesReportCounters();
        void networkBookmarkPlaces();
        void canonicalRemoteUriNormalizesSchemeHostAndTrailingSlash();
        void pathCompletion();
        void namesAreValidated();
        void batchRenameHandlesSwapsAndRollsBack();
        void formatSpeedAndEtaReadable();
        void adminCommandPreservesSpacesAndUnicodeWithoutShell();
        void pkexecExitCodesAreClassified();
        void undoRedoRenameAndCopyCycle();
        void undoRedoEmptyStackCopyTrashCyclicAndPartialFailure();
    };

    void CLoafCoreTest::fileOperationsAcceptOnlyLocalPaths() {
        const auto paths = parseLocalPaths(R"(["/tmp/local.txt", "mtp://2f74657374/Internal%20storage/file.txt", "relative.txt"])");
        QCOMPARE(paths, (std::vector<std::filesystem::path>{std::filesystem::path("/tmp/local.txt")}));
    }

    void CLoafCoreTest::restoreAndTransferMessagesReportCounters() {
        auto keyOf = [](const std::string& json) {
            return QJsonDocument::fromJson(QByteArray::fromStdString(json)).object().value(QStringLiteral("key")).toString().toStdString();
        };

        QCOMPARE(keyOf(restoreSuccessMessage(3, 1, std::nullopt)), std::string("outcome.restored-renamed"));
        QCOMPARE(keyOf(restoreSuccessMessage(1, 0, "a.txt")), std::string("outcome.restored"));
        QCOMPARE(keyOf(transferSuccessMessage("move", EMessageKey::OutcomeVerbMoved, 2, 1)), std::string("outcome.transferred-skipped"));
        QCOMPARE(keyOf(transferSuccessMessage("move", EMessageKey::OutcomeVerbMoved, 0, 2)), std::string("outcome.skipped-only"));
        QCOMPARE(keyOf(transferSuccessMessage("move", EMessageKey::OutcomeVerbMoved, 2, 0)), std::string("outcome.moved"));

        std::vector<SMessage> errs;
        errs.push_back(SMessage::key(EMessageKey::OutcomeItemFailed).text("a.txt").text("denied"));
        const std::string failed = SMessage::key(EMessageKey::OutcomeRestoreFailedRenamed).count(3).count(1).nested(SMessage::list(std::move(errs))).toJsonString();
        QCOMPARE(keyOf(failed), std::string("outcome.restore-failed-renamed"));
    }

    void CLoafCoreTest::networkBookmarkPlaces() {
        const auto v = networkPlaceFromBookmark(SBookmarkEntry{"sftp://user@example-nas/media", "Media"});
        QVERIFY(v.has_value());
        QCOMPARE(v->value(QStringLiteral("kind")).toString(), QStringLiteral("network"));
        QCOMPARE(v->value(QStringLiteral("id")).toString(), QStringLiteral("network:sftp://user@example-nas/media"));
        QCOMPARE(v->value(QStringLiteral("name")).toString(), SMessage::raw("Media").toQString());
        QCOMPARE(v->value(QStringLiteral("path")).toString(), QStringLiteral("sftp://user@example-nas/media"));

        const auto bare = networkPlaceFromBookmark(SBookmarkEntry{"ftp://nas/share", ""});
        QVERIFY(bare.has_value());
        QCOMPARE(bare->value(QStringLiteral("name")).toString(), SMessage::raw("ftp://nas/share").toQString());

        QVERIFY(!networkPlaceFromBookmark(SBookmarkEntry{"file:///home/x", ""}).has_value());
        QVERIFY(!networkPlaceFromBookmark(SBookmarkEntry{"not a uri", ""}).has_value());
    }

    void CLoafCoreTest::canonicalRemoteUriNormalizesSchemeHostAndTrailingSlash() {
        QCOMPARE(canonicalRemoteUri("SMB://Alice@NAS.EXAMPLE/share/"), canonicalRemoteUri("smb://Alice@nas.example/share"));
        QVERIFY(canonicalRemoteUri("smb://nas.example/share") != canonicalRemoteUri("smb://nas.example/other"));
    }

    void CLoafCoreTest::pathCompletion() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "Documents");
        std::filesystem::create_directories(d / "Downloads");
        std::filesystem::create_directories(d / "Music");
        QVERIFY(writeAtomic(d / "Mfile", std::string_view{""}).has_value());

        const std::string base = d.string();
        QCOMPARE(completePath(base + "/mu", false), base + "/Music/");
        QCOMPARE(completePath(base + "/Do", false), base + "/Do");
        QCOMPARE(completePath(base + "/Doc", false), base + "/Documents/");
        QCOMPARE(completePath(base + "/zz", false), base + "/zz");
    }

    void CLoafCoreTest::namesAreValidated() {
        QVERIFY(!validateName("").has_value());
        QVERIFY(!validateName("a/b").has_value());
        QVERIFY(!validateName("..").has_value());
        const auto ok = validateName("  ok.txt ");
        QVERIFY(ok.has_value());
        QCOMPARE(*ok, std::string("ok.txt"));
    }

    void CLoafCoreTest::batchRenameHandlesSwapsAndRollsBack() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        QVERIFY(writeAtomic(d / "a", std::string_view{"A"}).has_value());
        QVERIFY(writeAtomic(d / "b", std::string_view{"B"}).has_value());

        const std::vector<std::pair<std::filesystem::path, std::filesystem::path>> swapPairs = {{d / "a", d / "b"}, {d / "b", d / "a"}};
        QVERIFY(batchRenamePairs(swapPairs).has_value());

        auto readAll = [](const std::filesystem::path& p) {
            std::ifstream in(p, std::ios::binary);
            return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        };
        QCOMPARE(readAll(d / "a"), std::string("B"));
        QCOMPARE(readAll(d / "b"), std::string("A"));

        QVERIFY(writeAtomic(d / "c", std::string_view{"C"}).has_value());
        const std::vector<std::pair<std::filesystem::path, std::filesystem::path>> conflictPairs = {{d / "a", d / "x"}, {d / "b", d / "c"}};
        QVERIFY(!batchRenamePairs(conflictPairs).has_value());
        QVERIFY(std::filesystem::exists(d / "a") && std::filesystem::exists(d / "b") && !std::filesystem::exists(d / "x"));

        const std::vector<std::pair<std::filesystem::path, std::filesystem::path>> dupPairs = {{d / "a", d / "y"}, {d / "b", d / "y"}};
        QVERIFY(!batchRenamePairs(dupPairs).has_value());
    }

    void CLoafCoreTest::formatSpeedAndEtaReadable() {
        QCOMPARE(formatSpeed(0.0), std::string(""));
        QCOMPARE(formatSpeed(512.0), std::string("512 B/s"));
        QCOMPARE(formatSpeed(2048.0), std::string("2 KB/s"));
        QCOMPARE(formatSpeed(15.5 * 1024.0 * 1024.0), std::string("15.5 MB/s"));
        QCOMPARE(formatEta(0), std::string(""));
        QCOMPARE(formatEta(42), std::string("42s left"));
        QCOMPARE(formatEta(125), std::string("2m 5s left"));
        QCOMPARE(formatEta(3660), std::string("1h 1m left"));
    }

    void CLoafCoreTest::adminCommandPreservesSpacesAndUnicodeWithoutShell() {
        const std::filesystem::path pkexec("/usr/bin/pkexec");
        const std::filesystem::path exe("/tmp/my loaf/loaf");
        const std::filesystem::path dir("/tmp/caf\xC3\xA9 folder/\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E");
        const std::string           snap = R"({"version":1,"settings":{}})";

        const auto                  cmd = buildAdminCommand(pkexec, exe, dir, snap);
        QVERIFY(!cmd.args.empty());
        QCOMPARE(cmd.args.front(), std::string("env"));
        const std::string expectedEnv = std::string(kAdminSettingsEnv) + "=" + snap;
        QVERIFY(std::ranges::find(cmd.args, expectedEnv) != cmd.args.end());
        const std::size_t n = cmd.args.size();
        QCOMPARE(cmd.args[n - 4], std::string("/tmp/my loaf/loaf"));
        QCOMPARE(cmd.args[n - 3], std::string("--new-window"));
        QCOMPARE(cmd.args[n - 2], std::string("--"));
        QCOMPARE(cmd.args[n - 1], dir.string());
    }

    void CLoafCoreTest::pkexecExitCodesAreClassified() {
        QVERIFY(!classifyPkexecExit(0).has_value());
        QVERIFY(classifyPkexecExit(126).has_value());
        QVERIFY(classifyPkexecExit(127).has_value());
        QVERIFY(classifyPkexecExit(1).has_value());
        QVERIFY(classifyPkexecExit(std::nullopt).has_value());
    }

    void CLoafCoreTest::undoRedoRenameAndCopyCycle() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  oldPath = d / "orig.txt";
        const auto                  newPath = d / "renamed.txt";
        QVERIFY(writeAtomic(oldPath, std::string_view{"data"}).has_value());
        std::filesystem::rename(oldPath, newPath);

        CUndoStack stack;
        stack.push(SUndoEntry{"Rename", SUndoRename{{{oldPath, newPath}}}});
        QVERIFY(stack.canUndo());
        QVERIFY(!stack.canRedo());

        QVERIFY(stack.undo().has_value());
        QVERIFY(std::filesystem::exists(oldPath));
        QVERIFY(!std::filesystem::exists(newPath));
        QVERIFY(stack.canRedo());

        QVERIFY(stack.redo().has_value());
        QVERIFY(!std::filesystem::exists(oldPath));
        QVERIFY(std::filesystem::exists(newPath));
    }

    void CLoafCoreTest::undoRedoEmptyStackCopyTrashCyclicAndPartialFailure() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        const auto                  dataDir = d / "xdg_data";
        std::filesystem::create_directories(dataDir);
        ::setenv("XDG_DATA_HOME", dataDir.c_str(), 1);

        // Empty stack returns error instead of aborting.
        CUndoStack stack;
        QVERIFY(!stack.undo().has_value());
        QVERIFY(!stack.redo().has_value());

        // Cyclic rename undo/redo.
        QVERIFY(writeAtomic(d / "a.txt", std::string_view{"A"}).has_value());
        QVERIFY(writeAtomic(d / "b.txt", std::string_view{"B"}).has_value());
        const std::vector<std::pair<std::filesystem::path, std::filesystem::path>> swap = {{d / "a.txt", d / "b.txt"}, {d / "b.txt", d / "a.txt"}};
        QVERIFY(batchRenamePairs(swap).has_value());
        stack.push(SUndoEntry{"Batch Rename", SUndoRename{swap}});
        QVERIFY(stack.undo().has_value());
        {
            std::ifstream     inA(d / "a.txt", std::ios::binary);
            const std::string sA((std::istreambuf_iterator<char>(inA)), std::istreambuf_iterator<char>());
            QCOMPARE(sA, std::string("A"));
        }
        QVERIFY(stack.redo().has_value());
        {
            std::ifstream     inA(d / "a.txt", std::ios::binary);
            const std::string sA((std::istreambuf_iterator<char>(inA)), std::istreambuf_iterator<char>());
            QCOMPARE(sA, std::string("B"));
        }

        // Copy undo trashes target instead of permanent delete, and redo restores it.
        QVERIFY(writeAtomic(d / "src.txt", std::string_view{"orig"}).has_value());
        QVERIFY(writeAtomic(d / "copy.txt", std::string_view{"edited"}).has_value());
        stack.push(SUndoEntry{"Copy", SUndoCopy{{{d / "src.txt", d / "copy.txt"}}}});
        QVERIFY(stack.undo().has_value());
        QVERIFY(!std::filesystem::exists(d / "copy.txt"));
        const auto onlyHome = CTrashService::homeTrash();
        QVERIFY(!CTrashService::listIn(std::span{&onlyHome, 1}).empty());
        QVERIFY(stack.redo().has_value());
        QVERIFY(std::filesystem::exists(d / "copy.txt"));
        {
            std::ifstream     inC(d / "copy.txt", std::ios::binary);
            const std::string sC((std::istreambuf_iterator<char>(inC)), std::istreambuf_iterator<char>());
            QCOMPARE(sC, std::string("edited"));
        }

        // Partial failure preserves remaining items on undo stack.
        QVERIFY(writeAtomic(d / "moved1.txt", std::string_view{"1"}).has_value());
        stack.push(SUndoEntry{"Move", SUndoMove{{{d / "missing_orig.txt", d / "missing_moved.txt"}, {d / "orig1.txt", d / "moved1.txt"}}}});
        QVERIFY(!stack.undo().has_value());
        QVERIFY(std::filesystem::exists(d / "orig1.txt"));
        QVERIFY(stack.canUndo());
        QVERIFY(stack.canRedo());

        ::unsetenv("XDG_DATA_HOME");
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CLoafCoreTest)
#include "test_loaf_core.moc"
