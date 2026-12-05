#include "portal_service.hpp"

#include "native_bridge.hpp"

#include "qcoreapplication.h"
#include "qdbusconnection.h"
#include "qdbusmetatype.h"
#include "qguiapplication.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qloggingcategory.h"
#include "qmimedatabase.h"
#include "qtimer.h"
#include "qwindow.h"

#include <algorithm>
#include <cctype>
#include <format>

namespace loaf {

    Q_LOGGING_CATEGORY(lcPortal, "loaf.portal")

    namespace portal {
        namespace {

            std::string toLowerCopy(std::string_view input) {
                std::string out(input);
                for (char& c : out)
                    c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
                return out;
            }

            std::string normalizeGlob(std::string_view pattern) {
                std::string out;
                out.reserve(pattern.size());
                for (std::size_t i = 0; i < pattern.size(); ++i) {
                    if (pattern[i] == '\\' && i + 1 < pattern.size() && pattern[i + 1] == '.') {
                        out.push_back('.');
                        ++i;
                    } else {
                        out.push_back(pattern[i]);
                    }
                }
                if (out.starts_with(".*"))
                    out = "*" + out.substr(2);
                if (out == "*.*")
                    out = "*";
                return out;
            }

            std::optional<std::string> globExtension(std::string_view pattern) {
                if (!pattern.starts_with("*."))
                    return std::nullopt;
                const std::string_view rest = pattern.substr(2);
                if (rest.empty())
                    return std::nullopt;

                std::string suffix;
                suffix.reserve(rest.size());
                for (std::size_t i = 0; i < rest.size(); ++i) {
                    const char ch = rest[i];
                    if (ch == '*' || ch == '?' || ch == '/' || ch == '\0' || ch == ']')
                        return std::nullopt;
                    if (ch == '[') {
                        std::optional<char> classChar;
                        bool                closed = false;
                        for (++i; i < rest.size(); ++i) {
                            const char c = rest[i];
                            if (c == ']') {
                                closed = true;
                                break;
                            }
                            if (c == '!' || c == '^' || c == '-' || c == '*' || c == '?' || c == '/' || c == '\0')
                                return std::nullopt;
                            if (!classChar)
                                classChar = c;
                            else if (*classChar != c)
                                return std::nullopt;
                        }
                        if (!closed || !classChar)
                            return std::nullopt;
                        suffix.push_back(*classChar);
                    } else {
                        suffix.push_back(ch);
                    }
                }
                if (suffix.empty() || suffix.front() == '.' || suffix.back() == '.')
                    return std::nullopt;
                return "." + suffix;
            }

            std::optional<std::string> jsonOptString(const QJsonObject& obj, const QString& key) {
                const QJsonValue v = obj.value(key);
                if (!v.isString())
                    return std::nullopt;
                return v.toString().toStdString();
            }

            TResult<std::string> optionalPathField(const QJsonObject& obj, std::string_view key) {
                const auto val = jsonOptString(obj, QString::fromUtf8(key.data(), static_cast<qsizetype>(key.size())));
                if (!val)
                    return std::string{};
                if (val->find('\0') != std::string::npos)
                    return std::unexpected(SError::invalidArgument(std::format("{} contains a NUL byte", key)));
                if (!val->empty() && !val->starts_with('/'))
                    return std::unexpected(SError::invalidArgument(std::format("{} is not an absolute path", key)));
                return *val;
            }

            TResult<std::string> plainStringField(const QJsonObject& obj, std::string_view key) {
                const auto val = jsonOptString(obj, QString::fromUtf8(key.data(), static_cast<qsizetype>(key.size())));
                if (!val)
                    return std::string{};
                if (val->find('\0') != std::string::npos)
                    return std::unexpected(SError::invalidArgument(std::format("{} contains a NUL byte", key)));
                return *val;
            }

            TResult<void> validateFileName(std::string_view name, std::string_view field) {
                if (name.empty())
                    return {};
                if (name.find('/') != std::string_view::npos || name.find('\0') != std::string_view::npos)
                    return std::unexpected(SError::invalidArgument(std::format("{} must be a plain file name", field)));
                if (name == "." || name == "..")
                    return std::unexpected(SError::invalidArgument(std::format("{} must not be '.' or '..'", field)));
                return {};
            }

