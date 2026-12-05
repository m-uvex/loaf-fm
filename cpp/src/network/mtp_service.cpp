#include "mtp_service.hpp"

#include "../core/message.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qstring.h"

#include <cctype>
#include <format>
#include <unordered_set>

namespace loaf {
    namespace {

        bool isValidComponent(std::string_view name) {
            return !name.empty() && name != "." && name != ".." && name.find('/') == std::string_view::npos && name.find('\0') == std::string_view::npos;
        }

        int hexNibble(char c) {
            if (c >= '0' && c <= '9')
                return c - '0';
            if (c >= 'a' && c <= 'f')
                return 10 + (c - 'a');
            if (c >= 'A' && c <= 'F')
                return 10 + (c - 'A');
            return -1;
        }

        std::string toLowerCopy(std::string_view s) {
            std::string out(s);
            for (char& c : out)
                c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            return out;
        }

    } // namespace

    std::string CMtpService::hexEncode(std::string_view bytes) {
        static constexpr char kHex[] = "0123456789abcdef";
        std::string           out;
        out.reserve(bytes.size() * 2);
        for (const char raw : bytes) {
            const auto b = static_cast<unsigned char>(raw);
            out.push_back(kHex[(b >> 4U) & 0x0FU]);
            out.push_back(kHex[b & 0x0FU]);
        }
        return out;
    }

    std::optional<std::string> CMtpService::hexDecode(std::string_view hex) {
        if (hex.empty() || (hex.size() & 1U) != 0U)
            return std::nullopt;
        std::string out;
        out.reserve(hex.size() / 2);
        for (std::size_t i = 0; i < hex.size(); i += 2) {
            const int hi = hexNibble(hex[i]);
            const int lo = hexNibble(hex[i + 1]);
            if (hi < 0 || lo < 0)
                return std::nullopt;
            out.push_back(static_cast<char>((hi << 4) | lo));
        }
        return out;
    }

    std::string CMtpService::percentEncode(std::string_view s) {
        std::string out;
        out.reserve(s.size());
        for (const char raw : s) {
            const auto b = static_cast<unsigned char>(raw);
            if (std::isalnum(b) != 0 || b == '-' || b == '.' || b == '_' || b == '~')
                out.push_back(static_cast<char>(b));
            else
                out += std::format("%{:02X}", b);
        }
        return out;
    }

    std::optional<std::string> CMtpService::percentDecode(std::string_view s) {
        std::string out;
        out.reserve(s.size());
        for (std::size_t i = 0; i < s.size();) {
            if (s[i] == '%') {
                if (i + 2 >= s.size())
                    return std::nullopt;
                const int hi = hexNibble(s[i + 1]);
                const int lo = hexNibble(s[i + 2]);
                if (hi < 0 || lo < 0)
                    return std::nullopt;
                out.push_back(static_cast<char>((hi << 4) | lo));
                i += 3;
            } else {
                out.push_back(s[i]);
                ++i;
            }
        }
        return out;
    }

    std::optional<SMtpLocation> SMtpLocation::parse(std::string_view input) {
        if (!input.starts_with("mtp://"))
            return std::nullopt;
        std::string_view rest = input.substr(6);
        if (rest.starts_with("loaf/"))
            rest.remove_prefix(5);

        const std::size_t slashCount = static_cast<std::size_t>(std::count(rest.begin(), rest.end(), '/'));
        if (rest.ends_with('/') && slashCount == 1)
            rest.remove_suffix(1);
        if (rest.empty() || rest.find('?') != std::string_view::npos || rest.find('#') != std::string_view::npos)
            return std::nullopt;

        std::vector<std::string_view> parts;
        std::size_t                   start = 0;
        while (start <= rest.size()) {
            std::size_t slash = rest.find('/', start);
            if (slash == std::string_view::npos)
                slash = rest.size();
            parts.push_back(rest.substr(start, slash - start));
            if (slash == rest.size())
                break;
            start = slash + 1;
        }
        if (parts.empty())
            return std::nullopt;

        const std::string_view udiHex = parts[0];
        if (udiHex.empty())
            return std::nullopt;
        for (const char c : udiHex) {
            if (c >= 'A' && c <= 'Z')
                return std::nullopt;
        }
        const auto udi = CMtpService::hexDecode(udiHex);
        if (!udi || !udi->starts_with('/') || udi->find('\0') != std::string::npos)
            return std::nullopt;

        if (parts.size() == 1)
            return SMtpLocation{*udi, std::nullopt, {}};

        const auto storage = CMtpService::percentDecode(parts[1]);
        if (!storage || !isValidComponent(*storage))
            return std::nullopt;

        std::vector<std::string> dirs;
        for (std::size_t i = 2; i < parts.size(); ++i) {
            const auto dir = CMtpService::percentDecode(parts[i]);
            if (!dir || !isValidComponent(*dir))
                return std::nullopt;
            dirs.push_back(*dir);
        }

        return SMtpLocation{*udi, *storage, std::move(dirs)};
    }

