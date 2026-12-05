#pragma once

#include "../core/error.hpp"

#include <cstdint>
#include <filesystem>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <tuple>
#include <utility>
#include <vector>

namespace loaf {

    enum class ENetworkProtocol {
        Smb,
        Webdav,
    };

    struct SNetworkProfile {
        std::string                    id;
        ENetworkProtocol               protocol = ENetworkProtocol::Smb;
        std::string                    name;
        std::string                    server;
        std::string                    share;
        std::string                    username;
        std::string                    domain;
        std::optional<std::uint16_t>   port;
        bool                           ssl      = true;
        bool                           remember = false;

        [[nodiscard]] std::string      label() const;
        [[nodiscard]] std::string_view protocolStr() const;
        [[nodiscard]] std::string_view protocolDisplayName() const;
        [[nodiscard]] std::string_view protocolIcon() const;
    };

    struct SSmbMountEntry {
        std::string                  server;
        std::string                  share;
        std::string                  user;
        std::string                  domain;
        std::optional<std::uint16_t> port;
    };

    struct SDavMountEntry {
        std::string                  host;
        bool                         ssl = false;
        std::string                  prefix;
        std::string                  user;
        std::optional<std::uint16_t> port;
    };

    struct SDiscoveredServer {
        std::string              server;
        std::string              name;
        std::string              address;
        std::vector<std::string> shares;
        std::string              source;
    };

    struct SMountResult {
        bool        ok           = false;
        bool        authRequired = false;
        std::string mountPoint;
        std::string error;
    };

    class CNetworkService {
      public:
        static constexpr std::string_view                                              kGvfsSchema = "org.gnome.keyring.NetworkPassword";

        [[nodiscard]] static std::pair<std::string_view, std::optional<std::uint16_t>> splitServer(std::string_view value);
        [[nodiscard]] static std::string                                               normalizedServer(std::string_view server);
        [[nodiscard]] static std::string                                               buildUri(const SNetworkProfile& profile);
        [[nodiscard]] static std::vector<std::string>                                  keyringAttributes(const SNetworkProfile& profile);

        [[nodiscard]] static std::optional<SSmbMountEntry>                             parseSmbMountEntry(std::string_view name);
        [[nodiscard]] static std::optional<SDavMountEntry>                             parseDavMountEntry(std::string_view name);
        [[nodiscard]] static std::optional<std::filesystem::path>    parseCifsMountLine(std::string_view line, std::string_view wantHost, std::string_view wantShare);
        [[nodiscard]] static bool                                    remoteMountForPath(const std::filesystem::path& path, std::string_view mountsContent);
        [[nodiscard]] static bool                                    isRemotePath(const std::filesystem::path& path);
        [[nodiscard]] static std::pair<std::uint64_t, std::uint64_t> spaceMetrics(std::uint64_t totalBytes, std::uint64_t availableBytes);
        [[nodiscard]] static std::tuple<std::uint64_t, std::uint64_t, std::uint64_t, double> computeUsage(std::uint64_t totalBytes, std::uint64_t freeBytes);
        [[nodiscard]] static std::optional<std::string>                                      friendlyGvfsMountName(std::string_view mountDir);

        // SMB LAN discovery parsers (smb.rs)
        static void                                          parseAvahiLine(std::string_view line, std::map<std::string, SDiscoveredServer>& found);
        static void                                          parseNmblookup(std::string_view output, std::map<std::string, SDiscoveredServer>& found);
        static void                                          parseGioNetwork(std::string_view output, std::map<std::string, SDiscoveredServer>& found);
        [[nodiscard]] static std::vector<std::string>        parseSmbclientShares(std::string_view output);
        [[nodiscard]] static std::optional<std::string_view> xmlTagText(std::string_view xml, std::string_view tag);
        [[nodiscard]] static std::optional<std::string>      hostFromUrl(std::string_view url);
        static void                                          parseWsDiscoveryResponse(std::string_view xml, std::map<std::string, SDiscoveredServer>& found);

        // Live SMB/WebDAV discovery, mount/unmount & libsecret keyring integration
        [[nodiscard]] static std::optional<std::filesystem::path> findMountPoint(const SNetworkProfile& profile);
        [[nodiscard]] static std::optional<std::string>           lookupKeyringPassword(const SNetworkProfile& profile);
        [[nodiscard]] static bool                                 storeKeyringPassword(const SNetworkProfile& profile, std::string_view password);
        static void                                               clearKeyringPassword(const SNetworkProfile& profile);
        [[nodiscard]] static std::vector<SDiscoveredServer>       discoverSmbServers();
        [[nodiscard]] static SMountResult                         mountProfile(const SNetworkProfile& profile, std::optional<std::string_view> password, bool remember);
        [[nodiscard]] static TResult<void>                        unmountProfile(const SNetworkProfile& profile);
    };

} // namespace loaf
