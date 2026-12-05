#include "network_service.hpp"

#include "../core/util.hpp"
#include "../fs/trash_service.hpp"

#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <format>
#include <fstream>
#include <sstream>

namespace loaf {
    namespace {

        std::string_view trimView(std::string_view input) {
            while (!input.empty() && std::isspace(static_cast<unsigned char>(input.front())) != 0)
                input.remove_prefix(1);
            while (!input.empty() && std::isspace(static_cast<unsigned char>(input.back())) != 0)
                input.remove_suffix(1);
            return input;
        }

        bool eqIgnoreCase(std::string_view a, std::string_view b) {
            if (a.size() != b.size())
                return false;
            for (std::size_t i = 0; i < a.size(); ++i) {
                if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i])))
                    return false;
            }
            return true;
        }

        std::optional<std::uint16_t> parsePort(std::string_view s) {
            if (s.empty())
                return std::nullopt;
            std::uint16_t value  = 0;
            const auto [ptr, ec] = std::from_chars(s.data(), s.data() + s.size(), value);
            if (ec != std::errc{} || ptr != s.data() + s.size())
                return std::nullopt;
            return value;
        }

        std::string percentEncodeComponent(std::string_view value) {
            std::string out;
            out.reserve(value.size());
            for (const char raw : value) {
                const auto b = static_cast<unsigned char>(raw);
                if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '-' || b == '.' || b == '_' || b == '~') {
                    out.push_back(static_cast<char>(b));
                } else {
                    out += std::format("%{:02X}", b);
                }
            }
            return out;
        }

        std::string percentEncodePath(std::string_view value) {
            std::string out;
            std::size_t start = 0;
            while (start <= value.size()) {
                std::size_t slash = value.find('/', start);
                if (slash == std::string_view::npos)
                    slash = value.size();
                const std::string_view part = value.substr(start, slash - start);
                if (!part.empty()) {
                    if (!out.empty())
                        out.push_back('/');
                    out += percentEncodeComponent(part);
                }
                if (slash == value.size())
                    break;
                start = slash + 1;
            }
            return out;
        }

        std::string unescapeMountField(std::string_view s) {
            std::string out(s);
            const auto  replaceStr = [&](std::string_view from, std::string_view to) {
                std::size_t pos = 0;
                while ((pos = out.find(from, pos)) != std::string::npos) {
                    out.replace(pos, from.size(), to);
                    pos += to.size();
                }
            };
            replaceStr("\\040", " ");
            replaceStr("\\011", "\t");
            replaceStr("\\012", "\n");
            replaceStr("\\134", "\\");
            return out;
        }

        bool isRemoteFilesystem(std::string_view fstype) {
            if (fstype == "nfs" || fstype == "nfs4" || fstype == "cifs" || fstype == "smb3" || fstype == "smbfs" || fstype == "sshfs" || fstype == "9p" || fstype == "afs" ||
                fstype == "ceph" || fstype == "glusterfs")
                return true;
            return fstype.starts_with("fuse.") && fstype != "fuse.ntfs-3g" && fstype != "fuse.ntfs" && fstype != "fuse.exfat";
        }

        void addFoundServer(std::map<std::string, SDiscoveredServer>& found, std::string server, std::string name, std::string address, std::string_view source) {
            std::string key = CNetworkService::normalizedServer(server);
            if (key.empty())
                return;

            std::string targetKey = key;
            for (const auto& [k, d] : found) {
                const bool sameServer  = k == key;
                const bool sameAddress = !address.empty() && !d.address.empty() && eqIgnoreCase(d.address, address);
                if (sameServer || sameAddress) {
                    targetKey = k;
                    break;
                }
            }

            auto [it, inserted] = found.try_emplace(targetKey,
                                                    SDiscoveredServer{
                                                        .server  = server,
                                                        .name    = name,
                                                        .address = address,
                                                        .shares  = {},
                                                        .source  = std::string(source),
                                                    });
            if (inserted)
                return;

            auto& entry = it->second;
            if (trimCopy(entry.name).empty() || (entry.name == entry.server && !name.empty()))
                entry.name = std::move(name);
            if (entry.address.empty() && !address.empty())
                entry.address = std::move(address);
            if (server.find('.') != std::string::npos && entry.server.find('.') == std::string::npos && entry.server.find(':') == std::string::npos &&
                server.find(':') == std::string::npos) {
                entry.server = std::move(server);
            }
            if (source == "mdns" || entry.source.empty())
                entry.source = std::string(source);
        }

        std::filesystem::path gvfsDir() {
            if (const char* rt = std::getenv("XDG_RUNTIME_DIR"); rt != nullptr && rt[0] != '\0')
                return std::filesystem::path(rt) / "gvfs";
            return std::filesystem::path(std::format("/run/user/{}", ::getuid())) / "gvfs";
        }

    } // namespace

    std::string SNetworkProfile::label() const {
        const std::string trimmedName = trimCopy(name);
        if (!trimmedName.empty())
            return trimmedName;
        const std::string trimmedServer = trimCopy(server);
        std::string       trimmedShare  = trimCopy(share);
        while (!trimmedShare.empty() && trimmedShare.front() == '/')
            trimmedShare.erase(trimmedShare.begin());
        while (!trimmedShare.empty() && trimmedShare.back() == '/')
            trimmedShare.pop_back();
        if (trimmedShare.empty())
            return trimmedServer;
        return std::format("{}/{}", trimmedServer, trimmedShare);
    }

    std::string_view SNetworkProfile::protocolStr() const {
        return protocol == ENetworkProtocol::Smb ? "smb" : "webdav";
    }

    std::string_view SNetworkProfile::protocolDisplayName() const {
        return protocol == ENetworkProtocol::Smb ? "SMB / CIFS" : "WebDAV";
    }

    std::string_view SNetworkProfile::protocolIcon() const {
        return protocol == ENetworkProtocol::Smb ? "network" : "globe";
    }

    std::pair<std::string_view, std::optional<std::uint16_t>> CNetworkService::splitServer(std::string_view value) {
        value = trimView(value);
        if (value.starts_with('[')) {
            const std::size_t close = value.find(']');
            if (close != std::string_view::npos) {
                const std::string_view host = value.substr(1, close - 1);
                const std::string_view tail = value.substr(close + 1);
                if (tail.starts_with(':'))
                    return {host, parsePort(tail.substr(1))};
                return {host, std::nullopt};
            }
        }
        if (const std::size_t colon = value.rfind(':'); colon != std::string_view::npos) {
            const std::string_view host = value.substr(0, colon);
            if (host.find(':') == std::string_view::npos) {
                if (const auto port = parsePort(value.substr(colon + 1)))
                    return {host, port};
            }
        }
        return {value, std::nullopt};
    }

    std::string CNetworkService::normalizedServer(std::string_view server) {
        const auto [host, unusedPort] = splitServer(server);
        (void)unusedPort;
        std::string out = trimCopy(host);
        while (!out.empty() && out.back() == '.')
            out.pop_back();
        return toLowerCopy(out);
    }

    std::string CNetworkService::buildUri(const SNetworkProfile& profile) {
        const auto [rawHost, hostPort]          = splitServer(profile.server);
        const std::optional<std::uint16_t> port = profile.port ? profile.port : hostPort;

        // Sanitize host against URI authority/path/query/fragment injection.
        std::string host;
        host.reserve(rawHost.size());
        for (const char ch : rawHost) {
            const auto b = static_cast<unsigned char>(ch);
            if (b <= 0x20U || b >= 0x7FU || ch == '@' || ch == '/' || ch == '?' || ch == '#' || ch == '\\')
                continue;
            host.push_back(ch);
        }

        std::string hostPortStr;
        if (port) {
            if (host.starts_with('[') && host.ends_with(']'))
                hostPortStr = std::format("{}:{}", host, *port);
            else if (host.find(':') != std::string::npos)
                hostPortStr = std::format("[{}]:{}", host, *port);
            else
                hostPortStr = std::format("{}:{}", host, *port);
        } else if (!host.starts_with('[') && host.find(':') != std::string::npos) {
            hostPortStr = std::format("[{}]", host);
        } else {
            hostPortStr = host;
        }

        if (profile.protocol == ENetworkProtocol::Smb) {
            std::string       userinfo;
            const std::string domain   = trimCopy(profile.domain);
            const std::string username = trimCopy(profile.username);
            if (!username.empty()) {
                if (!domain.empty()) {
                    userinfo += percentEncodeComponent(domain);
                    userinfo.push_back(';');
                }
                userinfo += percentEncodeComponent(username);
                userinfo.push_back('@');
            }
            const std::string share = percentEncodePath(trimCopy(profile.share));
            if (share.empty())
                return std::format("smb://{}{}/", userinfo, hostPortStr);
            return std::format("smb://{}{}/{}", userinfo, hostPortStr, share);
        }

        const std::string_view scheme = profile.ssl ? "davs" : "dav";
        std::string            userinfo;
        const std::string      username = trimCopy(profile.username);
        if (!username.empty())
            userinfo = percentEncodeComponent(username) + "@";
        std::string path = trimCopy(profile.share);
        if (!path.empty() && !path.starts_with('/'))
            path = "/" + path;
        const std::string encodedPath = percentEncodePath(path);
        if (encodedPath.empty())
            return std::format("{}://{}{}/", scheme, userinfo, hostPortStr);
        return std::format("{}://{}{}/{}", scheme, userinfo, hostPortStr, encodedPath);
    }

    std::vector<std::string> CNetworkService::keyringAttributes(const SNetworkProfile& profile) {
        const auto [host, hostPort]             = splitServer(profile.server);
        const std::optional<std::uint16_t> port = profile.port ? profile.port : hostPort;
        std::vector<std::string>           args{
            "xdg:schema", std::string(kGvfsSchema), "server", std::string(host), "protocol", profile.protocol == ENetworkProtocol::Smb ? "smb" : "http",
        };
        const std::string username = trimCopy(profile.username);
        if (!username.empty()) {
            args.emplace_back("user");
            args.push_back(username);
        }
        if (profile.protocol == ENetworkProtocol::Smb) {
            const std::string domain = trimCopy(profile.domain);
            if (!domain.empty()) {
                args.emplace_back("domain");
                args.push_back(domain);
            }
        }
        if (port) {
            args.emplace_back("port");
            args.push_back(std::to_string(*port));
        }
        return args;
    }

    std::optional<SSmbMountEntry> CNetworkService::parseSmbMountEntry(std::string_view name) {
        if (!name.starts_with("smb-share:"))
            return std::nullopt;
        const std::string_view rest = name.substr(10);
        SSmbMountEntry         entry;
        std::size_t            start = 0;
        while (start <= rest.size()) {
            std::size_t comma = rest.find(',', start);
            if (comma == std::string_view::npos)
                comma = rest.size();
            const std::string_view part = rest.substr(start, comma - start);
            if (const std::size_t eq = part.find('='); eq != std::string_view::npos) {
                const std::string_view key = part.substr(0, eq);
                const std::string_view val = part.substr(eq + 1);
                if (key == "server")
                    entry.server = std::string(val);
                else if (key == "share")
                    entry.share = std::string(val);
                else if (key == "user")
                    entry.user = std::string(val);
                else if (key == "domain")
                    entry.domain = std::string(val);
                else if (key == "port")
                    entry.port = parsePort(val);
            }
            if (comma == rest.size())
                break;
            start = comma + 1;
        }
        if (entry.server.empty())
            return std::nullopt;
        return entry;
    }

    std::optional<SDavMountEntry> CNetworkService::parseDavMountEntry(std::string_view name) {
        if (!name.starts_with("dav:"))
            return std::nullopt;
        const std::string_view rest = name.substr(4);
        SDavMountEntry         entry;
        std::size_t            start = 0;
        while (start <= rest.size()) {
            std::size_t comma = rest.find(',', start);
            if (comma == std::string_view::npos)
                comma = rest.size();
            const std::string_view part = rest.substr(start, comma - start);
            if (const std::size_t eq = part.find('='); eq != std::string_view::npos) {
                const std::string_view key = part.substr(0, eq);
                const std::string_view val = part.substr(eq + 1);
                if (key == "host")
                    entry.host = std::string(val);
                else if (key == "ssl")
                    entry.ssl = eqIgnoreCase(val, "true");
                else if (key == "prefix")
                    entry.prefix = std::string(val);
                else if (key == "user")
                    entry.user = std::string(val);
                else if (key == "port")
                    entry.port = parsePort(val);
            }
            if (comma == rest.size())
                break;
            start = comma + 1;
        }
        if (entry.host.empty())
            return std::nullopt;
        return entry;
    }

    std::optional<std::filesystem::path> CNetworkService::parseCifsMountLine(std::string_view line, std::string_view wantHost, std::string_view wantShare) {
        std::istringstream ss{std::string(line)};
        std::string        rawSrc;
        std::string        rawTarget;
        std::string        fstype;
        if (!(ss >> rawSrc >> rawTarget >> fstype))
            return std::nullopt;
        if (fstype != "cifs" && fstype != "smb3")
            return std::nullopt;
        const std::string src    = unescapeMountField(rawSrc);
        const std::string target = unescapeMountField(rawTarget);
        if (!src.starts_with("//"))
            return std::nullopt;
        const std::string_view rest  = std::string_view(src).substr(2);
        const std::size_t      slash = rest.find('/');
        if (slash == std::string_view::npos)
            return std::nullopt;
        const std::string_view host  = rest.substr(0, slash);
        std::string_view       share = rest.substr(slash + 1);
        while (!share.empty() && share.front() == '/')
            share.remove_prefix(1);
        while (!share.empty() && share.back() == '/')
            share.remove_suffix(1);
        if (eqIgnoreCase(host, wantHost) && eqIgnoreCase(share, wantShare))
            return std::filesystem::path(target);
        return std::nullopt;
    }

    bool CNetworkService::remoteMountForPath(const std::filesystem::path& path, std::string_view mountsContent) {
        std::optional<std::pair<std::size_t, bool>> matched;
        std::istringstream                          ss{std::string(mountsContent)};
        std::string                                 line;
        const std::string                           pathStr = path.string();
        while (std::getline(ss, line)) {
            std::istringstream ls(line);
            std::string        source;
            std::string        rawMp;
            std::string        fstype;
            if (!(ls >> source >> rawMp >> fstype))
                continue;
            const std::string mp = CTrashService::unescapeMount(rawMp);
            const bool isPrefix  = pathStr == mp || (mp == "/" && pathStr.starts_with('/')) || (pathStr.starts_with(mp) && pathStr.size() > mp.size() && pathStr[mp.size()] == '/');
            if (isPrefix && (!matched || mp.size() >= matched->first))
                matched = std::make_pair(mp.size(), isRemoteFilesystem(fstype));
        }
        return matched && matched->second;
    }

    bool CNetworkService::isRemotePath(const std::filesystem::path& path) {
        const std::string gvfs = gvfsDir().string();
        const std::string p    = path.string();
        if (p == gvfs || (p.starts_with(gvfs) && p.size() > gvfs.size() && p[gvfs.size()] == '/'))
            return true;
        std::ifstream in("/proc/self/mounts");
        if (!in.is_open())
            return false;
        std::ostringstream ss;
        ss << in.rdbuf();
        return remoteMountForPath(path, ss.str());
    }

    std::pair<std::uint64_t, std::uint64_t> CNetworkService::spaceMetrics(std::uint64_t totalBytes, std::uint64_t availableBytes) {
        const std::uint64_t freeBytes = std::min(availableBytes, totalBytes);
        return {totalBytes - freeBytes, freeBytes};
    }

    std::tuple<std::uint64_t, std::uint64_t, std::uint64_t, double> CNetworkService::computeUsage(std::uint64_t totalBytes, std::uint64_t freeBytes) {
        const auto [used, free] = spaceMetrics(totalBytes, freeBytes);
        const double pct        = totalBytes > 0 ? std::round((static_cast<double>(used) / static_cast<double>(totalBytes)) * 1000.0) / 10.0 : 0.0;
        return {totalBytes, used, free, pct};
    }

    std::optional<std::string> CNetworkService::friendlyGvfsMountName(std::string_view mountDir) {
        if (const auto smb = parseSmbMountEntry(mountDir)) {
            if (!trimCopy(smb->share).empty())
                return smb->share;
            if (!trimCopy(smb->server).empty())
                return smb->server;
        }
        if (const auto dav = parseDavMountEntry(mountDir)) {
            if (!trimCopy(dav->host).empty())
                return dav->host;
        }
        return std::nullopt;
    }

    void CNetworkService::parseAvahiLine(std::string_view line, std::map<std::string, SDiscoveredServer>& found) {
        std::vector<std::string_view> parts;
        std::size_t                   start = 0;
        while (start <= line.size()) {
            std::size_t sep = line.find(';', start);
            if (sep == std::string_view::npos)
                sep = line.size();
            parts.push_back(line.substr(start, sep - start));
            if (sep == line.size())
                break;
            start = sep + 1;
        }
        if (parts.size() < 8 || parts[0] != "=")
            return;
        const std::string      name    = trimCopy(parts[3]);
        const std::string_view service = trimView(parts[4]);
        const std::string      host    = trimCopy(parts[6]);
        const std::string      address = trimCopy(parts[7]);
        if (service != "_smb._tcp" && service != "_nmb._tcp" && service != "_workstation._tcp")
            return;
        std::string server = host.empty() ? address : host;
        while (!server.empty() && server.back() == '.')
            server.pop_back();
        if (server.empty())
            return;
        addFoundServer(found, std::move(server), name, address, "mdns");
    }

    void CNetworkService::parseNmblookup(std::string_view output, std::map<std::string, SDiscoveredServer>& found) {
        std::istringstream ss{std::string(output)};
        std::string        line;
        while (std::getline(ss, line)) {
            std::istringstream ls(line);
            std::string        address;
            std::string        record;
            if (!(ls >> address >> record))
                continue;
            if (address.empty() || std::isdigit(static_cast<unsigned char>(address.front())) == 0)
                continue;
            const std::size_t lt = record.rfind('<');
            if (lt == std::string::npos)
                continue;
            std::string name   = trimCopy(std::string_view(record).substr(0, lt));
            std::string suffix = record.substr(lt + 1);
            while (!suffix.empty() && suffix.back() == '>')
                suffix.pop_back();
            if (suffix != "00" && suffix != "20")
                continue;
            if (name.empty() || eqIgnoreCase(name, "__MSBROWSE__"))
                continue;
            addFoundServer(found, name, name, address, "netbios");
        }
    }

    void CNetworkService::parseGioNetwork(std::string_view output, std::map<std::string, SDiscoveredServer>& found) {
        std::istringstream ss{std::string(output)};
        std::string        line;
        while (std::getline(ss, line)) {
            const std::string uri = trimCopy(line);
            if (!uri.starts_with("smb://"))
                continue;
            const std::string_view rest   = std::string_view(uri).substr(6);
            const std::size_t      slash  = rest.find('/');
            const std::string      server = trimCopy(slash == std::string_view::npos ? rest : rest.substr(0, slash));
            if (server.empty())
                continue;
            addFoundServer(found, server, server, {}, "gvfs");
        }
    }

    std::vector<std::string> CNetworkService::parseSmbclientShares(std::string_view output) {
        std::vector<std::string> shares;
        std::istringstream       ss{std::string(output)};
        std::string              line;
        while (std::getline(ss, line)) {
            const std::string trimmed = trimCopy(line);
            const std::size_t p1      = trimmed.find('|');
            if (p1 == std::string::npos)
                continue;
            const std::string_view kind = std::string_view(trimmed).substr(0, p1);
            if (!eqIgnoreCase(kind, "Disk"))
                continue;
            const std::size_t p2   = trimmed.find('|', p1 + 1);
            const std::string name = trimCopy(p2 == std::string::npos ? std::string_view(trimmed).substr(p1 + 1) : std::string_view(trimmed).substr(p1 + 1, p2 - p1 - 1));
            if (name.empty() || name.back() == '$')
                continue;
            if (std::ranges::none_of(shares, [&](const std::string& s) { return eqIgnoreCase(s, name); }))
                shares.push_back(name);
        }
        std::ranges::sort(shares, [](const std::string& a, const std::string& b) { return toLowerCopy(a) < toLowerCopy(b); });
        return shares;
    }

    std::optional<std::string_view> CNetworkService::xmlTagText(std::string_view xml, std::string_view tag) {
        const std::string open  = std::format("<{}", tag);
        const std::string close = std::format("</{}>", tag);
        std::size_t       from  = 0;
        while (from < xml.size()) {
            const std::size_t start = xml.find(open, from);
            if (start == std::string_view::npos)
                return std::nullopt;
            const std::size_t afterPos = start + open.size();
            if (afterPos >= xml.size())
                return std::nullopt;
            const char nextCh = xml[afterPos];
            if (nextCh != '>' && nextCh != ' ' && nextCh != '\t' && nextCh != '\n' && nextCh != '\r') {
                from = afterPos;
                continue;
            }
            const std::size_t gt = xml.find('>', afterPos);
            if (gt == std::string_view::npos)
                return std::nullopt;
            const std::size_t contentStart = gt + 1;
            const std::size_t end          = xml.find(close, contentStart);
            if (end == std::string_view::npos)
                return std::nullopt;
            return xml.substr(contentStart, end - contentStart);
        }
        return std::nullopt;
    }

    std::optional<std::string> CNetworkService::hostFromUrl(std::string_view url) {
        if (const std::size_t sep = url.find("://"); sep != std::string_view::npos)
            url = url.substr(sep + 3);
        const std::size_t      cut       = url.find_first_of("/?#");
        const std::string_view authority = trimView(cut == std::string_view::npos ? url : url.substr(0, cut));
        if (authority.empty())
            return std::nullopt;
        if (authority.starts_with('[')) {
            const std::size_t close = authority.find(']');
            if (close == std::string_view::npos)
                return std::nullopt;
            return std::string(authority.substr(1, close - 1));
        }
        const std::size_t colon = authority.find(':');
        const std::string host  = trimCopy(colon == std::string_view::npos ? authority : authority.substr(0, colon));
        if (host.empty())
            return std::nullopt;
        return host;
    }

    void CNetworkService::parseWsDiscoveryResponse(std::string_view xml, std::map<std::string, SDiscoveredServer>& found) {
        std::optional<std::string> computer;
        if (const auto c = xmlTagText(xml, "wsdp:Computer")) {
            const std::string t = trimCopy(*c);
            if (!t.empty())
                computer = t;
        }
        const auto addrs = xmlTagText(xml, "d:XAddrs");
        if (!addrs)
            return;
        std::istringstream ss{std::string(*addrs)};
        std::string        url;
        while (ss >> url) {
            const auto address = hostFromUrl(url);
            if (!address)
                continue;
            const std::string name = computer.value_or(*address);
            addFoundServer(found, name, name, *address, "ws-discovery");
        }
    }

    std::optional<std::filesystem::path> CNetworkService::findMountPoint(const SNetworkProfile& profile) {
        const auto [rawHost, hostPort]               = splitServer(profile.server);
        const std::string                  host      = normalizedServer(rawHost);
        const std::optional<std::uint16_t> port      = profile.port ? profile.port : hostPort;
        std::string                        wantShare = trimCopy(profile.share);
        while (!wantShare.empty() && wantShare.front() == '/')
            wantShare.erase(wantShare.begin());
        while (!wantShare.empty() && wantShare.back() == '/')
            wantShare.pop_back();

        std::error_code ec;
        const auto      gdir = gvfsDir();
        if (std::filesystem::is_directory(gdir, ec)) {
            for (const auto& entry : std::filesystem::directory_iterator(gdir, ec)) {
                const std::string fname = entry.path().filename().string();
                if (profile.protocol == ENetworkProtocol::Smb) {
                    const auto parsed = parseSmbMountEntry(fname);
                    if (!parsed)
                        continue;
                    if (normalizedServer(parsed->server) != host)
                        continue;
                    if (!wantShare.empty() && !eqIgnoreCase(parsed->share, wantShare))
                        continue;
                    if (port && parsed->port && *port != *parsed->port)
                        continue;
                    return entry.path();
                }
                const auto parsed = parseDavMountEntry(fname);
                if (!parsed)
                    continue;
                if (normalizedServer(parsed->host) != host)
                    continue;
                if (port && parsed->port && *port != *parsed->port)
                    continue;
                return entry.path();
            }
        }

        if (profile.protocol == ENetworkProtocol::Smb && !wantShare.empty()) {
            std::ifstream mounts("/proc/self/mounts");
            std::string   line;
            while (std::getline(mounts, line)) {
                if (const auto mp = parseCifsMountLine(line, host, wantShare))
                    return mp;
            }
        }
        return std::nullopt;
    }

    std::optional<std::string> CNetworkService::lookupKeyringPassword(const SNetworkProfile& profile) {
        const auto bin = which("secret-tool");
        if (!bin)
            return std::nullopt;
        QStringList args{QStringLiteral("lookup")};
        for (const auto& a : keyringAttributes(profile))
            args.append(QString::fromStdString(a));
        const auto res = runCapture(QString::fromStdString(bin->string()), args, std::nullopt, 4000, true);
        if (!res.ok)
            return std::nullopt;
        std::string pw = res.stdoutText;
        while (!pw.empty() && (pw.back() == '\n' || pw.back() == '\r'))
            pw.pop_back();
        if (pw.empty())
            return std::nullopt;
        return pw;
    }

    bool CNetworkService::storeKeyringPassword(const SNetworkProfile& profile, std::string_view password) {
        const auto bin = which("secret-tool");
        if (!bin || password.empty())
            return false;
        QStringList args{QStringLiteral("store"), QStringLiteral("--label=Loaf network password (%1)").arg(QString::fromStdString(profile.label()))};
        for (const auto& a : keyringAttributes(profile))
            args.append(QString::fromStdString(a));
        const QByteArray payload(password.data(), static_cast<qsizetype>(password.size()));
        const auto       res = runCapture(QString::fromStdString(bin->string()), args, QByteArrayView(payload), 4000, true);
        return res.ok;
    }

    void CNetworkService::clearKeyringPassword(const SNetworkProfile& profile) {
        const auto bin = which("secret-tool");
        if (!bin)
            return;
        QStringList args{QStringLiteral("clear")};
        for (const auto& a : keyringAttributes(profile))
            args.append(QString::fromStdString(a));
        (void)runCapture(QString::fromStdString(bin->string()), args, std::nullopt, 4000, true);
    }

    std::vector<SDiscoveredServer> CNetworkService::discoverSmbServers() {
        std::map<std::string, SDiscoveredServer> found;

        if (const auto avahi = which("avahi-browse")) {
            const auto res = runCapture(QString::fromStdString(avahi->string()), {QStringLiteral("-rtpk"), QStringLiteral("_smb._tcp")}, std::nullopt, 3500, true);
            if (res.ok || !res.stdoutText.empty()) {
                std::istringstream ss(res.stdoutText);
                std::string        line;
                while (std::getline(ss, line))
                    parseAvahiLine(line, found);
            }
        }

        if (const auto nmb = which("nmblookup")) {
            const auto res = runCapture(QString::fromStdString(nmb->string()), {QStringLiteral("-S"), QStringLiteral("*")}, std::nullopt, 2500, true);
            if (res.ok || !res.stdoutText.empty())
                parseNmblookup(res.stdoutText, found);
        }

        if (const auto gio = which("gio")) {
            const auto res = runCapture(QString::fromStdString(gio->string()), {QStringLiteral("list"), QStringLiteral("network:///")}, std::nullopt, 3500, true);
            if (res.ok || !res.stdoutText.empty())
                parseGioNetwork(res.stdoutText, found);
        }

        const auto                     smbclient = which("smbclient");
        std::vector<SDiscoveredServer> out;
        out.reserve(found.size());
        std::size_t probed = 0;
        for (auto& [key, srv] : found) {
            if (smbclient && probed < 12) {
                ++probed;
                const std::string target = srv.address.empty() ? srv.server : srv.address;
                const auto        res    = runCapture(QString::fromStdString(smbclient->string()),
                                                      {QStringLiteral("-g"), QStringLiteral("-N"), QStringLiteral("-L"), QString::fromStdString(target)}, std::nullopt, 2500, true);
                if (!res.stdoutText.empty())
                    srv.shares = parseSmbclientShares(res.stdoutText);
            }
            out.push_back(std::move(srv));
        }
        return out;
    }

    SMountResult CNetworkService::mountProfile(const SNetworkProfile& profile, std::optional<std::string_view> password, bool remember) {
        if (const auto existing = findMountPoint(profile))
            return {true, false, existing->string(), {}};

        const auto gio = which("gio");
        if (!gio)
            return {false, false, {}, "gio is not installed"};

        std::string resolvedPw;
        bool        hasExplicitPw = password.has_value() && !password->empty();
        if (hasExplicitPw) {
            resolvedPw = std::string(*password);
        } else if (const auto cached = lookupKeyringPassword(profile)) {
            resolvedPw = *cached;
        }

        const QString uri = QString::fromStdString(buildUri(profile));
        QStringList   args{QStringLiteral("mount")};
        if (resolvedPw.empty() && trimCopy(profile.username).empty())
            args.append(QStringLiteral("--anonymous"));
        args.append(uri);

        std::optional<QByteArray> stdinBuf;
        if (!resolvedPw.empty()) {
            // gio mount prompts sequentially (User/Domain/Password as needed);
            // when URI already embeds user/domain, stdin supplies the password line.
            QByteArray buf = QByteArray::fromStdString(resolvedPw);
            buf.append('\n');
            stdinBuf = std::move(buf);
        }

        const auto res = runCapture(QString::fromStdString(gio->string()), args, stdinBuf ? std::optional<QByteArrayView>(*stdinBuf) : std::nullopt, 15000, true);
        if (res.ok) {
            if (remember && hasExplicitPw)
                (void)storeKeyringPassword(profile, resolvedPw);
            const auto mp = findMountPoint(profile);
            return {true, false, mp ? mp->string() : std::string{}, {}};
        }

        const std::string errLower = toLowerCopy(res.stderrText + " " + res.stdoutText);
        const bool        authFail = errLower.find("permission denied") != std::string::npos || errLower.find("authentication") != std::string::npos ||
            errLower.find("logon failure") != std::string::npos || errLower.find("unauthorized") != std::string::npos || errLower.find("password") != std::string::npos ||
            errLower.find("401") != std::string::npos || errLower.find("mount failed: invalid argument") != std::string::npos;
        if (authFail)
            return {false, true, {}, trimCopy(res.stderrText)};

        // Might already be mounted despite non-zero exit ("Location is already mounted").
        if (const auto mp = findMountPoint(profile))
            return {true, false, mp->string(), {}};

        const std::string errMsg = trimCopy(res.stderrText);
        return {false, false, {}, errMsg.empty() ? "Could not mount network share" : errMsg};
    }

    TResult<void> CNetworkService::unmountProfile(const SNetworkProfile& profile) {
        const auto gio = which("gio");
        if (!gio)
            return std::unexpected(SError::notFound("gio is not installed"));
        const QString uri = QString::fromStdString(buildUri(profile));
        const auto    res = runCapture(QString::fromStdString(gio->string()), {QStringLiteral("mount"), QStringLiteral("-u"), uri}, std::nullopt, 8000, true);
        if (!res.ok) {
            const std::string err = trimCopy(res.stderrText);
            return std::unexpected(SError::io(err.empty() ? "Could not unmount network share" : err));
        }
        return {};
    }

} // namespace loaf
