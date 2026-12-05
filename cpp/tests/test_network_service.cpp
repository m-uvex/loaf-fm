#include "../src/core/util.hpp"
#include "../src/network/network_service.hpp"
#include "../src/network/share_service.hpp"

#include "qelapsedtimer.h"
#include "qhostaddress.h"
#include "qtcpsocket.h"
#include "qtemporarydir.h"
#include "qtest.h"
#include "qurl.h"

#include <map>
#include <string>
#include <vector>

using namespace loaf;

namespace {

    SNetworkProfile sampleSmbProfile() {
        return SNetworkProfile{
            .id       = "one",
            .protocol = ENetworkProtocol::Smb,
            .name     = "Media",
            .server   = "nas.local",
            .share    = "media/movies",
            .username = "alice",
            .domain   = "WORKGROUP",
            .port     = std::nullopt,
            .ssl      = false,
            .remember = false,
        };
    }

} // namespace

class CNetworkServiceTest : public QObject {
    Q_OBJECT
  private Q_SLOTS:
    // smb.rs (13 tests)
    void buildsUris();
    void buildsKeyringAttributes();
    void readsMountEntries();
    void splitsServerPorts();
    void labelsFallBackToServerAndShare();
    void readsAvahiRecords();
    void readsNmblookupHostsAndMergesByAddress();
    void mergesMdnsNamesWithNetbiosAddresses();
    void readsGioNetworkServers();
    void readsSmbclientShareList();
    void readsWsDiscoveryResponses();
    void extractsHostsFromUrls();
    void ignoresUnrelatedTagsWithSamePrefix();

    // network.rs (8 tests)
    void remotePathUsesMostSpecificMount();
    void remotePathUnescapesMountPoint();
    void smbSpaceMetricsReportUsedAndAvailableBytes();
    void smbUriBuilding();
    void webdavUriBuilding();
    void parseMountEntries();
    void parsesKernelCifsMountsAndUsage();
    void friendlyGvfsMountNameExtractsShareOrServer();

    // rclone.rs (2 tests)
    void parsesRcloneMountAndCmdline();
    void buildsRemotePath();

    // WP-02 security tests
    void buildUriBracketsIpv6AndSanitizesHost();
    void shareServiceAuthSanitizationStreamingAndRateLimit();
};

void CNetworkServiceTest::buildsUris() {
    const auto p = sampleSmbProfile();
    QCOMPARE(CNetworkService::buildUri(p), std::string("smb://WORKGROUP;alice@nas.local/media/movies"));

    auto guest = p;
    guest.username.clear();
    guest.domain.clear();
    guest.share.clear();
    QCOMPARE(CNetworkService::buildUri(guest), std::string("smb://nas.local/"));

    auto plain = p;
    plain.domain.clear();
    QCOMPARE(CNetworkService::buildUri(plain), std::string("smb://alice@nas.local/media/movies"));

    auto spaced  = p;
    spaced.share = "my media";
    QCOMPARE(CNetworkService::buildUri(spaced), std::string("smb://WORKGROUP;alice@nas.local/my%20media"));
}

void CNetworkServiceTest::buildsKeyringAttributes() {
    const std::vector<std::string> expected{
        "xdg:schema", std::string(CNetworkService::kGvfsSchema), "server", "nas.local", "protocol", "smb", "user", "alice", "domain", "WORKGROUP",
    };
    QCOMPARE(CNetworkService::keyringAttributes(sampleSmbProfile()), expected);
}

void CNetworkServiceTest::readsMountEntries() {
    const auto entry = CNetworkService::parseSmbMountEntry("smb-share:server=nas.local,share=media,user=alice");
    QVERIFY(entry.has_value());
    QCOMPARE(entry->server, std::string("nas.local"));
    QCOMPARE(entry->share, std::string("media"));
    QCOMPARE(entry->user, std::string("alice"));
    QCOMPARE(entry->domain, std::string());
    QVERIFY(!entry->port.has_value());
    QVERIFY(!CNetworkService::parseSmbMountEntry("smb-share:share=media").has_value());

    const auto withPort = CNetworkService::parseSmbMountEntry("smb-share:domain=WORKGROUP,port=4455,server=127.0.0.1,share=media,user=archy");
    QVERIFY(withPort.has_value());
    QCOMPARE(withPort->port, std::optional<std::uint16_t>(4455));
}