            QJsonArray normalizeFilterList(const QJsonObject& root) {
                QJsonArray       out;
                const QJsonValue val = root.value(QStringLiteral("filters"));
                if (!val.isArray())
                    return out;
                for (const QJsonValue& entry : val.toArray()) {
                    const auto parsed = SFilter::fromJson(entry);
                    if (!parsed || !entry.isObject())
                        continue;
                    QJsonObject              obj         = entry.toObject();
                    std::vector<std::string> exts        = parsed->extensions();
                    const QJsonValue         mimeExtsVal = obj.take(QStringLiteral("mime_extensions"));
                    if (mimeExtsVal.isArray()) {
                        for (const QJsonValue& m : mimeExtsVal.toArray()) {
                            if (!m.isString())
                                continue;
                            const std::string ext = toLowerCopy(m.toString().toStdString());
                            if (ext.starts_with('.') && ext.size() > 1 && ext.find('/') == std::string::npos && ext.find('\0') == std::string::npos &&
                                std::ranges::find(exts, ext) == exts.end()) {
                                exts.push_back(ext);
                            }
                        }
                    }
                    QJsonArray extArr;
                    for (const std::string& e : exts)
                        extArr.append(QString::fromStdString(e));
                    obj.insert(QStringLiteral("extensions"), extArr);
                    out.append(obj);
                }
                return out;
            }

            QJsonValue normalizeCurrentFilter(const QJsonObject& root) {
                const QJsonValue filter = root.value(QStringLiteral("current_filter"));
                if (!SFilter::fromJson(filter))
                    return QJsonValue::Null;
                return filter;
            }

            QJsonArray normalizeChoiceList(const QJsonObject& root) {
                QJsonArray       out;
                const QJsonValue val = root.value(QStringLiteral("choices"));
                if (!val.isArray())
                    return out;
                for (const QJsonValue& entry : val.toArray()) {
                    if (!entry.isObject())
                        continue;
                    const QJsonObject obj = entry.toObject();
                    if (!obj.value(QStringLiteral("label")).isString() || !obj.value(QStringLiteral("id")).isString() || !obj.value(QStringLiteral("selected")).isString() ||
                        !obj.value(QStringLiteral("values")).isArray())
                        continue;
                    bool valuesOk = true;
                    for (const QJsonValue& v : obj.value(QStringLiteral("values")).toArray()) {
                        if (!v.isObject() || !v.toObject().value(QStringLiteral("id")).isString() || !v.toObject().value(QStringLiteral("label")).isString()) {
                            valuesOk = false;
                            break;
                        }
                    }
                    if (valuesOk)
                        out.append(obj);
                }
                return out;
            }

        } // namespace

        SFilterPattern SFilterPattern::create(EFilterKind kind, std::string_view pattern) {
            if (kind == EFilterKind::Glob)
                return {kind, toLowerCopy(normalizeGlob(pattern))};
            return {kind, std::string(pattern)};
        }

        std::optional<SFilter> SFilter::fromJson(const QJsonValue& value) {
            if (!value.isObject())
                return std::nullopt;
            const QJsonObject obj     = value.toObject();
            const QJsonValue  nameVal = obj.value(QStringLiteral("name"));
            const QJsonValue  patsVal = obj.value(QStringLiteral("patterns"));
            if (!nameVal.isString() || !patsVal.isArray())
                return std::nullopt;

            std::vector<SFilterPattern> patterns;
            for (const QJsonValue& entryVal : patsVal.toArray()) {
                if (!entryVal.isArray())
                    return std::nullopt;
                const QJsonArray entry = entryVal.toArray();
                if (entry.size() < 2 || !entry.at(0).isString() || !entry.at(1).isString())
                    return std::nullopt;
                const QString kindStr = entry.at(0).toString();
                EFilterKind   kind    = EFilterKind::Glob;
                if (kindStr == QLatin1StringView("glob"))
                    kind = EFilterKind::Glob;
                else if (kindStr == QLatin1StringView("mime"))
                    kind = EFilterKind::MimeType;
                else
                    return std::nullopt;
                patterns.push_back(SFilterPattern::create(kind, entry.at(1).toString().toStdString()));
            }
            return SFilter{nameVal.toString().toStdString(), std::move(patterns)};
        }

        std::optional<SFilter> SFilter::parse(std::string_view json) {
            if (json.empty())
                return std::nullopt;
            QJsonParseError     err{};
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(json.data(), static_cast<qsizetype>(json.size())), &err);
            if (err.error != QJsonParseError::NoError || !doc.isObject())
                return std::nullopt;
            return fromJson(doc.object());
        }

