#include "../src/fs/directory_scanner.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <algorithm>
#include <array>
#include <limits>

namespace loaf {

    namespace {

        SFileEntry makeEntry(std::string_view name, bool isDir, std::uint64_t size, std::int64_t modified = 0) {
            const auto cls = CDirectoryScanner::classify(name, isDir);
            return SFileEntry{
                std::string(name),
                CDirectoryScanner::lowerFilter(name),
                std::string("/d/") + std::string(name),
                isDir,
                false,
                name.starts_with('.'),
                size,
                modified,
                cls.icon,
                cls.systemIcon,
                cls.category,
                cls.thumbable,
                {},
                std::string(name),
            };
        }

        void checkDiff(const std::vector<SFileEntry>& oldList, const std::vector<SFileEntry>& newList) {
            const auto changes = CDirectoryScanner::diff(oldList, newList);
            auto       cur     = oldList;
            CDirectoryScanner::apply(cur, changes);
            QCOMPARE(cur, newList);
        }

    } // namespace

    class CDirectoryScannerTest : public QObject {
        Q_OBJECT

      private slots:
        void naturalOrder();
        void foldersFirstAndSorting();
        void dateGroupBucketsDeterministic();
        void dateGroupUnknownLastInBothSortDirections();
        void dateGroupIntraBucketTimestampOrdering();
        void dateGroupFoldersPolicyWithinEachGroup();
        void nameGroupUnicodeAndDotsAndDigits();
        void sizeGroupBoundaries();
        void independentGroupingAndSortingMatrix();
        void hiddenFilterRules();
        void smartFilterGlobAndSize();
        void diffCases();
        void diffRandomPermutations();
        void diffSharedRowsMatchOwned();
        void disambiguateSharedStreams();
        void scansRealFolder();
    };

    void CDirectoryScannerTest::naturalOrder() {
        std::vector<std::string_view> v = {"file10", "File2", "file1", "a", "B", "file02b"};
        std::ranges::sort(v, [](std::string_view a, std::string_view b) { return CDirectoryScanner::naturalCmp(a, b) < 0; });
        const std::vector<std::string_view> expected = {"a", "B", "file1", "File2", "file02b", "file10"};
        QCOMPARE(v, expected);
    }

    void CDirectoryScannerTest::foldersFirstAndSorting() {
        std::vector<SFileEntry> v = {
            makeEntry("b.txt", false, 5),
            makeEntry("Zdir", true, 0),
            makeEntry("a.txt", false, 9),
            makeEntry("adir", true, 0),
        };
        CDirectoryScanner::sort(v, SSortSpec{});
        QCOMPARE(v[0].name, std::string("adir"));
        QCOMPARE(v[1].name, std::string("Zdir"));
        QCOMPARE(v[2].name, std::string("a.txt"));
        QCOMPARE(v[3].name, std::string("b.txt"));

        SSortSpec spec;
        spec.key       = "size";
        spec.ascending = false;
        spec.folders   = "last";
        CDirectoryScanner::sort(v, spec);
        QCOMPARE(v[0].name, std::string("a.txt"));
        QCOMPARE(v[1].name, std::string("b.txt"));
        QCOMPARE(v[2].name, std::string("Zdir"));
        QCOMPARE(v[3].name, std::string("adir"));
    }

    void CDirectoryScannerTest::dateGroupBucketsDeterministic() {
        constexpr std::int64_t kNowUtc = 1794484800LL;
        const auto             ctx     = SDateGroupContext::create(kNowUtc);

        QCOMPARE(CDirectoryScanner::dateBucketKey(kNowUtc, ctx).order, 0LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNowUtc, ctx), std::string("Today"));

