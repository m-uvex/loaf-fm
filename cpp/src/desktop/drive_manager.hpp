#pragma once

#include "../core/error.hpp"

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace loaf {

    struct SDrive {
        std::string   name;
        std::string   device;
        std::string   disk;
        std::string   mountPoint;
        bool          isMounted   = false;
        bool          isExternal  = false;
        bool          isLocked    = false;
        bool          isEncrypted = false;
        std::string   cryptDevice;
        std::string   fsType;
        std::uint64_t totalBytes = 0;
        std::uint64_t usedBytes  = 0;
        std::uint64_t freeBytes  = 0;
        std::string   totalStr;
        std::string   usedStr;
        std::string   freeStr;
        double        percent = 0.0;
        std::string   model;
        std::string   provider = "block";
        std::string   icon;

        bool          operator==(const SDrive&) const = default;
    };

    class CDriveManager {
      public:
        using UsageFn     = std::function<std::optional<std::pair<std::uint64_t, std::uint64_t>>(std::string_view)>;
        using RemovableFn = std::function<bool(std::string_view)>;

        [[nodiscard]] static std::optional<std::pair<std::uint64_t, std::uint64_t>> statvfsMount(std::string_view mount);
        [[nodiscard]] static std::string                                            mountpointOfJson(std::string_view blockObjectJson);
        [[nodiscard]] static std::vector<SDrive>                                    parseLsblk(std::string_view json, const UsageFn& usage, const RemovableFn& removable);
        [[nodiscard]] static std::vector<SDrive>                                    parseMtpDevices(std::string_view json);
        [[nodiscard]] static std::vector<SDrive>                                    listBlock();
        [[nodiscard]] static std::vector<SDrive>                                    list();
        [[nodiscard]] static std::string                                            udisksObjectPath(std::string_view device);

        [[nodiscard]] static TResult<std::string>                                   mount(std::string_view device);
        [[nodiscard]] static TResult<void>                                          unmount(std::string_view device);
        [[nodiscard]] static TResult<void>                                          eject(std::string_view disk, const std::vector<SDrive>& drives);
        [[nodiscard]] static TResult<std::string>                                   unlock(std::string_view device, std::string_view passphrase);
        [[nodiscard]] static TResult<void>                                          lock(std::string_view device);
        [[nodiscard]] static TResult<void>                                          setLabel(std::string_view device, std::string_view label);
    };

} // namespace loaf