        bool globMatch(std::string_view pattern, std::string_view text) {
            std::size_t pi    = 0;
            std::size_t ti    = 0;
            std::size_t starP = std::string_view::npos;
            std::size_t starT = 0;
            while (ti < text.size()) {
                if (pi < pattern.size() && pattern[pi] == '*') {
                    starP = pi++;
                    starT = ti;
                } else if (pi < pattern.size() && pattern[pi] == '?') {
                    ++pi;
                    ++ti;
                } else if (pi < pattern.size() && pattern[pi] == '[') {
                    const std::size_t close = pattern.find(']', pi + 1);
                    if (close == std::string_view::npos) {
                        if (pattern[pi] == text[ti]) {
                            ++pi;
                            ++ti;
                        } else if (starP != std::string_view::npos) {
                            pi = starP + 1;
                            ti = ++starT;
                        } else {
                            return false;
                        }
                    } else {
                        std::size_t idx    = pi + 1;
                        bool        negate = false;
                        if (idx < close && (pattern[idx] == '!' || pattern[idx] == '^')) {
                            negate = true;
                            ++idx;
                        }
                        bool matched = false;
                        while (idx < close) {
                            if (idx + 2 < close && pattern[idx + 1] == '-') {
                                if (text[ti] >= pattern[idx] && text[ti] <= pattern[idx + 2])
                                    matched = true;
                                idx += 3;
                            } else {
                                if (text[ti] == pattern[idx])
                                    matched = true;
                                ++idx;
                            }
                        }
                        if (negate)
                            matched = !matched;
                        if (matched) {
                            pi = close + 1;
                            ++ti;
                        } else if (starP != std::string_view::npos) {
                            pi = starP + 1;
                            ti = ++starT;
                        } else {
                            return false;
                        }
                    }
                } else if (pi < pattern.size() && pattern[pi] == text[ti]) {
                    ++pi;
                    ++ti;
                } else if (starP != std::string_view::npos) {
                    pi = starP + 1;
                    ti = ++starT;
                } else {
                    return false;
                }
            }
            while (pi < pattern.size() && pattern[pi] == '*')
                ++pi;
            return pi == pattern.size();
        }

        bool SFilter::matches(std::string_view fileName, const std::function<bool(std::string_view, const SFilter&)>& mimeMatches) const {
            if (patterns.empty())
                return true;
            const std::string lowered = toLowerCopy(fileName);
            for (const SFilterPattern& p : patterns) {
                if (p.kind == EFilterKind::Glob && globMatch(p.pattern, lowered))
                    return true;
            }
            const bool hasMime = std::ranges::any_of(patterns, [](const SFilterPattern& p) { return p.kind == EFilterKind::MimeType; });
            return hasMime && mimeMatches(fileName, *this);
        }

        bool SFilter::isCatchAll() const {
            return patterns.empty() || std::ranges::all_of(patterns, [](const SFilterPattern& p) { return p.kind == EFilterKind::Glob && p.pattern == "*"; });
        }

        std::vector<std::string> SFilter::extensions() const {
            std::vector<std::string> out;
            for (const SFilterPattern& p : patterns) {
                if (p.kind != EFilterKind::Glob)
                    continue;
                if (auto ext = globExtension(p.pattern)) {
                    if (std::ranges::find(out, *ext) == out.end())
                        out.push_back(std::move(*ext));
                }
            }
            return out;
        }