        QCOMPARE(CDirectoryScanner::dateBucketKey(kNowUtc - 86400, ctx).order, 1LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNowUtc - 86400, ctx), std::string("Yesterday"));

        QCOMPARE(CDirectoryScanner::dateBucketKey(kNowUtc - 86400 * 2, ctx).order, 2LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNowUtc - 86400 * 2, ctx), std::string("Earlier this week"));

        QCOMPARE(CDirectoryScanner::dateBucketKey(kNowUtc - 86400 * 5, ctx).order, 3LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNowUtc - 86400 * 5, ctx), std::string("Last week"));

        QCOMPARE(CDirectoryScanner::dateBucketKey(kNowUtc + 86400 * 2, ctx).order, -1LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNowUtc + 86400 * 2, ctx), std::string("Future"));

        constexpr std::int64_t kHistTs = -315604800LL;
        const auto             histKey = CDirectoryScanner::dateBucketKey(kHistTs, ctx);
        QVERIFY(!histKey.isUnknown);
        QVERIFY(histKey.order >= 10);
        QVERIFY(CDirectoryScanner::dateGroupLabel(kHistTs, ctx).find("1960") != std::string::npos);

        QVERIFY(CDirectoryScanner::dateBucketKey(0, ctx).isUnknown);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(0, ctx), std::string("Unknown date"));

        QVERIFY(CDirectoryScanner::dateBucketKey(std::numeric_limits<std::int64_t>::max(), ctx).isUnknown);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(std::numeric_limits<std::int64_t>::max(), ctx), std::string("Unknown date"));

        QVERIFY(CDirectoryScanner::dateBucketKey(std::numeric_limits<std::int64_t>::min(), ctx).isUnknown);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(std::numeric_limits<std::int64_t>::min(), ctx), std::string("Unknown date"));

        constexpr std::int64_t kNov1   = 1793534400LL;
        const auto             nov1Ctx = SDateGroupContext::create(kNov1);
        QCOMPARE(CDirectoryScanner::dateBucketKey(kNov1 - 86400, nov1Ctx).order, 1LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kNov1 - 86400, nov1Ctx), std::string("Yesterday"));

        constexpr std::int64_t kMar1   = 1709294400LL;
        const auto             leapCtx = SDateGroupContext::create(kMar1);
        QCOMPARE(CDirectoryScanner::dateBucketKey(kMar1 - 86400, leapCtx).order, 1LL);
        QCOMPARE(CDirectoryScanner::dateGroupLabel(kMar1 - 86400, leapCtx), std::string("Yesterday"));
    }

    void CDirectoryScannerTest::dateGroupUnknownLastInBothSortDirections() {
        constexpr std::int64_t  kToday = 1794484800LL;
        const auto              ctx    = SDateGroupContext::create(kToday);
        std::vector<SFileEntry> items  = {
            makeEntry("unknown1.txt", false, 1, 0),
            makeEntry("yesterday.txt", false, 1, kToday - 86400),
            makeEntry("future.txt", false, 1, kToday + 86400),
            makeEntry("unknown2.txt", false, 1, std::numeric_limits<std::int64_t>::max()),
            makeEntry("today.txt", false, 1, kToday),
        };

        auto asc = items;
        CDirectoryScanner::sortWithCtx(asc, SSortSpec{"modified", true, "modified", true, "first"}, ctx);
        QCOMPARE(asc[0].name, std::string("future.txt"));
        QCOMPARE(asc[1].name, std::string("today.txt"));
        QCOMPARE(asc[2].name, std::string("yesterday.txt"));
        QCOMPARE(asc[3].name, std::string("unknown1.txt"));
        QCOMPARE(asc[4].name, std::string("unknown2.txt"));

        auto desc = items;
        CDirectoryScanner::sortWithCtx(desc, SSortSpec{"modified", false, "modified", false, "first"}, ctx);
        QCOMPARE(desc[0].name, std::string("yesterday.txt"));
        QCOMPARE(desc[1].name, std::string("today.txt"));
        QCOMPARE(desc[2].name, std::string("future.txt"));
        QCOMPARE(desc[3].name, std::string("unknown1.txt"));
        QCOMPARE(desc[4].name, std::string("unknown2.txt"));
    }

    void CDirectoryScannerTest::dateGroupIntraBucketTimestampOrdering() {
        constexpr std::int64_t  kToday = 1794484800LL;
        const auto              ctx    = SDateGroupContext::create(kToday);
        std::vector<SFileEntry> items  = {
            makeEntry("earlier.txt", false, 1, kToday - 3600),
            makeEntry("later.txt", false, 1, kToday - 60),
        };

        auto asc = items;
        CDirectoryScanner::sortWithCtx(asc, SSortSpec{"modified", true, "modified", true, "first"}, ctx);
        QCOMPARE(asc[0].name, std::string("later.txt"));
        QCOMPARE(asc[1].name, std::string("earlier.txt"));

        auto desc = items;
        CDirectoryScanner::sortWithCtx(desc, SSortSpec{"modified", true, "modified", false, "first"}, ctx);
        QCOMPARE(desc[0].name, std::string("earlier.txt"));
        QCOMPARE(desc[1].name, std::string("later.txt"));
    }

    void CDirectoryScannerTest::dateGroupFoldersPolicyWithinEachGroup() {
        constexpr std::int64_t  kToday = 1794484800LL;
        const auto              ctx    = SDateGroupContext::create(kToday);
        std::vector<SFileEntry> items  = {
            makeEntry("file_yest.txt", false, 1, kToday - 86400),
            makeEntry("dir_today", true, 0, kToday),
            makeEntry("file_today.txt", false, 1, kToday),
            makeEntry("dir_yest", true, 0, kToday - 86400),
        };

        auto first = items;
        CDirectoryScanner::sortWithCtx(first, SSortSpec{"modified", true, "modified", true, "first"}, ctx);
        QCOMPARE(first[0].name, std::string("dir_today"));
        QCOMPARE(first[1].name, std::string("file_today.txt"));
        QCOMPARE(first[2].name, std::string("dir_yest"));
        QCOMPARE(first[3].name, std::string("file_yest.txt"));

        auto last = items;
        CDirectoryScanner::sortWithCtx(last, SSortSpec{"modified", true, "modified", true, "last"}, ctx);
        QCOMPARE(last[0].name, std::string("file_today.txt"));
        QCOMPARE(last[1].name, std::string("dir_today"));
        QCOMPARE(last[2].name, std::string("file_yest.txt"));
        QCOMPARE(last[3].name, std::string("dir_yest"));
    }

    void CDirectoryScannerTest::nameGroupUnicodeAndDotsAndDigits() {
        QCOMPARE(CDirectoryScanner::nameGroupLabel("apple"), std::string("A"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel(".bashrc"), std::string("B"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel(".config"), std::string("C"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel("..hidden"), std::string("H"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel("."), std::string("Other"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel(".."), std::string("Other"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel("123"),
                 std::string("0\xE2\x80\x93"
                             "9"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel("#tag"), std::string("Other"));
        QCOMPARE(CDirectoryScanner::nameGroupLabel("Zebra"), std::string("Z"));
    }

    void CDirectoryScannerTest::sizeGroupBoundaries() {
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("mydir", true, 0)), std::string("Folders"));
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("zero.txt", false, 0)), std::string("Empty (0 B)"));
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("small.txt", false, 512)), std::string("Small (< 1 MiB)"));
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("med.bin", false, 10ULL * 1024 * 1024)), std::string("Medium (1 MiB \xE2\x80\x93 <100 MiB)"));
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("big.iso", false, 500ULL * 1024 * 1024)), std::string("Large (100 MiB \xE2\x80\x93 <1 GiB)"));
        QCOMPARE(CDirectoryScanner::sizeGroupLabel(makeEntry("huge.tar", false, 2ULL * 1024 * 1024 * 1024)), std::string("Huge (\xE2\x89\xA5 1 GiB)"));
    }

    void CDirectoryScannerTest::independentGroupingAndSortingMatrix() {
        const auto              ctx       = SDateGroupContext::create(1794484800LL);
        std::vector<SFileEntry> baseItems = {
            makeEntry("folder_a", true, 4096, 1794484800LL),   makeEntry("alpha.txt", false, 500, 1794484800LL - 86400),
            makeEntry("bravo.txt", false, 2000, 1794484800LL), makeEntry("charlie.png", false, 100, 1794484800LL),
            makeEntry("delta.unknown", false, 5000000, 0),
        };
        baseItems[1].category = "document";
        baseItems[2].category = "document";
        baseItems[4].category = "other";

        for (const char* groupBy : {"none", "name", "modified", "size", "type"}) {
            for (const char* sortBy : {"name", "modified", "size", "type"}) {
                for (const bool groupAsc : {true, false}) {
                    for (const bool sortAsc : {true, false}) {
                        for (const char* folders : {"first", "last", "mixed"}) {
                            const SSortSpec spec{groupBy, groupAsc, sortBy, sortAsc, folders};
                            auto            items = baseItems;
                            CDirectoryScanner::sortWithCtx(items, spec, ctx);
                            QCOMPARE(items.size(), baseItems.size());

                            for (std::size_t i = 0; i < items.size(); ++i) {
                                for (std::size_t j = i + 1; j < items.size(); ++j)
                                    QVERIFY(CDirectoryScanner::compareWithCtx(items[i], items[j], spec, ctx) <= 0);
                            }

                            if (std::string_view(groupBy) != "none") {
                                std::vector<std::string> seenLabels;
                                std::string              currentLabel;
                                for (const auto& item : items) {
                                    const std::string lbl = CDirectoryScanner::groupLabel(item, groupBy, ctx);
                                    if (lbl != currentLabel) {
                                        QVERIFY(std::ranges::find(seenLabels, lbl) == seenLabels.end());
                                        seenLabels.push_back(lbl);
                                        currentLabel = lbl;
                                    }
                                }
                            }

                            if (std::string_view(groupBy) == "modified")
                                QCOMPARE(CDirectoryScanner::groupLabel(items.back(), "modified", ctx), std::string("Unknown date"));
                        }
                    }
                }
            }
        }
    }

    void CDirectoryScannerTest::hiddenFilterRules() {
        const auto dot = makeEntry(".bashrc", false, 1);
        QVERIFY(!CDirectoryScanner::visible(dot, false, ""));
        QVERIFY(CDirectoryScanner::visible(dot, false, ".bash"));
        QVERIFY(!CDirectoryScanner::visible(dot, false, "bash"));
        QVERIFY(CDirectoryScanner::visible(dot, true, "bash"));
    }

    void CDirectoryScannerTest::smartFilterGlobAndSize() {
        const auto rs  = makeEntry("main.rs", false, 2048);
        const auto big = makeEntry("video.mp4", false, 20ULL * 1024 * 1024);
        const auto dir = makeEntry("src", true, 1);

        QVERIFY(CDirectoryScanner::visible(rs, false, "*.rs"));
        QVERIFY(CDirectoryScanner::visible(rs, false, "m?in.rs"));
        QVERIFY(!CDirectoryScanner::visible(big, false, "*.rs"));
        QVERIFY(CDirectoryScanner::visible(big, false, ">10mb"));
        QVERIFY(!CDirectoryScanner::visible(rs, false, ">10mb"));
        QVERIFY(CDirectoryScanner::visible(rs, false, "<=2kb"));
        QVERIFY(!CDirectoryScanner::visible(dir, false, ">0"));
    }

    void CDirectoryScannerTest::diffCases() {
        const auto a = makeEntry("a", false, 1);
        const auto b = makeEntry("b", false, 1);
        const auto c = makeEntry("c", false, 1);
        const auto d = makeEntry("d", false, 1);
        checkDiff({a, b, c}, {a, c});
        checkDiff({a, c}, {a, b, c, d});
        checkDiff({}, {a, b});
        checkDiff({a, b}, {});
        auto b2 = b;
        b2.size = 99;
        checkDiff({a, b, c}, {a, b2, c});
        checkDiff({a, b, c, d}, {b, c, a, d});
        checkDiff({a, b, c, d}, {d, a, b, c});
        checkDiff({a, b, c, d}, {d, c, b, a});

        const std::vector<SFileEntry> oldThree = {a, b, c};
        const std::vector<SFileEntry> newOne   = {d};
        const auto                    changes  = CDirectoryScanner::diff(oldThree, newOne);
        QVERIFY(changes.size() <= 2);
    }

    void CDirectoryScannerTest::diffRandomPermutations() {
        std::uint64_t seed = 12345ULL;
        auto          rnd  = [&]() -> std::uint64_t {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            return seed;
        };

        std::vector<SFileEntry> pool;
        for (std::uint64_t i = 0; i < 12; ++i)
            pool.push_back(makeEntry("f" + std::to_string(i), false, i));

        auto pick = [&]() -> std::vector<SFileEntry> {
            std::vector<SFileEntry> v;
            for (const auto& item : pool) {
                if ((rnd() & 1ULL) == 0)
                    v.push_back(item);
            }
            for (auto& x : v) {
                if ((rnd() & 3ULL) == 0)
                    x.size += 100;
            }
            for (std::size_t i = v.size(); i > 1; --i) {
                const std::size_t j = static_cast<std::size_t>(rnd() % i);
                std::swap(v[i - 1], v[j]);
            }
            return v;
        };

        for (int trial = 0; trial < 500; ++trial) {
            const auto oldList = pick();
            const auto newList = pick();
            checkDiff(oldList, newList);
        }
    }

    void CDirectoryScannerTest::diffSharedRowsMatchOwned() {
        const std::vector<SFileEntry> oldOwned = {makeEntry("a", false, 1), makeEntry("b", false, 2), makeEntry("c", false, 3)};
        const std::vector<SFileEntry> newOwned = {makeEntry("a", false, 1), makeEntry("b", false, 9), makeEntry("d", false, 4), makeEntry("c", false, 3)};

        auto                          toShared = [](const std::vector<SFileEntry>& src) {
            std::vector<EntryPtr> out;
            for (const auto& e : src)
                out.push_back(std::make_shared<const SFileEntry>(e));
            return out;
        };

        const auto oldShared  = toShared(oldOwned);
        const auto newShared  = toShared(newOwned);
        const auto ownedDiff  = CDirectoryScanner::diff(oldOwned, newOwned);
        const auto sharedDiff = CDirectoryScanner::diffShared(oldShared, newShared);
        QCOMPARE(sharedDiff.size(), ownedDiff.size());

        auto cur = oldShared;
        CDirectoryScanner::applyShared(cur, sharedDiff);
        std::vector<SFileEntry> plain;
        for (const auto& p : cur)
            plain.push_back(*p);
        QCOMPARE(plain, newOwned);
    }

    void CDirectoryScannerTest::disambiguateSharedStreams() {
        auto a = makeEntry("report", false, 1);
        a.path = "/home/x/report";
        auto b = makeEntry("notes", false, 2);
        b.path = "/home/y/notes";

        std::vector<EntryPtr> all = {
            std::make_shared<const SFileEntry>(a),
            std::make_shared<const SFileEntry>(b),
        };
        CDirectoryScanner::disambiguateShared(all);
        QCOMPARE(all[0]->displayName, std::string("report"));
        QCOMPARE(all[1]->displayName, std::string("notes"));

        auto c = makeEntry("report", false, 3);
        c.path = "/home/z/report";
        all.push_back(std::make_shared<const SFileEntry>(c));
        CDirectoryScanner::disambiguateShared(all);
        QCOMPARE(all[0]->displayName, std::string("x/report"));
        QCOMPARE(all[2]->displayName, std::string("z/report"));
        QCOMPARE(all[0]->nameLower, std::string("report"));
        QCOMPARE(all[1]->displayName, std::string("notes"));
    }

    void CDirectoryScannerTest::scansRealFolder() {
        QTemporaryDir tmpDir;
        QVERIFY(tmpDir.isValid());
        const std::filesystem::path d(tmpDir.path().toStdString());
        std::filesystem::create_directories(d / "sub");
        QVERIFY(writeAtomic(d / "x.png", std::string_view{""}).has_value());
        QVERIFY(writeAtomic(d / "secret", std::string_view{""}).has_value());
        QVERIFY(writeAtomic(d / ".hidden", std::string_view{"secret\n"}).has_value());
        std::filesystem::create_symlink(d / "sub", d / "link");

        const auto res = CDirectoryScanner::scan(d, []() { return false; });
        QVERIFY(res.has_value());
        auto findByName = [&](std::string_view n) -> const SFileEntry* {
            for (const auto& e : *res) {
                if (e.name == n)
                    return &e;
            }
            return nullptr;
        };

        const auto* link = findByName("link");
        QVERIFY(link != nullptr);
        QVERIFY(link->isDir && link->isSymlink);

        const auto* secret = findByName("secret");
        QVERIFY(secret != nullptr);
        QVERIFY(secret->isHidden);

        const auto* png = findByName("x.png");
        QVERIFY(png != nullptr);
        QVERIFY(png->thumbable);
    }

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CDirectoryScannerTest)
#include "test_directory_scanner.moc"
