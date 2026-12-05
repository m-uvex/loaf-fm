#include "loaf_core.hpp"

#include "../desktop/desktop_integration.hpp"
#include "../desktop/file_info_provider.hpp"
#include "../desktop/icon_resolver.hpp"
#include "../desktop/native_bridge.hpp"
#include "../desktop/theme_engine.hpp"
#include "../desktop/thumbnail_provider.hpp"
#include "../fs/archive_service.hpp"
#include "../fs/file_operation_runner.hpp"
#include "../fs/folder_watcher.hpp"
#include "../fs/size_totals.hpp"
#include "../fs/trash_service.hpp"
#include "../network/mtp_service.hpp"
#include "../network/share_service.hpp"
#include "core_helpers.hpp"
#include "message.hpp"
#include "settings_store.hpp"
#include "startup.hpp"
#include "util.hpp"

#include "qcoreapplication.h"
#include "qdbusconnection.h"
#include "qdesktopservices.h"
#include "qfile.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qmetaobject.h"
#include "qmimedatabase.h"
#include "qpointer.h"
#include "qprocess.h"
#include "qstandardpaths.h"
#include "qthreadpool.h"
#include "qurl.h"

#include "qtconcurrentrun.h"
#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <set>
#include <sstream>
#include <sys/stat.h>
#include <system_error>
#include <thread>
#include <unistd.h>

namespace loaf {

    namespace {

        bool detectLowEndHardware() {
            const unsigned int cores = std::thread::hardware_concurrency();
            if (cores > 0 && cores <= 2)
                return true;
            std::ifstream in("/proc/meminfo");
            std::string   line;
            while (std::getline(in, line)) {
                if (line.starts_with("MemTotal:")) {
                    std::istringstream ls(line.substr(9));
                    std::uint64_t      kb = 0;
                    if (ls >> kb && kb > 0 && kb < 4ULL * 1024ULL * 1024ULL)
                        return true;
                    break;
                }
            }
            return false;
        }

        QJsonObject appToJson(const SDesktopApp& app, std::string_view iconTheme) {
            QJsonObject o;
            o.insert(QStringLiteral("id"), QString::fromStdString(app.id));
            o.insert(QStringLiteral("name"), QString::fromStdString(app.name));
            const std::string resolved = app.icon.empty() ? std::string{} : CIconResolver::resolve(iconTheme, app.icon, 24);
            o.insert(QStringLiteral("icon"), QString::fromStdString(resolved));
            return o;
        }

        QJsonArray menuFilesToJson(const std::vector<SMenuFile>& items) {
            QJsonArray arr;
            for (const auto& item : items) {
                QJsonObject o;
                o.insert(QStringLiteral("name"), QString::fromStdString(item.name));
                o.insert(QStringLiteral("path"), QString::fromStdString(item.path));
                if (!item.children.empty())
                    o.insert(QStringLiteral("children"), menuFilesToJson(item.children));
                arr.append(o);
            }
            return arr;
        }

        QJsonObject driveToJson(const SDrive& d) {
            QJsonObject o;
            o.insert(QStringLiteral("name"), QString::fromStdString(d.name));
            o.insert(QStringLiteral("device"), QString::fromStdString(d.device));
            o.insert(QStringLiteral("disk"), QString::fromStdString(d.disk));
            o.insert(QStringLiteral("mount_point"), QString::fromStdString(d.mountPoint));
            o.insert(QStringLiteral("is_mounted"), d.isMounted);
            o.insert(QStringLiteral("is_external"), d.isExternal);
            o.insert(QStringLiteral("is_locked"), d.isLocked);
            o.insert(QStringLiteral("is_encrypted"), d.isEncrypted);
            o.insert(QStringLiteral("crypt_device"), QString::fromStdString(d.cryptDevice));
            o.insert(QStringLiteral("fs_type"), QString::fromStdString(d.fsType));
            o.insert(QStringLiteral("total_bytes"), static_cast<qint64>(d.totalBytes));
            o.insert(QStringLiteral("used_bytes"), static_cast<qint64>(d.usedBytes));
            o.insert(QStringLiteral("free_bytes"), static_cast<qint64>(d.freeBytes));
            o.insert(QStringLiteral("total_str"), QString::fromStdString(d.totalStr));
            o.insert(QStringLiteral("used_str"), QString::fromStdString(d.usedStr));
            o.insert(QStringLiteral("free_str"), QString::fromStdString(d.freeStr));
            o.insert(QStringLiteral("percent"), d.percent);
            o.insert(QStringLiteral("model"), QString::fromStdString(d.model));
            o.insert(QStringLiteral("provider"), QString::fromStdString(d.provider));
            o.insert(QStringLiteral("icon"), QString::fromStdString(d.icon));
            return o;
        }

        QJsonObject profileToJson(const SNetworkProfile& p) {
            const auto  mp        = CNetworkService::findMountPoint(p);
            const bool  connected = mp.has_value();
            QJsonObject o;
            o.insert(QStringLiteral("id"), QString::fromStdString(p.id));
            o.insert(QStringLiteral("protocol"), QString::fromLatin1(p.protocolStr()));
            o.insert(QStringLiteral("protocol_name"), QString::fromLatin1(p.protocolDisplayName()));
            o.insert(QStringLiteral("icon"), QString::fromLatin1(p.protocolIcon()));
            o.insert(QStringLiteral("name"), QString::fromStdString(p.name));
            o.insert(QStringLiteral("label"), QString::fromStdString(p.label()));
            o.insert(QStringLiteral("server"), QString::fromStdString(p.server));
            o.insert(QStringLiteral("share"), QString::fromStdString(p.share));
            o.insert(QStringLiteral("username"), QString::fromStdString(p.username));
            o.insert(QStringLiteral("domain"), QString::fromStdString(p.domain));
            o.insert(QStringLiteral("port"), p.port ? static_cast<int>(*p.port) : 0);
            o.insert(QStringLiteral("ssl"), p.ssl);
            o.insert(QStringLiteral("uri"), QString::fromStdString(CNetworkService::buildUri(p)));
            o.insert(QStringLiteral("connected"), connected);
            o.insert(QStringLiteral("mount_point"), connected ? QString::fromStdString(mp->string()) : QString{});
            if (connected) {
                if (const auto usage = CDriveManager::statvfsMount(mp->string())) {
                    const auto [total, used, free, pct] = CNetworkService::computeUsage(usage->first, usage->second);
                    o.insert(QStringLiteral("total_bytes"), static_cast<double>(total));
                    o.insert(QStringLiteral("used_bytes"), static_cast<double>(used));
                    o.insert(QStringLiteral("free_bytes"), static_cast<double>(free));
                    o.insert(QStringLiteral("percent"), pct);
                }
            }
            return o;
        }

        class CProgressMonitor final : public ITransferMonitor {
          public:
            CProgressMonitor(std::shared_ptr<std::atomic<bool>> cancelFlag, std::uint64_t totalBytes, std::function<void(double, const QString&)> onProgress) :
                mCancelFlag(std::move(cancelFlag)), mTotalBytes(totalBytes), mOnProgress(std::move(onProgress)), mStart(std::chrono::steady_clock::now()), mLastReport(mStart) {}

            [[nodiscard]] bool cancelled() const override {
                return mCancelFlag && mCancelFlag->load(std::memory_order_relaxed);
            }

            void advance(std::uint64_t bytes, const std::filesystem::path&) override {
                if (cancelled())
                    return;
                mDoneBytes += bytes;
                const auto now = std::chrono::steady_clock::now();
                if (now - mLastReport < std::chrono::milliseconds(150))
                    return;
                mLastReport        = now;
                const double secs  = std::chrono::duration<double>(now - mStart).count();
                const double speed = secs > 0.05 ? static_cast<double>(mDoneBytes) / secs : 0.0;
                const double prog  = mTotalBytes > 0 ? std::clamp(static_cast<double>(mDoneBytes) / static_cast<double>(mTotalBytes), 0.0, 1.0) : -1.0;
                if (mOnProgress && !cancelled())
                    mOnProgress(prog, QString::fromStdString(formatSpeed(speed)));
            }

          private:
            std::shared_ptr<std::atomic<bool>>          mCancelFlag;
            std::uint64_t                               mTotalBytes = 0;
            std::uint64_t                               mDoneBytes  = 0;
            std::function<void(double, const QString&)> mOnProgress;
            std::chrono::steady_clock::time_point       mStart;
            std::chrono::steady_clock::time_point       mLastReport;
        };

    } // namespace

