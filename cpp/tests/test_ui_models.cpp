#include "../src/ui/batch_rename_model.hpp"
#include "../src/ui/keymap_registry.hpp"
#include "../src/ui/loaf_format.hpp"
#include "../src/ui/theme_palette.hpp"

#include "qjsondocument.h"
#include "qtemporarydir.h"
#include "qtest.h"

namespace loaf {

    class CUiModelsTest : public QObject {
        Q_OBJECT

      private Q_SLOTS:
        void initTestCase() {
            QVERIFY(mTempConfig.isValid());
            qputenv("XDG_CONFIG_HOME", mTempConfig.path().toUtf8());
        }

        void loafFormatBasics() {
            auto* fmt = CLoafFormat::instance();
            QCOMPARE(fmt->formatBytes(0), QStringLiteral("0 B"));
            QCOMPARE(fmt->formatBytes(2048), QStringLiteral("2 KB"));
            QVERIFY(fmt->formatBytes(5.0 * 1024.0 * 1024.0).contains(QStringLiteral("MB")));
            QCOMPARE(fmt->plural(1, QStringLiteral("1 item"), QStringLiteral("%1 items")), QStringLiteral("1 item"));
            QCOMPARE(fmt->plural(3, QStringLiteral("1 item"), QStringLiteral("%1 items")), QStringLiteral("3 items"));
            QCOMPARE(fmt->substitute(QStringLiteral("Hello %1 (%2)"), QVariantList{QStringLiteral("Loaf"), 42}), QStringLiteral("Hello Loaf (42)"));
            QCOMPARE(fmt->gameEmblemIcon(QStringLiteral("Stardew Valley")), QStringLiteral("plant"));
            QCOMPARE(fmt->gameEmblemIcon(QStringLiteral("Elden Ring")), QStringLiteral("sword"));
            QCOMPARE(fmt->gameEmblemIcon(QStringLiteral("Totally Unknown Title")), QString());
        }

        void loafFormatQuickLookHtml() {
            auto*             fmt = CLoafFormat::instance();
            const QVariantMap colors{
                {QStringLiteral("keyword"), QStringLiteral("#ff0000")}, {QStringLiteral("string"), QStringLiteral("#00ff00")},
                {QStringLiteral("number"), QStringLiteral("#0000ff")},  {QStringLiteral("comment"), QStringLiteral("#888888")},
                {QStringLiteral("muted"), QStringLiteral("#888888")},   {QStringLiteral("primary"), QStringLiteral("#aa00aa")},
            };
            const QString codeHtml = fmt->formatQuickLookHtml(QStringLiteral("int x = 42; // hi\n"), QStringLiteral("text"), QStringLiteral("cpp"), false, colors);
            QVERIFY(codeHtml.contains(QStringLiteral("42")));
            QVERIFY(codeHtml.contains(QStringLiteral("#ff0000")));

            const QString mdHtml =
                fmt->formatQuickLookHtml(QStringLiteral("# Heading\n\nSome **bold** and `code`."), QStringLiteral("text"), QStringLiteral("markdown"), false, colors);
            QVERIFY(mdHtml.contains(QStringLiteral("Heading")));
            QVERIFY(mdHtml.contains(QStringLiteral("<b>bold</b>")));
        }

        void themePaletteAllPresets() {
            auto* pal = CThemePalette::instance();
            for (const QString& name : {QStringLiteral("lavender"), QStringLiteral("amber"), QStringLiteral("catppuccin"), QStringLiteral("nord"), QStringLiteral("tokyonight"),
                                        QStringLiteral("gruvbox"), QStringLiteral("rosepine")}) {
                const QVariantMap p = pal->paletteFor(name, QStringLiteral("{}"));
                QVERIFY2(p.contains(QStringLiteral("darkBg")), qPrintable(name));
                QVERIFY2(p.contains(QStringLiteral("lightPrimary")), qPrintable(name));
            }
            const QVariantMap wp = pal->paletteFor(QStringLiteral("wallpaper"), QStringLiteral("{\"dark\":{\"primary\":\"#abcdef\"},\"light\":{\"primary\":\"#123456\"}}"));
            QCOMPARE(wp.value(QStringLiteral("darkPrimary")).toString(), QStringLiteral("#abcdef"));
            QCOMPARE(wp.value(QStringLiteral("lightPrimary")).toString(), QStringLiteral("#123456"));
            QCOMPARE(pal->onColor(QColor(QStringLiteral("#ffffff"))), QColor(QStringLiteral("#000000")));
            QCOMPARE(pal->onColor(QColor(QStringLiteral("#000000"))), QColor(QStringLiteral("#ffffff")));
            QCOMPARE(pal->systemIcon(QStringLiteral("phosphor"), QString(), QStringLiteral("folder")), QString());
        }

