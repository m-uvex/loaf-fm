#include "../src/core/util.hpp"
#include "../src/fs/file_pane_model.hpp"

#include "qelapsedtimer.h"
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
        void globbingAvoidsCatastrophicBacktracking();
        void directoriesRemainVisibleUnderPortalGlobFilter();
        void archiveChildrenListsOneLevel();
        void incrementalDiffEmitsGranularSignals();
        void selectionAndGroupedModelOperateInCpp();
        void clearEntriesDropsRowsAndSelection();
        void directoryAndSelectionSizeStayShallow();
        void navigationSortSyncAvoidsStaleDiffAndGroupedRebuildStorm();
        void interactiveSortChangeRebuildsGroupedModelOnce();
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

    void CFilePaneModelTest::globbingAvoidsCatastrophicBacktracking() {
        const std::string text(64, 'a');
        QElapsedTimer     timer;
        timer.start();
        QVERIFY(!fnmatchGlob("*a*a*a*a*a*a*a*a*a*a*b", text));
        QVERIFY(timer.elapsed() < 50);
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

    void CFilePaneModelTest::selectionAndGroupedModelOperateInCpp() {
        QTemporaryDir cfgDir;
        QVERIFY(cfgDir.isValid());
        const QByteArray oldXdg = qgetenv("XDG_CONFIG_HOME");
        qputenv("XDG_CONFIG_HOME", cfgDir.path().toUtf8());

        CFilePaneModel model;
        auto           makePtr = [](const std::string& name, const char* category) {
            auto e         = std::make_shared<SFileEntry>();
            e->name        = name;
            e->nameLower   = name;
            e->path        = "/tmp/loaf_sel/" + name;
            e->category    = category;
            e->displayName = name;
            return std::static_pointer_cast<const SFileEntry>(e);
        };

        model.applyRowsForTesting({
            makePtr("a.png", "image"),
            makePtr("b.png", "image"),
            makePtr("c.png", "image"),
            makePtr("d.txt", "document"),
            makePtr("e.txt", "document"),
        });

        model.select_all();
        QCOMPARE(model.selectedCount(), 5);
        QVERIFY(model.is_selected(QStringLiteral("/tmp/loaf_sel/a.png")));

        model.toggle_selection(QStringLiteral("/tmp/loaf_sel/b.png"));
        QCOMPARE(model.selectedCount(), 4);
        QVERIFY(!model.is_selected(QStringLiteral("/tmp/loaf_sel/b.png")));

        model.invert_selection();
        QCOMPARE(model.selectedCount(), 1);
        QCOMPARE(model.selected_paths(), QStringList{QStringLiteral("/tmp/loaf_sel/b.png")});

        model.select_pattern(QStringLiteral("*.txt"));
        QCOMPARE(model.selectedCount(), 2);
        QCOMPARE(model.selected_items().size(), 2);

        model.begin_band_selection(true);
        model.update_band_rows({0, 1});
        QCOMPARE(model.selectedCount(), 4);
        model.end_band_selection();

        model.set_group(QStringLiteral("type"), true);
        model.applyRowsForTesting({
            makePtr("a.png", "image"),
            makePtr("b.png", "image"),
            makePtr("c.png", "image"),
            makePtr("d.txt", "document"),
            makePtr("e.txt", "document"),
        });
        model.update_grouped_layout(2, 100.0, 32.0);
        auto* grouped = qobject_cast<CGroupedRowsModel*>(model.groupedRowsModel());
        QVERIFY(grouped != nullptr);
        // Group 0 (3 items -> header + 2 rows) + Group 1 (2 items -> header + 1 row) = 5 visual rows
        QCOMPARE(grouped->rowCount(), 5);
        const QVariantMap mapped = grouped->mapFile(2);
        QVERIFY(mapped.value(QStringLiteral("valid")).toBool());
        QCOMPARE(mapped.value(QStringLiteral("visualRow")).toInt(), 2);
        QCOMPARE(mapped.value(QStringLiteral("col")).toInt(), 0);
        QCOMPARE(grouped->moveFile(0, 0, 1, 2), 2);
        QCOMPARE(grouped->moveFile(2, 0, 1, 2), 3);
        QVERIFY(!grouped->visibleFileIndices(0.0, 200.0, 100.0).isEmpty());
        QCOMPARE(model.items_slice(0, 2).size(), 2);

        if (oldXdg.isEmpty())
            qunsetenv("XDG_CONFIG_HOME");
        else
            qputenv("XDG_CONFIG_HOME", oldXdg);
    }

    void CFilePaneModelTest::clearEntriesDropsRowsAndSelection() {
        CFilePaneModel model;
        auto           e = std::make_shared<SFileEntry>();
        e->name          = "only.txt";
        e->nameLower     = "only.txt";
        e->path          = "/tmp/only.txt";
        e->displayName   = "only.txt";
        model.applyRowsForTesting({std::static_pointer_cast<const SFileEntry>(e)});
        model.select_all();
        QCOMPARE(model.rowCount(), 1);
        QCOMPARE(model.selectedCount(), 1);

        model.clear_entries();
        QCOMPARE(model.rowCount(), 0);
        QCOMPARE(model.selectedCount(), 0);
    }

    void CFilePaneModelTest::directoryAndSelectionSizeStayShallow() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path root(tmpDir.path().toStdString());
        const auto                  nested = root / "nested_folder";
        std::filesystem::create_directories(nested);
        QVERIFY(writeAtomic(root / "top.bin", std::string(1024, 'a')).has_value());
        QVERIFY(writeAtomic(nested / "deep.bin", std::string(8192, 'b')).has_value());

        CFilePaneModel model;
        QSignalSpy     loadedSpy(&model, &CFilePaneModel::loaded);
        model.set_path(QString::fromStdString(root.string()));
        QVERIFY(loadedSpy.wait(3000));

        // Directory status bar reflects immediate regular files only (1 KiB, not 9 KiB).
        QCOMPARE(model.directorySizeState(), QStringLiteral("ready"));
        QCOMPARE(model.directorySizeText(), QString::fromStdString(formatSize(1024)));

        // Selecting a folder does not recursively sum nested files.
        model.select_single(QString::fromStdString(nested.string()));
        QCOMPARE(model.selectionSizeState(), QStringLiteral("ready"));
        QVERIFY(model.selectionSizeText().isEmpty());

        // Selecting a regular file sums immediately without recursion.
        model.select_single(QString::fromStdString((root / "top.bin").string()));
        QCOMPARE(model.selectionSizeState(), QStringLiteral("ready"));
        QCOMPARE(model.selectionSizeText(), QString::fromStdString(formatSize(1024)));
    }

    void CFilePaneModelTest::navigationSortSyncAvoidsStaleDiffAndGroupedRebuildStorm() {
        QTemporaryDir cfgDir;
        QTemporaryDir tmpDir;
        QVERIFY(cfgDir.isValid() && tmpDir.isValid());
        const QByteArray oldXdg = qgetenv("XDG_CONFIG_HOME");
        qputenv("XDG_CONFIG_HOME", cfgDir.path().toUtf8());

        const std::filesystem::path root(tmpDir.path().toStdString());
        const auto                  dirA = root / "dir_a";
        const auto                  dirB = root / "dir_b";
        std::filesystem::create_directories(dirA);
        std::filesystem::create_directories(dirB);

        const auto baseTime = std::filesystem::file_time_type::clock::now() - std::chrono::hours(24 * 60);
        for (int i = 0; i < 60; ++i) {
            const auto file = dirA / ("file_" + std::to_string(100 + i) + ".txt");
            QVERIFY(writeAtomic(file, std::string_view{"a"}).has_value());
            // Reverse/interleave mtimes so sorting by modified vs name reorders almost every row.
            const auto offset = std::chrono::hours(24 * ((i * 17) % 60));
            std::filesystem::last_write_time(file, baseTime + offset);
        }
        for (int i = 0; i < 15; ++i) {
            const auto file = dirB / ("item_" + std::to_string(10 + i) + ".txt");
            QVERIFY(writeAtomic(file, std::string_view{"b"}).has_value());
            const auto offset = std::chrono::hours(24 * (15 - i));
            std::filesystem::last_write_time(file, baseTime + offset);
        }

        CFilePaneModel model;
        auto*          grouped = qobject_cast<CGroupedRowsModel*>(model.groupedRowsModel());
        QVERIFY(grouped != nullptr);
        model.apply_view_prefs(QStringLiteral("grid"), QStringLiteral("modified"), false, QStringLiteral("modified"), false, QStringLiteral("top"), false, false);
        model.set_grouped_layout_metrics(4, 140.0, 32.0);

        QSignalSpy loadedSpy(&model, &CFilePaneModel::loaded);
        model.set_path(QString::fromStdString(dirA.string()));
        QVERIFY(loadedSpy.wait(3000));
        QCOMPARE(model.rowCount(), 60);
        QVERIFY(grouped->rowCount() > 0);

        QObject::connect(&model, &CFilePaneModel::current_pathChanged, &model, [&model, dirB]() {
            if (model.currentPath() == QString::fromStdString(dirB.string()))
                model.apply_view_prefs(QStringLiteral("grid"), QStringLiteral("name"), true, QStringLiteral("modified"), false, QStringLiteral("top"), false, false);
        });

        QSignalSpy resetSpy(&model, &QAbstractItemModel::modelReset);
        QSignalSpy insertSpy(&model, &QAbstractItemModel::rowsInserted);
        QSignalSpy removeSpy(&model, &QAbstractItemModel::rowsRemoved);
        QSignalSpy dataSpy(&model, &QAbstractItemModel::dataChanged);
        QSignalSpy groupedLayoutSpy(grouped, &CGroupedRowsModel::layoutUpdated);
        loadedSpy.clear();

        model.set_path(QString::fromStdString(dirB.string()));
        QVERIFY(loadedSpy.wait(3000));

        QCOMPARE(removeSpy.count(), 0);
        QCOMPARE(insertSpy.count(), 0);
        QCOMPARE(dataSpy.count(), 0);
        QCOMPARE(resetSpy.count(), 1);
        QCOMPARE(groupedLayoutSpy.count(), 1);
        QCOMPARE(model.rowCount(), 15);
        QCOMPARE(model.sortBy(), QStringLiteral("name"));
        QCOMPARE(model.data(model.index(0, 0), CFilePaneModel::NameRole).toString(), QStringLiteral("item_10.txt"));

        if (oldXdg.isEmpty())
            qunsetenv("XDG_CONFIG_HOME");
        else
            qputenv("XDG_CONFIG_HOME", oldXdg);
    }

    void CFilePaneModelTest::interactiveSortChangeRebuildsGroupedModelOnce() {
        QTemporaryDir cfgDir;
        QTemporaryDir tmpDir;
        QVERIFY(cfgDir.isValid() && tmpDir.isValid());
        const QByteArray oldXdg = qgetenv("XDG_CONFIG_HOME");
        qputenv("XDG_CONFIG_HOME", cfgDir.path().toUtf8());

        const std::filesystem::path dir(tmpDir.path().toStdString());
        const auto                  baseTime = std::filesystem::file_time_type::clock::now() - std::chrono::hours(24 * 60);
        for (int i = 0; i < 60; ++i) {
            const auto ext  = (i % 2 == 0) ? ".txt" : ".png";
            const auto file = dir / ("entry_" + std::to_string(100 + i) + ext);
            QVERIFY(writeAtomic(file, std::string_view{"x"}).has_value());
            const auto offset = std::chrono::hours(24 * ((i * 19) % 60));
            std::filesystem::last_write_time(file, baseTime + offset);
        }

        CFilePaneModel model;
        auto*          grouped = qobject_cast<CGroupedRowsModel*>(model.groupedRowsModel());
        QVERIFY(grouped != nullptr);
        model.apply_view_prefs(QStringLiteral("grid"), QStringLiteral("modified"), false, QStringLiteral("type"), true, QStringLiteral("top"), false, false);
        model.set_grouped_layout_metrics(4, 140.0, 32.0);

        QSignalSpy loadedSpy(&model, &CFilePaneModel::loaded);
        model.set_path(QString::fromStdString(dir.string()));
        QVERIFY(loadedSpy.wait(3000));
        QCOMPARE(model.rowCount(), 60);

        QSignalSpy groupedLayoutSpy(grouped, &CGroupedRowsModel::layoutUpdated);
        model.set_sort(QStringLiteral("name"), true);
        QCOMPARE(groupedLayoutSpy.count(), 1);
        QVERIFY(grouped->rowCount() > 0);

        if (oldXdg.isEmpty())
            qunsetenv("XDG_CONFIG_HOME");
        else
            qputenv("XDG_CONFIG_HOME", oldXdg);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CFilePaneModelTest)
#include "test_file_pane_model.moc"
