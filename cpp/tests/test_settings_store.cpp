#include "../src/core/settings_store.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qtemporarydir.h"
#include "qtest.h"

#include <cstdlib>
#include <filesystem>
#include <fstream>

namespace loaf {

    class CSettingsStoreTest : public QObject {
        Q_OBJECT

      private slots:
        void parseRejectsCorruptWrongVersionAndOversized();
        void parseFiltersDisallowedKeysAndRemotePlaces();
        void nonRootNeverExposesImportedSnapshot();
        void virtualPlacesSurviveWithoutRemoteOrExtraData();
        void importedFontFactorIsBounded();
        void customSidebarSnapshotExcludesRemoteAndUnknownData();
        void corruptConfigCreatesBackupFile();
    };

    void CSettingsStoreTest::parseRejectsCorruptWrongVersionAndOversized() {
        QVERIFY(!CSettingsStore::parseAdminSnapshot("").has_value());
        QVERIFY(!CSettingsStore::parseAdminSnapshot("{not json").has_value());
        QVERIFY(!CSettingsStore::parseAdminSnapshot(R"({"version":99,"settings":{}})").has_value());

        const std::string huge(kAdminSnapshotMaxBytes + 1, 'x');
        QVERIFY(!CSettingsStore::parseAdminSnapshot(huge).has_value());
    }

    void CSettingsStoreTest::parseFiltersDisallowedKeysAndRemotePlaces() {
        const char* raw = R"({
            "version": 1,
            "settings": {
                "fontChoice": "custom",
                "customFontFamily": "JetBrains Mono",
                "panelOpacity": "0.85",
                "sidebarCustomTabs": "[]",
                "sharePassword": "secret",
                "sgdbApiKey": "secret",
                "smbProfiles": "creds",
                "session": "tabs",
                "openWithCustomCommand": "rm -rf"
            },
            "wallpaper_colors_json": "{\"primary\":\"#123456\"}",
            "system_dark": true,
            "font_family": "Inter",
            "places_json": "[{\"name\":\"Home\",\"path\":\"/home/user\"},{\"name\":\"SMB\",\"path\":\"smb://user:pass@host/share\"}]"
        })";

        const auto  snap = CSettingsStore::parseAdminSnapshot(raw);
        QVERIFY(snap.has_value());
        QCOMPARE(snap->settings.at("fontChoice"), std::string("custom"));
        QCOMPARE(snap->settings.at("customFontFamily"), std::string("JetBrains Mono"));
        QCOMPARE(snap->settings.at("panelOpacity"), std::string("0.85"));
        QCOMPARE(snap->settings.at("sidebarCustomTabs"), std::string("[]"));
        QVERIFY(!snap->settings.contains("sharePassword"));
        QVERIFY(!snap->settings.contains("sgdbApiKey"));
        QVERIFY(!snap->settings.contains("smbProfiles"));
        QVERIFY(!snap->settings.contains("session"));
        QVERIFY(!snap->settings.contains("openWithCustomCommand"));
        QCOMPARE(snap->systemDark, std::optional<bool>(true));
        QCOMPARE(snap->fontFamily, std::optional<std::string>("Inter"));
        QVERIFY(snap->placesJson.has_value());
        QVERIFY(snap->placesJson->find("/home/user") != std::string::npos);
        QVERIFY(snap->placesJson->find("smb://") == std::string::npos);
    }

    void CSettingsStoreTest::nonRootNeverExposesImportedSnapshot() {
        if (!CSettingsStore::isEffectiveRoot())
            QVERIFY(!CSettingsStore::importedAdminSnapshot().has_value());
    }

    void CSettingsStoreTest::virtualPlacesSurviveWithoutRemoteOrExtraData() {
        const char* raw =
            R"([{"id":"pc","kind":"pc","path":""},{"id":"recent","kind":"recent","path":"recent:///"},{"id":"starred","kind":"starred","path":"starred:///"},{"id":"trash","kind":"trash","path":"trash:///"},{"id":"home","kind":"place","path":"/home/test","password":"secret"},{"id":"remote","path":"smb://user:secret@host/share"}])";
        const auto filtered = CSettingsStore::filterLocalPlacesJson(raw);
        QVERIFY(filtered.has_value());
        const QJsonArray arr = QJsonDocument::fromJson(QByteArray::fromStdString(*filtered)).array();
        QCOMPARE(arr.size(), 5);
        for (const char* id : {"pc", "recent", "starred", "trash", "home"}) {
            bool found = false;
            for (const QJsonValue& item : arr) {
                if (item.toObject().value(QStringLiteral("id")).toString() == QLatin1StringView(id))
                    found = true;
            }
            QVERIFY(found);
        }
        QVERIFY(filtered->find("secret") == std::string::npos);
        QVERIFY(filtered->find("password") == std::string::npos);
    }

    void CSettingsStoreTest::importedFontFactorIsBounded() {
        const auto valid = CSettingsStore::parseAdminSnapshot(R"({"version":1,"font_family":"Sans Serif","font_factor":1.25})");
        QVERIFY(valid.has_value());
        QCOMPARE(valid->fontFamily, std::optional<std::string>("Sans Serif"));
        QCOMPARE(valid->fontFactor, std::optional<double>(1.25));

        const auto invalid = CSettingsStore::parseAdminSnapshot(R"({"version":1,"font_factor":30})");
        QVERIFY(invalid.has_value());
        QVERIFY(!invalid->fontFactor.has_value());
    }

    void CSettingsStoreTest::customSidebarSnapshotExcludesRemoteAndUnknownData() {
        std::map<std::string, std::string> settings = {
            {"sidebarCustomTabs",
             R"([{"id":"work","name":"Work","password":"secret","items":[{"id":"local","name":"Local","path":"/home/test"},{"id":"remote","path":"smb://user:secret@host/share"}]}])"},
            {"placesConfig", "private override"},
        };
        CSettingsStore::filterAdminSettings(settings);
        QVERIFY(!settings.contains("placesConfig"));
        const auto& tabs = settings.at("sidebarCustomTabs");
        QVERIFY(tabs.find("/home/test") != std::string::npos);
        QVERIFY(tabs.find("Work") != std::string::npos);
        QVERIFY(tabs.find("secret") == std::string::npos);
        QVERIFY(tabs.find("remote") == std::string::npos);
        QVERIFY(tabs.find("password") == std::string::npos);
    }

    void CSettingsStoreTest::corruptConfigCreatesBackupFile() {
        QTemporaryDir tempDir;
        QVERIFY(tempDir.isValid());
        const QByteArray oldXdg = qgetenv("XDG_CONFIG_HOME");
        qputenv("XDG_CONFIG_HOME", tempDir.path().toUtf8());

        const std::filesystem::path loafDir = std::filesystem::path(tempDir.path().toStdString()) / "loaf";
        std::filesystem::create_directories(loafDir);
        const auto cfgPath = loafDir / "config.json";
        {
            std::ofstream out(cfgPath, std::ios::binary);
            out << "{corrupt json";
        }

        const auto val = CSettingsStore::get("anyKey");
        QVERIFY(!val.has_value());

        bool foundBackup = false;
        for (const auto& entry : std::filesystem::directory_iterator(loafDir)) {
            if (entry.path().filename().string().starts_with("config.json.corrupt."))
                foundBackup = true;
        }
        QVERIFY(foundBackup);

        if (oldXdg.isEmpty())
            qunsetenv("XDG_CONFIG_HOME");
        else
            qputenv("XDG_CONFIG_HOME", oldXdg);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CSettingsStoreTest)
#include "test_settings_store.moc"
