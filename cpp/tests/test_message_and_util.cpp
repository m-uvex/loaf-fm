#include "../src/core/message.hpp"
#include "../src/core/util.hpp"

#include "qfile.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <filesystem>
#include <fstream>
#include <set>
#include <sys/stat.h>

namespace loaf {

    class CMessageAndUtilTest : public QObject {
        Q_OBJECT

      private slots:
        void atomicWriteRoundtrip();
        void isExecutableChecksMode();
        void findsSh();
        void sizes();
        void atomicWriteOverwrite();
        void messagesParseAsSingleJsonObject_data();
        void messagesParseAsSingleJsonObject();
        void rawTextRoundTripsLiterally();
        void messageListNestsMessagesAndPlainText();
        void goldenMessageSerialization();
        void cppMessageKeysMatchQmlMessages();
    };

    void CMessageAndUtilTest::atomicWriteRoundtrip() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path target = std::filesystem::path(tmpDir.path().toStdString()) / "test.txt";
        const auto                  res    = writeAtomic(target, std::string_view{"content"});
        QVERIFY(res.has_value());

        std::ifstream in(target, std::ios::binary);
        std::string   content((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        QCOMPARE(content, std::string("content"));

        struct stat st{};
        QCOMPARE(::stat(target.c_str(), &st), 0);
        QCOMPARE(st.st_mode & 0777, mode_t{0600});
    }

    void CMessageAndUtilTest::isExecutableChecksMode() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path dir(tmpDir.path().toStdString());
        const std::filesystem::path exe = dir / "prog";
        QVERIFY(writeAtomic(exe, std::string_view{"#!/bin/sh\n"}).has_value());
        QCOMPARE(::chmod(exe.c_str(), 0755), 0);
        QVERIFY(isExecutable(exe));

        const std::filesystem::path link = dir / "link-to-prog";
        std::filesystem::create_symlink(exe, link);
        QVERIFY(isExecutable(link));

        QCOMPARE(::chmod(exe.c_str(), 0644), 0);
        QVERIFY(!isExecutable(exe));
        QVERIFY(!isExecutable(dir));
    }

    void CMessageAndUtilTest::findsSh() {
        QVERIFY(which("sh").has_value());
        QVERIFY(!which("definitely-not-a-real-binary-xyz").has_value());
    }

    void CMessageAndUtilTest::sizes() {
        QCOMPARE(formatSize(0), std::string("0 B"));
        QCOMPARE(formatSize(1536), std::string("1.5 KB"));
        QCOMPARE(formatSize(5ULL * 1024ULL * 1024ULL * 1024ULL), std::string("5.0 GB"));
    }

    void CMessageAndUtilTest::atomicWriteOverwrite() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path target = std::filesystem::path(tmpDir.path().toStdString()) / "overwrite.txt";
        QVERIFY(writeAtomic(target, std::string_view{"one"}).has_value());
        QVERIFY(writeAtomic(target, std::string_view{"two"}).has_value());