        std::string pathToFileUri(const std::filesystem::path& path) {
            const std::string bytes = path.native();
            std::string       uri;
            uri.reserve(bytes.size() + 7);
            uri += "file://";
            for (const char raw : bytes) {
                const auto b = static_cast<unsigned char>(raw);
                if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '-' || b == '.' || b == '_' || b == '~' || b == '/') {
                    uri.push_back(static_cast<char>(b));
                } else {
                    uri += std::format("%{:02X}", b);
                }
            }
            return uri;
        }

        std::optional<std::filesystem::path> fileUriToPath(std::string_view uri) {
            if (!uri.starts_with("file://"))
                return std::nullopt;
            std::string_view rest = uri.substr(7);
            if (rest.starts_with("localhost/"))
                rest.remove_prefix(9);
            if (!rest.starts_with('/'))
                return std::nullopt;

            const auto hexVal = [](char c) -> int {
                if (c >= '0' && c <= '9')
                    return c - '0';
                if (c >= 'a' && c <= 'f')
                    return 10 + (c - 'a');
                if (c >= 'A' && c <= 'F')
                    return 10 + (c - 'A');
                return -1;
            };

            std::string out;
            out.reserve(rest.size());
            for (std::size_t i = 0; i < rest.size();) {
                if (rest[i] == '%' && i + 2 < rest.size()) {
                    const int hi = hexVal(rest[i + 1]);
                    const int lo = hexVal(rest[i + 2]);
                    if (hi >= 0 && lo >= 0) {
                        const int decoded = (hi << 4) | lo;
                        if (decoded == 0)
                            return std::nullopt;
                        out.push_back(static_cast<char>(decoded));
                        i += 3;
                        continue;
                    }
                }
                if (rest[i] == '\0')
                    return std::nullopt;
                out.push_back(rest[i]);
                ++i;
            }
            std::filesystem::path p(out);
            if (p.is_absolute())
                return p;
            return std::nullopt;
        }

        bool isValidDbusRequestHandle(std::string_view handle) {
            constexpr std::string_view kPrefix = "/org/freedesktop/portal/desktop/request/";
            if (!handle.starts_with(kPrefix) || handle.size() <= kPrefix.size() || handle.back() == '/')
                return false;
            const std::string_view tail      = handle.substr(kPrefix.size());
            int                    segments  = 1;
            bool                   prevSlash = true;
            for (const char ch : tail) {
                if (ch == '/') {
                    if (prevSlash)
                        return false;
                    prevSlash = true;
                    ++segments;
                    continue;
                }
                prevSlash         = false;
                const bool okChar = (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_';
                if (!okChar)
                    return false;
            }
            return segments >= 2;
        }

        TResult<QJsonObject> normalizeRequest(std::string_view rawJson) {
            QJsonParseError     err{};
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(rawJson.data(), static_cast<qsizetype>(rawJson.size())), &err);
            if (err.error != QJsonParseError::NoError || !doc.isObject())
                return std::unexpected(SError::invalidArgument("malformed request: " + err.errorString().toStdString()));

            const QJsonObject value   = doc.object();
            const auto        kindOpt = jsonOptString(value, QStringLiteral("kind"));
            if (!kindOpt)
                return std::unexpected(SError::invalidArgument("request kind is missing"));
            const std::string& kind = *kindOpt;
            if (kind != "open" && kind != "save" && kind != "save-files")
                return std::unexpected(SError::invalidArgument(std::format("unknown request kind '{}'", kind)));

            const auto handle = plainStringField(value, "handle");
            if (!handle)
                return std::unexpected(handle.error());
            if (!handle->starts_with('/'))
                return std::unexpected(SError::invalidArgument("request handle is not an object path"));

            std::string currentFile;
            if (kind == "save") {
                const auto cf = optionalPathField(value, "current_file");
                if (!cf)
                    return std::unexpected(cf.error());
                currentFile = *cf;
            }
            const auto currentFolderRes = optionalPathField(value, "current_folder");
            if (!currentFolderRes)
                return std::unexpected(currentFolderRes.error());
            const std::string& currentFolder = *currentFolderRes;

            std::string        startFolder;
            if (!currentFolder.empty()) {
                startFolder = currentFolder;
            } else if (const std::size_t slash = currentFile.rfind('/'); slash != std::string::npos) {
                startFolder = currentFile.substr(0, slash);
            }

            std::string currentName;
            if (kind == "save") {
                currentName = jsonOptString(value, QStringLiteral("current_name")).value_or("");
                if (currentName.empty() && !currentFile.empty()) {
                    const std::size_t slash = currentFile.rfind('/');
                    currentName             = slash == std::string::npos ? currentFile : currentFile.substr(slash + 1);
                }
            }
            if (auto res = validateFileName(currentName, "current_name"); !res)
                return std::unexpected(res.error());

            QJsonArray filesArr;
            if (kind == "save-files") {
                const QJsonValue listVal = value.value(QStringLiteral("files"));
                if (!listVal.isArray())
                    return std::unexpected(SError::invalidArgument("save-files requests need a 'files' list"));
                for (const QJsonValue& entry : listVal.toArray()) {
                    if (!entry.isString())
                        return std::unexpected(SError::invalidArgument("files entries must be file names"));
                    const std::string name = entry.toString().toStdString();
                    if (auto res = validateFileName(name, "files"); !res)
                        return std::unexpected(res.error());
                    filesArr.append(QString::fromStdString(name));
                }
            }

            const QJsonArray filters        = normalizeFilterList(value);
            bool             appHasCatchAll = false;
            for (const QJsonValue& f : filters) {
                if (const auto parsed = SFilter::fromJson(f); parsed && parsed->isCatchAll()) {
                    appHasCatchAll = true;
                    break;
                }
            }

            QJsonObject spec;
            spec.insert(QStringLiteral("kind"), QString::fromStdString(kind));
            spec.insert(QStringLiteral("handle"), QString::fromStdString(*handle));
            spec.insert(QStringLiteral("app_id"), QString::fromStdString(jsonOptString(value, QStringLiteral("app_id")).value_or("")));
            spec.insert(QStringLiteral("parent_window"), QString::fromStdString(jsonOptString(value, QStringLiteral("parent_window")).value_or("")));
            spec.insert(QStringLiteral("title"), QString::fromStdString(jsonOptString(value, QStringLiteral("title")).value_or("")));
            spec.insert(QStringLiteral("accept_label"), QString::fromStdString(jsonOptString(value, QStringLiteral("accept_label")).value_or("")));
            spec.insert(QStringLiteral("modal"), value.value(QStringLiteral("modal")).toBool(true));
            spec.insert(QStringLiteral("multiple"), kind == "open" && value.value(QStringLiteral("multiple")).toBool(false));
            spec.insert(QStringLiteral("directory"), kind == "open" && value.value(QStringLiteral("directory")).toBool(false));
            spec.insert(QStringLiteral("start_folder"), QString::fromStdString(startFolder));
            spec.insert(QStringLiteral("current_name"), QString::fromStdString(currentName));
            spec.insert(QStringLiteral("current_file"), QString::fromStdString(currentFile));
            spec.insert(QStringLiteral("files"), filesArr);
            spec.insert(QStringLiteral("filters"), filters);
            spec.insert(QStringLiteral("app_has_catch_all"), appHasCatchAll);
            spec.insert(QStringLiteral("current_filter"), normalizeCurrentFilter(value));
            spec.insert(QStringLiteral("choices"), normalizeChoiceList(value));
            return spec;
        }

        std::string normalizeRequestJson(std::string_view rawJson) {
            const auto  normalized = normalizeRequest(rawJson);
            QJsonObject envelope;
            if (normalized) {
                envelope.insert(QStringLiteral("ok"), true);
                envelope.insert(QStringLiteral("spec"), *normalized);
            } else {
                envelope.insert(QStringLiteral("ok"), false);
                envelope.insert(QStringLiteral("error"), QString::fromStdString(normalized.error().message));
            }
            return QJsonDocument(envelope).toJson(QJsonDocument::Compact).toStdString();
        }

    } // namespace portal

    namespace {

        void sendReply(const QDBusMessage& message, uint response, const QVariantMap& results) {
            QDBusMessage reply = message.createReply();
            reply << response << results;
            QDBusConnection::sessionBus().send(reply);
        }

        QByteArray demarshalBytes(const QVariant& value) {
            if (value.userType() == qMetaTypeId<QDBusArgument>()) {
                QByteArray bytes;
                value.value<QDBusArgument>() >> bytes;
                return bytes;
            }
            return value.toByteArray();
        }

        QList<QByteArray> demarshalBytesList(const QVariant& value) {
            if (value.userType() == qMetaTypeId<QDBusArgument>()) {
                QList<QByteArray>   list;
                const QDBusArgument arg = value.value<QDBusArgument>();
                arg.beginArray();
                while (!arg.atEnd()) {
                    QByteArray bytes;
                    arg >> bytes;
                    list.append(bytes);
                }
                arg.endArray();
                return list;
            }
            return value.value<QList<QByteArray>>();
        }

        QString pathFromBytes(QByteArray bytes) {
            while (bytes.endsWith('\0'))
                bytes.chop(1);
            return QString::fromUtf8(bytes);
        }

        QJsonObject filterToJson(const SPortalFilter& filter) {
            QJsonArray           patterns;
            QStringList          mimeExtensions;
            static QMimeDatabase mimeDb;
            for (const SPortalPattern& pattern : filter.patterns) {
                const char* kind = pattern.kind == 1 ? "mime" : "glob";
                patterns.append(QJsonArray{QLatin1StringView(kind), pattern.pattern});
                if (pattern.kind == 1) {
                    const QMimeType mime = mimeDb.mimeTypeForName(pattern.pattern);
                    if (mime.isValid()) {
                        const QString preferred = mime.preferredSuffix();
                        if (!preferred.isEmpty()) {
                            const QString dotExt = QLatin1Char('.') + preferred.toLower();
                            if (!mimeExtensions.contains(dotExt))
                                mimeExtensions.append(dotExt);
                        }
                        for (const QString& suffix : mime.suffixes()) {
                            if (suffix.isEmpty())
                                continue;
                            const QString dotExt = QLatin1Char('.') + suffix.toLower();
                            if (!mimeExtensions.contains(dotExt))
                                mimeExtensions.append(dotExt);
                        }
                    }
                }
            }
            QJsonObject out{{QStringLiteral("name"), filter.name}, {QStringLiteral("patterns"), patterns}};
            if (!mimeExtensions.isEmpty())
                out.insert(QStringLiteral("mime_extensions"), QJsonArray::fromStringList(mimeExtensions));
            return out;
        }

        QJsonArray filtersToJson(const QList<SPortalFilter>& filters) {
            QJsonArray out;
            for (const SPortalFilter& filter : filters)
                out.append(filterToJson(filter));
            return out;
        }

        QJsonArray choicesToJson(const QList<SPortalChoice>& choices) {
            QJsonArray out;
            for (const SPortalChoice& choice : choices) {
                QJsonArray values;
                for (const SPortalChoicePair& value : choice.values)
                    values.append(QJsonObject{{QStringLiteral("id"), value.id}, {QStringLiteral("label"), value.label}});
                out.append(QJsonObject{
                    {QStringLiteral("label"), choice.label},
                    {QStringLiteral("id"), choice.id},
                    {QStringLiteral("values"), values},
                    {QStringLiteral("selected"), choice.selected},
                });
            }
            return out;
        }

        template <typename T>
        T demarshal(const QVariant& value) {
            if (value.userType() != qMetaTypeId<QDBusArgument>())
                return T{};
            return qdbus_cast<T>(value.value<QDBusArgument>());
        }

        QString buildRequestJson(const QString& kind, const QString& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options) {
            QJsonObject spec;
            spec.insert(QStringLiteral("kind"), kind);
            spec.insert(QStringLiteral("handle"), handle);
            spec.insert(QStringLiteral("app_id"), appId);
            spec.insert(QStringLiteral("parent_window"), parentWindow);
            spec.insert(QStringLiteral("title"), title);
            if (options.contains(QStringLiteral("accept_label")))
                spec.insert(QStringLiteral("accept_label"), options.value(QStringLiteral("accept_label")).toString());
            if (options.contains(QStringLiteral("modal")))
                spec.insert(QStringLiteral("modal"), options.value(QStringLiteral("modal")).toBool());
            if (kind == QLatin1StringView("open")) {
                if (options.contains(QStringLiteral("multiple")))
                    spec.insert(QStringLiteral("multiple"), options.value(QStringLiteral("multiple")).toBool());
                if (options.contains(QStringLiteral("directory")))
                    spec.insert(QStringLiteral("directory"), options.value(QStringLiteral("directory")).toBool());
            }

            const QList<SPortalFilter> filters = demarshal<QList<SPortalFilter>>(options.value(QStringLiteral("filters")));
            if (!filters.isEmpty())
                spec.insert(QStringLiteral("filters"), filtersToJson(filters));
            if (options.contains(QStringLiteral("current_filter"))) {
                const SPortalFilter current = demarshal<SPortalFilter>(options.value(QStringLiteral("current_filter")));
                if (!current.name.isEmpty())
                    spec.insert(QStringLiteral("current_filter"), filterToJson(current));
            }
            const QList<SPortalChoice> choices = demarshal<QList<SPortalChoice>>(options.value(QStringLiteral("choices")));
            if (!choices.isEmpty())
                spec.insert(QStringLiteral("choices"), choicesToJson(choices));

            const QString folder = pathFromBytes(demarshalBytes(options.value(QStringLiteral("current_folder"))));
            if (!folder.isEmpty())
                spec.insert(QStringLiteral("current_folder"), folder);
            if (kind == QLatin1StringView("save")) {
                if (options.contains(QStringLiteral("current_name")))
                    spec.insert(QStringLiteral("current_name"), options.value(QStringLiteral("current_name")).toString());
                const QString file = pathFromBytes(demarshalBytes(options.value(QStringLiteral("current_file"))));
                if (!file.isEmpty())
                    spec.insert(QStringLiteral("current_file"), file);
            }
            if (kind == QLatin1StringView("save-files")) {
                const QList<QByteArray> files = demarshalBytesList(options.value(QStringLiteral("files")));
                QJsonArray              names;
                for (const QByteArray& file : files)
                    names.append(pathFromBytes(file));
                if (!files.isEmpty())
                    spec.insert(QStringLiteral("files"), names);
            }
            return QString::fromUtf8(QJsonDocument(spec).toJson(QJsonDocument::Compact));
        }

        QVariantMap resultsFromJson(const QString& json) {
            QVariantMap       results;
            const QJsonObject object = QJsonDocument::fromJson(json.toUtf8()).object();
            if (object.isEmpty())
                return results;

            QStringList uris;
            for (const QString& path : object.value(QStringLiteral("uris")).toVariant().toStringList()) {
                if (path.startsWith(QLatin1StringView("file://")))
                    uris.append(path);
                else
                    uris.append(QString::fromStdString(portal::pathToFileUri(path.toStdString())));
            }
            if (!uris.isEmpty())
                results.insert(QStringLiteral("uris"), uris);

            QList<SPortalChoicePair> choices;
            for (const QJsonValue& value : object.value(QStringLiteral("choices")).toArray()) {
                const QJsonArray pair = value.toArray();
                if (pair.size() >= 2)
                    choices.append({pair.at(0).toString(), pair.at(1).toString()});
            }
            if (!choices.isEmpty())
                results.insert(QStringLiteral("choices"), QVariant::fromValue(choices));

            const QJsonObject filterObject = object.value(QStringLiteral("current_filter")).toObject();
            if (!filterObject.isEmpty()) {
                SPortalFilter filter;
                filter.name = filterObject.value(QStringLiteral("name")).toString();
                for (const QJsonValue& value : filterObject.value(QStringLiteral("patterns")).toArray()) {
                    const QJsonArray pattern = value.toArray();
                    if (pattern.size() < 2)
                        continue;
                    const uint kind = pattern.at(0) == QLatin1StringView("glob") ? 0U : (pattern.at(0) == QLatin1StringView("mime") ? 1U : 2U);
                    filter.patterns.append({kind, pattern.at(1).toString()});
                }
                results.insert(QStringLiteral("current_filter"), QVariant::fromValue(filter));
            }
            return results;
        }

    } // namespace

    QDBusArgument& operator<<(QDBusArgument& argument, const SPortalPattern& pattern) {
        argument.beginStructure();
        argument << pattern.kind << pattern.pattern;
        argument.endStructure();
        return argument;
    }

    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalPattern& pattern) {
        argument.beginStructure();
        argument >> pattern.kind >> pattern.pattern;
        argument.endStructure();
        return argument;
    }

    QDBusArgument& operator<<(QDBusArgument& argument, const SPortalFilter& filter) {
        argument.beginStructure();
        argument << filter.name << filter.patterns;
        argument.endStructure();
        return argument;
    }

    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalFilter& filter) {
        argument.beginStructure();
        argument >> filter.name >> filter.patterns;
        argument.endStructure();
        return argument;
    }

    QDBusArgument& operator<<(QDBusArgument& argument, const SPortalChoicePair& pair) {
        argument.beginStructure();
        argument << pair.id << pair.label;
        argument.endStructure();
        return argument;
    }

    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalChoicePair& pair) {
        argument.beginStructure();
        argument >> pair.id >> pair.label;
        argument.endStructure();
        return argument;
    }

    QDBusArgument& operator<<(QDBusArgument& argument, const SPortalChoice& choice) {
        argument.beginStructure();
        argument << choice.label << choice.id << choice.values << choice.selected;
        argument.endStructure();
        return argument;
    }

    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalChoice& choice) {
        argument.beginStructure();
        argument >> choice.label >> choice.id >> choice.values >> choice.selected;
        argument.endStructure();
        return argument;
    }

    CPortalService::CPortalService(CNativeBridge* nativeBridge) : QObject(nativeBridge), mNativeBridge(nativeBridge) {
        qDBusRegisterMetaType<SPortalPattern>();
        qDBusRegisterMetaType<QList<SPortalPattern>>();
        qDBusRegisterMetaType<SPortalFilter>();
        qDBusRegisterMetaType<QList<SPortalFilter>>();
        qDBusRegisterMetaType<SPortalChoicePair>();
        qDBusRegisterMetaType<QList<SPortalChoicePair>>();
        qDBusRegisterMetaType<SPortalChoice>();
        qDBusRegisterMetaType<QList<SPortalChoice>>();
    }

    void CPortalService::setPortalOnly(bool portalOnly) {
        mPortalOnly = portalOnly;
    }

    bool CPortalService::registerService() {
        auto* host = new QObject(this);
        new CPortalFileChooserAdaptor(host, this);
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (bus.registerService(QStringLiteral("org.freedesktop.impl.portal.desktop.loaf"))) {
            bus.registerObject(QStringLiteral("/org/freedesktop/portal/desktop"), host, QDBusConnection::ExportAdaptors);
            return true;
        }
        host->deleteLater();
        return false;
    }

    std::optional<CPortalService::SPendingRequest> CPortalService::takePending(const QString& handle) {
        const auto it = mPending.constFind(handle);
        if (it == mPending.constEnd())
            return std::nullopt;
        SPendingRequest taken = *it;
        mPending.erase(it);
        return taken;
    }

    void CPortalService::start(const QString& kind, const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title,
                               const QVariantMap& options, const QDBusMessage& message) {
        constexpr qsizetype kMaxPendingRequests = 32;
        message.setDelayedReply(true);
        const QString handlePath = handle.path();
        if (!portal::isValidDbusRequestHandle(handlePath.toStdString())) {
            qCWarning(lcPortal) << "rejecting invalid portal request handle:" << handlePath;
            sendReply(message, 2, QVariantMap());
            return;
        }
        if (mPending.size() >= kMaxPendingRequests) {
            qCWarning(lcPortal) << "rejecting portal request: pending limit reached";
            sendReply(message, 2, QVariantMap());
            return;
        }
        if (mPending.contains(handlePath)) {
            qCWarning(lcPortal) << "rejecting duplicate portal request handle:" << handlePath;
            sendReply(message, 2, QVariantMap());
            return;
        }

        const QString     requestJson = buildRequestJson(kind, handlePath, appId, parentWindow, title, options);
        const std::string normalized  = portal::normalizeRequestJson(requestJson.toStdString());
        const QJsonObject envelope    = QJsonDocument::fromJson(QByteArray::fromStdString(normalized)).object();
        if (!envelope.value(QStringLiteral("ok")).toBool(false)) {
            qCWarning(lcPortal) << "rejecting portal" << kind << "request:" << envelope.value(QStringLiteral("error")).toString();
            sendReply(message, 2, QVariantMap());
            return;
        }
        const QString spec = QString::fromUtf8(QJsonDocument(envelope.value(QStringLiteral("spec")).toObject()).toJson(QJsonDocument::Compact));

        mPending.insert(handlePath, SPendingRequest{message, nullptr});
        beginRequest(handlePath, spec);
    }

    void CPortalService::beginRequest(const QString& handle, const QString& spec) {
        auto* host = new QObject(this);
        new CPortalRequestAdaptor(host, this, handle);
        if (!QDBusConnection::sessionBus().registerObject(handle, host, QDBusConnection::ExportAdaptors)) {
            qCWarning(lcPortal) << "could not export portal request object at" << handle;
            if (auto pending = takePending(handle))
                sendReply(pending->reply, 2, QVariantMap());
            host->deleteLater();
            return;
        }
        if (auto it = mPending.find(handle); it != mPending.end())
            it->requestObject = host;
        Q_EMIT pickerRequested(handle, spec);
    }

    void CPortalService::respond(const QString& handle, uint code, const QString& resultsJson) {
        auto pending = takePending(handle);
        if (!pending)
            return;
        sendReply(pending->reply, code, resultsFromJson(resultsJson));
        finishRequest(handle, pending->requestObject, false);
    }

    void CPortalService::closeRequest(const QString& handle) {
        auto pending = takePending(handle);
        if (!pending)
            return;
        sendReply(pending->reply, 2, QVariantMap());
        finishRequest(handle, pending->requestObject, true);
    }

    void CPortalService::finishRequest(const QString& handle, QObject* requestObject, bool dismissed) {
        QDBusConnection::sessionBus().unregisterObject(handle, QDBusConnection::UnregisterNode);
        if (requestObject != nullptr)
            requestObject->deleteLater();
        if (dismissed)
            Q_EMIT pickerDismissed(handle);
        if (mPortalOnly)
            QTimer::singleShot(300, this, &CPortalService::quitIfIdle);
    }

    void CPortalService::quitIfIdle() {
        if (!mPending.isEmpty())
            return;
        for (const QWindow* window : QGuiApplication::topLevelWindows()) {
            if (window->isVisible())
                return;
        }
        QCoreApplication::quit();
    }

    CPortalFileChooserAdaptor::CPortalFileChooserAdaptor(QObject* host, CPortalService* service) : QDBusAbstractAdaptor(host), mService(service) {}

    uint CPortalFileChooserAdaptor::version() const {
        return 4;
    }

    void CPortalFileChooserAdaptor::OpenFile(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                                             const QDBusMessage& message) {
        mService->start(QStringLiteral("open"), handle, appId, parentWindow, title, options, message);
    }

    void CPortalFileChooserAdaptor::SaveFile(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                                             const QDBusMessage& message) {
        mService->start(QStringLiteral("save"), handle, appId, parentWindow, title, options, message);
    }

    void CPortalFileChooserAdaptor::SaveFiles(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                                              const QDBusMessage& message) {
        mService->start(QStringLiteral("save-files"), handle, appId, parentWindow, title, options, message);
    }

    CPortalRequestAdaptor::CPortalRequestAdaptor(QObject* host, CPortalService* service, const QString& handle) : QDBusAbstractAdaptor(host), mService(service), mHandle(handle) {}

    void CPortalRequestAdaptor::Close(const QDBusMessage& message) {
        Q_UNUSED(message);
        mService->closeRequest(mHandle);
    }

} // namespace loaf