void CNetworkServiceTest::splitsServerPorts() {
    QCOMPARE(CNetworkService::splitServer("nas.local"), (std::pair<std::string_view, std::optional<std::uint16_t>>{"nas.local", std::nullopt}));
    QCOMPARE(CNetworkService::splitServer("127.0.0.1:4455"), (std::pair<std::string_view, std::optional<std::uint16_t>>{"127.0.0.1", std::uint16_t{4455}}));
    QCOMPARE(CNetworkService::splitServer("[fe80::1]:4455"), (std::pair<std::string_view, std::optional<std::uint16_t>>{"fe80::1", std::uint16_t{4455}}));
    QCOMPARE(CNetworkService::splitServer("fe80::1"), (std::pair<std::string_view, std::optional<std::uint16_t>>{"fe80::1", std::nullopt}));
}

void CNetworkServiceTest::labelsFallBackToServerAndShare() {
    auto p = sampleSmbProfile();
    p.name.clear();
    QCOMPARE(p.label(), std::string("nas.local/media/movies"));
    p.share.clear();
    QCOMPARE(p.label(), std::string("nas.local"));
}

void CNetworkServiceTest::readsAvahiRecords() {
    std::map<std::string, SDiscoveredServer> found;
    CNetworkService::parseAvahiLine("=;eth0;IPv4;NAS;_smb._tcp;local;nas.local;192.168.1.5;445;", found);
    CNetworkService::parseAvahiLine("=;eth0;IPv4;NAS;_smb._tcp;local;nas.local;fe80::1;445;", found);
    CNetworkService::parseAvahiLine("=;eth0;IPv4;Printer;_ipp._tcp;local;printer.local;192.168.1.9;631;", found);
    QCOMPARE(found.size(), std::size_t{1});
    const auto& first = found.begin()->second;
    QCOMPARE(first.server, std::string("nas.local"));
    QCOMPARE(first.name, std::string("NAS"));
    QCOMPARE(first.address, std::string("192.168.1.5"));
}

void CNetworkServiceTest::readsNmblookupHostsAndMergesByAddress() {
    std::map<std::string, SDiscoveredServer> found;
    CNetworkService::parseNmblookup("querying * on 192.168.1.255\n192.168.1.5 NAS<00>\n192.168.1.5 NAS<20>\n192.168.1.7 DESKTOP<00>\n", found);
    QCOMPARE(found.size(), std::size_t{2});
    bool hasNas     = false;
    bool hasDesktop = false;
    for (const auto& [_k, d] : found) {
        if (d.server == "NAS" && d.address == "192.168.1.5")
            hasNas = true;
        if (d.server == "DESKTOP")
            hasDesktop = true;
    }
    QVERIFY(hasNas);
    QVERIFY(hasDesktop);
}

void CNetworkServiceTest::mergesMdnsNamesWithNetbiosAddresses() {
    std::map<std::string, SDiscoveredServer> found;
    CNetworkService::parseNmblookup("192.168.1.5 NAS<00>\n", found);
    CNetworkService::parseAvahiLine("=;eth0;IPv4;NAS;_smb._tcp;local;nas.local;192.168.1.5;445;", found);
    QCOMPARE(found.size(), std::size_t{1});
    QCOMPARE(found.begin()->second.server, std::string("nas.local"));
    QCOMPARE(found.begin()->second.name, std::string("NAS"));
}

void CNetworkServiceTest::readsGioNetworkServers() {
    std::map<std::string, SDiscoveredServer> found;
    CNetworkService::parseGioNetwork("smb://nas.local/\ndns-sd://printer/\nsmb://\n", found);
    QCOMPARE(found.size(), std::size_t{1});
    QCOMPARE(found.begin()->second.server, std::string("nas.local"));
}

void CNetworkServiceTest::readsSmbclientShareList() {
    const std::string out = "Disk|media|Media library\n"
                            "Disk|backup|Snapshots\n"
                            "IPC|IPC$|IPC Service\n"
                            "Disk|print$|Printer drivers\n"
                            "Disk|MEDIA|Duplicate\n";
    QCOMPARE(CNetworkService::parseSmbclientShares(out), (std::vector<std::string>{"backup", "media"}));
}

