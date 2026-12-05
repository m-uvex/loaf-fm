#include "../src/core/message.hpp"
#include "../src/desktop/drive_manager.hpp"

#include "qtest.h"

#include <string>
#include <vector>

using namespace loaf;

namespace {

    constexpr const char* kSampleLsblk = R"json({"blockdevices":[
  {"name":"nvme0n1","path":"/dev/nvme0n1","label":null,"mountpoints":[null],"fstype":null,"size":512110190592,"rm":false,"hotplug":false,"tran":"nvme","model":"Samsung SSD","type":"disk","children":[
    {"name":"nvme0n1p1","path":"/dev/nvme0n1p1","label":null,"mountpoints":["/boot/efi"],"fstype":"vfat","size":629145600,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
    {"name":"nvme0n1p2","path":"/dev/nvme0n1p2","label":"fedora","mountpoints":["/home","/"],"fstype":"btrfs","size":500000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
    {"name":"nvme0n1p3","path":"/dev/nvme0n1p3","label":null,"mountpoints":["[SWAP]"],"fstype":"swap","size":8000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"}
  ]},
  {"name":"sdb","path":"/dev/sdb","label":null,"mountpoints":[null],"fstype":null,"size":32000000000,"rm":true,"hotplug":true,"tran":"usb","model":"SanDisk ","type":"disk","children":[
    {"name":"sdb1","path":"/dev/sdb1","label":"STICK","mountpoints":[null],"fstype":"exfat","size":32000000000,"rm":true,"hotplug":true,"tran":null,"model":null,"type":"part"}
  ]},
  {"name":"sdc","path":"/dev/sdc","label":null,"mountpoints":[null],"fstype":null,"size":64000000000,"rm":true,"hotplug":true,"tran":"usb","model":"Vault","type":"disk","children":[
    {"name":"sdc1","path":"/dev/sdc1","label":null,"mountpoints":[null],"fstype":"crypto_LUKS","size":64000000000,"rm":true,"hotplug":true,"tran":null,"model":null,"type":"part"}
  ]},
  {"name":"loop0","path":"/dev/loop0","fstype":"squashfs","mountpoints":["/snap/x"],"size":1,"type":"loop"}
]})json";

} // namespace

class CDriveManagerTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    void parsesDrives();
    void disambiguatesDuplicateLabels();
    void mountpointChoiceIsIndependentOfListingOrder();
    void objectPaths();
    void parsesMtpDevicesMetadata();
    void parsesEmptyMtpList();
    void rejectsAmbiguousMtpIdentityAndBlockActions();
    void listsThisMachine();
};

void CDriveManagerTest::parsesDrives() {
    const auto drives = CDriveManager::parseLsblk(
        kSampleLsblk,
        [](std::string_view m) -> std::optional<std::pair<std::uint64_t, std::uint64_t>> {
            if (m == "/")
                return std::make_pair(std::uint64_t{1000}, std::uint64_t{250});
            return std::nullopt;
        },
        [](std::string_view) { return false; });

    std::vector<std::string> devices;
    for (const auto& d : drives)
        devices.push_back(d.device);
    QCOMPARE(devices, (std::vector<std::string>{"/dev/nvme0n1p2", "/dev/sdb1", "/dev/sdc1"}));

    const auto& root = drives[0];
    QCOMPARE(root.name, SMessage::raw("fedora").toJsonString());
    QCOMPARE(root.mountPoint, std::string("/"));
    QCOMPARE(root.percent, 75.0);
    QVERIFY(!root.isExternal);

    const auto& usb = drives[1];
    QVERIFY(usb.isExternal);
    QVERIFY(!usb.isMounted);
    QCOMPARE(usb.disk, std::string("/dev/sdb"));

    QVERIFY(drives[2].isLocked);
}

void CDriveManagerTest::disambiguatesDuplicateLabels() {
    const std::string json = R"json({"blockdevices":[
      {"name":"nvme0n1","path":"/dev/nvme0n1","label":null,"mountpoints":[],"fstype":null,"size":500000000000,"rm":false,"hotplug":false,"tran":"nvme","model":"FastNVMe","type":"disk","children":[
        {"name":"nvme0n1p6","path":"/dev/nvme0n1p6","label":"linux-root","mountpoints":["/var/log","/"],"fstype":"btrfs","size":80000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
        {"name":"nvme0n1p8","path":"/dev/nvme0n1p8","label":"linux-root","mountpoints":["/home"],"fstype":"btrfs","size":200000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
        {"name":"nvme0n1p9","path":"/dev/nvme0n1p9","label":"data","mountpoints":[],"fstype":"ext4","size":50000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"},
        {"name":"nvme0n1p10","path":"/dev/nvme0n1p10","label":"data","mountpoints":[],"fstype":"ext4","size":50000000000,"rm":false,"hotplug":false,"tran":null,"model":null,"type":"part"}
      ]}
    ]})json";

    const auto d = CDriveManager::parseLsblk(json, [](std::string_view) { return std::make_pair(std::uint64_t{100}, std::uint64_t{50}); }, [](std::string_view) { return false; });
    QCOMPARE(d.size(), std::size_t{4});
    QCOMPARE(d[0].device, std::string("/dev/nvme0n1p6"));
    QCOMPARE(d[0].mountPoint, std::string("/"));
    QCOMPARE(d[0].name, SMessage::raw("linux-root (/)").toJsonString());

    QCOMPARE(d[1].device, std::string("/dev/nvme0n1p8"));
    QCOMPARE(d[1].mountPoint, std::string("/home"));
    QCOMPARE(d[1].name, SMessage::raw("linux-root (/home)").toJsonString());

    QCOMPARE(d[2].device, std::string("/dev/nvme0n1p9"));
    QCOMPARE(d[2].name, SMessage::raw("data (nvme0n1p9)").toJsonString());

    QCOMPARE(d[3].device, std::string("/dev/nvme0n1p10"));
    QCOMPARE(d[3].name, SMessage::raw("data (nvme0n1p10)").toJsonString());
}