        void keymapRegistryRoundTrip() {
            auto* km = CKeymapRegistry::instance();
            km->resetAll();
            QCOMPARE(km->defaultShortcut(QStringLiteral("copy")), QStringLiteral("Ctrl+C"));
            QCOMPARE(km->shortcutFor(QStringLiteral("copy")), QStringLiteral("Ctrl+C"));
            km->setShortcut(QStringLiteral("copy"), QStringLiteral("Ctrl+Shift+C"));
            QCOMPARE(km->shortcutFor(QStringLiteral("copy")), QStringLiteral("Ctrl+Shift+C"));
            QCOMPARE(km->findConflict(QStringLiteral("paste"), QStringLiteral("Ctrl+Shift+C")), QStringLiteral("copy"));
            QCOMPARE(km->keyEventToSequence(Qt::Key_F2, Qt::NoModifier, QString()), QStringLiteral("F2"));
            QCOMPARE(km->keyEventToSequence(Qt::Key_C, Qt::ControlModifier, QStringLiteral("c")), QStringLiteral("Ctrl+C"));
            km->resetShortcut(QStringLiteral("copy"));
            QCOMPARE(km->shortcutFor(QStringLiteral("copy")), QStringLiteral("Ctrl+C"));
        }

        void batchRenameModelModesAndConflicts() {
            CBatchRenameModel  model;
            const QVariantList items{
                QVariantMap{
                    {QStringLiteral("path"), QStringLiteral("/tmp/photo_1.jpg")}, {QStringLiteral("name"), QStringLiteral("photo_1.jpg")}, {QStringLiteral("is_dir"), false}},
                QVariantMap{
                    {QStringLiteral("path"), QStringLiteral("/tmp/photo_2.jpg")}, {QStringLiteral("name"), QStringLiteral("photo_2.jpg")}, {QStringLiteral("is_dir"), false}},
            };
            model.setItems(items);
            QCOMPARE(model.rowCount(), 2);

            // Mode 0: Find & Replace preserving extension
            model.updatePreview(0, QStringLiteral("photo"), QStringLiteral("img"), false, false, QString(), 1, QStringLiteral("lower"));
            QVERIFY(model.valid());
            QCOMPARE(model.changedCount(), 2);
            QVERIFY(!model.hasConflict());
            QCOMPARE(model.data(model.index(0, 0), CBatchRenameModel::NewNameRole).toString(), QStringLiteral("img_1.jpg"));
            const auto doc = QJsonDocument::fromJson(model.pairsJson().toUtf8());
            QVERIFY(doc.isArray());
            QCOMPARE(doc.array().size(), 2);

            // Duplicate collision detection
            model.updatePreview(0, QStringLiteral("photo_\\d+"), QStringLiteral("same"), true, false, QString(), 1, QStringLiteral("lower"));
            QVERIFY(model.hasConflict());
            QVERIFY(!model.valid());

            // Mode 1: Pattern
            model.updatePreview(1, QString(), QString(), false, false, QStringLiteral("trip_###"), 10, QStringLiteral("lower"));
            QVERIFY(model.valid());
            QCOMPARE(model.data(model.index(0, 0), CBatchRenameModel::NewNameRole).toString(), QStringLiteral("trip_010.jpg"));
            QCOMPARE(model.data(model.index(1, 0), CBatchRenameModel::NewNameRole).toString(), QStringLiteral("trip_011.jpg"));

            // Mode 2: Case
            model.updatePreview(2, QString(), QString(), false, false, QString(), 1, QStringLiteral("upper"));
            QVERIFY(model.valid());
            QCOMPARE(model.data(model.index(0, 0), CBatchRenameModel::NewNameRole).toString(), QStringLiteral("PHOTO_1.jpg"));
        }

      private:
        QTemporaryDir mTempConfig;
    };

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CUiModelsTest)
#include "test_ui_models.moc"
