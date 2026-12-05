#include "../src/core/util.hpp"
#include "../src/fs/file_pane_model.hpp"

#include "qsignalspy.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <algorithm>

namespace loaf {

    class CFilePaneModelTest : public QObject {
        Q_OBJECT

      private slots:
        void locationsRoundTrip();
        void globbing();
        void globbingMatchesFnmatchCharacterClasses();
        void directoriesRemainVisibleUnderPortalGlobFilter();
        void archiveChildrenListsOneLevel();
        void incrementalDiffEmitsGranularSignals();
    };

    void CFilePaneModelTest::locationsRoundTrip() {
        const auto trash = SPaneLocation::parse("trash:///");
        QVERIFY(trash.has_value());
        QCOMPARE(trash->kind, ELocationKind::Trash);

        const SPaneLocation arch{ELocationKind::Archive, std::filesystem::path("/tmp/x y.zip"), "a/b", {}, false};
        QCOMPARE(SPaneLocation::parse(arch.toString()), std::optional<SPaneLocation>(arch));
        QVERIFY(!SPaneLocation::parse("relative/path").has_value());
        QCOMPARE(SPaneLocation::parse("/"), (std::optional<SPaneLocation>(SPaneLocation{ELocationKind::Dir, std::filesystem::path("/"), {}, {}, false})));
    }

    void CFilePaneModelTest::globbing() {
        QVERIFY(fnmatchGlob("*.jpg", "photo.jpg"));
        QVERIFY(fnmatchGlob("img_??.png", "img_01.png"));
        QVERIFY(!fnmatchGlob("*.jpg", "photo.jpeg"));
        QVERIFY(fnmatchGlob("*", ""));
    }

    void CFilePaneModelTest::globbingMatchesFnmatchCharacterClasses() {
        QVERIFY(fnmatchGlob("*.[bb][ii][nn]", "100mb.bin"));
        QVERIFY(!fnmatchGlob("*.[bb][ii][nn]", "notes.txt"));
        QVERIFY(fnmatchGlob("*.[a-c]ab", "drum.cab"));
        QVERIFY(!fnmatchGlob("*.[a-c]ab", "drum.jar"));
        QVERIFY(fnmatchGlob("b[!aeiou]t", "bxt"));
        QVERIFY(!fnmatchGlob("b[!aeiou]t", "bat"));
        QVERIFY(fnmatchGlob("[]]x", "]x"));
        QVERIFY(fnmatchGlob("a[bc", "a[bc"));
        QVERIFY(!fnmatchGlob("a[bc", "abc"));
        QVERIFY(fnmatchGlob("*.[pP][dD][fF]", "doc.PDF"));
        QVERIFY(fnmatchGlob("?.[ab]", "1.b"));
    }

    void CFilePaneModelTest::directoriesRemainVisibleUnderPortalGlobFilter() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "Telegram Desktop");
        QVERIFY(writeAtomic(d / "photo.png", std::string_view{"png"}).has_value());
        QVERIFY(writeAtomic(d / "notes.md", std::string_view{"# hi"}).has_value());
        QVERIFY(writeAtomic(d / "archive.bin", std::string_view{"bin"}).has_value());

        CFilePaneModel model;
        QSignalSpy     loadedSpy(&model, &CFilePaneModel::loaded);
        model.set_path(QString::fromStdString(d.string()));
        QVERIFY(loadedSpy.wait(3000));
        QCOMPARE(model.rowCount(), 4);

        model.set_picker_rules(QStringLiteral(R"({"name":"Images & Text","patterns":[["glob","*.png"],["mime","text/plain"]]})"), false);
        std::vector<std::string> shown;
        for (int i = 0; i < model.rowCount(); ++i)
            shown.push_back(model.data(model.index(i, 0), CFilePaneModel::NameRole).toString().toStdString());
        QVERIFY(std::ranges::find(shown, std::string_view("Telegram Desktop")) != shown.end());
        QVERIFY(std::ranges::find(shown, std::string_view("photo.png")) != shown.end());
        QVERIFY(std::ranges::find(shown, std::string_view("notes.md")) != shown.end());
        QVERIFY(std::ranges::find(shown, std::string_view("archive.bin")) == shown.end());

        model.set_picker_rules(QString{}, true);
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.data(model.index(0, 0), CFilePaneModel::NameRole).toString(), QStringLiteral("Telegram Desktop"));
    }

    void CFilePaneModelTest::archiveChildrenListsOneLevel() {
        const auto               entries = withImpliedArchiveDirs({
            SArchiveListEntry{"a/b/c.txt", false, 3, "2024-01-01 00:00:00"},
            SArchiveListEntry{"top.txt", false, 1, ""},
        });

        const auto               root = archiveChildren(std::filesystem::path("/x.zip"), "", entries);
        std::vector<std::string> names;
        for (const auto& e : root)
            names.push_back(e.name);
        std::ranges::sort(names);
        QCOMPARE(names, (std::vector<std::string>{"a", "top.txt"}));

        const auto inner = archiveChildren(std::filesystem::path("/x.zip"), "a/b", entries);
        QCOMPARE(inner.size(), 1U);
        QCOMPARE(inner[0].path, std::string("archive:///x.zip#a/b/c.txt"));
    }

    void CFilePaneModelTest::incrementalDiffEmitsGranularSignals() {
        CFilePaneModel model;
        QSignalSpy     resetSpy(&model, &QAbstractItemModel::modelReset);
        QSignalSpy     insertSpy(&model, &QAbstractItemModel::rowsInserted);
        QSignalSpy     removeSpy(&model, &QAbstractItemModel::rowsRemoved);
        QSignalSpy     dataSpy(&model, &QAbstractItemModel::dataChanged);

        auto           makePtr = [](const std::string& name, std::uint64_t size) {
            auto e         = std::make_shared<SFileEntry>();
            e->name        = name;
            e->nameLower   = name;
            e->path        = "/tmp/" + name;
            e->size        = size;
            e->displayName = name;
            return std::static_pointer_cast<const SFileEntry>(e);
        };

        model.applyRowsForTesting({makePtr("a.txt", 10), makePtr("b.txt", 20)});
        QCOMPARE(resetSpy.count(), 0);
        QCOMPARE(insertSpy.count(), 1);
        QCOMPARE(model.rowCount(), 2);

        model.applyRowsForTesting({makePtr("a.txt", 10), makePtr("b.txt", 99), makePtr("c.txt", 30)});
        QCOMPARE(resetSpy.count(), 0);
        QCOMPARE(dataSpy.count(), 1);
        QCOMPARE(insertSpy.count(), 2);
        QCOMPARE(model.rowCount(), 3);

        model.applyRowsForTesting({makePtr("c.txt", 30)});
        QCOMPARE(resetSpy.count(), 0);
        QCOMPARE(removeSpy.count(), 1);
        QCOMPARE(model.rowCount(), 1);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CFilePaneModelTest)
#include "test_file_pane_model.moc"
