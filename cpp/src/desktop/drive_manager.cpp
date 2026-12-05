#include "drive_manager.hpp"

#include "../core/message.hpp"
#include "../core/util.hpp"
#include "../fs/file_operation_runner.hpp"
#include "../network/mtp_service.hpp"

#include "qdbusconnection.h"
#include "qdbusmessage.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qvariant.h"

#include <sys/statvfs.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <filesystem>
#include <format>
#include <fstream>
#include <sstream>
#include <unordered_map>

namespace loaf {
    namespace {

        bool sysfsRemovable(std::string_view name) {
            std::error_code ec;
            const auto      block = std::filesystem::path("/sys/class/block") / name;
            const auto      real  = std::filesystem::canonical(block, ec);
            if (!ec && real.string().find("/usb") != std::string::npos)
                return true;

            std::ifstream in(std::filesystem::path("/sys/block") / name / "removable");
            if (!in.is_open())
                return false;
            std::string text;
            std::getline(in, text);
            return trimCopy(text) == "1";
        }

        std::string jsonStr(const QJsonObject& obj, const QString& key) {
            const QJsonValue v = obj.value(key);
            return v.isString() ? v.toString().toStdString() : std::string{};
        }

        bool jsonBool(const QJsonObject& obj, const QString& key) {
            const QJsonValue v = obj.value(key);
            if (v.isBool())
                return v.toBool();
            if (v.isString())
                return v.toString() == QLatin1StringView("1");
            if (v.isDouble()) {
                const double d = v.toDouble();
                return std::isfinite(d) && d == 1.0;
            }
            return false;
        }

        std::uint64_t jsonU64(const QJsonObject& obj, const QString& key) {
            const QJsonValue v = obj.value(key);
            if (v.isDouble()) {
                const double d = v.toDouble();
                if (!std::isfinite(d) || d < 0.0)
                    return 0;
                if (d >= 18446744073709551616.0)
                    return std::numeric_limits<std::uint64_t>::max();
                return static_cast<std::uint64_t>(d);
            }
            return 0;
        }

        std::uint8_t mountpointScore(std::string_view m) {
            if (m == "/")
                return 0;
            if (m == "/home")
                return 1;
            if (m.starts_with("/home/"))
                return 2;
            if (m.starts_with("/media/") || m.starts_with("/run/media/"))
                return 3;
            if (m.starts_with("/mnt/"))
                return 4;
            if (!m.starts_with("/var/") && !m.starts_with("/srv") && !m.starts_with("/root") && !m.starts_with("/nix"))
                return 5;
            return 6;
        }

        std::string mountpointOfObject(const QJsonObject& obj) {
            const QJsonValue mpsVal = obj.value(QStringLiteral("mountpoints"));
            if (mpsVal.isArray()) {
                std::vector<std::string> valid;
                for (const QJsonValue& m : mpsVal.toArray()) {
                    if (m.isString() && !m.toString().isEmpty())
                        valid.push_back(m.toString().toStdString());
                }
                std::ranges::sort(valid, [](const std::string& a, const std::string& b) {
                    const auto sa = mountpointScore(a);
                    const auto sb = mountpointScore(b);
                    if (sa != sb)
                        return sa < sb;
                    if (a.size() != b.size())
                        return a.size() < b.size();
                    return a < b;
                });
                if (!valid.empty())
                    return valid.front();
            }
            return jsonStr(obj, QStringLiteral("mountpoint"));
        }

        struct SWalkCtx {
            std::string                   disk;
            std::string                   model;
            bool                          external = false;
            const CDriveManager::UsageFn* usage    = nullptr;
        };