void CNetworkServiceTest::readsWsDiscoveryResponses() {
    const std::string                        xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                                                   "<soap:Envelope xmlns:soap=\"http://www.w3.org/2003/05/soap-envelope\"\n"
                                                   " xmlns:d=\"http://schemas.xmlsoap.org/ws/2005/04/discovery\"\n"
                                                   " xmlns:wsdp=\"http://schemas.xmlsoap.org/ws/2006/02/devprof\">\n"
                                                   " <soap:Body>\n"
                                                   "  <d:ProbeMatches><d:ProbeMatch>\n"
                                                   "   <d:XAddrs>http://192.168.1.5:5357/abc/</d:XAddrs>\n"
                                                   "   <wsdp:Computer>STUDIO</wsdp:Computer>\n"
                                                   "  </d:ProbeMatch></d:ProbeMatches>\n"
                                                   " </soap:Body>\n"
                                                   "</soap:Envelope>";
    std::map<std::string, SDiscoveredServer> found;
    CNetworkService::parseWsDiscoveryResponse(xml, found);
    QCOMPARE(found.size(), std::size_t{1});
    const auto& first = found.begin()->second;
    QCOMPARE(first.server, std::string("STUDIO"));
    QCOMPARE(first.name, std::string("STUDIO"));
    QCOMPARE(first.address, std::string("192.168.1.5"));
    QCOMPARE(first.source, std::string("ws-discovery"));
}

void CNetworkServiceTest::extractsHostsFromUrls() {
    QCOMPARE(CNetworkService::hostFromUrl("http://192.168.1.5:5357/abc/"), std::optional<std::string>("192.168.1.5"));
    QCOMPARE(CNetworkService::hostFromUrl("http://[fe80::1]:5357/x"), std::optional<std::string>("fe80::1"));
    QCOMPARE(CNetworkService::hostFromUrl("http://nas.local/"), std::optional<std::string>("nas.local"));
    QVERIFY(!CNetworkService::hostFromUrl("").has_value());
}

void CNetworkServiceTest::ignoresUnrelatedTagsWithSamePrefix() {
    const std::string xml = "<d:XAddrsFoo>nope</d:XAddrsFoo><d:XAddrs>http://10.0.0.2:1/x</d:XAddrs>";
    QCOMPARE(CNetworkService::xmlTagText(xml, "d:XAddrs"), std::optional<std::string_view>("http://10.0.0.2:1/x"));
}

void CNetworkServiceTest::remotePathUsesMostSpecificMount() {
    const std::string mounts = "//nas/roms /mnt/nas cifs rw 0 0\n"
                               "/dev/sda1 /mnt/nas/local ext4 rw 0 0\n";
    QVERIFY(CNetworkService::remoteMountForPath("/mnt/nas/roms", mounts));
    QVERIFY(!CNetworkService::remoteMountForPath("/mnt/nas/local/games", mounts));
    QVERIFY(!CNetworkService::remoteMountForPath("/mnt/nas-backup", mounts));
}

void CNetworkServiceTest::remotePathUnescapesMountPoint() {
    const std::string mounts = "//nas/roms /mnt/NAS\\040Share cifs rw 0 0\n";
    QVERIFY(CNetworkService::remoteMountForPath("/mnt/NAS Share/games", mounts));
}

void CNetworkServiceTest::smbSpaceMetricsReportUsedAndAvailableBytes() {
    QCOMPARE(CNetworkService::spaceMetrics(100, 25), (std::pair<std::uint64_t, std::uint64_t>{75, 25}));
    QCOMPARE(CNetworkService::spaceMetrics(100, 150), (std::pair<std::uint64_t, std::uint64_t>{0, 100}));
}

void CNetworkServiceTest::smbUriBuilding() {
    auto p = sampleSmbProfile();
    QCOMPARE(CNetworkService::buildUri(p), std::string("smb://WORKGROUP;alice@nas.local/media/movies"));
    p.port = 445;
    QCOMPARE(CNetworkService::buildUri(p), std::string("smb://WORKGROUP;alice@nas.local:445/media/movies"));
}

void CNetworkServiceTest::webdavUriBuilding() {
    SNetworkProfile p{
        .id       = "dav1",
        .protocol = ENetworkProtocol::Webdav,
        .name     = "Nextcloud",
        .server   = "cloud.example.com",
        .share    = "/remote.php/dav/files/alice/",
        .username = "alice",
        .domain   = {},
        .port     = std::nullopt,
        .ssl      = true,
        .remember = false,
    };
    QCOMPARE(CNetworkService::buildUri(p), std::string("davs://alice@cloud.example.com/remote.php/dav/files/alice"));

    auto insecure  = p;
    insecure.ssl   = false;
    insecure.port  = 8080;
    insecure.share = "webdav";
    insecure.username.clear();
    QCOMPARE(CNetworkService::buildUri(insecure), std::string("dav://cloud.example.com:8080/webdav"));
}