    std::string SMtpLocation::url() const {
        std::string out = "mtp://loaf/" + CMtpService::hexEncode(udi);
        if (storage) {
            out.push_back('/');
            out += CMtpService::percentEncode(*storage);
            for (const std::string& d : dirs) {
                out.push_back('/');
                out += CMtpService::percentEncode(d);
            }
        } else {
            out.push_back('/');
        }
        return out;
    }

    bool SMtpLocation::isRoot() const {
        return !storage.has_value() && dirs.empty();
    }

    std::optional<SMtpLocation> SMtpLocation::parent() const {
        if (!dirs.empty()) {
            auto nextDirs = dirs;
            nextDirs.pop_back();
            return SMtpLocation{udi, storage, std::move(nextDirs)};
        }
        if (storage)
            return SMtpLocation{udi, std::nullopt, {}};
        return std::nullopt;
    }

    std::string SMtpLocation::title() const {
        if (!dirs.empty())
            return dirs.back();
        if (storage)
            return *storage;
        return "Phone";
    }

    std::string SMtpLocation::rootUrl() const {
        return "mtp://loaf/" + CMtpService::hexEncode(udi) + "/";
    }

    std::vector<std::pair<std::string, std::string>> SMtpLocation::breadcrumbs() const {
        std::vector<std::pair<std::string, std::string>> crumbs;
        const std::string                                rootU = rootUrl();
        crumbs.emplace_back("Phone", rootU);
        if (storage) {
            std::string cur = rootU + CMtpService::percentEncode(*storage);
            crumbs.emplace_back(*storage, cur);
            for (const std::string& d : dirs) {
                cur += "/" + CMtpService::percentEncode(d);
                crumbs.emplace_back(d, cur);
            }
        }
        return crumbs;
    }

    std::optional<SMtpLocation> SMtpLocation::child(std::string_view name) const {
        if (!isValidComponent(name))
            return std::nullopt;
        if (!storage)
            return SMtpLocation{udi, std::string(name), {}};
        auto nextDirs = dirs;
        nextDirs.emplace_back(name);
        return SMtpLocation{udi, storage, std::move(nextDirs)};
    }