        void walkBlock(const QJsonObject& obj, const SWalkCtx& ctx, std::string_view crypt, std::vector<SDrive>& out) {
            const std::string name        = jsonStr(obj, QStringLiteral("name"));
            const std::string fstype      = jsonStr(obj, QStringLiteral("fstype"));
            const QJsonValue  childrenVal = obj.value(QStringLiteral("children"));
            const bool        isLuks      = fstype == "crypto_LUKS";

            if (childrenVal.isArray()) {
                const QJsonArray children = childrenVal.toArray();
                if (!isLuks) {
                    for (const QJsonValue& c : children) {
                        if (c.isObject())
                            walkBlock(c.toObject(), ctx, crypt, out);
                    }
                    return;
                }
                const std::string rawPath = jsonStr(obj, QStringLiteral("path"));
                const std::string me      = rawPath.empty() ? ("/dev/" + name) : rawPath;
                for (const QJsonValue& c : children) {
                    if (c.isObject())
                        walkBlock(c.toObject(), ctx, me, out);
                }
                return;
            }

            if (name.empty() || (fstype.empty() && !isLuks) || fstype == "swap")
                return;
            const std::string mount = mountpointOfObject(obj);
            if (mount == "[SWAP]" || mount.starts_with("/boot") || mount == "/nix/store")
                return;

            const std::string   rawPath = jsonStr(obj, QStringLiteral("path"));
            const std::string   path    = rawPath.empty() ? ("/dev/" + name) : rawPath;
            const std::uint64_t size    = jsonU64(obj, QStringLiteral("size"));
            const bool          mounted = !mount.empty();

            std::uint64_t       total = size;
            std::uint64_t       free  = size;
            if (mounted) {
                if (const auto u = (*ctx.usage)(mount)) {
                    total = u->first;
                    free  = u->second;
                } else {
                    total = size;
                    free  = 0;
                }
            }
            const std::uint64_t used = total > free ? total - free : 0;

            const std::string   label = jsonStr(obj, QStringLiteral("label"));
            std::string         display;
            if (!label.empty()) {
                display = SMessage::raw(label).toJsonString();
            } else if (mount == "/") {
                display = SMessage::key(EMessageKey::DriveRoot).toJsonString();
            } else if (mounted) {
                const std::string fname = std::filesystem::path(mount).filename().string();
                display                 = SMessage::raw(fname.empty() ? name : fname).toJsonString();
            } else if (!ctx.model.empty()) {
                display = SMessage::raw(std::format("{} ({})", trimCopy(ctx.model), formatSize(size))).toJsonString();
            } else {
                display = SMessage::key(EMessageKey::DriveVolume).text(formatSize(size)).toJsonString();
            }

            const double pct = (total > 0 && mounted) ? std::round((static_cast<double>(used) / static_cast<double>(total)) * 1000.0) / 10.0 : 0.0;

            out.push_back(SDrive{
                .name        = std::move(display),
                .device      = path,
                .disk        = ctx.disk,
                .mountPoint  = mount,
                .isMounted   = mounted,
                .isExternal  = ctx.external,
                .isLocked    = isLuks,
                .isEncrypted = !crypt.empty(),
                .cryptDevice = std::string(crypt),
                .fsType      = fstype,
                .totalBytes  = total,
                .usedBytes   = used,
                .freeBytes   = free,
                .totalStr    = formatSize(total),
                .usedStr     = formatSize(used),
                .freeStr     = formatSize(free),
                .percent     = pct,
                .model       = ctx.model,
                .provider    = "block",
                .icon        = {},
            });
        }

        void disambiguateDriveNames(std::vector<SDrive>& drives) {
            std::unordered_map<std::string, std::size_t> counts;
            for (const SDrive& d : drives)
                ++counts[d.name];

            for (SDrive& d : drives) {
                if (counts[d.name] <= 1)
                    continue;
                std::string suffix = d.mountPoint;
                if (suffix.empty()) {
                    suffix = std::filesystem::path(d.device).filename().string();
                    if (suffix.empty())
                        suffix = d.device;
                }
                std::string         baseName = d.name;
                const QJsonDocument doc      = QJsonDocument::fromJson(QByteArray::fromStdString(d.name));
                if (doc.isObject() && doc.object().value(QStringLiteral("raw")).isString())
                    baseName = doc.object().value(QStringLiteral("raw")).toString().toStdString();
                d.name = SMessage::raw(std::format("{} ({})", baseName, suffix)).toJsonString();
            }
        }

        std::optional<std::string> hexDecodeString(std::string_view hex) {
            if (hex.empty() || hex.size() % 2 != 0)
                return std::nullopt;
            std::string out;
            out.reserve(hex.size() / 2);
            const auto nibble = [](char c) -> int {
                if (c >= '0' && c <= '9')
                    return c - '0';
                if (c >= 'a' && c <= 'f')
                    return 10 + (c - 'a');
                if (c >= 'A' && c <= 'F')
                    return 10 + (c - 'A');
                return -1;
            };
            for (std::size_t i = 0; i < hex.size(); i += 2) {
                const int hi = nibble(hex[i]);
                const int lo = nibble(hex[i + 1]);
                if (hi < 0 || lo < 0)
                    return std::nullopt;
                out.push_back(static_cast<char>((hi << 4) | lo));
            }
            return out;
        }