void CNetworkServiceTest::parseMountEntries() {
    const auto smb = CNetworkService::parseSmbMountEntry("smb-share:server=nas.local,share=media,user=alice");
    QVERIFY(smb.has_value());
    QCOMPARE(smb->server, std::string("nas.local"));
    QCOMPARE(smb->share, std::string("media"));
    QCOMPARE(smb->user, std::string("alice"));

    const auto dav = CNetworkService::parseDavMountEntry("dav:host=cloud.example.com,ssl=true,prefix=/remote.php/webdav,user=alice");
    QVERIFY(dav.has_value());
    QCOMPARE(dav->host, std::string("cloud.example.com"));
    QVERIFY(dav->ssl);
    QCOMPARE(dav->prefix, std::string("/remote.php/webdav"));
    QCOMPARE(dav->user, std::string("alice"));
}

void CNetworkServiceTest::parsesKernelCifsMountsAndUsage() {
    const std::string line = "//192.168.99.50/Share1 /mnt/nas/LAN/Share1 cifs rw,relatime 0 0";
    QCOMPARE(CNetworkService::parseCifsMountLine(line, "192.168.99.50", "share1"), std::optional<std::filesystem::path>("/mnt/nas/LAN/Share1"));
    QVERIFY(!CNetworkService::parseCifsMountLine(line, "192.168.1.50", "share1").has_value());

    const auto [total, used, free, pct] = CNetworkService::computeUsage(200, 50);
    QCOMPARE(total, std::uint64_t{200});
    QCOMPARE(used, std::uint64_t{150});
    QCOMPARE(free, std::uint64_t{50});
    QCOMPARE(pct, 75.0);
    QCOMPARE(std::get<3>(CNetworkService::computeUsage(0, 0)), 0.0);
}

void CNetworkServiceTest::friendlyGvfsMountNameExtractsShareOrServer() {
    QCOMPARE(CNetworkService::friendlyGvfsMountName("smb-share:server=192.168.1.50,share=share3,user=haris"), std::optional<std::string>("share3"));
    QCOMPARE(CNetworkService::friendlyGvfsMountName("smb-share:server=nas.local,share=,user=alice"), std::optional<std::string>("nas.local"));
    QVERIFY(!CNetworkService::friendlyGvfsMountName("unrelated-dir").has_value());
}

void CNetworkServiceTest::parsesRcloneMountAndCmdline() {
    const std::string line   = "Personal\\040Drive /home/alice/Personal\\040Drive fuse.rclone rw,relatime 0 0";
    const auto        parsed = CNetworkService::parseRcloneMountLine(line);
    QVERIFY(parsed.has_value());
    QCOMPARE(parsed->first, std::string("Personal Drive"));
    QCOMPARE(parsed->second, std::string("/home/alice/Personal Drive"));

    const std::vector<std::string> args{
        "/usr/bin/rclone", "--config", "/tmp/rclone.conf", "mount", "gdrive:", "/home/alice/Personal Drive", "--rc", "--rc-addr", "unix:///tmp/rc.sock",
    };
    const auto meta = CNetworkService::parseRcloneCmdline(args, "/home/alice/Personal Drive");
    QVERIFY(meta.has_value());
    QCOMPARE(std::get<0>(*meta), std::string("gdrive:"));
    QCOMPARE(std::get<1>(*meta), std::string("/tmp/rclone.conf"));
    QCOMPARE(std::get<2>(*meta), std::string("unix:///tmp/rc.sock"));
}

void CNetworkServiceTest::buildsRemotePath() {
    const SRcloneMount mount{"/mnt/gdrive", "gdrive:", {}, {}};
    QCOMPARE(CNetworkService::remotePathFor(mount, "/mnt/gdrive/Docs/report.pdf"), std::string("gdrive:Docs/report.pdf"));
    QCOMPARE(CNetworkService::remotePathFor(mount, "/mnt/gdrive"), std::string("gdrive:"));
}