        std::ifstream in(target, std::ios::binary);
        std::string   content((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        QCOMPARE(content, std::string("two"));
    }

    void CMessageAndUtilTest::messagesParseAsSingleJsonObject_data() {
        QTest::addColumn<QString>("json");
        QTest::addColumn<QString>("expectedKey");

        QTest::newRow("simple") << SMessage::key(EMessageKey::InfoNoPreview).toQString() << QStringLiteral("info.no-preview");
        QTest::newRow("with_args") << SMessage::key(EMessageKey::InfoNoPreview).text("one").text("two").toQString() << QStringLiteral("info.no-preview");
        std::vector<SMessage> listItems;
        listItems.push_back(SMessage::key(EMessageKey::InfoNoPreview));
        QTest::newRow("list") << SMessage::list(std::move(listItems)).toQString() << QStringLiteral("list.join");
    }

    void CMessageAndUtilTest::messagesParseAsSingleJsonObject() {
        QFETCH(QString, json);
        QFETCH(QString, expectedKey);

        const QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
        QVERIFY(doc.isObject());
        const QJsonObject obj = doc.object();
        QCOMPARE(obj.value(QStringLiteral("key")).toString(), expectedKey);
        QCOMPARE(obj.value(QStringLiteral("v")).toInt(), 1);
    }

    void CMessageAndUtilTest::rawTextRoundTripsLiterally() {
        const std::string   json = SMessage::raw(R"({"key":"notify.cancelled"})").toJsonString();
        const QJsonDocument doc  = QJsonDocument::fromJson(QByteArray::fromStdString(json));
        QVERIFY(doc.isObject());
        QCOMPARE(doc.object().value(QStringLiteral("v")).toInt(), 1);
        QCOMPARE(doc.object().value(QStringLiteral("raw")).toString(), QStringLiteral(R"({"key":"notify.cancelled"})"));
    }

    void CMessageAndUtilTest::messageListNestsMessagesAndPlainText() {
        std::vector<SMessage> items;
        items.push_back(SMessage::key(EMessageKey::PlaceHome));
        items.push_back(SMessage::raw("plain text"));
        items.push_back(SMessage::key(EMessageKey::NotifyBookmarkAdded).text("arg"));
        const std::string   json = SMessage::list(std::move(items)).toJsonString();
        const QJsonDocument doc  = QJsonDocument::fromJson(QByteArray::fromStdString(json));
        QVERIFY(doc.isObject());
        const QJsonObject obj = doc.object();
        QCOMPARE(obj.value(QStringLiteral("key")).toString(), QStringLiteral("list.join"));
        const QJsonArray args = obj.value(QStringLiteral("args")).toArray();
        QCOMPARE(args.at(0).toObject().value(QStringLiteral("key")).toString(), QStringLiteral("place.home"));
        QCOMPARE(args.at(1).toObject().value(QStringLiteral("raw")).toString(), QStringLiteral("plain text"));
        QCOMPARE(args.at(2).toObject().value(QStringLiteral("key")).toString(), QStringLiteral("notify.bookmark-added"));

        const std::string nestedJson = SMessage::key(EMessageKey::OutcomeRestoreItemFailed).text("100%2.txt").nested(SMessage::key(EMessageKey::InfoMissing)).toJsonString();
        const QJsonObject outer      = QJsonDocument::fromJson(QByteArray::fromStdString(nestedJson)).object();
        QCOMPARE(outer.value(QStringLiteral("args")).toArray().at(0).toString(), QStringLiteral("100%2.txt"));
        QCOMPARE(outer.value(QStringLiteral("args")).toArray().at(1).toObject().value(QStringLiteral("key")).toString(), QStringLiteral("info.missing"));
    }

    void CMessageAndUtilTest::goldenMessageSerialization() {
        QCOMPARE(SMessage::key(EMessageKey::InfoNoPreview).toJsonString(), std::string(R"({"key":"info.no-preview","v":1})"));
        QCOMPARE(SMessage::raw(R"({"key":"notify.cancelled"})").toJsonString(), std::string(R"({"raw":"{\"key\":\"notify.cancelled\"}","v":1})"));
        QCOMPARE(SMessage::raw("{filename}.txt").toJsonString(), std::string(R"({"raw":"{filename}.txt","v":1})"));
        QCOMPARE(SMessage::key(EMessageKey::NotifyBookmarkAdded).text("100%2.txt").toJsonString(), std::string(R"({"args":["100%2.txt"],"key":"notify.bookmark-added","v":1})"));
        QCOMPARE(SMessage::key(EMessageKey::OutcomeRestoreItemFailed).text("arg%1").nested(SMessage::key(EMessageKey::InfoMissing)).toJsonString(),
                 std::string(R"({"args":["arg%1",{"key":"info.missing","v":1}],"key":"outcome.restore-item-failed","v":1})"));
        QCOMPARE(SMessage::list({
                                    SMessage::key(EMessageKey::PlaceHome),
                                    SMessage::raw("plain text"),
                                    SMessage::key(EMessageKey::NotifyBookmarkAdded).text("arg"),
                                })
                     .toJsonString(),
                 std::string(R"({"args":[{"key":"place.home","v":1},{"raw":"plain text","v":1},{"args":["arg"],"key":"notify.bookmark-added","v":1}],"key":"list.join","v":1})"));
    }

    void CMessageAndUtilTest::cppMessageKeysMatchQmlMessages() {
        const auto            allCpp = allMessageKeyStrings();
        std::set<std::string> cppKeys(allCpp.begin(), allCpp.end());

        QFile                 qmlFile(QStringLiteral(LOAF_SOURCE_DIR "/qml/theme/Messages.qml"));
        QVERIFY2(qmlFile.open(QIODevice::ReadOnly | QIODevice::Text), "Could not open qml/theme/Messages.qml");
        std::set<std::string> qmlKeys;
        while (!qmlFile.atEnd()) {
            const QString line = QString::fromUtf8(qmlFile.readLine()).trimmed();
            if (line.startsWith(QLatin1StringView("case \""))) {
                const qsizetype endQuote = line.indexOf(QLatin1Char('"'), 6);
                if (endQuote > 6)
                    qmlKeys.insert(line.mid(6, endQuote - 6).toStdString());
            }
        }

        std::string onlyCpp;
        for (const auto& k : cppKeys) {
            if (!qmlKeys.contains(k))
                onlyCpp += k + " ";
        }
        std::string onlyQml;
        for (const auto& k : qmlKeys) {
            if (!cppKeys.contains(k))
                onlyQml += k + " ";
        }

        QVERIFY2(onlyCpp.empty() && onlyQml.empty(),
                 qPrintable(QStringLiteral("Key mismatch! C++-only: [%1] QML-only: [%2]").arg(QString::fromStdString(onlyCpp), QString::fromStdString(onlyQml))));
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CMessageAndUtilTest)
#include "test_message_and_util.moc"