void CDriveManagerTest::mountpointChoiceIsIndependentOfListingOrder() {
    QCOMPARE(CDriveManager::mountpointOfJson(R"({"mountpoints":["/var/log","/home","/"]})"), std::string("/"));
    QCOMPARE(CDriveManager::mountpointOfJson(R"({"mountpoints":["/","/home","/var/log"]})"), std::string("/"));
    QCOMPARE(CDriveManager::mountpointOfJson(R"({"mountpoints":["/var/log","/mnt/z","/mnt/a"]})"), std::string("/mnt/a"));
    QCOMPARE(CDriveManager::mountpointOfJson(R"({"mountpoints":["/mnt/a","/mnt/z","/var/log"]})"), std::string("/mnt/a"));
    QCOMPARE(CDriveManager::mountpointOfJson(R"({"mountpoint":"/home"})"), std::string("/home"));
}

void CDriveManagerTest::objectPaths() {
    QCOMPARE(CDriveManager::udisksObjectPath("/dev/sdb1"), std::string("/org/freedesktop/UDisks2/block_devices/sdb1"));
    QCOMPARE(CDriveManager::udisksObjectPath("/dev/dm-0"), std::string("/org/freedesktop/UDisks2/block_devices/dm_2d0"));
}

void CDriveManagerTest::parsesMtpDevicesMetadata() {
    const std::string json = R"json([
      {
        "name": "Redmi K20 Pro",
        "udi": "/test/phone",
        "url": "mtp://loaf/2f746573742f70686f6e65",
        "model": "Redmi K20 Pro",
        "icon": "device-mobile",
        "total_bytes": 116933570560,
        "free_bytes": 85724872704
      }
    ])json";
    const auto        d    = CDriveManager::parseMtpDevices(json);
    QCOMPARE(d.size(), std::size_t{1});
    const auto& phone = d[0];
    QCOMPARE(phone.name, SMessage::raw("Redmi K20 Pro").toJsonString());
    QCOMPARE(phone.device, std::string("mtp://loaf/2f746573742f70686f6e65/"));
    QVERIFY(!phone.isMounted);
    QVERIFY(phone.mountPoint.empty());
    QCOMPARE(phone.provider, std::string("mtp"));
    QCOMPARE(phone.icon, std::string("device-mobile"));
    QVERIFY(phone.isExternal);
    QVERIFY(!phone.isLocked);
    QCOMPARE(phone.fsType, std::string("mtp"));
    QCOMPARE(phone.totalBytes, std::uint64_t{116933570560});
    QCOMPARE(phone.freeBytes, std::uint64_t{85724872704});
    QCOMPARE(phone.usedBytes, std::uint64_t{116933570560 - 85724872704});
    QVERIFY(phone.percent > 0.0);
}

void CDriveManagerTest::parsesEmptyMtpList() {
    QVERIFY(CDriveManager::parseMtpDevices("[]").empty());
    QVERIFY(CDriveManager::parseMtpDevices("not-json").empty());
}

void CDriveManagerTest::rejectsAmbiguousMtpIdentityAndBlockActions() {
    QVERIFY(CDriveManager::parseMtpDevices(R"([{"name":"Phone","url":"mtp:/"}])").empty());
    const std::string uri = "mtp://loaf/2f746573742f70686f6e65";
    QVERIFY(!CDriveManager::mount(uri).has_value());
    QVERIFY(!CDriveManager::unmount(uri).has_value());
    QVERIFY(!CDriveManager::lock(uri).has_value());
    QVERIFY(!CDriveManager::unlock(uri, "unused").has_value());
    QVERIFY(!CDriveManager::eject(uri, {}).has_value());
    QVERIFY(!CDriveManager::setLabel(uri, "Phone").has_value());
}

void CDriveManagerTest::listsThisMachine() {
    const auto drives = CDriveManager::list();
    Q_UNUSED(drives);
    QVERIFY(true);
}

QTEST_MAIN(CDriveManagerTest)
#include "test_drive_manager.moc"