void CNetworkServiceTest::buildUriBracketsIpv6AndSanitizesHost() {
    auto p   = sampleSmbProfile();
    p.server = "fe80::1";
    p.port   = std::nullopt;
    QCOMPARE(CNetworkService::buildUri(p), std::string("smb://WORKGROUP;alice@[fe80::1]/media/movies"));

    p.server = "evil@nas.local/inject?q#f";
    QCOMPARE(CNetworkService::buildUri(p), std::string("smb://WORKGROUP;alice@evilnas.localinjectqf/media/movies"));
}

void CNetworkServiceTest::shareServiceAuthSanitizationStreamingAndRateLimit() {
    QVERIFY(CShareService::constantTimeEqual("secret123", "secret123"));
    QVERIFY(!CShareService::constantTimeEqual("secret", "secret123"));
    QVERIFY(!CShareService::constantTimeEqual("secret123", "secret124"));

    QCOMPARE(CShareService::sanitizeDispositionFilename("a\"b\r\nX-Injected: 1.txt"), std::string("abX-Injected: 1.txt"));
    QCOMPARE(CShareService::sanitizeDispositionFilename("\r\n\""), std::string("download"));

    QTemporaryDir tmpDir;
    QVERIFY(tmpDir.isValid());
    const std::filesystem::path filePath = std::filesystem::path(tmpDir.path().toStdString()) / "hello\"world.txt";
    const std::string           payload(200 * 1024, 'Z');
    QVERIFY(writeAtomic(filePath, std::string_view{payload}).has_value());

    CShareService svc;
    SShareConfig  cfg;
    cfg.targetPath           = filePath;
    cfg.password             = "s3cr3t";
    cfg.maxRequestsPerMinute = 3;
    cfg.useCloudflared       = false;
    const auto urlRes        = svc.startShare(cfg);
    QVERIFY(urlRes.has_value());

    const QUrl    u(*urlRes);
    const quint16 port = static_cast<quint16>(u.port());
    QVERIFY(port > 0);

    auto sendRaw = [&](const QByteArray& req) -> QByteArray {
        QTcpSocket sock;
        sock.connectToHost(QHostAddress::LocalHost, port);
        if (!sock.waitForConnected(2000))
            return {};
        sock.write(req);
        sock.flush();
        QByteArray    out;
        QElapsedTimer timer;
        timer.start();
        while (timer.elapsed() < 3000) {
            QCoreApplication::processEvents();
            if (sock.bytesAvailable() > 0)
                out.append(sock.readAll());
            if (sock.state() == QAbstractSocket::UnconnectedState) {
                out.append(sock.readAll());
                break;
            }
            sock.waitForReadyRead(20);
        }
        return out;
    };

    // 1. Prefix-bypass password must be rejected with 401.
    const QByteArray r1 = sendRaw("GET / HTTP/1.1\r\nHost: localhost\r\nX-Loaf-Password: s3cr3tExtra\r\n\r\n");
    QVERIFY2(r1.startsWith("HTTP/1.1 401 "), r1.constData());

    // 2. Exact password streams full 200 KiB payload with sanitized Content-Disposition.
    const QByteArray r2 = sendRaw("GET / HTTP/1.1\r\nHost: localhost\r\nX-Loaf-Password: s3cr3t\r\n\r\n");
    QVERIFY2(r2.startsWith("HTTP/1.1 200 "), r2.left(200).constData());
    const qsizetype sep = r2.indexOf("\r\n\r\n");
    QVERIFY(sep > 0);
    const QByteArray headers = r2.left(sep);
    const QByteArray body    = r2.mid(sep + 4);
    QVERIFY(headers.contains("filename=\"helloworld.txt\""));
    QCOMPARE(body.size(), static_cast<qsizetype>(payload.size()));
    QCOMPARE(body, QByteArray(payload.data(), static_cast<qsizetype>(payload.size())));

    // 3. Third request succeeds (3/3), fourth hits 429 rate limit.
    const QByteArray r3 = sendRaw("HEAD / HTTP/1.1\r\nHost: localhost\r\nX-Loaf-Password: s3cr3t\r\n\r\n");
    QVERIFY2(r3.startsWith("HTTP/1.1 200 "), r3.constData());
    const QByteArray r4 = sendRaw("HEAD / HTTP/1.1\r\nHost: localhost\r\nX-Loaf-Password: s3cr3t\r\n\r\n");
    QVERIFY2(r4.startsWith("HTTP/1.1 429 "), r4.constData());

    svc.stopShare();
    QVERIFY(!svc.isActive());
}

QTEST_GUILESS_MAIN(CNetworkServiceTest)
#include "test_network_service.moc"
