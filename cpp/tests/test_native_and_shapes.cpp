#include "../m3shapes/morph.h"
#include "../m3shapes/shapes.h"
#include "../src/desktop/mime_matcher.hpp"
#include "../src/desktop/native_bridge.hpp"

#include "qfont.h"
#include "qfontdatabase.h"
#include "qguiapplication.h"
#include "qtest.h"

namespace loaf {

    class CNativeAndShapesTest : public QObject {
        Q_OBJECT

      private slots:
        void mimeMatcherDistinguishesCompoundExtensions();
        void mimeMatcherUsesMimeInheritance();
        void mimeMatcherHandlesExtensionlessNames();
        void mimeMatcherRejectsUnknownFilterTypes();
        void m3shapesCatalogAndMorphAreValid();
        void nativeBridgeDecodesFileUrisAndPreservesFontSizeAndFifoOpens();
    };

    void CNativeAndShapesTest::mimeMatcherDistinguishesCompoundExtensions() {
        const CMimeFilterMatcher matcher({QStringLiteral("application/x-compressed-tar")});
        QVERIFY(matcher.matches(QStringLiteral("a.tar.gz")));
        QVERIFY(!matcher.matches(QStringLiteral("b.gz")));
    }

    void CNativeAndShapesTest::mimeMatcherUsesMimeInheritance() {
        const CMimeFilterMatcher matcher({QStringLiteral("text/plain")});
        QVERIFY(matcher.matches(QStringLiteral("notes.md")));
    }

    void CNativeAndShapesTest::mimeMatcherHandlesExtensionlessNames() {
        const CMimeFilterMatcher matcher({QStringLiteral("text/x-makefile")});
        QVERIFY(matcher.matches(QStringLiteral("Makefile")));
    }

    void CNativeAndShapesTest::mimeMatcherRejectsUnknownFilterTypes() {
        const CMimeFilterMatcher matcher({QStringLiteral("application/x-definitely-unknown-loaf-mime")});
        QVERIFY(!matcher.matches(QStringLiteral("photo.png")));
    }

    void CNativeAndShapesTest::m3shapesCatalogAndMorphAreValid() {
        for (int i = 0; i < static_cast<int>(m3shapes::ShapeType::Heart) + 1; ++i) {
            const auto shape = m3shapes::MaterialShapes::get(static_cast<m3shapes::ShapeType>(i));
            QVERIFY(!shape.cubics().empty());
        }
        const auto            circle = m3shapes::MaterialShapes::get(m3shapes::ShapeType::Circle);
        const auto            heart  = m3shapes::MaterialShapes::get(m3shapes::ShapeType::Heart);
        const m3shapes::Morph morph(circle, heart);
        QVERIFY(!morph.asCubics(0.5F).empty());
    }

    void CNativeAndShapesTest::nativeBridgeDecodesFileUrisAndPreservesFontSizeAndFifoOpens() {
        const QStringList decoded = CNativeBridge::decodeOpenPaths({
            QStringLiteral("file:///tmp/My%20Folder/doc.txt"),
            QStringLiteral("file:///tmp/bad%00path"),
            QStringLiteral("file://evil.example/etc/passwd"),
            QStringLiteral("mtp://2f74657374/Internal"),
            QStringLiteral("/tmp/plain"),
        });
        QCOMPARE(decoded, (QStringList{QStringLiteral("/tmp/My Folder/doc.txt"), QStringLiteral("mtp://2f74657374/Internal"), QStringLiteral("/tmp/plain")}));

        // setApplicationFont takes CSS weight (400), NOT scale factor (regression check for F-BLK-07 1.6x blowup).
        const QFont baseFont = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
        CNativeBridge::instance()->setApplicationFont(baseFont.family(), 400);
        const QFont afterFont = QGuiApplication::font();
        QCOMPARE(afterFont.pointSizeF(), baseFont.pointSizeF());
        QCOMPARE(afterFont.weight(), QFont::Normal);

        // configureStartup + queueOpen preserve FIFO order and return QStringList from takePendingOpen().
        CNativeBridge::instance()->configureStartup({QStringLiteral("/tmp/a")}, QStringLiteral("mini"), true, false, nullptr);
        QCOMPARE(CNativeBridge::instance()->startupMode(), QStringLiteral("mini"));
        CNativeBridge::instance()->queueOpen({QStringLiteral("file:///tmp/b%20c")}, QStringLiteral("tab"));
        const QStringList pending = CNativeBridge::instance()->takePendingOpen();
        QCOMPARE(pending, (QStringList{QStringLiteral("/tmp/a"), QStringLiteral("/tmp/b c")}));
        QVERIFY(CNativeBridge::instance()->takePendingOpen().isEmpty());
    }

} // namespace loaf

QTEST_MAIN(loaf::CNativeAndShapesTest)
#include "test_native_and_shapes.moc"