    TResult<std::vector<SFileEntry>> CMtpService::decodeEntries(const SMtpLocation& location, std::string_view json) {
        QJsonParseError     err{};
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(json.data(), static_cast<qsizetype>(json.size())), &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject()) {
            return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::MtpErrorParseResponse).text(err.errorString().toStdString()).toJsonString()));
        }
        const QJsonObject root = doc.object();
        if (const QJsonValue errVal = root.value(QStringLiteral("error")); errVal.isString() && !errVal.toString().isEmpty())
            return std::unexpected(SError::io(errVal.toString().toStdString()));

        const QJsonValue entriesVal = root.value(QStringLiteral("entries"));
        if (!entriesVal.isArray())
            return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::MtpErrorMissingEntries).toJsonString()));

        std::vector<SFileEntry>         out;
        std::unordered_set<std::string> names;
        for (const QJsonValue& v : entriesVal.toArray()) {
            if (!v.isObject())
                continue;
            const QJsonObject item = v.toObject();
            const std::string name = item.value(QStringLiteral("name")).toString().toStdString();
            if (!isValidComponent(name) || !names.insert(name).second)
                return std::unexpected(SError::invalidArgument(SMessage::key(EMessageKey::MtpErrorInvalidFilename).toJsonString()));
            const auto childLoc = location.child(name);
            if (!childLoc)
                continue;
            const bool   isDir      = item.value(QStringLiteral("is_dir")).toBool(false);
            const auto   classified = CDirectoryScanner::classify(name, isDir);
            const double rawSize    = item.value(QStringLiteral("size")).toDouble(0.0);
            const double rawMod     = item.value(QStringLiteral("modified")).toDouble(0.0);
            out.push_back(SFileEntry{
                .name        = name,
                .nameLower   = toLowerCopy(name),
                .path        = childLoc->url(),
                .isDir       = isDir,
                .isSymlink   = false,
                .isHidden    = name.starts_with('.'),
                .size        = (std::isfinite(rawSize) && rawSize >= 0.0 && rawSize < 18446744073709551616.0) ? static_cast<std::uint64_t>(rawSize) : 0ULL,
                .modified    = (std::isfinite(rawMod) && rawMod >= -9223372036854775808.0 && rawMod < 9223372036854775808.0) ? static_cast<std::int64_t>(rawMod) : 0LL,
                .icon        = classified.icon,
                .systemIcon  = classified.systemIcon,
                .category    = classified.category,
                .thumbable   = false,
                .detail      = "MTP",
                .displayName = name,
            });
        }
        return out;
    }

    TResult<SMtpStatResponse> CMtpService::decodeStatResponse(std::string_view json) {
        QJsonParseError     err{};
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(json.data(), static_cast<qsizetype>(json.size())), &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject())
            return std::unexpected(SError::invalidArgument(err.errorString().toStdString()));

        const QJsonObject obj = doc.object();
        SMtpStatResponse  resp;
        if (obj.value(QStringLiteral("exists")).isBool())
            resp.exists = obj.value(QStringLiteral("exists")).toBool();
        if (obj.value(QStringLiteral("name")).isString())
            resp.name = obj.value(QStringLiteral("name")).toString().toStdString();
        if (obj.value(QStringLiteral("is_dir")).isBool())
            resp.isDir = obj.value(QStringLiteral("is_dir")).toBool();
        if (obj.value(QStringLiteral("size")).isDouble()) {
            const double d = obj.value(QStringLiteral("size")).toDouble();
            if (std::isfinite(d) && d >= 0.0 && d < 18446744073709551616.0)
                resp.size = static_cast<std::uint64_t>(d);
        }
        if (obj.value(QStringLiteral("modified")).isDouble()) {
            const double d = obj.value(QStringLiteral("modified")).toDouble();
            if (std::isfinite(d) && d >= -9223372036854775808.0 && d < 9223372036854775808.0)
                resp.modified = static_cast<std::int64_t>(d);
        }
        if (obj.value(QStringLiteral("error")).isString())
            resp.error = obj.value(QStringLiteral("error")).toString().toStdString();
        return resp;
    }

    std::pair<std::string_view, std::string_view> CMtpService::splitName(std::string_view name) {
        const std::size_t dot = name.rfind('.');
        if (dot != std::string_view::npos && dot > 0 && dot + 1 < name.size())
            return {name.substr(0, dot), name.substr(dot + 1)};
        return {name, {}};
    }

    std::string CMtpService::sanitizeFilename(std::string_view name) {
        const QString q = QString::fromUtf8(name.data(), static_cast<qsizetype>(name.size()));
        QString       out;
        out.reserve(q.size());
        for (const QChar c : q) {
            if (c.isLetterOrNumber() || c == QLatin1Char('.') || c == QLatin1Char('-') || c == QLatin1Char('_'))
                out.append(c);
            else
                out.append(QLatin1Char('_'));
        }
        const std::string res = out.toStdString();
        if (res.empty() || res == "." || res == "..")
            return "file";
        return res;
    }

    std::string CMtpService::findUniqueLocalName(const std::filesystem::path& dir, std::string_view originalName) {
        std::error_code ec;
        const auto      exists = [&](const std::string& candidate) {
            const auto st = std::filesystem::symlink_status(dir / candidate, ec);
            return !ec && st.type() != std::filesystem::file_type::not_found;
        };
        std::string base(originalName);
        if (!exists(base))
            return base;
        const auto [stem, ext] = splitName(originalName);
        for (std::uint64_t counter = 1;; ++counter) {
            const std::string candidate = ext.empty() ? std::format("{} ({})", stem, counter) : std::format("{} ({}).{}", stem, counter, ext);
            if (!exists(candidate))
                return candidate;
        }
    }

} // namespace loaf
