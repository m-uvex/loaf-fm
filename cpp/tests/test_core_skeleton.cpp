#include "../src/core/error.hpp"
#include "../src/core/loaf_core.hpp"
#include "../src/core/reflection_util.hpp"

#include "qtest.h"

namespace loaf {

    class CCoreSkeletonTest : public QObject {
        Q_OBJECT

      private slots:
        void coreMetadataNonEmpty() {
            CLoafCore core;
            QVERIFY(!core.version().isEmpty());
            QVERIFY(!core.channel().isEmpty());
            QVERIFY(!core.buildCommit().isEmpty());
        }

        void reflectionEnumRoundTrip_data() {
            QTest::addColumn<int>("codeInt");
            QTest::addColumn<QString>("expectedName");

            QTest::newRow("invalid_arg") << static_cast<int>(EErrorCode::InvalidArgument) << QStringLiteral("InvalidArgument");
            QTest::newRow("not_found") << static_cast<int>(EErrorCode::NotFound) << QStringLiteral("NotFound");
            QTest::newRow("cancelled") << static_cast<int>(EErrorCode::Cancelled) << QStringLiteral("Cancelled");
            QTest::newRow("dbus") << static_cast<int>(EErrorCode::DBusError) << QStringLiteral("DBusError");
        }

        void reflectionEnumRoundTrip() {
            QFETCH(int, codeInt);
            QFETCH(QString, expectedName);

            const auto code = static_cast<EErrorCode>(codeInt);
            const auto name = enumToString(code);
            QCOMPARE(QString::fromUtf8(name), expectedName);

            const auto parsed = enumFromString<EErrorCode>(name);
            QVERIFY(parsed.has_value());
            QCOMPARE(parsed.value(), code);
        }
    };

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CCoreSkeletonTest)
#include "test_core_skeleton.moc"