        // Validates a root MTP URL of the form "mtp://loaf/<hex(udi)>[/]" matching udi.
        std::optional<std::string> parseMtpRootUrl(std::string_view url, std::string_view expectedUdi) {
            static constexpr std::string_view kPrefix = "mtp://loaf/";
            if (!url.starts_with(kPrefix) || expectedUdi.empty())
                return std::nullopt;
            std::string_view rest = url.substr(kPrefix.size());
            if (rest.ends_with('/'))
                rest.remove_suffix(1);
            if (rest.empty() || rest.find('/') != std::string_view::npos)
                return std::nullopt;
            const auto decoded = hexDecodeString(rest);
            if (!decoded || *decoded != expectedUdi)
                return std::nullopt;
            return std::format("mtp://loaf/{}/", rest);
        }

        TResult<std::string> runUdisks(const std::vector<std::string>& args, std::optional<std::string_view> stdinData) {
            std::string device;
            for (std::size_t i = 0; i + 1 < args.size(); ++i) {
                if (args[i] == "-b") {
                    device = args[i + 1];
                    break;
                }
            }
            if (!device.starts_with("/dev/"))
                return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::DriveErrorBlockOnly).toJsonString()));

            const auto bin = which("udisksctl");
            if (!bin)
                return std::unexpected(SError::notFound(SMessage::key(EMessageKey::DriveErrorUdisksMissing).toJsonString()));

            QStringList qArgs;
            for (const auto& a : args)
                qArgs << QString::fromStdString(a);
            std::optional<QByteArrayView> qStdin;
            if (stdinData)
                qStdin = QByteArrayView(stdinData->data(), static_cast<qsizetype>(stdinData->size()));
            const auto res = runCapture(QString::fromStdString(bin->string()), qArgs, qStdin, 15000, true);
            if (res.ok)
                return res.stdoutText;

            std::string        lastLine;
            std::istringstream ss(res.stderrText);
            std::string        line;
            while (std::getline(ss, line)) {
                const std::string t = trimCopy(line);
                if (!t.empty())
                    lastLine = t;
            }
            if (!lastLine.empty())
                return std::unexpected(SError::io(SMessage::raw(lastLine).toJsonString()));
            return std::unexpected(SError::io(SMessage::key(EMessageKey::DriveErrorUdisksFailed).toJsonString()));
        }

    } // namespace

    std::optional<std::pair<std::uint64_t, std::uint64_t>> CDriveManager::statvfsMount(std::string_view mount) {
        struct statvfs    st{};
        const std::string path(mount);
        if (::statvfs(path.c_str(), &st) != 0)
            return std::nullopt;
        const std::uint64_t frag  = (st.f_frsize > 0) ? static_cast<std::uint64_t>(st.f_frsize) : static_cast<std::uint64_t>(st.f_bsize);
        const std::uint64_t total = static_cast<std::uint64_t>(st.f_blocks) * frag;
        const std::uint64_t free  = static_cast<std::uint64_t>(st.f_bavail) * frag;
        return std::make_pair(total, free);
    }

    std::string CDriveManager::mountpointOfJson(std::string_view blockObjectJson) {
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(blockObjectJson.data(), static_cast<qsizetype>(blockObjectJson.size())));
        if (!doc.isObject())
            return {};
        return mountpointOfObject(doc.object());
    }

    std::vector<SDrive> CDriveManager::parseLsblk(std::string_view json, const UsageFn& usage, const RemovableFn& removable) {
        std::vector<SDrive> out;
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(json.data(), static_cast<qsizetype>(json.size())));
        if (!doc.isObject())
            return out;
        const QJsonValue devsVal = doc.object().value(QStringLiteral("blockdevices"));
        if (!devsVal.isArray())
            return out;

        for (const QJsonValue& devVal : devsVal.toArray()) {
            if (!devVal.isObject())
                continue;
            const QJsonObject d  = devVal.toObject();
            const std::string ty = jsonStr(d, QStringLiteral("type"));
            if (ty == "loop" || (ty == "rom" && !d.contains(QStringLiteral("children")) && jsonStr(d, QStringLiteral("fstype")).empty()))
                continue;

            const std::string name     = jsonStr(d, QStringLiteral("name"));
            const std::string tran     = toLowerCopy(jsonStr(d, QStringLiteral("tran")));
            const bool        external = jsonBool(d, QStringLiteral("rm")) || jsonBool(d, QStringLiteral("hotplug")) || tran == "usb" || tran == "mmc" || tran == "sdio" ||
                tran == "firewire" || tran == "1394" || tran == "memstick" || removable(name);

            const std::string rawPath = jsonStr(d, QStringLiteral("path"));
            SWalkCtx          ctx{
                         .disk     = rawPath.empty() ? ("/dev/" + name) : rawPath,
                         .model    = trimCopy(jsonStr(d, QStringLiteral("model"))),
                         .external = external,
                         .usage    = &usage,
            };
            walkBlock(d, ctx, "", out);
        }

        disambiguateDriveNames(out);
        return out;
    }

    std::vector<SDrive> CDriveManager::parseMtpDevices(std::string_view json) {
        std::vector<SDrive> out;
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(json.data(), static_cast<qsizetype>(json.size())));
        if (!doc.isArray())
            return out;

        for (const QJsonValue& itemVal : doc.array()) {
            if (!itemVal.isObject())
                continue;
            const QJsonObject   item  = itemVal.toObject();
            const std::string   name  = trimCopy(jsonStr(item, QStringLiteral("name")));
            const std::string   url   = jsonStr(item, QStringLiteral("url"));
            const std::string   udi   = jsonStr(item, QStringLiteral("udi"));
            const std::string   model = trimCopy(jsonStr(item, QStringLiteral("model")));
            const std::uint64_t total = jsonU64(item, QStringLiteral("total_bytes"));
            const std::uint64_t free  = jsonU64(item, QStringLiteral("free_bytes"));
            const std::uint64_t used  = total > free ? total - free : 0;
            const double        pct   = total > 0 ? std::round((static_cast<double>(used) / static_cast<double>(total)) * 1000.0) / 10.0 : 0.0;

            const auto          normalizedUrl = parseMtpRootUrl(url, udi);
            if (!normalizedUrl)
                continue;

            out.push_back(SDrive{
                .name        = !name.empty() ? SMessage::raw(name).toJsonString() : SMessage::key(EMessageKey::DriveMtpDevice).toJsonString(),
                .device      = *normalizedUrl,
                .disk        = {},
                .mountPoint  = {},
                .isMounted   = false,
                .isExternal  = true,
                .isLocked    = false,
                .isEncrypted = false,
                .cryptDevice = {},
                .fsType      = "mtp",
                .totalBytes  = total,
                .usedBytes   = used,
                .freeBytes   = free,
                .totalStr    = formatSize(total),
                .usedStr     = formatSize(used),
                .freeStr     = formatSize(free),
                .percent     = pct,
                .model       = model,
                .provider    = "mtp",
                .icon        = "device-mobile",
            });
        }
        return out;
    }

    std::vector<SDrive> CDriveManager::listBlock() {
        const auto lsblk = which("lsblk");
        if (!lsblk)
            return {};
        auto res =
            runCapture(QString::fromStdString(lsblk->string()),
                       {QStringLiteral("-J"), QStringLiteral("-b"), QStringLiteral("-o"), QStringLiteral("NAME,PATH,LABEL,MOUNTPOINTS,FSTYPE,SIZE,RM,HOTPLUG,TRAN,MODEL,TYPE")},
                       std::nullopt, 5000, true);
        if (!res.ok) {
            res =
                runCapture(QString::fromStdString(lsblk->string()),
                           {QStringLiteral("-J"), QStringLiteral("-b"), QStringLiteral("-o"), QStringLiteral("NAME,PATH,LABEL,MOUNTPOINT,FSTYPE,SIZE,RM,HOTPLUG,TRAN,MODEL,TYPE")},
                           std::nullopt, 5000, true);
        }
        if (!res.ok)
            return {};
        return parseLsblk(res.stdoutText, [](std::string_view m) { return statvfsMount(m); }, [](std::string_view n) { return sysfsRemovable(n); });
    }

    std::vector<SDrive> CDriveManager::list() {
        auto drives = listBlock();
        for (const SMtpDevice& dev : CMtpService::listDevices()) {
            const std::uint64_t total = dev.totalBytes;
            const std::uint64_t free  = std::min(dev.freeBytes, total);
            const std::uint64_t used  = total > free ? total - free : 0;
            const double        pct   = total > 0 ? std::round((static_cast<double>(used) / static_cast<double>(total)) * 1000.0) / 10.0 : 0.0;
            drives.push_back(SDrive{
                .name        = SMessage::raw(dev.name).toJsonString(),
                .device      = dev.url,
                .disk        = {},
                .mountPoint  = {},
                .isMounted   = false,
                .isExternal  = true,
                .isLocked    = false,
                .isEncrypted = false,
                .cryptDevice = {},
                .fsType      = "mtp",
                .totalBytes  = total,
                .usedBytes   = used,
                .freeBytes   = free,
                .totalStr    = formatSize(total),
                .usedStr     = formatSize(used),
                .freeStr     = formatSize(free),
                .percent     = pct,
                .model       = dev.name,
                .provider    = "mtp",
                .icon        = "device-mobile",
            });
        }
        return drives;
    }

    std::string CDriveManager::udisksObjectPath(std::string_view device) {
        const std::string base = std::filesystem::path(device).filename().string();
        std::string       escaped;
        for (const char raw : base) {
            const auto c = static_cast<unsigned char>(raw);
            if (std::isalnum(c) != 0)
                escaped.push_back(static_cast<char>(c));
            else
                escaped += std::format("_{:02x}", c);
        }
        return "/org/freedesktop/UDisks2/block_devices/" + escaped;
    }

    TResult<std::string> CDriveManager::mount(std::string_view device) {
        if (auto res = runUdisks({"mount", "-b", std::string(device)}, std::nullopt); !res)
            return std::unexpected(res.error());
        for (const SDrive& d : listBlock()) {
            if (d.device == device && d.isMounted)
                return d.mountPoint;
        }
        return std::unexpected(SError::io(SMessage::key(EMessageKey::DriveErrorNoMountpoint).toJsonString()));
    }

    TResult<void> CDriveManager::unmount(std::string_view device) {
        if (auto res = runUdisks({"unmount", "-b", std::string(device)}, std::nullopt); !res)
            return std::unexpected(res.error());
        return {};
    }

    TResult<void> CDriveManager::eject(std::string_view disk, const std::vector<SDrive>& drives) {
        for (const SDrive& d : drives) {
            if (d.disk == disk && d.isMounted) {
                if (auto res = unmount(d.device); !res)
                    return std::unexpected(res.error());
            }
        }
        for (const SDrive& d : drives) {
            if (d.disk == disk && d.isEncrypted) {
                if (auto res = lock(d.cryptDevice); !res)
                    return std::unexpected(res.error());
            }
        }
        CFileOperationRunner::syncFilesystem("/");
        if (auto res = runUdisks({"power-off", "-b", std::string(disk)}, std::nullopt); !res)
            return std::unexpected(res.error());
        return {};
    }

    TResult<std::string> CDriveManager::unlock(std::string_view device, std::string_view passphrase) {
        const auto out = runUdisks({"unlock", "-b", std::string(device), "--key-file", "/dev/stdin"}, passphrase);
        if (!out)
            return std::unexpected(out.error());
        std::string trimmed = trimCopy(*out);
        if (const std::size_t pos = trimmed.rfind(" as "); pos != std::string::npos)
            trimmed = trimmed.substr(pos + 4);
        while (!trimmed.empty() && trimmed.back() == '.')
            trimmed.pop_back();
        return trimmed;
    }

    TResult<void> CDriveManager::lock(std::string_view device) {
        if (auto res = runUdisks({"lock", "-b", std::string(device)}, std::nullopt); !res)
            return std::unexpected(res.error());
        return {};
    }

    TResult<void> CDriveManager::setLabel(std::string_view device, std::string_view label) {
        if (!device.starts_with("/dev/"))
            return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::DriveErrorRenameBlockOnly).toJsonString()));

        QDBusMessage msg = QDBusMessage::createMethodCall(QStringLiteral("org.freedesktop.UDisks2"), QString::fromStdString(udisksObjectPath(device)),
                                                          QStringLiteral("org.freedesktop.UDisks2.Filesystem"), QStringLiteral("SetLabel"));
        msg << QString::fromUtf8(label.data(), static_cast<qsizetype>(label.size())) << QVariantMap{};

        const QDBusMessage reply = QDBusConnection::systemBus().call(msg);
        if (reply.type() == QDBusMessage::ErrorMessage) {
            const QString errMsg = reply.errorMessage().trimmed();
            if (!errMsg.isEmpty())
                return std::unexpected(SError::io(SMessage::raw(errMsg.toStdString()).toJsonString()));
            return std::unexpected(SError::io(SMessage::key(EMessageKey::DriveErrorRenameFailed).toJsonString()));
        }
        return {};
    }

} // namespace loaf