    CLoafCore::CLoafCore(QObject* parent) :
        QObject(parent), mIsDark(false), mWallpaperColorsJson(QString::fromStdString(CThemeEngine::readWallpaperColors())),
        mHostname(QString::fromStdString(CThemeEngine::readSystemHostname())), mDeviceType(QString::fromStdString(CThemeEngine::detectDeviceType())),
        mPcName(QString::fromStdString(CSettingsStore::get("pcName").value_or(CSettingsStore::getOr("pcCustomName", "")))), mIconTheme(QStringLiteral("hicolor")),
        mCloudflaredReady(false), mLowEndHardware(detectLowEndHardware()), mDispatcher(this) {
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (bus.isConnected()) {
            bus.connect(QStringLiteral("org.freedesktop.portal.Desktop"), QStringLiteral("/org/freedesktop/portal/desktop"), QStringLiteral("org.freedesktop.portal.Settings"),
                        QStringLiteral("SettingChanged"), this, SLOT(onPortalSettingChanged(QString, QString, QDBusVariant)));
        }

        mColorsDirWatcher    = new CFolderWatcher(this);
        mColorsTargetWatcher = new CFolderWatcher(this);
        mDeviceWatcher       = new CDeviceWatcher(this);
        connect(mColorsDirWatcher, &CFolderWatcher::directoryChanged, this, &CLoafCore::reloadWallpaperColors);
        connect(mColorsTargetWatcher, &CFolderWatcher::directoryChanged, this, &CLoafCore::reloadWallpaperColors);
        connect(mDeviceWatcher, &CDeviceWatcher::devicesChanged, this, &CLoafCore::load_drives);
        syncColorsWatchers();

        loadNetworkProfiles();
        load_places();
        refresh_frequent_dirs();
        load_drives();
        refreshTrashEmpty();

        // Defer subprocess/PATH startup probes off the GUI thread.
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token]() {
            const bool    dark       = CThemeEngine::detectSystemDarkMode();
            const QString iconTheme  = QString::fromStdString(CIconResolver::systemTheme());
            const bool    cloudReady = !QStandardPaths::findExecutable(QStringLiteral("cloudflared")).isEmpty();
            CGuiDispatcher::post(token, [this, dark, iconTheme, cloudReady]() {
                if (mIsDark != dark) {
                    mIsDark = dark;
                    emit is_darkChanged();
                }
                if (mIconTheme != iconTheme) {
                    mIconTheme = iconTheme;
                    emit icon_themeChanged();
                }
                if (mCloudflaredReady != cloudReady) {
                    mCloudflaredReady = cloudReady;
                    emit cloudflared_readyChanged();
                }
            });
        });
    }

    CLoafCore::~CLoafCore() {
        mDispatcher.invalidate();
        {
            std::lock_guard lock(mOpsMutex);
            for (auto& op : mActiveOps) {
                if (op.cancelFlag)
                    op.cancelFlag->store(true, std::memory_order_relaxed);
            }
        }
    }

    QString CLoafCore::version() const {
        return QStringLiteral(LOAF_VERSION);
    }

    QString CLoafCore::channel() const {
        return QStringLiteral(LOAF_CHANNEL);
    }

    QString CLoafCore::buildCommit() const {
        return QStringLiteral(LOAF_BUILD_COMMIT);
    }

    QString CLoafCore::getSetting(const QString& key) const {
        const auto val = CSettingsStore::get(key.toStdString());
        return val.has_value() ? QString::fromStdString(*val) : QString{};
    }

    void CLoafCore::setSetting(const QString& key, const QString& value) {
        CSettingsStore::set(key.toStdString(), value.toStdString());
    }

    void CLoafCore::reloadWallpaperColors() {
        syncColorsWatchers();
        const QString next = QString::fromStdString(CThemeEngine::readWallpaperColors());
        if (next != mWallpaperColorsJson) {
            mWallpaperColorsJson = next;
            emit wallpaper_colors_jsonChanged();
        }
    }

    void CLoafCore::syncColorsWatchers() {
        const auto      colorsPath = CThemeEngine::colorsFilePath();
        const auto      colorsDir  = colorsPath.parent_path();
        const auto      colorsFile = colorsPath.filename().string();
        std::error_code ec;
        std::filesystem::create_directories(colorsDir, ec);
        if (!ec && std::filesystem::is_directory(colorsDir, ec)) {
            if (colorsDir != mWatchedColorsDir || colorsFile != mWatchedColorsFile) {
                mWatchedColorsDir  = colorsDir;
                mWatchedColorsFile = colorsFile;
                mColorsDirWatcher->watch(colorsDir, colorsFile);
            }
        }

        std::filesystem::path targetDir;
        std::string           targetFile;
        if (std::filesystem::exists(colorsPath, ec) && !ec) {
            const auto resolved = std::filesystem::canonical(colorsPath, ec);
            if (!ec && resolved.parent_path() != colorsDir) {
                targetDir  = resolved.parent_path();
                targetFile = resolved.filename().string();
            }
        }
        if (targetDir != mWatchedColorsTargetDir || targetFile != mWatchedColorsTargetFile) {
            mWatchedColorsTargetDir  = targetDir;
            mWatchedColorsTargetFile = targetFile;
            if (targetDir.empty())
                mColorsTargetWatcher->unwatch();
            else
                mColorsTargetWatcher->watch(targetDir, targetFile);
        }
    }

    QString CLoafCore::wallpaperPaletteSourcesJson() const {
        return QString::fromStdString(CThemeEngine::wallpaperColorSourcesJson());
    }

    QString CLoafCore::effective_language() const {
        const auto envLang = envLanguage();
        const auto stored  = CSettingsStore::get("language");
        return QString::fromStdString(
            resolveLanguage(envLang ? std::optional<std::string_view>(*envLang) : std::nullopt, stored ? std::optional<std::string_view>(*stored) : std::nullopt));
    }

    void CLoafCore::set_language(const QString& lang) {
        CSettingsStore::set("language", lang.toStdString());
        CNativeBridge::setApplicationLanguage(lang);
    }

    QString CLoafCore::available_languages() const {
        QFile f(QStringLiteral(":/loaf/settings/languages.json"));
        if (!f.open(QIODevice::ReadOnly))
            return QStringLiteral("[]");
        return QString::fromUtf8(f.readAll());
    }

    bool CLoafCore::language_overridden_by_env() const {
        return envLanguage().has_value();
    }

    QString CLoafCore::imported_admin_font_family() const {
        if (const auto& snap = CSettingsStore::importedAdminSnapshot(); snap.has_value() && snap->fontFamily.has_value())
            return QString::fromStdString(*snap->fontFamily);
        return {};
    }

    double CLoafCore::imported_admin_font_factor() const {
        if (const auto& snap = CSettingsStore::importedAdminSnapshot(); snap.has_value() && snap->fontFactor.has_value())
            return *snap->fontFactor;
        return 0.0;
    }

    void CLoafCore::set_pc_custom_name(const QString& name) {
        const QString trimmed = name.trimmed();
        CSettingsStore::set("pcName", trimmed.toStdString());
        if (mPcName != trimmed) {
            mPcName = trimmed;
            emit pc_nameChanged();
            load_places();
        }
    }

    QString CLoafCore::resolve_icon(const QString& source, const QString& name) const {
        const std::string themeName = source == QLatin1StringView("system") ? mIconTheme.toStdString() : source.toStdString();
        return QString::fromStdString(CIconResolver::resolve(themeName, name.toStdString(), 32));
    }

    QString CLoafCore::icon_themes_json() const {
        QJsonArray arr;
        for (const auto& [id, label] : CIconResolver::installedThemes()) {
            QJsonObject o;
            o.insert(QStringLiteral("id"), QString::fromStdString(id));
            o.insert(QStringLiteral("name"), QString::fromStdString(label));
            arr.append(o);
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::theme_icon_names_json(const QString& theme) const {
        const std::string t = theme == QLatin1StringView("system") ? mIconTheme.toStdString() : theme.toStdString();
        QJsonArray        arr;
        for (const auto& name : CIconResolver::themeIconNames(t))
            arr.append(QString::fromStdString(name));
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::set_custom_icon_spec(const QString& path, const QString& specJson) {
        const auto res = CCustomIconStore::setSpec(path.toStdString(), specJson.toStdString());
        return res.has_value() ? QString{} : res.error().toQString();
    }

    void CLoafCore::clear_custom_icon(const QString& path) {
        CCustomIconStore::clear(path.toStdString());
    }

    namespace {

        QJsonObject loadPlacesConfigObj() {
            if (const auto raw = CSettingsStore::get("placesConfig")) {
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
                if (doc.isObject())
                    return doc.object();
            }
            QJsonObject obj;
            if (const auto rawHidden = CSettingsStore::get("hiddenPlaces")) {
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*rawHidden));
                if (doc.isArray())
                    obj.insert(QStringLiteral("hidden"), doc.array());
            }
            if (const auto rawOrder = CSettingsStore::get("placeOrder")) {
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*rawOrder));
                if (doc.isArray())
                    obj.insert(QStringLiteral("order"), doc.array());
            }
            return obj;
        }

        void savePlacesConfigObj(const QJsonObject& obj) {
            CSettingsStore::set("placesConfig", QJsonDocument(obj).toJson(QJsonDocument::Compact).toStdString());
        }

        std::set<std::string> loadHiddenPlacesSet() {
            std::set<std::string> hiddenIds;
            const QJsonObject     cfg = loadPlacesConfigObj();
            for (const QJsonValue& v : cfg.value(QStringLiteral("hidden")).toArray())
                hiddenIds.insert(v.toString().toStdString());
            return hiddenIds;
        }

        std::vector<std::string> loadPlaceOrderList() {
            std::vector<std::string> order;
            const QJsonObject        cfg = loadPlacesConfigObj();
            for (const QJsonValue& v : cfg.value(QStringLiteral("order")).toArray())
                order.push_back(v.toString().toStdString());
            return order;
        }

        void applyPlaceOrder(std::vector<QJsonObject>& items, const std::vector<std::string>& order) {
            if (order.empty())
                return;
            std::unordered_map<std::string, std::size_t> rank;
            for (std::size_t i = 0; i < order.size(); ++i)
                rank.try_emplace(order[i], i);
            std::ranges::stable_sort(items, [&](const QJsonObject& a, const QJsonObject& b) {
                const auto ia = rank.find(a.value(QStringLiteral("id")).toString().toStdString());
                const auto ib = rank.find(b.value(QStringLiteral("id")).toString().toStdString());
                const auto ra = ia != rank.end() ? ia->second : std::size_t(-1);
                const auto rb = ib != rank.end() ? ib->second : std::size_t(-1);
                return ra < rb;
            });
        }

        std::vector<QJsonObject> buildStandardAndBookmarkPlaces(const QString& pcName, const QString& hostname, const QString& deviceType, const std::set<std::string>& hiddenIds,
                                                                bool includeHidden) {
            std::vector<QJsonObject> items;
            const auto               push = [&](QJsonObject o) {
                const std::string id     = o.value(QStringLiteral("id")).toString().toStdString();
                const bool        hidden = hiddenIds.contains(id);
                if (!includeHidden && hidden)
                    return;
                o.insert(QStringLiteral("hidden"), hidden);
                items.push_back(std::move(o));
            };

            const bool    isLaptop = (deviceType == QLatin1StringView("laptop"));
            const QString pcLabel  = !pcName.isEmpty() ? pcName : (!hostname.isEmpty() ? hostname : SMessage::key(EMessageKey::PlacePc).toQString());
            {
                QJsonObject o;
                o.insert(QStringLiteral("id"), QStringLiteral("pc"));
                o.insert(QStringLiteral("name"), pcLabel);
                o.insert(QStringLiteral("path"), QStringLiteral("pc://"));
                o.insert(QStringLiteral("icon"), isLaptop ? QStringLiteral("laptop") : QStringLiteral("desktop"));
                o.insert(QStringLiteral("system_icon"), isLaptop ? QStringLiteral("computer-laptop-symbolic") : QStringLiteral("computer-symbolic"));
                o.insert(QStringLiteral("kind"), QStringLiteral("pc"));
                o.insert(QStringLiteral("removable"), false);
                push(std::move(o));
            }
            {
                QJsonObject o;
                o.insert(QStringLiteral("id"), QStringLiteral("recent"));
                o.insert(QStringLiteral("name"), SMessage::key(EMessageKey::PlaceRecent).toQString());
                o.insert(QStringLiteral("path"), QStringLiteral("recent:///"));
                o.insert(QStringLiteral("icon"), QStringLiteral("clock-counter-clockwise"));
                o.insert(QStringLiteral("system_icon"), QStringLiteral("document-open-recent-symbolic"));
                o.insert(QStringLiteral("kind"), QStringLiteral("recent"));
                o.insert(QStringLiteral("removable"), false);
                push(std::move(o));
            }
            {
                QJsonObject o;
                o.insert(QStringLiteral("id"), QStringLiteral("starred"));
                o.insert(QStringLiteral("name"), SMessage::key(EMessageKey::PlaceStarred).toQString());
                o.insert(QStringLiteral("path"), QStringLiteral("starred:///"));
                o.insert(QStringLiteral("icon"), QStringLiteral("star"));
                o.insert(QStringLiteral("system_icon"), QStringLiteral("starred-symbolic"));
                o.insert(QStringLiteral("kind"), QStringLiteral("starred"));
                o.insert(QStringLiteral("removable"), false);
                push(std::move(o));
            }

            for (const auto& p : CDesktopIntegration::defaultPlaces()) {
                QJsonObject o;
                o.insert(QStringLiteral("id"), QString::fromStdString(p.id));
                o.insert(QStringLiteral("name"), QString::fromStdString(p.name));
                o.insert(QStringLiteral("path"), QString::fromStdString(p.path));
                o.insert(QStringLiteral("icon"), QString::fromStdString(p.icon));
                o.insert(QStringLiteral("system_icon"), QString::fromStdString(p.systemIcon));
                o.insert(QStringLiteral("kind"), QString::fromStdString(p.kind));
                o.insert(QStringLiteral("removable"), false);
                push(std::move(o));
            }

            for (const auto& bm : CDesktopIntegration::bookmarks()) {
                if (const auto localPath = bm.path()) {
                    const std::string id = "bookmark:" + localPath->string();
                    QJsonObject       o;
                    o.insert(QStringLiteral("id"), QString::fromStdString(id));
                    o.insert(QStringLiteral("name"), QString::fromStdString(bm.displayName()));
                    o.insert(QStringLiteral("path"), QString::fromStdString(localPath->string()));
                    o.insert(QStringLiteral("icon"), QStringLiteral("bookmark-simple"));
                    o.insert(QStringLiteral("system_icon"), QStringLiteral("folder-symbolic"));
                    o.insert(QStringLiteral("kind"), QStringLiteral("bookmark"));
                    o.insert(QStringLiteral("removable"), true);
                    std::error_code exEc;
                    const bool      bmExists = std::filesystem::exists(*localPath, exEc) && !exEc;
                    o.insert(QStringLiteral("missing"), !bmExists);
                    push(std::move(o));
                }
            }

            applyPlaceOrder(items, loadPlaceOrderList());
            return items;
        }

    } // namespace

    void CLoafCore::load_places() {
        const auto    hiddenIds  = loadHiddenPlacesSet();
        const QString pcName     = mPcName;
        const QString hostname   = mHostname;
        const QString deviceType = mDeviceType;
        const auto    profiles   = mNetworkProfiles;
        const auto    token      = mDispatcher.token();

        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, hiddenIds, pcName, hostname, deviceType, profiles]() {
            auto       items = buildStandardAndBookmarkPlaces(pcName, hostname, deviceType, hiddenIds, false);
            QJsonArray arr;
            for (const auto& o : items)
                arr.append(o);

            for (const auto& bm : CDesktopIntegration::bookmarks()) {
                if (!bm.path().has_value()) {
                    if (const auto netPlace = networkPlaceFromBookmark(SBookmarkEntry{bm.uri, bm.label}))
                        arr.append(*netPlace);
                }
            }

            for (const auto& prof : profiles) {
                QJsonObject o;
                o.insert(QStringLiteral("id"), QStringLiteral("net:") + QString::fromStdString(prof.id));
                o.insert(QStringLiteral("profile_id"), QString::fromStdString(prof.id));
                o.insert(QStringLiteral("name"), QString::fromStdString(prof.label()));
                o.insert(QStringLiteral("path"), QString::fromStdString(CNetworkService::buildUri(prof)));
                o.insert(QStringLiteral("icon"), QString::fromLatin1(prof.protocolIcon()));
                o.insert(QStringLiteral("system_icon"), QStringLiteral("network-server-symbolic"));
                o.insert(QStringLiteral("kind"), prof.protocol == ENetworkProtocol::Smb ? QStringLiteral("smb") : QStringLiteral("network"));
                o.insert(QStringLiteral("connected"), false);
                arr.append(o);
            }

            if (!hiddenIds.contains("trash")) {
                QJsonObject trash;
                trash.insert(QStringLiteral("id"), QStringLiteral("trash"));
                trash.insert(QStringLiteral("name"), SMessage::key(EMessageKey::PlaceTrash).toQString());
                trash.insert(QStringLiteral("path"), QStringLiteral("trash:///"));
                trash.insert(QStringLiteral("icon"), QStringLiteral("trash"));
                trash.insert(QStringLiteral("system_icon"), QStringLiteral("user-trash-symbolic"));
                trash.insert(QStringLiteral("kind"), QStringLiteral("trash"));
                trash.insert(QStringLiteral("hidden"), false);
                trash.insert(QStringLiteral("removable"), false);
                arr.append(trash);
            }

            const QString next = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, next]() {
                if (next != mPlacesJson) {
                    mPlacesJson = next;
                    emit places_jsonChanged();
                }
            });
        });
    }

    QString CLoafCore::all_places_json() const {
        const auto hiddenIds = loadHiddenPlacesSet();
        auto       items     = buildStandardAndBookmarkPlaces(mPcName, mHostname, mDeviceType, hiddenIds, true);
        QJsonArray arr;
        for (const auto& o : items)
            arr.append(o);
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    void CLoafCore::add_bookmark(const QString& path) {
        if (const auto res = CDesktopIntegration::addBookmark(std::filesystem::path(path.toStdString())); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
        load_places();
    }

    void CLoafCore::remove_bookmark(const QString& path) {
        if (const auto res = CDesktopIntegration::removeBookmark(std::filesystem::path(path.toStdString())); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
        load_places();
    }

    bool CLoafCore::is_bookmarked(const QString& path) const {
        const std::filesystem::path target(path.toStdString());
        for (const auto& bm : CDesktopIntegration::bookmarks()) {
            if (bm.path() == target)
                return true;
        }
        return false;
    }

    void CLoafCore::edit_place(const QString& id, const QString& name, const QString& path) {
        if (id.startsWith(QLatin1StringView("bookmark:"))) {
            const std::filesystem::path p = path.isEmpty() ? std::filesystem::path(id.mid(9).toStdString()) : std::filesystem::path(path.toStdString());
            (void)CDesktopIntegration::renameBookmark(p, name.toStdString());
        }
        load_places();
    }

    void CLoafCore::move_place(const QString& id, int targetIdx) {
        const auto               hiddenIds = loadHiddenPlacesSet();
        auto                     items     = buildStandardAndBookmarkPlaces(mPcName, mHostname, mDeviceType, hiddenIds, true);
        std::vector<std::string> ids;
        ids.reserve(items.size());
        for (const auto& o : items)
            ids.push_back(o.value(QStringLiteral("id")).toString().toStdString());
        const std::string target = id.toStdString();
        const auto        it     = std::ranges::find(ids, target);
        if (it != ids.end() && !ids.empty()) {
            const std::size_t clamped = static_cast<std::size_t>(std::clamp(targetIdx, 0, static_cast<int>(ids.size()) - 1));
            ids.erase(it);
            ids.insert(ids.begin() + static_cast<std::ptrdiff_t>(clamped), target);
            QJsonArray arr;
            for (const auto& s : ids)
                arr.append(QString::fromStdString(s));
            QJsonObject cfg = loadPlacesConfigObj();
            cfg.insert(QStringLiteral("order"), arr);
            savePlacesConfigObj(cfg);
        }
        load_places();
    }

    void CLoafCore::set_place_hidden(const QString& id, bool hidden) {
        auto hiddenIds = loadHiddenPlacesSet();
        if (hidden)
            hiddenIds.insert(id.toStdString());
        else
            hiddenIds.erase(id.toStdString());
        QJsonArray arr;
        for (const auto& s : hiddenIds)
            arr.append(QString::fromStdString(s));
        QJsonObject cfg = loadPlacesConfigObj();
        cfg.insert(QStringLiteral("hidden"), arr);
        savePlacesConfigObj(cfg);
        load_places();
    }

    void CLoafCore::reset_places() {
        QJsonObject cfg;
        cfg.insert(QStringLiteral("hidden"), QJsonArray{});
        cfg.insert(QStringLiteral("order"), QJsonArray{});
        savePlacesConfigObj(cfg);
        load_places();
    }

    QString CLoafCore::user_dir(const QString& key) const {
        if (key == QLatin1StringView("HOME"))
            return QString::fromStdString(homeDir().string());
        if (const auto p = CDesktopIntegration::userDir(key.toStdString()))
            return QString::fromStdString(p->string());
        return QString::fromStdString(homeDir().string());
    }

    void CLoafCore::refresh_frequent_dirs() {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token]() {
            QJsonArray arr;
            for (const auto& dir : CSettingsStore::frequent(12)) {
                const std::filesystem::path p(dir);
                std::error_code             ec;
                if (!std::filesystem::is_directory(p, ec) || ec)
                    continue;
                QJsonObject o;
                const auto  fname = p.filename().string();
                o.insert(QStringLiteral("name"), fname.empty() ? QStringLiteral("/") : QString::fromStdString(fname));
                o.insert(QStringLiteral("path"), QString::fromStdString(dir));
                o.insert(QStringLiteral("icon"), QStringLiteral("folder"));
                arr.append(o);
            }
            const QString next = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, next]() {
                if (next != mFrequentDirsJson) {
                    mFrequentDirsJson = next;
                    emit frequent_dirs_jsonChanged();
                }
            });
        });
    }

    void CLoafCore::load_drives() {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token]() {
            auto       drives = CDriveManager::list();
            QJsonArray arr;
            for (const auto& d : drives)
                arr.append(driveToJson(d));
            const QString json = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, drives = std::move(drives), json]() mutable {
                mDrives = std::move(drives);
                if (mDrivesJson != json) {
                    mDrivesJson = json;
                    emit drives_jsonChanged();
                }
            });
        });
    }

    void CLoafCore::mount_drive(const QString& device) {
        const auto        token = mDispatcher.token();
        const std::string dev   = device.toStdString();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, dev, device]() {
            const auto res = CDriveManager::mount(dev);
            CGuiDispatcher::post(token, [this, res, device]() {
                QJsonObject out;
                out.insert(QStringLiteral("action"), QStringLiteral("mount"));
                out.insert(QStringLiteral("device"), device);
                out.insert(QStringLiteral("reload_drives"), true);
                if (res.has_value()) {
                    out.insert(QStringLiteral("mount_point"), QString::fromStdString(*res));
                    emit operation_finished(QStringLiteral("drive"), true, QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
                } else {
                    emit notify(QStringLiteral("error"), res.error().toQString());
                    emit operation_finished(QStringLiteral("drive"), false, QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
                }
            });
        });
    }

    void CLoafCore::unmount_drive(const QString& device) {
        const auto        token = mDispatcher.token();
        const std::string dev   = device.toStdString();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, dev, device]() {
            const auto res = CDriveManager::unmount(dev);
            CGuiDispatcher::post(token, [this, res, device]() {
                QJsonObject out;
                out.insert(QStringLiteral("action"), QStringLiteral("unmount"));
                out.insert(QStringLiteral("device"), device);
                out.insert(QStringLiteral("reload_drives"), true);
                if (!res.has_value())
                    emit notify(QStringLiteral("error"), res.error().toQString());
                emit operation_finished(QStringLiteral("drive"), res.has_value(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    void CLoafCore::eject_drive(const QString& disk) {
        const auto        token  = mDispatcher.token();
        const std::string d      = disk.toStdString();
        const auto        drives = mDrives;
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, d, drives]() {
            const auto res = CDriveManager::eject(d, drives);
            CGuiDispatcher::post(token, [this, res]() {
                QJsonObject out;
                out.insert(QStringLiteral("action"), QStringLiteral("eject"));
                out.insert(QStringLiteral("reload_drives"), true);
                if (!res.has_value())
                    emit notify(QStringLiteral("error"), res.error().toQString());
                emit operation_finished(QStringLiteral("drive"), res.has_value(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    void CLoafCore::unlock_drive(const QString& device, const QString& password, bool) {
        if (password.isEmpty()) {
            QJsonObject req;
            req.insert(QStringLiteral("kind"), QStringLiteral("luks"));
            req.insert(QStringLiteral("device"), device);
            emit password_required(QString::fromUtf8(QJsonDocument(req).toJson(QJsonDocument::Compact)));
            return;
        }
        const auto        token = mDispatcher.token();
        const std::string dev   = device.toStdString();
        const std::string pw    = password.toStdString();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, dev, pw, device]() {
            const auto res = CDriveManager::unlock(dev, pw);
            CGuiDispatcher::post(token, [this, res, device]() {
                QJsonObject out;
                out.insert(QStringLiteral("action"), QStringLiteral("unlock"));
                out.insert(QStringLiteral("device"), device);
                out.insert(QStringLiteral("reload_drives"), true);
                if (res.has_value()) {
                    out.insert(QStringLiteral("mount_point"), QString::fromStdString(*res));
                    emit operation_finished(QStringLiteral("drive"), true, QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
                } else {
                    emit notify(QStringLiteral("error"), res.error().toQString());
                    emit operation_finished(QStringLiteral("drive"), false, QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
                }
            });
        });
    }

    void CLoafCore::lock_drive(const QString& cryptDevice) {
        const auto        token = mDispatcher.token();
        const std::string dev   = cryptDevice.toStdString();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, dev]() {
            const auto res = CDriveManager::lock(dev);
            CGuiDispatcher::post(token, [this, res]() {
                QJsonObject out;
                out.insert(QStringLiteral("action"), QStringLiteral("lock"));
                out.insert(QStringLiteral("reload_drives"), true);
                if (!res.has_value())
                    emit notify(QStringLiteral("error"), res.error().toQString());
                emit operation_finished(QStringLiteral("drive"), res.has_value(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    void CLoafCore::rename_drive(const QString& device, const QString& label) {
        const auto        token = mDispatcher.token();
        const std::string dev   = device.toStdString();
        const std::string lbl   = label.toStdString();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, dev, lbl]() {
            const auto res = CDriveManager::setLabel(dev, lbl);
            CGuiDispatcher::post(token, [this, res]() {
                if (!res.has_value())
                    emit notify(QStringLiteral("error"), res.error().toQString());
                load_drives();
            });
        });
    }

    void CLoafCore::transfer(const QString& pathsJson, const QString& destDir, const QString& mode, const QString& resolution) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty())
            return;
        const std::filesystem::path        dest(destDir.toStdString());
        const bool                         isMove = (mode == QLatin1StringView("move"));
        const bool                         isLink = (mode == QLatin1StringView("link"));
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const QString                      title = isMove ? QStringLiteral("Moving items…") : (isLink ? QStringLiteral("Linking items…") : QStringLiteral("Copying items…"));
        const std::int64_t                 opId  = beginOp(title, cancelFlag);
        const auto                         token = mDispatcher.token();

        (void)QtConcurrent::run(bulkThreadPool(), [this, token, paths, dest, isMove, isLink, resolution, opId, cancelFlag]() {
            std::uint64_t totalBytes = 0;
            if (!isLink) {
                const auto measured = measureDetailed(paths, [&]() { return cancelFlag->load(std::memory_order_relaxed); });
                totalBytes          = measured.bytes;
            }
            CProgressMonitor                                                     monitor(cancelFlag, totalBytes, [this, token, opId](double prog, const QString& speed) {
                CGuiDispatcher::post(token, [this, opId, prog, speed]() { updateOp(opId, prog, speed); });
            });

            std::vector<std::pair<std::filesystem::path, std::filesystem::path>> pairs;
            QJsonArray                                                           created;
            std::size_t                                                          skipped = 0;
            QString                                                              firstError;

            for (const auto& src : paths) {
                if (cancelFlag->load(std::memory_order_relaxed))
                    break;
                std::filesystem::path target = dest / src.filename();
                std::error_code       ec;
                const bool            exists = std::filesystem::exists(target, ec) || std::filesystem::is_symlink(target, ec);
                if (exists) {
                    if (resolution == QLatin1StringView("skip")) {
                        ++skipped;
                        continue;
                    }
                    if (resolution == QLatin1StringView("rename") || src == target) {
                        target = CFileOperationRunner::uniqueName(dest, src.filename().string());
                    }
                }

                TResult<void> res;
                if (isLink) {
                    if (exists && resolution == QLatin1StringView("replace")) {
                        res = CFileOperationRunner::replaceWithLink(src, target);
                    } else {
                        std::error_code linkEc;
                        std::filesystem::create_symlink(src, target, linkEc);
                        if (linkEc)
                            res = std::unexpected(SError{EErrorCode::IoError, linkEc.message()});
                    }
                } else if (exists && resolution == QLatin1StringView("replace")) {
                    res = CFileOperationRunner::replace(src, target, isMove, monitor);
                } else if (isMove) {
                    res = CFileOperationRunner::movePath(src, target, monitor);
                } else {
                    res = CFileOperationRunner::copyTree(src, target, monitor);
                }

                if (res.has_value()) {
                    pairs.emplace_back(src, target);
                    created.append(QString::fromStdString(target.string()));
                } else if (res.error().code == EErrorCode::Cancelled) {
                    break;
                } else if (firstError.isEmpty()) {
                    firstError = res.error().toQString();
                }
            }

            if (!pairs.empty() && !isLink)
                CFileOperationRunner::syncFilesystem(dest);

            const bool wasCancelled = cancelFlag->load(std::memory_order_relaxed);
            CGuiDispatcher::post(token, [this, opId, isMove, isLink, pairs = std::move(pairs), created, skipped, firstError, wasCancelled]() mutable {
                endOp(opId);
                if (!pairs.empty()) {
                    if (isMove)
                        mUndoStack.push(SUndoEntry{"Move", SUndoMove{std::move(pairs)}});
                    else if (!isLink)
                        mUndoStack.push(SUndoEntry{"Copy", SUndoCopy{std::move(pairs)}});
                    refreshUndoSignals();
                }
                if (!firstError.isEmpty())
                    emit notify(QStringLiteral("error"), firstError);
                QJsonObject out;
                out.insert(QStringLiteral("created"), created);
                out.insert(QStringLiteral("skipped"), static_cast<int>(skipped));
                out.insert(QStringLiteral("cancelled"), wasCancelled);
                emit operation_finished(QStringLiteral("transfer"), firstError.isEmpty() && !wasCancelled, QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    QString CLoafCore::check_conflicts(const QString& pathsJson, const QString& destDir) const {
        const auto                  paths = parseLocalPaths(pathsJson.toStdString());
        const std::filesystem::path dest(destDir.toStdString());
        QJsonArray                  conflicts;
        for (const auto& src : paths) {
            const auto      dst = dest / src.filename();
            std::error_code ec;
            if (dst != src && (std::filesystem::exists(dst, ec) || std::filesystem::is_symlink(dst, ec))) {
                QJsonObject c;
                c.insert(QStringLiteral("name"), QString::fromStdString(src.filename().string()));
                c.insert(QStringLiteral("src"), QString::fromStdString(src.string()));
                c.insert(QStringLiteral("dst"), QString::fromStdString(dst.string()));
                conflicts.append(c);
            }
        }
        return QString::fromUtf8(QJsonDocument(conflicts).toJson(QJsonDocument::Compact));
    }

    void CLoafCore::trash_items(const QString& pathsJson) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty())
            return;
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Moving to Trash…"), cancelFlag);
        const auto                         token = mDispatcher.token();

        (void)QtConcurrent::run(bulkThreadPool(), [this, token, paths, opId, cancelFlag]() {
            std::vector<STrashedItem> trashed;
            QJsonArray                failed;
            for (const auto& p : paths) {
                if (cancelFlag->load(std::memory_order_relaxed))
                    break;
                if (auto res = CTrashService::trash(p); res.has_value())
                    trashed.push_back(std::move(*res));
                else
                    failed.append(QString::fromStdString(p.string()));
            }
            CGuiDispatcher::post(token, [this, opId, trashed = std::move(trashed), failed]() mutable {
                endOp(opId);
                if (!trashed.empty()) {
                    mUndoStack.push(SUndoEntry{"Trash", SUndoTrash{std::move(trashed)}});
                    refreshUndoSignals();
                }
                refreshTrashEmpty();
                QJsonObject out;
                out.insert(QStringLiteral("failed"), failed);
                emit operation_finished(QStringLiteral("trash"), failed.isEmpty(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    void CLoafCore::delete_items(const QString& pathsJson) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty())
            return;
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Deleting items…"), cancelFlag);
        const auto                         token = mDispatcher.token();

        (void)QtConcurrent::run(bulkThreadPool(), [this, token, paths, opId, cancelFlag]() {
            QString firstError;
            for (const auto& p : paths) {
                if (cancelFlag->load(std::memory_order_relaxed))
                    break;
                TResult<void> res;
                if (CTrashService::isInTrash(p)) {
                    if (const auto item = CTrashService::lookup(p))
                        res = CTrashService::erase(*item);
                    else
                        res = CFileOperationRunner::removeTree(p);
                } else {
                    res = CFileOperationRunner::removeTree(p);
                }
                if (!res.has_value() && firstError.isEmpty())
                    firstError = res.error().toQString();
            }
            CGuiDispatcher::post(token, [this, opId, firstError]() {
                endOp(opId);
                refreshTrashEmpty();
                if (!firstError.isEmpty())
                    emit notify(QStringLiteral("error"), firstError);
                emit operation_finished(QStringLiteral("delete"), firstError.isEmpty(), QStringLiteral("{}"));
            });
        });
    }

    void CLoafCore::restore_items(const QString& pathsJson) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty())
            return;
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, paths]() {
            std::size_t restored = 0;
            std::size_t renamed  = 0;
            std::string singleName;
            QString     firstError;
            for (const auto& p : paths) {
                const auto item = CTrashService::lookup(p);
                if (!item.has_value())
                    continue;
                if (const auto res = CTrashService::restore(*item); res.has_value()) {
                    ++restored;
                    if (*res != item->original)
                        ++renamed;
                    singleName = res->filename().string();
                } else if (firstError.isEmpty()) {
                    firstError = res.error().toQString();
                }
            }
            CGuiDispatcher::post(token, [this, restored, renamed, singleName, firstError]() {
                refreshTrashEmpty();
                if (!firstError.isEmpty())
                    emit notify(QStringLiteral("error"), firstError);
                else if (restored > 0)
                    emit notify(QStringLiteral("info"),
                                QString::fromStdString(restoreSuccessMessage(restored, renamed, restored == 1 ? std::optional<std::string_view>(singleName) : std::nullopt)));
                emit operation_finished(QStringLiteral("restore"), firstError.isEmpty(), QStringLiteral("{}"));
            });
        });
    }

    void CLoafCore::empty_trash() {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token]() {
            const auto res = CTrashService::emptyAll();
            CGuiDispatcher::post(token, [this, res]() {
                refreshTrashEmpty();
                if (!res.has_value())
                    emit notify(QStringLiteral("error"), res.error().toQString());
                emit operation_finished(QStringLiteral("empty_trash"), res.has_value(), QStringLiteral("{}"));
            });
        });
    }

    QString CLoafCore::create_folder(const QString& parentDir, const QString& name) {
        const auto valid = validateName(name.toStdString());
        if (!valid.has_value())
            return valid.error().toQString();
        const auto      target = std::filesystem::path(parentDir.toStdString()) / *valid;
        std::error_code ec;
        if (std::filesystem::exists(target, ec))
            return QStringLiteral("An item with that name already exists");
        if (!std::filesystem::create_directory(target, ec) || ec)
            return QString::fromStdString(ec.message());
        mUndoStack.push(SUndoEntry{"New Folder", SUndoCreate{{target}}});
        refreshUndoSignals();
        return {};
    }

    QString CLoafCore::create_file(const QString& parentDir, const QString& name) {
        const auto valid = validateName(name.toStdString());
        if (!valid.has_value())
            return valid.error().toQString();
        const auto target = std::filesystem::path(parentDir.toStdString()) / *valid;
        CScopedFd  fd(::open(target.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644));
        if (!fd.isValid()) {
            if (errno == EEXIST)
                return QStringLiteral("An item with that name already exists");
            return QString::fromStdString(std::generic_category().message(errno));
        }
        if (::close(fd.release()) != 0)
            return QString::fromStdString(std::generic_category().message(errno));
        mUndoStack.push(SUndoEntry{"New File", SUndoCreate{{target}}});
        refreshUndoSignals();
        return {};
    }

    QString CLoafCore::create_from_template(const QString& templatePath, const QString& destDir) {
        const std::filesystem::path src(templatePath.toStdString());
        const std::filesystem::path dst = CFileOperationRunner::uniqueName(std::filesystem::path(destDir.toStdString()), src.filename().string());
        CSilentMonitor              monitor;
        if (const auto res = CFileOperationRunner::copyTree(src, dst, monitor); !res.has_value())
            return res.error().toQString();
        mUndoStack.push(SUndoEntry{"New from Template", SUndoCreate{{dst}}});
        refreshUndoSignals();
        return {};
    }

    void CLoafCore::start_create_from_template(const QString& templatePath, const QString& destDir) {
        const std::filesystem::path src(templatePath.toStdString());
        const std::filesystem::path dstDir(destDir.toStdString());
        const auto                  token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, src, dstDir, destDir]() {
            const std::filesystem::path dst = CFileOperationRunner::uniqueName(dstDir, src.filename().string());
            CSilentMonitor              monitor;
            const auto                  res = CFileOperationRunner::copyTree(src, dst, monitor);
            CGuiDispatcher::post(token, [this, destDir, dst, res]() {
                if (!res.has_value()) {
                    emit template_created(destDir, QString{}, res.error().toQString());
                    return;
                }
                mUndoStack.push(SUndoEntry{"New from Template", SUndoCreate{{dst}}});
                refreshUndoSignals();
                emit template_created(destDir, QString::fromStdString(dst.string()), QString{});
            });
        });
    }

    QString CLoafCore::create_symlink(const QString& target, const QString& linkPath) {
        std::error_code ec;
        std::filesystem::create_symlink(std::filesystem::path(target.toStdString()), std::filesystem::path(linkPath.toStdString()), ec);
        return ec ? QString::fromStdString(ec.message()) : QString{};
    }

    QString CLoafCore::rename_item(const QString& path, const QString& newName) {
        const auto valid = validateName(newName.toStdString());
        if (!valid.has_value())
            return valid.error().toQString();
        const std::filesystem::path from(path.toStdString());
        const std::filesystem::path to = from.parent_path() / *valid;
        if (from == to)
            return {};
        if (const auto res = CFileOperationRunner::renameNoReplace(from, to); !res.has_value())
            return res.error().toQString();
        CCustomIconStore::moved(from.string(), to.string());
        mUndoStack.push(SUndoEntry{"Rename", SUndoRename{{{from, to}}}});
        refreshUndoSignals();
        return {};
    }

    QString CLoafCore::batch_rename(const QString& pairsJson) {
        const QJsonDocument doc = QJsonDocument::fromJson(pairsJson.toUtf8());
        if (!doc.isArray())
            return QStringLiteral("Invalid rename list");
        std::vector<std::pair<std::filesystem::path, std::filesystem::path>> pairs;
        for (const QJsonValue& v : doc.array()) {
            const QJsonObject           o = v.toObject();
            const std::filesystem::path from(o.value(QStringLiteral("from")).toString().toStdString());
            const auto                  valid = validateName(o.value(QStringLiteral("to")).toString().toStdString());
            if (!valid.has_value())
                return valid.error().toQString();
            pairs.emplace_back(from, from.parent_path() / *valid);
        }
        if (const auto res = batchRenamePairs(pairs); !res.has_value())
            return res.error().toQString();
        mUndoStack.push(SUndoEntry{"Batch Rename", SUndoRename{std::move(pairs)}});
        refreshUndoSignals();
        return {};
    }

    void CLoafCore::undo() {
        if (mUndoBusy || !mUndoStack.canUndo())
            return;
        auto entry = mUndoStack.popUndo();
        if (!entry.has_value())
            return;
        mUndoBusy = true;
        refreshUndoSignals();
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Undoing…"), cancelFlag);
        const auto                         token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, opId, entry = std::move(*entry)]() mutable {
            auto outcome = CUndoStack::executeUndo(std::move(entry));
            CGuiDispatcher::post(token, [this, opId, outcome = std::move(outcome)]() mutable {
                const auto        err   = outcome.error;
                const std::string label = outcome.label;
                mUndoStack.commitUndo(std::move(outcome));
                mUndoBusy = false;
                endOp(opId);
                refreshUndoSignals();
                refreshTrashEmpty();
                if (!err.has_value())
                    emit notify(QStringLiteral("info"), QString::fromStdString(label));
                else
                    emit notify(QStringLiteral("error"), err->toQString());
                emit operation_finished(QStringLiteral("undo"), !err.has_value(), QStringLiteral("{}"));
            });
        });
    }

    void CLoafCore::redo() {
        if (mUndoBusy || !mUndoStack.canRedo())
            return;
        auto entry = mUndoStack.popRedo();
        if (!entry.has_value())
            return;
        mUndoBusy = true;
        refreshUndoSignals();
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Redoing…"), cancelFlag);
        const auto                         token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, opId, entry = std::move(*entry)]() mutable {
            auto outcome = CUndoStack::executeRedo(std::move(entry));
            CGuiDispatcher::post(token, [this, opId, outcome = std::move(outcome)]() mutable {
                const auto        err   = outcome.error;
                const std::string label = outcome.label;
                mUndoStack.commitRedo(std::move(outcome));
                mUndoBusy = false;
                endOp(opId);
                refreshUndoSignals();
                refreshTrashEmpty();
                if (!err.has_value())
                    emit notify(QStringLiteral("info"), QString::fromStdString(label));
                else
                    emit notify(QStringLiteral("error"), err->toQString());
                emit operation_finished(QStringLiteral("redo"), !err.has_value(), QStringLiteral("{}"));
            });
        });
    }

    void CLoafCore::cancel_operation(qint64 opId) {
        std::lock_guard lock(mOpsMutex);
        for (auto& op : mActiveOps) {
            if (op.id == opId && op.cancelFlag)
                op.cancelFlag->store(true, std::memory_order_relaxed);
        }
    }

    void CLoafCore::compress(const QString& pathsJson, const QString& format, const QString& password) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty())
            return;
        const std::filesystem::path        parent  = paths.front().parent_path();
        const std::string                  base    = paths.size() == 1 ? paths.front().filename().string() : std::string("Archive");
        const std::string                  ext     = (format == QLatin1StringView("zip_encrypted")) ? std::string("zip") : format.toStdString();
        const std::filesystem::path        archive = CFileOperationRunner::uniqueName(parent, base + "." + ext);
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Compressing…"), cancelFlag);
        const auto                         token = mDispatcher.token();

        (void)QtConcurrent::run(bulkThreadPool(), [this, token, paths, archive, format, password, opId, cancelFlag]() {
            auto       cancelled = [&]() { return cancelFlag->load(std::memory_order_relaxed); };
            const auto res       = CArchiveService::compress(archive, paths, format.toStdString(), password.toStdString(), cancelled);
            CGuiDispatcher::post(token, [this, opId, res, archive]() {
                endOp(opId);
                QJsonObject out;
                if (res.has_value()) {
                    QJsonArray created;
                    created.append(QString::fromStdString(archive.string()));
                    out.insert(QStringLiteral("created"), created);
                } else if (res.error().code != EErrorCode::Cancelled) {
                    emit notify(QStringLiteral("error"), res.error().toQString());
                }
                emit operation_finished(QStringLiteral("compress"), res.has_value(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    void CLoafCore::extract(const QString& archivePath, bool intoSubfolder, const QString& password) {
        const std::filesystem::path        archive(archivePath.toStdString());
        const std::filesystem::path        targetDir = archive.parent_path();
        std::shared_ptr<std::atomic<bool>> cancelFlag;
        const std::int64_t                 opId  = beginOp(QStringLiteral("Extracting…"), cancelFlag);
        const auto                         token = mDispatcher.token();

        (void)QtConcurrent::run(bulkThreadPool(), [this, token, archive, targetDir, intoSubfolder, password, opId, cancelFlag]() {
            auto       cancelled = [&]() { return cancelFlag->load(std::memory_order_relaxed); };
            const auto res       = CArchiveService::extractSafely(archive, targetDir, intoSubfolder, password.toStdString(), static_cast<std::uint64_t>(opId), cancelled);
            CGuiDispatcher::post(token, [this, opId, res, archive, intoSubfolder, password]() {
                endOp(opId);
                QJsonObject out;
                if (res.has_value()) {
                    QJsonArray created;
                    for (const auto& p : *res)
                        created.append(QString::fromStdString(p.string()));
                    out.insert(QStringLiteral("created"), created);
                } else if (res.error().code == EErrorCode::NeedPassword) {
                    QJsonObject req;
                    req.insert(QStringLiteral("kind"), QStringLiteral("archive"));
                    req.insert(QStringLiteral("archive"), QString::fromStdString(archive.string()));
                    req.insert(QStringLiteral("into_subfolder"), intoSubfolder);
                    req.insert(QStringLiteral("error"), !password.isEmpty());
                    emit password_required(QString::fromUtf8(QJsonDocument(req).toJson(QJsonDocument::Compact)));
                } else if (res.error().code != EErrorCode::Cancelled) {
                    emit notify(QStringLiteral("error"), res.error().toQString());
                }
                emit operation_finished(QStringLiteral("extract"), res.has_value(), QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
            });
        });
    }

    bool CLoafCore::is_archive_file(const QString& path) const {
        return CArchiveService::kindOf(std::filesystem::path(path.toStdString())).has_value();
    }

    void CLoafCore::set_starred(const QString& pathsJson, bool on) {
        for (const auto& p : parseLocalPaths(pathsJson.toStdString()))
            (void)CDesktopIntegration::setStarred(p, on);
        emit starred_changed();
    }

    QString CLoafCore::set_permissions(const QString& path, int mode, bool recursive) {
        const auto res = CFileInfoProvider::setPermissions(std::filesystem::path(path.toStdString()), static_cast<std::uint32_t>(mode), recursive);
        return res.has_value() ? QString{} : res.error().toQString();
    }

    void CLoafCore::start_set_permissions(const QString& path, int mode, bool recursive) {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, path, mode, recursive]() {
            const auto    res = CFileInfoProvider::setPermissions(std::filesystem::path(path.toStdString()), static_cast<std::uint32_t>(mode), recursive);
            const QString err = res.has_value() ? QString{} : res.error().toQString();
            CGuiDispatcher::post(token, [this, path, err]() { emit permissions_changed(path, err); });
        });
    }

    QString CLoafCore::get_item_info(const QString& path) const {
        return QString::fromUtf8(QJsonDocument(CFileInfoProvider::itemInfo(std::filesystem::path(path.toStdString()))).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::quick_look(const QString& path) const {
        const SQuickLook ql = CFileInfoProvider::quickLook(std::filesystem::path(path.toStdString()));
        QJsonObject      o;
        o.insert(QStringLiteral("name"), QString::fromStdString(ql.name));
        o.insert(QStringLiteral("path"), QString::fromStdString(ql.path));
        o.insert(QStringLiteral("kind"), QString::fromStdString(ql.kind));
        o.insert(QStringLiteral("language"), QString::fromStdString(ql.language));
        o.insert(QStringLiteral("text"), QString::fromStdString(ql.text));
        o.insert(QStringLiteral("truncated"), ql.truncated);
        o.insert(QStringLiteral("image_url"), QString::fromStdString(ql.imageUrl));
        o.insert(QStringLiteral("thumb_id"), QString::fromStdString(ql.thumbId));
        o.insert(QStringLiteral("size_str"), QString::fromStdString(ql.sizeStr));
        o.insert(QStringLiteral("modified"), static_cast<qint64>(ql.modified));
        o.insert(QStringLiteral("mime"), QString::fromStdString(ql.mime));
        o.insert(QStringLiteral("note"), QString::fromStdString(ql.note));
        return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }

    void CLoafCore::start_quick_look(const QString& path) {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, path]() {
            const QString json = quick_look(path);
            CGuiDispatcher::post(token, [this, path, json]() { emit quick_look_ready(path, json); });
        });
    }

    void CLoafCore::start_dir_size(const QString& key, const QString& pathsJson) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, key, paths]() {
            auto isCancelled = [&]() {
                std::scoped_lock lock(token->mutex);
                return token->target == nullptr;
            };
            const auto  measured = measureDetailed(paths, isCancelled);
            QJsonObject o;
            o.insert(QStringLiteral("bytes"), static_cast<qint64>(measured.bytes));
            o.insert(QStringLiteral("count"), static_cast<qint64>(measured.count));
            o.insert(QStringLiteral("text"), QString::fromStdString(formatSize(measured.bytes)));
            const QString json = QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, key, json]() { emit dir_size_ready(key, json); });
        });
    }

    void CLoafCore::start_item_details(const QString& path) {
        const auto        token = mDispatcher.token();
        const std::string p     = path.toStdString();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, path, p]() {
            const std::vector<std::string> cols = {"dimensions", "duration", "camera", "date_taken", "artist", "album", "title", "bitrate", "codec", "pages"};
            const auto                     map  = CFileInfoProvider::extractBatch({p}, cols);
            QJsonArray                     arr;
            if (const auto it = map.find(p); it != map.end()) {
                for (const auto& [k, v] : it->second) {
                    if (v.empty())
                        continue;
                    QJsonObject row;
                    row.insert(QStringLiteral("label"), QString::fromStdString(k));
                    row.insert(QStringLiteral("value"), QString::fromStdString(v));
                    arr.append(row);
                }
            }
            const QString json = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, path, json]() { emit item_details_ready(path, json); });
        });
    }

    QString CLoafCore::complete_path(const QString& input, bool showHidden) const {
        return QString::fromStdString(completePath(input.toStdString(), showHidden));
    }

    void CLoafCore::copy_text(const QString& text) const {
        CNativeBridge::instance()->setClipboardText(text);
    }

    void CLoafCore::open_item(const QString& path) {
        const std::filesystem::path p(path.toStdString());
        const QString               mime = QMimeDatabase().mimeTypeForFile(path).name();
        CDesktopIntegration::addRecent(p, mime.toStdString());
        if (const auto app = CDesktopIntegration::defaultFor(mime.toStdString())) {
            if (const auto res = CDesktopIntegration::launchApp(*app, {p}); res.has_value())
                return;
        }
        QDesktopServices::openUrl(QUrl::fromLocalFile(path));
    }

    void CLoafCore::open_uri(const QString& uri) {
        QDesktopServices::openUrl(QUrl(uri));
    }

    QString CLoafCore::open_with_apps(const QString& path) const {
        const std::string mime  = QMimeDatabase().mimeTypeForFile(path).name().toStdString();
        const std::string theme = mIconTheme.toStdString();
        QJsonArray        arr;
        for (const auto& app : CDesktopIntegration::appsForMime(mime))
            arr.append(appToJson(app, theme));
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::open_with_data(const QString& path) const {
        const std::string mime  = QMimeDatabase().mimeTypeForFile(path).name().toStdString();
        const std::string theme = mIconTheme.toStdString();
        QJsonArray        rec;
        for (const auto& app : CDesktopIntegration::appsForMime(mime))
            rec.append(appToJson(app, theme));
        const auto  def = CDesktopIntegration::defaultFor(mime);
        QJsonObject o;
        o.insert(QStringLiteral("recommended"), rec);
        o.insert(QStringLiteral("recent"), QJsonArray{});
        o.insert(QStringLiteral("defaultId"), def ? QString::fromStdString(def->id) : QString{});
        o.insert(QStringLiteral("hasOthers"), true);
        return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::all_open_with_apps() const {
        const std::string theme = mIconTheme.toStdString();
        QJsonArray        arr;
        for (const auto& app : CDesktopIntegration::allApps()) {
            if (!app.noDisplay)
                arr.append(appToJson(app, theme));
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::apps_for_mime(const QString& mime) const {
        const std::string theme = mIconTheme.toStdString();
        QJsonArray        arr;
        for (const auto& app : CDesktopIntegration::appsForMime(mime.toStdString()))
            arr.append(appToJson(app, theme));
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::default_app_for(const QString& path) const {
        const std::string mime = QMimeDatabase().mimeTypeForFile(path).name().toStdString();
        if (const auto app = CDesktopIntegration::defaultFor(mime))
            return QString::fromStdString(app->id);
        return {};
    }

    QString CLoafCore::user_default_app_for_mime(const QString& mime) const {
        if (const auto id = CDesktopIntegration::userDefaultApp(mime.toStdString()))
            return QString::fromStdString(*id);
        return {};
    }

    void CLoafCore::set_default_app(const QString& path, const QString& appId) {
        const std::string mime = QMimeDatabase().mimeTypeForFile(path).name().toStdString();
        set_default_mime_app(QString::fromStdString(mime), appId);
    }

    void CLoafCore::set_default_mime_app(const QString& mime, const QString& appId) {
        if (const auto res = CDesktopIntegration::setDefaultApp(mime.toStdString(), appId.toStdString()); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
    }

    void CLoafCore::clear_default_mime_app(const QString& mime) {
        if (const auto res = CDesktopIntegration::clearDefaultApp(mime.toStdString()); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
    }

    QString CLoafCore::used_mime_types() const {
        struct SMimeEntry {
            const char* mime;
            const char* label;
            const char* icon;
            bool        archive;
        };
        static constexpr SMimeEntry kCommon[] = {
            {"text/plain", "Plain Text", "file-text", false},     {"application/pdf", "PDF Document", "file-pdf", false},
            {"image/png", "PNG Image", "image", false},           {"image/jpeg", "JPEG Image", "image", false},
            {"video/mp4", "MP4 Video", "video", false},           {"audio/mpeg", "MP3 Audio", "music", false},
            {"application/zip", "ZIP Archive", "file-zip", true},
        };
        QJsonArray arr;
        for (const auto& m : kCommon) {
            QJsonObject o;
            o.insert(QStringLiteral("mime"), QString::fromLatin1(m.mime));
            o.insert(QStringLiteral("label"), QString::fromLatin1(m.label));
            o.insert(QStringLiteral("icon"), QString::fromLatin1(m.icon));
            o.insert(QStringLiteral("archive"), m.archive);
            arr.append(o);
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    void CLoafCore::open_with_app(const QString& pathsJson, const QString& appId) {
        const auto app = CDesktopIntegration::findApp(appId.toStdString());
        if (!app.has_value()) {
            emit notify(QStringLiteral("error"), QStringLiteral("Application not found"));
            return;
        }
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (const auto res = CDesktopIntegration::launchApp(*app, paths); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
    }

    void CLoafCore::run_executable(const QString& path) {
        const std::filesystem::path p(path.toStdString());
        QProcess::startDetached(path, {}, QString::fromStdString(p.parent_path().string()));
    }

    bool CLoafCore::is_runnable(const QString& path) const {
        struct stat st{};
        if (::stat(path.toUtf8().constData(), &st) != 0)
            return false;
        return S_ISREG(st.st_mode) && ((st.st_mode & 0111) != 0);
    }

    void CLoafCore::run_custom_command(const QString& command, const QString& targetPath) {
        const std::string cmd = command.toStdString();
        if (CDesktopIntegration::usesShellSyntax(cmd)) {
            const std::string script = CDesktopIntegration::commandScript(cmd);
            QProcess::startDetached(QStringLiteral("/bin/sh"), {QStringLiteral("-c"), QString::fromStdString(script), QStringLiteral("loaf"), targetPath});
            return;
        }
        auto tokens = CDesktopIntegration::tokenize(cmd);
        if (tokens.empty())
            return;
        const QString prog        = QString::fromStdString(tokens.front());
        const QString targetUri   = QUrl::fromLocalFile(targetPath).toString();
        bool          substituted = false;
        QStringList   args;
        for (std::size_t i = 1; i < tokens.size(); ++i) {
            const std::string& tok = tokens[i];
            if (tok == "%f" || tok == "%F") {
                args.append(targetPath);
                substituted = true;
            } else if (tok == "%u" || tok == "%U") {
                args.append(targetUri);
                substituted = true;
            } else {
                args.append(QString::fromStdString(tok));
            }
        }
        if (!substituted)
            args.append(targetPath);
        QProcess::startDetached(prog, args);
    }

    void CLoafCore::open_terminal(const QString& dir) {
        if (const auto res = CDesktopIntegration::openTerminalIn(std::filesystem::path(dir.toStdString())); !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
    }

    QString CLoafCore::available_terminal_options_json() const {
        return QString::fromStdString(CDesktopIntegration::availableTerminalOptionsJson(mIconTheme.toStdString()));
    }

    void CLoafCore::open_new_window(const QString& path) {
        const QString exe = QCoreApplication::applicationFilePath();
        QStringList   args{QStringLiteral("--new-window")};
        if (!path.isEmpty())
            args.append(path);
        QProcess::startDetached(exe, args);
    }

    void CLoafCore::open_as_admin(const QString& path, const QString& fontFamily, double fontFactor) {
        const QString pkexec = QStandardPaths::findExecutable(QStringLiteral("pkexec"));
        if (pkexec.isEmpty()) {
            emit notify(QStringLiteral("error"), QStringLiteral("pkexec is not installed"));
            return;
        }
        const auto snapRes = CSettingsStore::buildAdminSnapshot(mWallpaperColorsJson.isEmpty() ? std::nullopt : std::optional<std::string>(mWallpaperColorsJson.toStdString()),
                                                                mIsDark, fontFamily.isEmpty() ? std::nullopt : std::optional<std::string>(fontFamily.toStdString()),
                                                                fontFactor > 0.0 ? std::optional<double>(fontFactor) : std::nullopt,
                                                                mPlacesJson.isEmpty() ? std::nullopt : std::optional<std::string>(mPlacesJson.toStdString()));
        const std::string snapJson = snapRes.has_value() ? *snapRes : std::string(R"({"version":1,"settings":{}})");
        const auto        spec     = buildAdminCommand(std::filesystem::path(pkexec.toStdString()), std::filesystem::path(QCoreApplication::applicationFilePath().toStdString()),
                                                       std::filesystem::path(path.toStdString()), snapJson);
        QStringList       args;
        for (const auto& a : spec.args)
            args.append(QString::fromStdString(a));
        QProcess::startDetached(QString::fromStdString(spec.program.string()), args);
    }

    QString CLoafCore::templates_json() const {
        return QString::fromUtf8(QJsonDocument(menuFilesToJson(CDesktopIntegration::templates())).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::scripts_json() const {
        return QString::fromUtf8(QJsonDocument(menuFilesToJson(CDesktopIntegration::scripts())).toJson(QJsonDocument::Compact));
    }

    void CLoafCore::run_script(const QString& scriptPath, const QString& currentDir, const QString& selectedJson) {
        const auto selected = parseLocalPaths(selectedJson.toStdString());
        if (const auto res = CDesktopIntegration::runScript(std::filesystem::path(scriptPath.toStdString()), std::filesystem::path(currentDir.toStdString()), selected);
            !res.has_value())
            emit notify(QStringLiteral("error"), res.error().toQString());
    }

    void CLoafCore::preview_mtp(const QString& path) {
        const auto parsed = SMtpLocation::parse(path.toStdString());
        if (!parsed) {
            emit notify(QStringLiteral("error"), QStringLiteral("Invalid MTP file path"));
            return;
        }
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token, loc = *parsed]() {
            const auto res = CMtpService::downloadToTemp(loc);
            CGuiDispatcher::post(token, [this, res]() {
                if (res.has_value())
                    emit mtp_preview_ready(QString::fromStdString(res->string()));
                else
                    emit notify(QStringLiteral("error"), res.error().toQString());
            });
        });
    }

    QString CLoafCore::save_network_profile(const QString& id, const QString& protocol, const QString& name, const QString& server, const QString& share, const QString& username,
                                            const QString& domain, int port, bool ssl) {
        const std::string srv = server.trimmed().toStdString();
        if (srv.empty())
            return {};
        SNetworkProfile prof;
        prof.id       = id.isEmpty() ? std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) : id.toStdString();
        prof.protocol = (protocol == QLatin1StringView("webdav")) ? ENetworkProtocol::Webdav : ENetworkProtocol::Smb;
        prof.name     = name.trimmed().toStdString();
        prof.server   = srv;
        prof.share    = share.trimmed().toStdString();
        prof.username = username.trimmed().toStdString();
        prof.domain   = domain.trimmed().toStdString();
        if (port > 0 && port <= 65535)
            prof.port = static_cast<std::uint16_t>(port);
        prof.ssl = ssl;

        bool replaced = false;
        for (auto& existing : mNetworkProfiles) {
            if (existing.id == prof.id) {
                existing = prof;
                replaced = true;
                break;
            }
        }
        if (!replaced)
            mNetworkProfiles.push_back(prof);

        saveNetworkProfiles();
        loadNetworkProfiles();
        load_places();
        return QString::fromStdString(prof.id);
    }

    void CLoafCore::remove_network_profile(const QString& id) {
        const std::string target = id.toStdString();
        std::erase_if(mNetworkProfiles, [&](const SNetworkProfile& p) { return p.id == target; });
        saveNetworkProfiles();
        loadNetworkProfiles();
        load_places();
    }

    void CLoafCore::connect_network(const QString& id, const QString& password, bool remember) {
        const std::string target = id.toStdString();
        for (const auto& p : mNetworkProfiles) {
            if (p.id != target)
                continue;
            const SNetworkProfile prof  = p;
            const std::string     pw    = password.toStdString();
            const auto            token = mDispatcher.token();
            emit                  notify(QStringLiteral("info"), QStringLiteral("Connecting to ") + QString::fromStdString(prof.label()));
            (void)QtConcurrent::run(interactiveThreadPool(), [this, token, prof, pw, remember]() {
                const auto res = CNetworkService::mountProfile(prof, pw.empty() ? std::nullopt : std::optional<std::string_view>(pw), remember);
                CGuiDispatcher::post(token, [this, prof, pw, res]() {
                    if (res.ok) {
                        loadNetworkProfiles();
                        load_places();
                        emit smb_mounted(QString::fromStdString(prof.id), QString::fromStdString(res.mountPoint));
                        return;
                    }
                    if (res.authRequired) {
                        QJsonObject req;
                        req.insert(QStringLiteral("kind"), prof.protocol == ENetworkProtocol::Smb ? QStringLiteral("smb") : QStringLiteral("network"));
                        req.insert(QStringLiteral("id"), QString::fromStdString(prof.id));
                        req.insert(QStringLiteral("server"), QString::fromStdString(prof.server));
                        req.insert(QStringLiteral("username"), QString::fromStdString(prof.username));
                        req.insert(QStringLiteral("error"), !pw.empty());
                        emit password_required(QString::fromUtf8(QJsonDocument(req).toJson(QJsonDocument::Compact)));
                        return;
                    }
                    emit notify(QStringLiteral("error"), QString::fromStdString(res.error));
                });
            });
            return;
        }
    }

    void CLoafCore::disconnect_network(const QString& id) {
        const std::string target = id.toStdString();
        for (const auto& p : mNetworkProfiles) {
            if (p.id != target)
                continue;
            const SNetworkProfile prof  = p;
            const auto            token = mDispatcher.token();
            (void)QtConcurrent::run(interactiveThreadPool(), [this, token, prof]() {
                const auto res = CNetworkService::unmountProfile(prof);
                CGuiDispatcher::post(token, [this, res]() {
                    loadNetworkProfiles();
                    load_places();
                    if (!res.has_value())
                        emit notify(QStringLiteral("error"), res.error().toQString());
                });
            });
            return;
        }
    }

    void CLoafCore::refresh_smb_discovery() {
        if (!mSmbDiscoveryEnabled || mSmbDiscoveryScanning)
            return;
        mSmbDiscoveryScanning = true;
        emit       smb_discovery_scanningChanged();
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token]() {
            const auto            discovered = CNetworkService::discoverSmbServers();
            std::set<std::string> ignored;
            if (const auto raw = CSettingsStore::get("ignoredSmbServers")) {
                const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
                if (doc.isArray()) {
                    for (const QJsonValue& v : doc.array()) {
                        if (v.isString())
                            ignored.insert(CNetworkService::normalizedServer(v.toString().toStdString()));
                    }
                }
            }
            QJsonArray arr;
            for (const auto& srv : discovered) {
                if (ignored.contains(CNetworkService::normalizedServer(srv.server)))
                    continue;
                QJsonObject o;
                o.insert(QStringLiteral("server"), QString::fromStdString(srv.server));
                o.insert(QStringLiteral("name"), QString::fromStdString(srv.name));
                o.insert(QStringLiteral("address"), QString::fromStdString(srv.address));
                o.insert(QStringLiteral("source"), QString::fromStdString(srv.source));
                QJsonArray shares;
                for (const auto& sh : srv.shares)
                    shares.append(QString::fromStdString(sh));
                o.insert(QStringLiteral("shares"), shares);
                arr.append(o);
            }
            const QString json = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
            CGuiDispatcher::post(token, [this, json]() {
                mSmbDiscoveryScanning = false;
                emit smb_discovery_scanningChanged();
                if (mSmbDiscoveredJson != json) {
                    mSmbDiscoveredJson = json;
                    emit smb_discovered_jsonChanged();
                }
            });
        });
    }

    void CLoafCore::set_smb_discovery_enabled(bool enabled) {
        mSmbDiscoveryEnabled = enabled;
    }

    void CLoafCore::add_smb_discovered(const QString& server, const QString& share) {
        (void)save_network_profile({}, QStringLiteral("smb"), share.isEmpty() ? server : share, server, share, {}, {}, 0, false);
    }

    void CLoafCore::ignore_smb_server(const QString& server) {
        const std::string norm = CNetworkService::normalizedServer(server.toStdString());
        if (norm.empty())
            return;
        std::set<std::string> ignored;
        if (const auto raw = CSettingsStore::get("ignoredSmbServers")) {
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
            if (doc.isArray()) {
                for (const QJsonValue& v : doc.array()) {
                    if (v.isString())
                        ignored.insert(CNetworkService::normalizedServer(v.toString().toStdString()));
                }
            }
        }
        ignored.insert(norm);
        QJsonArray arr;
        for (const auto& s : ignored)
            arr.append(QString::fromStdString(s));
        CSettingsStore::set("ignoredSmbServers", QJsonDocument(arr).toJson(QJsonDocument::Compact).toStdString());
        refresh_smb_discovery();
    }

    void CLoafCore::unignore_smb_server(const QString& server) {
        const std::string norm = CNetworkService::normalizedServer(server.toStdString());
        if (norm.empty())
            return;
        std::set<std::string> ignored;
        if (const auto raw = CSettingsStore::get("ignoredSmbServers")) {
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
            if (doc.isArray()) {
                for (const QJsonValue& v : doc.array()) {
                    if (v.isString())
                        ignored.insert(CNetworkService::normalizedServer(v.toString().toStdString()));
                }
            }
        }
        ignored.erase(norm);
        QJsonArray arr;
        for (const auto& s : ignored)
            arr.append(QString::fromStdString(s));
        CSettingsStore::set("ignoredSmbServers", QJsonDocument(arr).toJson(QJsonDocument::Compact).toStdString());
        refresh_smb_discovery();
    }

    void CLoafCore::start_share(const QString& pathsJson) {
        const auto paths = parseLocalPaths(pathsJson.toStdString());
        if (paths.empty()) {
            emit share_link_error(QStringLiteral("No files selected to share"));
            return;
        }
        auto*        svc = new CShareService(this);
        SShareConfig cfg;
        cfg.targetPath     = paths.front();
        cfg.useCloudflared = mCloudflaredReady;
        const auto res     = svc->startShare(cfg);
        if (!res.has_value()) {
            svc->deleteLater();
            emit share_link_error(res.error().toQString());
            return;
        }
        const QString id = QString::number(mNextShareId++);
        mActiveShares.push_back(SActiveShare{id, *res, QString::fromStdString(paths.front().filename().string()), svc});
        QObject::connect(svc, &CShareService::shareUrlChanged, this, [this, id](const QString& newUrl) {
            for (auto& s : mActiveShares) {
                if (s.id == id) {
                    s.url = newUrl;
                    emit share_link_ready(id, newUrl);
                    break;
                }
            }
        });
        QObject::connect(svc, &CShareService::shareStopped, this, [this, id, svc]() {
            std::erase_if(mActiveShares, [&](const SActiveShare& s) { return s.id == id; });
            svc->deleteLater();
        });
        emit share_link_ready(id, *res);
    }

    void CLoafCore::cancel_share(const QString& shareId) {
        for (auto it = mActiveShares.begin(); it != mActiveShares.end(); ++it) {
            if (it->id == shareId) {
                CShareService* svc = it->service;
                mActiveShares.erase(it);
                if (svc != nullptr) {
                    svc->disconnect(this);
                    svc->stopShare();
                    svc->deleteLater();
                }
                return;
            }
        }
    }

    QString CLoafCore::list_shares_json() const {
        QJsonArray arr;
        for (const auto& s : mActiveShares) {
            QJsonObject o;
            o.insert(QStringLiteral("id"), s.id);
            o.insert(QStringLiteral("name"), s.name);
            o.insert(QStringLiteral("url"), s.url);
            arr.append(o);
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    QString CLoafCore::share_links_json(const QString& shareId) const {
        auto makeEntry = [](const QString& kind, const QString& label, const QString& url) {
            const SQrMatrix qr = CShareService::encodeQr(url.toStdString());
            QJsonObject     qrObj;
            qrObj.insert(QStringLiteral("size"), qr.size);
            qrObj.insert(QStringLiteral("bits"), QString::fromStdString(qr.bits));
            QJsonObject o;
            o.insert(QStringLiteral("kind"), kind);
            o.insert(QStringLiteral("label"), label);
            o.insert(QStringLiteral("url"), url);
            o.insert(QStringLiteral("qr"), qrObj);
            return o;
        };
        QJsonArray arr;
        for (const auto& s : mActiveShares) {
            if (s.id != shareId)
                continue;
            const QString tunnelUrl = s.service != nullptr ? s.service->tunnelUrl() : QString{};
            const QString lanUrl    = s.service != nullptr ? s.service->lanUrl() : s.url;
            if (!tunnelUrl.isEmpty())
                arr.append(makeEntry(QStringLiteral("public"), QStringLiteral("Public Link"), tunnelUrl));
            if (!lanUrl.isEmpty())
                arr.append(makeEntry(QStringLiteral("lan"), QStringLiteral("Local Network"), lanUrl));
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

    bool CLoafCore::is_cloudflared_installed() const {
        return !QStandardPaths::findExecutable(QStringLiteral("cloudflared")).isEmpty();
    }

    void CLoafCore::install_cloudflared() {
        emit notify(QStringLiteral("info"), QStringLiteral("Install cloudflared from your system package manager"));
    }

    void CLoafCore::onPortalSettingChanged(const QString& ns, const QString& key, const QDBusVariant& value) {
        if (ns != QLatin1StringView("org.freedesktop.appearance") || key != QLatin1StringView("color-scheme"))
            return;
        QVariant inner = value.variant();
        if (inner.canConvert<QDBusVariant>())
            inner = inner.value<QDBusVariant>().variant();
        bool       ok   = false;
        const uint code = inner.toUInt(&ok);
        if (!ok || (code != 1U && code != 2U))
            return;
        const bool nextDark = (code == 1U);
        if (nextDark != mIsDark) {
            mIsDark = nextDark;
            emit is_darkChanged();
        }
    }

    std::int64_t CLoafCore::beginOp(const QString& title, std::shared_ptr<std::atomic<bool>>& cancelOut) {
        cancelOut       = std::make_shared<std::atomic<bool>>(false);
        std::int64_t id = 0;
        {
            std::lock_guard lock(mOpsMutex);
            id = mNextOpId++;
            mActiveOps.push_back(SActiveOp{id, title, -1.0, {}, cancelOut});
        }
        publishOperations();
        return id;
    }

    void CLoafCore::updateOp(std::int64_t id, double progress, const QString& speed) {
        bool found = false;
        {
            std::lock_guard lock(mOpsMutex);
            for (auto& op : mActiveOps) {
                if (op.id == id) {
                    op.progress = progress;
                    op.speed    = speed;
                    found       = true;
                    break;
                }
            }
        }
        if (found)
            publishOperations();
    }

    void CLoafCore::endOp(std::int64_t id) {
        {
            std::lock_guard lock(mOpsMutex);
            std::erase_if(mActiveOps, [id](const SActiveOp& op) { return op.id == id; });
        }
        publishOperations();
    }

    void CLoafCore::publishOperations() {
        QJsonArray arr;
        bool       nowBusy = false;
        {
            std::lock_guard lock(mOpsMutex);
            nowBusy = !mActiveOps.empty();
            for (const auto& op : mActiveOps) {
                QJsonObject o;
                o.insert(QStringLiteral("id"), static_cast<qint64>(op.id));
                o.insert(QStringLiteral("title"), op.title);
                o.insert(QStringLiteral("progress"), op.progress);
                o.insert(QStringLiteral("speed"), op.speed);
                arr.append(o);
            }
        }
        mOperationsJson = QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
        emit operations_jsonChanged();
        if (nowBusy != mBusy) {
            mBusy = nowBusy;
            emit busyChanged();
        }
    }

    void CLoafCore::refreshTrashEmpty() {
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(interactiveThreadPool(), [this, token]() {
            const bool empty = CTrashService::list().empty();
            CGuiDispatcher::post(token, [this, empty]() {
                if (mTrashEmpty == empty)
                    return;
                mTrashEmpty = empty;
                emit trash_emptyChanged();
            });
        });
    }

    void CLoafCore::refreshUndoSignals() {
        emit can_undoChanged();
        emit can_redoChanged();
    }

    void CLoafCore::loadNetworkProfiles() {
        mNetworkProfiles.clear();
        auto raw             = CSettingsStore::get("networkProfiles");
        bool migratedFromSmb = false;
        if (!raw.has_value() || raw->empty() || *raw == "[]") {
            if (const auto legacy = CSettingsStore::get("smbProfiles"); legacy.has_value() && !legacy->empty() && *legacy != "[]") {
                raw             = legacy;
                migratedFromSmb = true;
            }
        }
        if (raw.has_value()) {
            const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
            if (doc.isArray()) {
                for (const QJsonValue& v : doc.array()) {
                    const QJsonObject o = v.toObject();
                    SNetworkProfile   p;
                    p.id         = o.value(QStringLiteral("id")).toString().toStdString();
                    p.protocol   = o.value(QStringLiteral("protocol")).toString() == QLatin1StringView("webdav") ? ENetworkProtocol::Webdav : ENetworkProtocol::Smb;
                    p.name       = o.value(QStringLiteral("name")).toString().toStdString();
                    p.server     = o.value(QStringLiteral("server")).toString().toStdString();
                    p.share      = o.value(QStringLiteral("share")).toString().toStdString();
                    p.username   = o.value(QStringLiteral("username")).toString().toStdString();
                    p.domain     = o.value(QStringLiteral("domain")).toString().toStdString();
                    const int pt = o.value(QStringLiteral("port")).toInt();
                    if (pt > 0 && pt <= 65535)
                        p.port = static_cast<std::uint16_t>(pt);
                    p.ssl = o.value(QStringLiteral("ssl")).toBool(true);
                    if (!p.id.empty() && !p.server.empty())
                        mNetworkProfiles.push_back(std::move(p));
                }
            }
        }
        if (migratedFromSmb && !mNetworkProfiles.empty())
            saveNetworkProfiles();
        QJsonArray allArr;
        QJsonArray smbArr;
        for (const auto& p : mNetworkProfiles) {
            const QJsonObject o = profileToJson(p);
            allArr.append(o);
            if (p.protocol == ENetworkProtocol::Smb)
                smbArr.append(o);
        }
        mNetworkProfilesJson = QString::fromUtf8(QJsonDocument(allArr).toJson(QJsonDocument::Compact));
        mSmbProfilesJson     = QString::fromUtf8(QJsonDocument(smbArr).toJson(QJsonDocument::Compact));
        emit network_profiles_jsonChanged();
        emit smb_profiles_jsonChanged();
    }

    void CLoafCore::saveNetworkProfiles() const {
        QJsonArray arr;
        for (const auto& p : mNetworkProfiles)
            arr.append(profileToJson(p));
        CSettingsStore::set("networkProfiles", QJsonDocument(arr).toJson(QJsonDocument::Compact).toStdString());
    }

    void CLoafCore::release_heap() const {
        CThumbnailProvider::clearMemoryCache();
        releaseUnusedHeap();
    }

} // namespace loaf
