#include "../src/fs/search_service.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <algorithm>

namespace loaf {

    class CSearchServiceTest : public QObject {
        Q_OBJECT

      private slots:
        void findsNamesContentsAndRespectsHidden();
    };

    void CSearchServiceTest::findsNamesContentsAndRespectsHidden() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "a/b/c");
        std::filesystem::create_directories(d / ".secret");
        std::filesystem::create_directories(d / "node_modules/report");
        QVERIFY(writeAtomic(d / "a/b/c/Report-2024.pdf", std::string_view{"x"}).has_value());
        QVERIFY(writeAtomic(d / "a/notes.txt", std::string_view{"the quarterly REPORT is due"}).has_value());
        QVERIFY(writeAtomic(d / ".secret/report.md", std::string_view{"x"}).has_value());
        QVERIFY(writeAtomic(d / "node_modules/report/x", std::string_view{"x"}).has_value());

        std::vector<std::string> found;
        SSearchQuery             q{"report", d, false, false, 100};
        (void)CSearchService::run(
            q, []() { return false; },
            [&](std::vector<SFileEntry> batch) {
                for (auto& e : batch)
                    found.push_back(std::move(e.name));
            });
        std::ranges::sort(found);
        QCOMPARE(found, (std::vector<std::string>{"Report-2024.pdf"}));

        found.clear();
        q.contents   = true;
        q.showHidden = true;
        (void)CSearchService::run(
            q, []() { return false; },
            [&](std::vector<SFileEntry> batch) {
                for (auto& e : batch)
                    found.push_back(std::move(e.name));
            });
        QVERIFY(std::ranges::find(found, std::string_view("notes.txt")) != found.end());
        QVERIFY(std::ranges::find(found, std::string_view("report.md")) != found.end());

        std::size_t n = 0;
        q.maxResults  = 1;
        (void)CSearchService::run(q, []() { return false; }, [&](std::vector<SFileEntry> batch) { n += batch.size(); });
        QCOMPARE(n, 1U);

        n = 0;
        (void)CSearchService::run(q, []() { return true; }, [&](std::vector<SFileEntry> batch) { n += batch.size(); });
        QCOMPARE(n, 0U);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CSearchServiceTest)
#include "test_search_service.moc"
