#pragma once

#include "../desktop/drive_manager.hpp"
#include "../network/network_service.hpp"
#include "gui_dispatcher.hpp"
#include "undo_stack.hpp"

#include "qdbusextratypes.h"
#include "qobject.h"
#include "qqmlintegration.h"
#include "qstring.h"

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace loaf {

    class CDeviceWatcher;
    class CFolderWatcher;
    class CShareService;

    // Ownership: QML-parented when instantiated in the root window, or C++-parented in tests.
    class CLoafCore : public QObject {
        Q_OBJECT

        Q_PROPERTY(QString version READ version CONSTANT)
        Q_PROPERTY(QString channel READ channel CONSTANT)
        Q_PROPERTY(QString buildCommit READ buildCommit CONSTANT)
        Q_PROPERTY(bool is_dark READ isDark NOTIFY is_darkChanged)
        Q_PROPERTY(QString wallpaper_colors_json READ wallpaperColorsJson NOTIFY wallpaper_colors_jsonChanged)
        Q_PROPERTY(QString hostname READ hostname CONSTANT)
        Q_PROPERTY(QString device_type READ deviceType CONSTANT)
        Q_PROPERTY(QString pc_name READ pcName NOTIFY pc_nameChanged)
        Q_PROPERTY(QString icon_theme READ iconTheme NOTIFY icon_themeChanged)
        Q_PROPERTY(QString places_json READ placesJson NOTIFY places_jsonChanged)
        Q_PROPERTY(QString drives_json READ drivesJson NOTIFY drives_jsonChanged)
        Q_PROPERTY(QString operations_json READ operationsJson NOTIFY operations_jsonChanged)
        Q_PROPERTY(QString frequent_dirs_json READ frequentDirsJson NOTIFY frequent_dirs_jsonChanged)
        Q_PROPERTY(QString network_profiles_json READ networkProfilesJson NOTIFY network_profiles_jsonChanged)
        Q_PROPERTY(QString smb_profiles_json READ smbProfilesJson NOTIFY smb_profiles_jsonChanged)
        Q_PROPERTY(QString smb_discovered_json READ smbDiscoveredJson NOTIFY smb_discovered_jsonChanged)
        Q_PROPERTY(bool smb_discovery_scanning READ smbDiscoveryScanning NOTIFY smb_discovery_scanningChanged)
        Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
        Q_PROPERTY(bool can_undo READ canUndo NOTIFY can_undoChanged)
        Q_PROPERTY(bool can_redo READ canRedo NOTIFY can_redoChanged)
        Q_PROPERTY(bool trash_empty READ trashEmpty NOTIFY trash_emptyChanged)
        Q_PROPERTY(bool cloudflared_ready READ cloudflaredReady NOTIFY cloudflared_readyChanged)
        Q_PROPERTY(bool low_end_hardware READ lowEndHardware CONSTANT)

      public:
        explicit CLoafCore(QObject* parent = nullptr);
        ~CLoafCore() override;

        [[nodiscard]] QString version() const;
        [[nodiscard]] QString channel() const;
        [[nodiscard]] QString buildCommit() const;
        [[nodiscard]] bool    isDark() const {
            return mIsDark;
        }
        [[nodiscard]] QString wallpaperColorsJson() const {
            return mWallpaperColorsJson;
        }
        [[nodiscard]] QString hostname() const {
            return mHostname;
        }
        [[nodiscard]] QString deviceType() const {
            return mDeviceType;
        }
        [[nodiscard]] QString pcName() const {
            return mPcName;
        }
        [[nodiscard]] QString iconTheme() const {
            return mIconTheme;
        }
        [[nodiscard]] QString placesJson() const {
            return mPlacesJson;
        }
        [[nodiscard]] QString drivesJson() const {
            return mDrivesJson;
        }
        [[nodiscard]] QString operationsJson() const {
            return mOperationsJson;
        }
        [[nodiscard]] QString frequentDirsJson() const {
            return mFrequentDirsJson;
        }
        [[nodiscard]] QString networkProfilesJson() const {
            return mNetworkProfilesJson;
        }
        [[nodiscard]] QString smbProfilesJson() const {
            return mSmbProfilesJson;
        }
        [[nodiscard]] QString smbDiscoveredJson() const {
            return mSmbDiscoveredJson;
        }
        [[nodiscard]] bool smbDiscoveryScanning() const {
            return mSmbDiscoveryScanning;
        }
        [[nodiscard]] bool busy() const {
            return mBusy;
        }
        [[nodiscard]] bool canUndo() const {
            return mUndoStack.canUndo();
        }
        [[nodiscard]] bool canRedo() const {
            return mUndoStack.canRedo();
        }
        [[nodiscard]] bool trashEmpty() const {
            return mTrashEmpty;
        }
        [[nodiscard]] bool cloudflaredReady() const {
            return mCloudflaredReady;
        }
        [[nodiscard]] bool lowEndHardware() const {
            return mLowEndHardware;
        }

        // C++ camelCase API (kept for existing tests)
        Q_INVOKABLE QString getSetting(const QString& key) const;
        Q_INVOKABLE void    setSetting(const QString& key, const QString& value);
        Q_INVOKABLE void    reloadWallpaperColors();
        Q_INVOKABLE QString wallpaperPaletteSourcesJson() const;

        // Settings, language, theme, icons
        Q_INVOKABLE QString get_setting(const QString& key) const {
            return getSetting(key);
        }
        Q_INVOKABLE void set_setting(const QString& key, const QString& value) {
            setSetting(key, value);
        }
        Q_INVOKABLE void reload_wallpaper_colors() {
            reloadWallpaperColors();
        }
        Q_INVOKABLE QString effective_language() const;
        Q_INVOKABLE void    set_language(const QString& lang);
        Q_INVOKABLE QString available_languages() const;
        Q_INVOKABLE bool    language_overridden_by_env() const;
        Q_INVOKABLE QString imported_admin_font_family() const;
        Q_INVOKABLE double  imported_admin_font_factor() const;
        Q_INVOKABLE void    set_pc_custom_name(const QString& name);
        Q_INVOKABLE QString resolve_icon(const QString& source, const QString& name) const;
        Q_INVOKABLE QString icon_themes_json() const;
        Q_INVOKABLE QString theme_icon_names_json(const QString& theme) const;
        Q_INVOKABLE QString set_custom_icon_spec(const QString& path, const QString& specJson);
        Q_INVOKABLE void    clear_custom_icon(const QString& path);

        // Places, bookmarks, frequent dirs, drives
        Q_INVOKABLE void    load_places();
        Q_INVOKABLE QString all_places_json() const;
        Q_INVOKABLE void    add_bookmark(const QString& path);
        Q_INVOKABLE void    remove_bookmark(const QString& path);
        Q_INVOKABLE bool    is_bookmarked(const QString& path) const;
        Q_INVOKABLE void    edit_place(const QString& id, const QString& name, const QString& path);
        Q_INVOKABLE void    move_place(const QString& id, int targetIdx);
        Q_INVOKABLE void    set_place_hidden(const QString& id, bool hidden);
        Q_INVOKABLE void    reset_places();
        Q_INVOKABLE QString user_dir(const QString& key) const;
        Q_INVOKABLE void    refresh_frequent_dirs();
        Q_INVOKABLE void    load_drives();
        Q_INVOKABLE void    mount_drive(const QString& device);
        Q_INVOKABLE void    unmount_drive(const QString& device);
        Q_INVOKABLE void    eject_drive(const QString& disk);
        Q_INVOKABLE void    unlock_drive(const QString& device, const QString& password, bool remember);
        Q_INVOKABLE void    lock_drive(const QString& cryptDevice);
        Q_INVOKABLE void    rename_drive(const QString& device, const QString& label);

        // File operations, trash, undo, archives, info
        Q_INVOKABLE void    transfer(const QString& pathsJson, const QString& destDir, const QString& mode, const QString& resolution);
        Q_INVOKABLE QString check_conflicts(const QString& pathsJson, const QString& destDir) const;
        Q_INVOKABLE void    trash_items(const QString& pathsJson);
        Q_INVOKABLE void    delete_items(const QString& pathsJson);
        Q_INVOKABLE void    restore_items(const QString& pathsJson);
        Q_INVOKABLE void    empty_trash();
        Q_INVOKABLE QString create_folder(const QString& parentDir, const QString& name);
        Q_INVOKABLE QString create_file(const QString& parentDir, const QString& name);
        Q_INVOKABLE QString create_from_template(const QString& templatePath, const QString& destDir);
        Q_INVOKABLE void    start_create_from_template(const QString& templatePath, const QString& destDir);
        Q_INVOKABLE QString create_symlink(const QString& target, const QString& linkPath);
        Q_INVOKABLE QString rename_item(const QString& path, const QString& newName);
        Q_INVOKABLE QString batch_rename(const QString& pairsJson);
        Q_INVOKABLE void    undo();
        Q_INVOKABLE void    redo();
        Q_INVOKABLE void    cancel_operation(qint64 opId);
        Q_INVOKABLE void    compress(const QString& pathsJson, const QString& format, const QString& password);
        Q_INVOKABLE void    extract(const QString& archivePath, bool intoSubfolder, const QString& password);
        Q_INVOKABLE bool    is_archive_file(const QString& path) const;
        Q_INVOKABLE void    set_starred(const QString& pathsJson, bool on);
        Q_INVOKABLE QString set_permissions(const QString& path, int mode, bool recursive);
        Q_INVOKABLE void    start_set_permissions(const QString& path, int mode, bool recursive);
        Q_INVOKABLE QString get_item_info(const QString& path) const;
        Q_INVOKABLE QString quick_look(const QString& path) const;
        Q_INVOKABLE void    start_quick_look(const QString& path);
        Q_INVOKABLE void    start_dir_size(const QString& key, const QString& pathsJson);
        Q_INVOKABLE void    start_item_details(const QString& path);
        Q_INVOKABLE QString complete_path(const QString& input, bool showHidden) const;
        Q_INVOKABLE void    copy_text(const QString& text) const;
        Q_INVOKABLE void    release_heap() const;

        // Applications, templates, scripts, terminal, launch
        Q_INVOKABLE void    open_item(const QString& path);
        Q_INVOKABLE void    open_uri(const QString& uri);
        Q_INVOKABLE QString open_with_apps(const QString& path) const;
        Q_INVOKABLE QString open_with_data(const QString& path) const;
        Q_INVOKABLE QString all_open_with_apps() const;
        Q_INVOKABLE QString apps_for_mime(const QString& mime) const;
        Q_INVOKABLE QString default_app_for(const QString& path) const;
        Q_INVOKABLE QString user_default_app_for_mime(const QString& mime) const;
        Q_INVOKABLE void    set_default_app(const QString& path, const QString& appId);
        Q_INVOKABLE void    set_default_mime_app(const QString& mime, const QString& appId);
        Q_INVOKABLE void    clear_default_mime_app(const QString& mime);
        Q_INVOKABLE QString used_mime_types() const;
        Q_INVOKABLE void    open_with_app(const QString& pathsJson, const QString& appId);
        Q_INVOKABLE void    run_executable(const QString& path);
        Q_INVOKABLE bool    is_runnable(const QString& path) const;
        Q_INVOKABLE void    run_custom_command(const QString& command, const QString& targetPath);
        Q_INVOKABLE void    open_terminal(const QString& dir);
        Q_INVOKABLE QString available_terminal_options_json() const;
        Q_INVOKABLE void    open_new_window(const QString& path);
        Q_INVOKABLE void    open_as_admin(const QString& path, const QString& fontFamily, double fontFactor);
        Q_INVOKABLE QString templates_json() const;
        Q_INVOKABLE QString scripts_json() const;
        Q_INVOKABLE void    run_script(const QString& scriptPath, const QString& currentDir, const QString& selectedJson);
        Q_INVOKABLE void    launch_action(const QString& kind, const QString& target);
        Q_INVOKABLE QString recent_games_json(int limit) const;
        Q_INVOKABLE void    preview_mtp(const QString& path);

        // Network, SMB, rclone, sharing, self-update
        Q_INVOKABLE QString save_network_profile(const QString& id, const QString& protocol, const QString& name, const QString& server, const QString& share,
                                                 const QString& username, const QString& domain, int port, bool ssl);
        Q_INVOKABLE void    remove_network_profile(const QString& id);
        Q_INVOKABLE void    connect_network(const QString& id, const QString& password, bool remember);
        Q_INVOKABLE void    disconnect_network(const QString& id);
        Q_INVOKABLE void    refresh_smb_discovery();
        Q_INVOKABLE void    set_smb_discovery_enabled(bool enabled);
        Q_INVOKABLE void    add_smb_discovered(const QString& server, const QString& share);
        Q_INVOKABLE void    ignore_smb_server(const QString& server);
        Q_INVOKABLE void    unignore_smb_server(const QString& server);
        Q_INVOKABLE QString rclone_context(const QString& path) const;
        Q_INVOKABLE void    rclone_action(const QString& action, const QString& path, const QString& remote);
        Q_INVOKABLE void    start_share(const QString& pathsJson);
        Q_INVOKABLE void    cancel_share(const QString& shareId);
        Q_INVOKABLE QString list_shares_json() const;
        Q_INVOKABLE QString share_links_json(const QString& shareId) const;
        Q_INVOKABLE bool    is_cloudflared_installed() const;
        Q_INVOKABLE void    install_cloudflared();
        Q_INVOKABLE void    share_to_kdeconnect(const QString& deviceId, const QString& pathsJson);
        Q_INVOKABLE QString update_status_json() const;
        Q_INVOKABLE void    start_update(bool apply);

      signals:
        void is_darkChanged();
        void wallpaper_colors_jsonChanged();
        void pc_nameChanged();
        void icon_themeChanged();
        void places_jsonChanged();
        void drives_jsonChanged();
        void operations_jsonChanged();
        void frequent_dirs_jsonChanged();
        void network_profiles_jsonChanged();
        void smb_profiles_jsonChanged();
        void smb_discovered_jsonChanged();
        void smb_discovery_scanningChanged();
        void busyChanged();
        void can_undoChanged();
        void can_redoChanged();
        void trash_emptyChanged();
        void cloudflared_readyChanged();

        void notify(const QString& kind, const QString& text);
        void operation_finished(const QString& kind, bool ok, const QString& resultJson);
        void password_required(const QString& json);
        void smb_mounted(const QString& profileId, const QString& path);
        void share_link_ready(const QString& shareId, const QString& url);
        void share_link_error(const QString& message);
        void rclone_link_ready(const QString& url);
        void starred_changed();
        void mtp_preview_ready(const QString& path);
        void dir_size_ready(const QString& key, const QString& json);
        void item_details_ready(const QString& path, const QString& json);
        void quick_look_ready(const QString& path, const QString& json);
        void permissions_changed(const QString& path, const QString& error);
        void template_created(const QString& destDir, const QString& createdPath, const QString& error);

      private slots:
        void onPortalSettingChanged(const QString& ns, const QString& key, const QDBusVariant& value);

      private:
        struct SActiveOp {
            std::int64_t                       id = 0;
            QString                            title;
            double                             progress = -1.0;
            QString                            speed;
            std::shared_ptr<std::atomic<bool>> cancelFlag;
        };

        struct SActiveShare {
            QString        id;
            QString        url;
            QString        name;
            CShareService* service = nullptr;
        };

        std::int64_t                 beginOp(const QString& title, std::shared_ptr<std::atomic<bool>>& cancelOut);
        void                         updateOp(std::int64_t id, double progress, const QString& speed);
        void                         endOp(std::int64_t id);
        void                         publishOperations();
        void                         refreshTrashEmpty();
        void                         refreshUndoSignals();
        void                         loadNetworkProfiles();
        void                         saveNetworkProfiles() const;
        void                         syncColorsWatchers();

        CFolderWatcher*              mColorsDirWatcher    = nullptr;
        CFolderWatcher*              mColorsTargetWatcher = nullptr;
        CDeviceWatcher*              mDeviceWatcher       = nullptr;
        std::filesystem::path        mWatchedColorsTargetDir;

        bool                         mIsDark = true;
        QString                      mWallpaperColorsJson;
        QString                      mHostname;
        QString                      mDeviceType;
        QString                      mPcName;
        QString                      mIconTheme;
        QString                      mPlacesJson           = QStringLiteral("[]");
        QString                      mDrivesJson           = QStringLiteral("[]");
        QString                      mOperationsJson       = QStringLiteral("[]");
        QString                      mFrequentDirsJson     = QStringLiteral("[]");
        QString                      mNetworkProfilesJson  = QStringLiteral("[]");
        QString                      mSmbProfilesJson      = QStringLiteral("[]");
        QString                      mSmbDiscoveredJson    = QStringLiteral("[]");
        bool                         mSmbDiscoveryScanning = false;
        bool                         mBusy                 = false;
        bool                         mTrashEmpty           = true;
        bool                         mCloudflaredReady     = false;
        bool                         mLowEndHardware       = false;
        bool                         mSmbDiscoveryEnabled  = true;

        std::vector<SDrive>          mDrives;
        std::vector<SNetworkProfile> mNetworkProfiles;
        CUndoStack                   mUndoStack;
        bool                         mUndoBusy = false;
        std::int64_t                 mNextOpId = 1;
        std::vector<SActiveOp>       mActiveOps;
        std::vector<SActiveShare>    mActiveShares;
        std::uint64_t                mNextShareId = 1;
        mutable std::mutex           mOpsMutex;
        CGuiDispatcher               mDispatcher;
    };

} // namespace loaf
