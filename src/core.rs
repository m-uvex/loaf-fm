//! `LoafCore`: the single application-wide object. It owns everything that
//! is not tied to one file view: file operations (with progress, cancel and
//! undo), drives, sidebar places, Open With, previews, settings and theme.
//!
//! Long work runs on worker threads and reports back through
//! `qt_thread().queue(..)`; nothing here blocks the UI thread on disk or
//! external programs except trivially quick calls.

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(bool, is_dark)]
        #[qproperty(QString, wallpaper_colors_json)]
        #[qproperty(QString, palettes_json)]
        #[qproperty(QString, keybinding_files_json)]
        #[qproperty(QString, hostname)]
        /// User-chosen label for the "This PC" page; empty uses the hostname.
        #[qproperty(QString, pc_name)]
        #[qproperty(QString, device_type)]
        // Glyph shown for this computer, and the picked icon as JSON.
        #[qproperty(QString, pc_icon)]
        #[qproperty(QString, pc_icon_spec)]
        #[qproperty(QString, icon_theme)]
        #[qproperty(QString, drives_json)]
        #[qproperty(QString, flash_targets_json)]
        #[qproperty(QString, frequent_dirs_json)]
        #[qproperty(QString, places_json)]
        #[qproperty(QString, network_profiles_json)]
        #[qproperty(QString, smb_profiles_json)]
        #[qproperty(QString, smb_discovered_json)]
        #[qproperty(bool, smb_discovery_scanning)]
        #[qproperty(QString, operations_json)]
        #[qproperty(bool, busy)]
        #[qproperty(bool, can_undo)]
        #[qproperty(bool, can_redo)]
        #[qproperty(QString, undo_text)]
        #[qproperty(QString, redo_text)]
        #[qproperty(bool, trash_empty)]
        #[qproperty(bool, cloudflared_ready)]
        /// SteamGridDB key: "" (none) | "ok" | "bad" | "offline" | "checking"
        #[qproperty(QString, sgdb_status)]
        /// Little RAM or few CPU cores: low-power mode's "Auto" turns on.
        #[qproperty(bool, low_end_hardware)]
        type LoafCore = super::CoreRust;
    }

    unsafe extern "RustQt" {
        /// kind: "info" | "error" | "undo" (offers an Undo button).
        #[qsignal]
        fn notify(self: Pin<&mut LoafCore>, kind: QString, text: QString);
        #[qsignal]
        fn operation_finished(
            self: Pin<&mut LoafCore>,
            kind: QString,
            ok: bool,
            result_json: QString,
        );
        #[qsignal]
        fn mtp_preview_ready(self: Pin<&mut LoafCore>, path: QString);
        /// A device page's connections and battery, for the `device` it asked about.
        #[qsignal]
        fn device_status_ready(self: Pin<&mut LoafCore>, device: QString, json: QString);
        /// A device page's storage, folders and newest files.
        #[qsignal]
        fn device_content_ready(self: Pin<&mut LoafCore>, device: QString, json: QString);
        /// Syncthing state for the folder holding `path` (`{}` when not synced).
        /// LocalSend devices found on the network, as `[{id, name, type}]`.
        #[qsignal]
        fn localsend_devices_ready(self: Pin<&mut LoafCore>, json: QString);
        /// Cloud accounts for the accounts dialog (see `accounts::accounts_json`).
        #[qsignal]
        fn cloud_accounts_ready(self: Pin<&mut LoafCore>, json: QString);
        /// The page to sign in on, for a browser sign-in that just started.
        #[qsignal]
        fn cloud_sign_in_url(self: Pin<&mut LoafCore>, url: QString);
        /// Adding an account finished: its name, or `error`.
        #[qsignal]
        fn cloud_add_done(self: Pin<&mut LoafCore>, name: QString, error: QString);
        /// A GNOME account's files are mounted at `path`, or `error` says why not.
        #[qsignal]
        fn cloud_opened(self: Pin<&mut LoafCore>, path: QString, error: QString);
        /// The LocalSend device typed in by number answered (`json` is
        /// `{id, name, type}`), or `error` says why it didn't.
        #[qsignal]
        fn localsend_device_found(self: Pin<&mut LoafCore>, json: QString, error: QString);
        /// A LocalSend receiver wants a PIN before taking the files; `wrong`
        /// when the one given was refused.
        #[qsignal]
        fn localsend_pin_needed(
            self: Pin<&mut LoafCore>,
            device_id: QString,
            name: QString,
            paths_json: QString,
            wrong: bool,
        );
        /// What `text` could become, as JSON (see `complete::Completions`).
        #[qsignal]
        fn path_completions_ready(self: Pin<&mut LoafCore>, text: QString, json: QString);
        /// Git state for the folder `path` (`{}` outside a repository).
        #[qsignal]
        fn git_status_ready(self: Pin<&mut LoafCore>, path: QString, json: QString);
        /// Everything for the Sync settings page (see `syncthing::overview_json`).
        #[qsignal]
        fn syncthing_overview_ready(self: Pin<&mut LoafCore>, json: QString);
        /// A `syncthing_manage` call finished; `error` is empty on success.
        #[qsignal]
        fn syncthing_action_done(self: Pin<&mut LoafCore>, action: QString, error: QString);
        #[qsignal]
        fn syncthing_status_ready(self: Pin<&mut LoafCore>, path: QString, json: QString);
        #[qsignal]
        fn quick_look_ready(self: Pin<&mut LoafCore>, path: QString, json: QString);
        #[qsignal]
        fn recent_games_changed(self: Pin<&mut LoafCore>);
        /// An archive or encrypted drive needs a password: {kind, ...}.
        #[qsignal]
        fn password_required(self: Pin<&mut LoafCore>, request_json: QString);
        #[qsignal]
        fn dir_size_ready(self: Pin<&mut LoafCore>, key: QString, info_json: QString);
        #[qsignal]
        fn disk_usage_progress(self: Pin<&mut LoafCore>, scan_id: i32, info_json: QString);
        #[qsignal]
        fn pane_tools_ready(self: Pin<&mut LoafCore>, json: QString, error: QString);
        #[qsignal]
        fn disk_usage_ready(self: Pin<&mut LoafCore>, scan_id: i32, focus_json: QString);
        /// Extra metadata for the Properties dialog: [{label, value, category}].
        #[qsignal]
        fn item_details_ready(self: Pin<&mut LoafCore>, path: QString, details_json: QString);
        #[qsignal]
        fn starred_changed(self: Pin<&mut LoafCore>);
        #[qsignal]
        fn network_mounted(self: Pin<&mut LoafCore>, profile_id: QString, path: QString);
        #[qsignal]
        fn smb_mounted(self: Pin<&mut LoafCore>, profile_id: QString, path: QString);
        #[qsignal]
        fn share_link_ready(self: Pin<&mut LoafCore>, share_id: QString, url: QString);
        #[qsignal]
        fn share_link_error(self: Pin<&mut LoafCore>, message: QString);
        #[qsignal]
        fn share_links_changed(self: Pin<&mut LoafCore>, share_id: QString);
        #[qsignal]
        fn cloudflared_status_changed(self: Pin<&mut LoafCore>, installed: bool);
        #[qsignal]
        fn rclone_link_ready(self: Pin<&mut LoafCore>, url: QString);
        #[qsignal]
        fn conflicts_found(
            self: Pin<&mut LoafCore>,
            conflicts_json: QString,
            paths_json: QString,
            dest: QString,
            mode: QString,
            from_cut: bool,
        );
    }

    unsafe extern "RustQt" {
        #[qinvokable]
        fn get_setting(self: &LoafCore, key: &QString) -> QString;
        #[qinvokable]
        fn set_setting(self: Pin<&mut LoafCore>, key: &QString, value: &QString);
        /// Update status as JSON: state, message, channel, label, remote.
        #[qinvokable]
        fn update_status_json(self: &LoafCore) -> QString;
        /// Dev Options diagnostics as JSON: tracked environment variables and
        /// the folder paths Loaf uses (config_dir, data_dir, cache_dir, state_dir).
        #[qinvokable]
        fn diagnostics_json(self: &LoafCore) -> QString;
        /// Checks for a newer build; with `apply`, downloads it for the next launch.
        #[qinvokable]
        fn start_update(self: Pin<&mut LoafCore>, apply: bool);
        /// Gets the running build's release notes; the result shows up in
        /// update_status_json.
        #[qinvokable]
        fn fetch_release_notes(self: Pin<&mut LoafCore>);
        /// Size of Loaf's own cache folder, formatted for display.
        #[qinvokable]
        fn cache_size_text(self: &LoafCore) -> QString;
        /// Empties Loaf's cache folder and returns the new size, formatted.
        #[qinvokable]
        fn clear_cache(self: Pin<&mut LoafCore>) -> QString;
        /// Sets (or clears, with an empty string) the custom "This PC" label.
        #[qinvokable]
        fn set_pc_custom_name(self: Pin<&mut LoafCore>, name: &QString);
        /// Sets this computer's icon from a JSON icon spec; empty resets it.
        #[qinvokable]
        fn set_pc_custom_icon(self: Pin<&mut LoafCore>, spec_json: &QString);
        #[qinvokable]
        fn set_language(self: Pin<&mut LoafCore>, locale: &QString);
        #[qinvokable]
        fn available_languages(self: &LoafCore) -> QString;
        #[qinvokable]
        fn language_overridden_by_env(self: &LoafCore) -> bool;
        #[qinvokable]
        fn effective_language(self: &LoafCore) -> QString;
        fn refresh_system_theme(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn reload_wallpaper_colors(self: Pin<&mut LoafCore>) -> bool;
        #[qinvokable]
        fn wallpaperPaletteSourcesJson(self: &LoafCore) -> QString;
        #[qinvokable]
        fn derive_palette_json(self: &LoafCore, hex: &QString) -> QString;
        #[qinvokable]
        fn reload_palettes(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn palette_generate(self: &LoafCore, seed_json: &QString) -> QString;
        #[qinvokable]
        fn palette_save(self: Pin<&mut LoafCore>, id: &QString, draft_json: &QString) -> QString;
        #[qinvokable]
        fn palette_delete(self: Pin<&mut LoafCore>, id: &QString) -> QString;
        #[qinvokable]
        fn palette_import(self: Pin<&mut LoafCore>, path: &QString) -> QString;
        #[qinvokable]
        fn palette_export(self: &LoafCore, id: &QString, path: &QString) -> QString;
        #[qinvokable]
        fn palette_folder(self: &LoafCore) -> QString;
        /// Reads one .loaf file for Quick Look and the editor tab.
        #[qinvokable]
        fn loaf_file(self: &LoafCore, path: &QString) -> QString;
        /// Saves a palette draft back over the file it was opened from.
        #[qinvokable]
        fn loaf_save_to(self: Pin<&mut LoafCore>, path: &QString, draft_json: &QString) -> QString;
        #[qinvokable]
        fn reload_keybinding_files(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn keybindings_save(
            self: Pin<&mut LoafCore>,
            id: &QString,
            draft_json: &QString,
        ) -> QString;
        #[qinvokable]
        fn keybindings_delete(self: Pin<&mut LoafCore>, id: &QString) -> QString;
        #[qinvokable]
        fn keybindings_import(self: Pin<&mut LoafCore>, path: &QString) -> QString;
        #[qinvokable]
        fn keybindings_export(self: &LoafCore, id: &QString, path: &QString) -> QString;
        #[qinvokable]
        fn keybindings_folder(self: &LoafCore) -> QString;
        #[qinvokable]
        fn resolve_icon(self: &LoafCore, theme: &QString, name: &QString) -> QString;
        #[qinvokable]
        fn icon_themes_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn load_places(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn all_places_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn imported_admin_font_family(self: &LoafCore) -> QString;
        #[qinvokable]
        fn imported_admin_font_factor(self: &LoafCore) -> f64;
        #[qinvokable]
        fn add_bookmark(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn remove_bookmark(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn rename_bookmark(self: Pin<&mut LoafCore>, path: &QString, label: &QString);
        #[qinvokable]
        fn create_symlink(self: &LoafCore, target: &QString, link_path: &QString) -> bool;
        #[qinvokable]
        fn is_bookmarked(self: &LoafCore, path: &QString) -> bool;
        #[qinvokable]
        fn set_place_hidden(self: Pin<&mut LoafCore>, id: &QString, hidden: bool);
        #[qinvokable]
        fn move_place(self: Pin<&mut LoafCore>, id: &QString, to: i32);
        #[qinvokable]
        fn edit_place(self: Pin<&mut LoafCore>, id: &QString, name: &QString, path: &QString);
        #[qinvokable]
        fn reset_places(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn set_starred(self: Pin<&mut LoafCore>, paths_json: &QString, on: bool);
        #[qinvokable]
        fn is_starred(self: &LoafCore, path: &QString) -> bool;
        #[qinvokable]
        fn refresh_frequent_dirs(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn templates_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn scripts_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn user_dir(self: &LoafCore, key: &QString) -> QString;
        /// Tab completion for the path bar: completes the last component
        /// to the longest common prefix of matching folders.
        #[qinvokable]
        fn complete_path(self: &LoafCore, text: &QString, show_hidden: bool) -> QString;
        /// Looks up what the path being typed could become, answered by
        /// `path_completions_ready`. Relative text is looked up in `base`.
        #[qinvokable]
        fn request_path_completions(
            self: Pin<&mut LoafCore>,
            text: &QString,
            base: &QString,
            show_hidden: bool,
        );
        #[qinvokable]
        fn load_drives(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn load_device_page(self: Pin<&mut LoafCore>, drive_json: &QString, with_content: bool);
        #[qinvokable]
        fn mount_drive(self: Pin<&mut LoafCore>, device: &QString);
        #[qinvokable]
        fn unmount_drive(self: Pin<&mut LoafCore>, device: &QString);
        #[qinvokable]
        fn eject_drive(self: Pin<&mut LoafCore>, disk: &QString);
        #[qinvokable]
        fn flash_drive(self: Pin<&mut LoafCore>, image: &QString, disk: &QString);
        #[qinvokable]
        fn format_filesystems_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn btrfs_subvolumes(self: Pin<&mut LoafCore>, mount: &QString);
        #[qinvokable]
        fn btrfs_action(
            self: Pin<&mut LoafCore>,
            mount: &QString,
            action: &QString,
            name: &QString,
            source: &QString,
        );
        #[qinvokable]
        fn format_drive(
            self: Pin<&mut LoafCore>,
            device: &QString,
            disk: &QString,
            whole_disk: bool,
            filesystem: &QString,
            label: &QString,
            table: &QString,
            erase: bool,
            size_bytes: f64,
        );
        #[qinvokable]
        fn unlock_drive(
            self: Pin<&mut LoafCore>,
            device: &QString,
            passphrase: &QString,
            remember: bool,
        );
        #[qinvokable]
        fn lock_drive(self: Pin<&mut LoafCore>, device: &QString);
        #[qinvokable]
        fn rename_drive(self: Pin<&mut LoafCore>, device: &QString, name: &QString);
        #[qinvokable]
        fn load_network_profiles(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn save_network_profile(
            self: Pin<&mut LoafCore>,
            id: &QString,
            protocol: &QString,
            name: &QString,
            server: &QString,
            share: &QString,
            username: &QString,
            domain: &QString,
            port: i32,
            ssl: bool,
        ) -> QString;
        #[qinvokable]
        fn remove_network_profile(self: Pin<&mut LoafCore>, id: &QString);
        #[qinvokable]
        fn connect_network(
            self: Pin<&mut LoafCore>,
            id: &QString,
            password: &QString,
            remember: bool,
        );
        #[qinvokable]
        fn disconnect_network(self: Pin<&mut LoafCore>, id: &QString);
        /// Hosts from ~/.ssh/config and keys in ~/.ssh, as JSON.
        #[qinvokable]
        fn ssh_info_json(self: &LoafCore) -> QString;
        /// How an SFTP drive signs in: `auth` "key" or "password", and the
        /// key file ("" for the agent and ~/.ssh/config).
        #[qinvokable]
        fn set_network_ssh(
            self: Pin<&mut LoafCore>,
            id: &QString,
            auth: &QString,
            key_file: &QString,
        );
        #[qinvokable]
        fn load_smb_profiles(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn save_smb_profile(
            self: Pin<&mut LoafCore>,
            id: &QString,
            name: &QString,
            server: &QString,
            share: &QString,
            username: &QString,
            domain: &QString,
        ) -> QString;
        #[qinvokable]
        fn remove_smb_profile(self: Pin<&mut LoafCore>, id: &QString);
        #[qinvokable]
        fn connect_smb(self: Pin<&mut LoafCore>, id: &QString, password: &QString, remember: bool);
        #[qinvokable]
        fn disconnect_smb(self: Pin<&mut LoafCore>, id: &QString);
        #[qinvokable]
        fn refresh_smb_discovery(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn set_smb_discovery_enabled(self: Pin<&mut LoafCore>, enabled: bool);
        #[qinvokable]
        fn ignore_smb_server(self: Pin<&mut LoafCore>, server: &QString);
        #[qinvokable]
        fn unignore_smb_server(self: Pin<&mut LoafCore>, server: &QString);
        #[qinvokable]
        fn ignore_smb_discovered(self: Pin<&mut LoafCore>, server: &QString);
        #[qinvokable]
        fn unignore_smb_discovered(self: Pin<&mut LoafCore>, server: &QString);
        #[qinvokable]
        fn clear_ignored_smb_servers(self: Pin<&mut LoafCore>);
        /// Saves a discovered server/share (if needed) and mounts it.
        #[qinvokable]
        fn add_smb_discovered(
            self: Pin<&mut LoafCore>,
            server: &QString,
            share: &QString,
        ) -> QString;
        #[qinvokable]
        fn open_item(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn rclone_context(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn rclone_action(
            self: Pin<&mut LoafCore>,
            action: &QString,
            path: &QString,
            extra: &QString,
        );
        #[qinvokable]
        fn open_with_apps(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn open_with_data(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn all_open_with_apps(self: &LoafCore) -> QString;
        #[qinvokable]
        fn recent_open_with_apps(self: &LoafCore) -> QString;
        #[qinvokable]
        fn default_app_for(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn default_app_for_mime(self: &LoafCore, mime: &QString) -> QString;
        #[qinvokable]
        fn used_mime_types(self: &LoafCore) -> QString;
        #[qinvokable]
        fn available_terminal_options_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn apps_for_mime(self: &LoafCore, mime: &QString) -> QString;
        /// App id the user explicitly chose for `mime`; empty = system default.
        #[qinvokable]
        fn user_default_app_for_mime(self: &LoafCore, mime: &QString) -> QString;
        #[qinvokable]
        fn clear_default_mime_app(self: Pin<&mut LoafCore>, mime: &QString) -> bool;
        #[qinvokable]
        fn set_default_mime_app(self: Pin<&mut LoafCore>, mime: &QString, app_id: &QString)
            -> bool;
        #[qinvokable]
        fn open_with_app(self: Pin<&mut LoafCore>, paths_json: &QString, app_id: &QString);
        #[qinvokable]
        fn set_default_app(self: Pin<&mut LoafCore>, path: &QString, app_id: &QString);
        #[qinvokable]
        fn run_custom_command(self: Pin<&mut LoafCore>, command: &QString, path: &QString) -> bool;
        #[qinvokable]
        fn run_script(
            self: Pin<&mut LoafCore>,
            script: &QString,
            dir: &QString,
            paths_json: &QString,
        );
        #[qinvokable]
        fn embedded_shell(self: &LoafCore) -> QString;
        #[qinvokable]
        fn terminal_style(self: &LoafCore) -> QString;
        #[qinvokable]
        fn open_terminal(self: Pin<&mut LoafCore>, dir: &QString);
        #[qinvokable]
        fn open_as_admin(
            self: Pin<&mut LoafCore>,
            path: &QString,
            font_family: &QString,
            font_factor: f64,
        );
        #[qinvokable]
        fn open_new_window(self: &LoafCore, path: &QString);
        /// The session to restore at launch, shaped by the startup setting.
        #[qinvokable]
        fn startup_session(
            self: &LoafCore,
            geometry_only: bool,
            has_paths: bool,
            portal_only: bool,
        ) -> QString;
        /// Stores the session, unless an earlier window owns it.
        #[qinvokable]
        fn save_session(self: Pin<&mut LoafCore>, session: &QString);
        /// Opens a non-file URI (e.g. a remote bookmark from the
        /// shared GTK bookmarks file) with the system's default handler.
        #[qinvokable]
        fn open_uri(self: Pin<&mut LoafCore>, uri: &QString);
        /// Runs an executable file directly (context-menu "Run Executable").
        #[qinvokable]
        fn run_executable(self: Pin<&mut LoafCore>, path: &QString);
        /// Launch a bookshelf/play action (steam://, heroic://, desktop, exec).
        #[qinvokable]
        fn launch_action(self: Pin<&mut LoafCore>, kind: &QString, target: &QString);
        /// Recently played games (Steam, Heroic, Loaf launches), newest first.
        #[qinvokable]
        fn recent_games_json(self: &LoafCore, limit: i32) -> QString;
        /// Fetches missing SteamGridDB covers for recent games; emits `recent_games_changed`.
        #[qinvokable]
        fn refresh_recent_games_metadata(self: Pin<&mut LoafCore>, limit: i32);
        /// Asks SteamGridDB whether the saved key works; `sgdb_status` follows.
        /// Once per session, unless the key has `changed`.
        #[qinvokable]
        fn check_sgdb_key(self: Pin<&mut LoafCore>, changed: bool);
        #[qinvokable]
        fn quick_look(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn request_quick_look(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn document_page(self: &LoafCore, path: &QString, page: i32, width: i32) -> QString;
        /// Editor tabs: whole file + metadata as JSON (see editor::OpenedFile).
        #[qinvokable]
        fn editor_open(self: &LoafCore, path: &QString) -> QString;
        /// Editor tabs: saves text; `expected_mtime` is the string from
        /// editor_open / the last save. Returns editor::SaveResult JSON.
        #[qinvokable]
        fn editor_save(
            self: &LoafCore,
            path: &QString,
            text: &QString,
            line_ending: &QString,
            expected_mtime: &QString,
            force: bool,
        ) -> QString;
        /// Editor tabs: current modification time as a string ("0" if gone).
        #[qinvokable]
        fn editor_mtime(self: &LoafCore, path: &QString) -> QString;
        /// What a file opens as inside Loaf ("text", "pdf", "video", ...),
        /// or "" when Loaf can't show it.
        #[qinvokable]
        fn editor_kind(self: &LoafCore, path: &QString) -> QString;

        /// Icon details of a file as JSON, the same ones the file list uses.
        #[qinvokable]
        fn file_icon(self: &LoafCore, path: &QString) -> QString;
        /// Opens a file in a new Loaf window, as an editor or viewer.
        #[qinvokable]
        fn open_file_window(self: &LoafCore, path: &QString);
        /// EPUB reader: the book's chapters as JSON (unpacks into the cache).
        #[qinvokable]
        fn epub_open(self: &LoafCore, path: &QString) -> QString;
        /// Office file as JSON (see office::Office); "" while it is being
        /// read in the background, ask again.
        #[qinvokable]
        fn office_open(self: &LoafCore, path: &QString) -> QString;
        /// One EPUB chapter's body as rich text, with no picture wider than `width`.
        #[qinvokable]
        fn epub_chapter(self: &LoafCore, path: &QString, width: i32) -> QString;
        /// Copies a font into ~/.local/share/fonts; "" or an error.
        #[qinvokable]
        fn install_font(self: &LoafCore, path: &QString) -> QString;
        /// PDF tab: writes `src` with its edits (see pdfedit::PageEdit) to
        /// `dest`. Returns an error message, empty on success.
        #[qinvokable]
        fn save_pdf(
            self: &LoafCore,
            src: &QString,
            dest: &QString,
            edits_json: &QString,
        ) -> QString;
        /// PDF tab: what a page has that can be edited, as JSON. "" until
        /// it is read.
        #[qinvokable]
        fn pdf_page_info(self: &LoafCore, path: &QString, page: i32) -> QString;
        /// PDF tab: a picture of a page with its elements edited, like
        /// document_page. "" until it is drawn.
        #[qinvokable]
        fn pdf_preview(
            self: &LoafCore,
            path: &QString,
            page: i32,
            elements_json: &QString,
            width: i32,
        ) -> QString;
        /// A free "<name> (edited).<ext>" path next to `path`.
        #[qinvokable]
        fn edited_name(self: &LoafCore, path: &QString, ext: &QString) -> QString;
        /// Audio editing: the waveform picture's path (drawn in background).
        #[qinvokable]
        fn audio_waveform(self: &LoafCore, path: &QString, color: &QString) -> QString;
        /// Opens a file in its default app, or the next best one when that
        /// is Loaf itself.
        #[qinvokable]
        fn open_outside(self: Pin<&mut LoafCore>, path: &QString);
        /// Markdown as a JSON list of blocks for MarkdownView.
        #[qinvokable]
        fn markdown_blocks(self: &LoafCore, text: &QString, options_json: &QString) -> QString;
        /// Video tab: length, size and whether it has sound, as JSON.
        #[qinvokable]
        fn video_probe(self: &LoafCore, path: &QString) -> QString;
        /// Starts making timeline frames; returns their folder.
        #[qinvokable]
        fn video_thumbs(self: &LoafCore, path: &QString, count: i32, duration_ms: f64) -> QString;
        /// Where an export of this video goes by default.
        #[qinvokable]
        fn video_export_name(self: &LoafCore, path: &QString) -> QString;
        /// Exports the edited timeline (clips JSON) to `dest` as an operation.
        #[qinvokable]
        fn export_video(
            self: Pin<&mut LoafCore>,
            path: &QString,
            clips_json: &QString,
            dest: &QString,
        );
        #[qinvokable]
        fn preview_mtp(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn get_item_info(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn probe_path(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn start_dir_size(self: Pin<&mut LoafCore>, key: &QString, paths_json: &QString);
        #[qinvokable]
        fn start_pane_tools(
            self: Pin<&mut LoafCore>,
            mode: &QString,
            left: &QString,
            right: &QString,
        );
        #[qinvokable]
        fn cancel_pane_tools(self: &LoafCore);
        #[qinvokable]
        fn is_disk_usage_supported(self: &LoafCore, path: &QString) -> bool;
        #[qinvokable]
        fn start_disk_usage(self: Pin<&mut LoafCore>, path: &QString) -> i32;
        #[qinvokable]
        fn cancel_disk_usage(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn focus_disk_usage(self: &LoafCore, scan_id: i32, node_id: i32) -> QString;
        #[qinvokable]
        fn start_item_details(self: Pin<&mut LoafCore>, path: &QString);
        /// Uses a copy of `image` as the item's icon. Returns "" or an error.
        #[qinvokable]
        fn set_custom_icon(self: Pin<&mut LoafCore>, path: &QString, image: &QString) -> QString;
        #[qinvokable]
        fn clear_custom_icon(self: Pin<&mut LoafCore>, path: &QString);
        /// Uses a picked icon: {"kind":"glyph"|"theme","name","color","weight"}.
        #[qinvokable]
        fn set_custom_icon_spec(
            self: Pin<&mut LoafCore>,
            path: &QString,
            spec_json: &QString,
        ) -> QString;
        /// File type icon settings as JSON (category -> "thumbnail" or spec).
        #[qinvokable]
        fn file_type_icons_json(self: &LoafCore) -> QString;
        /// Sets a file type icon. `value` is "thumbnail" or a JSON icon spec.
        #[qinvokable]
        fn set_file_type_icon(
            self: Pin<&mut LoafCore>,
            category: &QString,
            value: &QString,
        ) -> QString;
        /// Clears a file type icon override (back to default).
        #[qinvokable]
        fn clear_file_type_icon(self: Pin<&mut LoafCore>, category: &QString);
        /// Icon names of an icon theme ("system", "adwaita" or a theme id).
        #[qinvokable]
        fn theme_icon_names_json(self: &LoafCore, theme_name: &QString) -> QString;
        #[qinvokable]
        fn set_permissions(
            self: Pin<&mut LoafCore>,
            path: &QString,
            mode: i32,
            recursive: bool,
        ) -> QString;
        #[qinvokable]
        fn is_archive_file(self: &LoafCore, path: &QString) -> bool;
        #[qinvokable]
        fn is_adb_url(self: &LoafCore, path: &QString) -> bool;
        /// True when the file can be executed directly (exec bit set).
        #[qinvokable]
        fn is_runnable(self: &LoafCore, path: &QString) -> bool;
        #[qinvokable]
        fn mime_type(self: &LoafCore, path: &QString) -> QString;
        #[qinvokable]
        fn secret_lookup(self: &LoafCore, key: &QString) -> QString;
        #[qinvokable]
        fn check_conflicts(self: &LoafCore, paths_json: &QString, dest: &QString) -> QString;
        /// Checks conflicts off the UI thread and either starts the transfer or
        /// emits `conflicts_found`.
        #[qinvokable]
        fn check_and_transfer(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            dest: &QString,
            mode: &QString,
            from_cut: bool,
        );
        /// mode: copy | move | link; resolution: rename | skip | overwrite.
        #[qinvokable]
        fn transfer(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            dest: &QString,
            mode: &QString,
            resolution: &QString,
        );
        /// Like `transfer`, using per-item resolutions from `resolutions_json`
        /// (`{ src_path: rename | skip | overwrite }`) and verifying that any
        /// overwritten destination still matches the `dest_version` captured
        /// in `reviewed_json`.
        #[qinvokable]
        fn transfer_reviewed(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            dest: &QString,
            mode: &QString,
            resolutions_json: &QString,
            reviewed_json: &QString,
        );
        #[qinvokable]
        fn trash_items(self: Pin<&mut LoafCore>, paths_json: &QString);
        #[qinvokable]
        fn delete_items(self: Pin<&mut LoafCore>, paths_json: &QString);
        #[qinvokable]
        fn restore_items(self: Pin<&mut LoafCore>, paths_json: &QString);
        #[qinvokable]
        fn empty_trash(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn compress(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            format: &QString,
            password: &QString,
        );
        #[qinvokable]
        fn compress_to(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            dest_dir: &QString,
            archive_name: &QString,
            format: &QString,
            password: &QString,
            open_after: bool,
        );
        #[qinvokable]
        fn archive_extract_defaults(self: &LoafCore, archive_path: &QString) -> QString;
        #[qinvokable]
        fn archive_compress_defaults(
            self: &LoafCore,
            paths_json: &QString,
            include_advanced: bool,
        ) -> QString;
        #[qinvokable]
        fn validate_archive_destination(
            self: &LoafCore,
            dest_dir: &QString,
            archive_name: &QString,
            format: &QString,
            is_compress: bool,
            sources_json: &QString,
        ) -> QString;
        #[qinvokable]
        fn resume_jobs(self: Pin<&mut LoafCore>);
        /// Extracts items picked inside an archive next to that archive.
        #[qinvokable]
        fn extract_selected(self: Pin<&mut LoafCore>, urls_json: &QString, password: &QString);
        #[qinvokable]
        fn add_to_archive_with_password(
            self: Pin<&mut LoafCore>,
            paths_json: &QString,
            dest: &QString,
            password: &QString,
        );

        #[qinvokable]
        fn extract(
            self: Pin<&mut LoafCore>,
            archive: &QString,
            into_subfolder: bool,
            password: &QString,
        );
        #[qinvokable]
        fn extract_to(
            self: Pin<&mut LoafCore>,
            archive: &QString,
            dest_dir: &QString,
            into_subfolder: bool,
            password: &QString,
            open_after: bool,
        );
        #[qinvokable]
        fn create_folder(self: Pin<&mut LoafCore>, dir: &QString, name: &QString) -> QString;
        #[qinvokable]
        fn create_file(self: Pin<&mut LoafCore>, dir: &QString, name: &QString) -> QString;
        #[qinvokable]
        fn create_from_template(
            self: Pin<&mut LoafCore>,
            template_path: &QString,
            dir: &QString,
        ) -> QString;
        /// Returns "" on success or an error message.
        #[qinvokable]
        fn rename_item(self: Pin<&mut LoafCore>, path: &QString, new_name: &QString) -> QString;
        /// renames_json: [{path, name}]. Returns "" or an error message.
        #[qinvokable]
        fn batch_rename(self: Pin<&mut LoafCore>, renames_json: &QString) -> QString;
        #[qinvokable]
        fn cancel_operation(self: Pin<&mut LoafCore>, id: i32);
        /// Stops an operation and puts back everything it changed.
        #[qinvokable]
        fn reset_operation(self: Pin<&mut LoafCore>, id: i32);
        #[qinvokable]
        fn pause_operation(self: Pin<&mut LoafCore>, id: i32);
        #[qinvokable]
        fn resume_operation(self: Pin<&mut LoafCore>, id: i32);
        #[qinvokable]
        fn undo(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn redo(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn is_cloudflared_installed(self: &LoafCore) -> bool;
        #[qinvokable]
        fn install_cloudflared(self: Pin<&mut LoafCore>);
        #[qinvokable]
        fn start_share(self: Pin<&mut LoafCore>, paths_json: &QString);
        #[qinvokable]
        fn set_share_colors(self: &LoafCore, json: &QString);
        #[qinvokable]
        fn list_shares_json(self: &LoafCore) -> QString;
        #[qinvokable]
        fn share_links_json(self: &LoafCore, share_id: &QString) -> QString;
        #[qinvokable]
        fn share_error(self: &LoafCore, share_id: &QString) -> QString;
        #[qinvokable]
        fn stop_share(self: Pin<&mut LoafCore>, share_id: &QString) -> bool;
        #[qinvokable]
        fn remove_share(self: Pin<&mut LoafCore>, share_id: &QString) -> bool;
        #[qinvokable]
        fn share_to_kdeconnect(self: Pin<&mut LoafCore>, device_id: &QString, paths_json: &QString);
        #[qinvokable]
        fn localsend_discover(self: Pin<&mut LoafCore>);
        /// Looks up the LocalSend device with this number (`#62`) or address.
        #[qinvokable]
        fn localsend_find(self: Pin<&mut LoafCore>, input: &QString);
        /// Sends files to a LocalSend device as a tracked operation; `pin`
        /// is empty unless the receiver asked for one.
        #[qinvokable]
        fn localsend_send(
            self: Pin<&mut LoafCore>,
            device_id: &QString,
            name: &QString,
            paths_json: &QString,
            pin: &QString,
        );
        /// The services cloud accounts can be added for, as JSON.
        #[qinvokable]
        fn cloud_providers_json(self: &LoafCore) -> QString;
        /// Lists rclone and GNOME accounts; answers with `cloud_accounts_ready`.
        #[qinvokable]
        fn cloud_accounts(self: Pin<&mut LoafCore>);
        /// Adds an account: browser sign-in for OAuth services, else the
        /// typed `fields_json`. Ends with `cloud_add_done`.
        #[qinvokable]
        fn cloud_add(self: Pin<&mut LoafCore>, provider: &QString, fields_json: &QString);
        /// Runs rclone's own setup in a terminal: `{name}` it saves under, or `{error}`.
        #[qinvokable]
        fn cloud_add_in_terminal(self: Pin<&mut LoafCore>, provider: &QString) -> QString;
        #[qinvokable]
        fn cloud_cancel_add(self: Pin<&mut LoafCore>);
        /// Removes an rclone remote (`source` "rclone") or a GNOME account.
        #[qinvokable]
        fn cloud_remove(self: Pin<&mut LoafCore>, source: &QString, id: &QString);
        /// Opens GNOME Settings at Online Accounts.
        #[qinvokable]
        fn cloud_open_gnome_settings(self: Pin<&mut LoafCore>);
        /// Mounts a GNOME account's files; answers with `cloud_opened`.
        #[qinvokable]
        fn cloud_open_gnome(self: Pin<&mut LoafCore>, uri: &QString);
        #[qinvokable]
        fn git_status(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn git_clone(self: Pin<&mut LoafCore>, url: &QString, dest: &QString);
        #[qinvokable]
        fn git_sync(self: Pin<&mut LoafCore>, path: &QString, action: &QString);
        #[qinvokable]
        fn syncthing_overview(self: Pin<&mut LoafCore>);
        /// Whether Syncthing is installed or set up, for showing its menu items.
        #[qinvokable]
        fn syncthing_installed(self: &LoafCore) -> bool;
        #[qinvokable]
        fn rclone_installed(self: &LoafCore) -> bool;
        /// A QR code for `text`, as `{size, bits}` JSON for LoafQrCode.
        #[qinvokable]
        fn qr_matrix_json(self: &LoafCore, text: &QString) -> QString;
        /// Changes Syncthing's setup: `action` with its arguments as JSON.
        #[qinvokable]
        fn syncthing_manage(self: Pin<&mut LoafCore>, action: &QString, args_json: &QString);
        #[qinvokable]
        fn syncthing_status(self: Pin<&mut LoafCore>, path: &QString);
        #[qinvokable]
        fn syncthing_rescan(self: Pin<&mut LoafCore>, folder_id: &QString, path: &QString);
        #[qinvokable]
        fn syncthing_set_paused(
            self: Pin<&mut LoafCore>,
            folder_id: &QString,
            paused: bool,
            path: &QString,
        );
        #[qinvokable]
        fn share_to_device(
            self: Pin<&mut LoafCore>,
            provider: &QString,
            device_id: &QString,
            paths_json: &QString,
        );
    }

    impl cxx_qt::Threading for LoafCore {}
    impl cxx_qt::Initialize for LoafCore {}
}

use crate::archive::{self, ArchiveError};
use crate::fsops::{self, Monitor};
use crate::inplace;
use crate::message::{Message, MessageKey};
use crate::opened;
use crate::share;
use crate::transfer;
use crate::{
    apps, disk_usage, drives, games, icons, info, native, network, palette, smb, state, theme,
    trash, util, watcher, xdg,
};
use core::pin::Pin;
use cxx_qt::{CxxQtThread, CxxQtType, Threading};
use cxx_qt_lib::QString;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicU8, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
#[derive(Default)]
struct SpeedTracker {
    last_ms: u64,
    last_bytes: u64,
    ema_bps: f64,
}

fn format_speed(bps: f64) -> String {
    if !bps.is_finite() || bps < 1.0 {
        return String::new();
    }
    const KB: f64 = 1024.0;
    const MB: f64 = KB * 1024.0;
    const GB: f64 = MB * 1024.0;
    if bps >= GB {
        format!("{:.1} GB/s", bps / GB)
    } else if bps >= MB {
        format!("{:.1} MB/s", bps / MB)
    } else if bps >= KB {
        format!("{:.0} KB/s", bps / KB)
    } else {
        format!("{:.0} B/s", bps)
    }
}

fn format_eta(secs: u64) -> String {
    if secs == 0 {
        return String::new();
    }
    if secs < 60 {
        format!("{}s left", secs)
    } else if secs < 3600 {
        let m = secs / 60;
        let s = secs % 60;
        if s == 0 {
            format!("{}m left", m)
        } else {
            format!("{}m {}s left", m, s)
        }
    } else {
        let h = secs / 3600;
        let m = (secs % 3600) / 60;
        format!("{}h {}m left", h, m)
    }
}

struct Op {
    id: u64,
    title: String,
    kind: String,
    total: AtomicU64,
    done: AtomicU64,
    cancel: AtomicBool,
    pause: AtomicBool,
    /// One of the RESET_ constants.
    reset: AtomicU8,
    current: Mutex<String>,
    last_publish: AtomicU64,
    speed: Mutex<SpeedTracker>,
    started: Instant,
    thread: CxxQtThread<qobject::LoafCore>,
}

/// Reset is possible until the operation starts wrapping up.
const RESET_OPEN: u8 = 0;
const RESET_ASKED: u8 = 1;
const RESET_CLOSED: u8 = 2;

/// Operations that can put everything back.
const RESETTABLE: &[&str] = &["copy", "move", "link", "trash", "compress", "extract"];

/// Progress of putting things back, which cancelling must not stop.
struct Resetting<'a>(&'a Op);

impl Monitor for Resetting<'_> {
    fn cancelled(&self) -> bool {
        false
    }
    fn advance(&self, _bytes: u64, _current: &Path) {
        self.0.publish_soon();
    }
}

impl Op {
    /// Ends the time in which a reset can be asked for. True when one was.
    fn close_reset(&self) -> bool {
        self.reset
            .compare_exchange(RESET_OPEN, RESET_CLOSED, Ordering::SeqCst, Ordering::SeqCst)
            .is_err_and(|state| state == RESET_ASKED)
    }

    fn publish_soon(&self) {
        let now = self.started.elapsed().as_millis() as u64;
        let last = self.last_publish.load(Ordering::Relaxed);
        if now >= last + 200
            && self
                .last_publish
                .compare_exchange(last, now, Ordering::Relaxed, Ordering::Relaxed)
                .is_ok()
        {
            let _ = self.thread.queue(|core| core.publish_ops());
        }
    }
}

impl Monitor for Op {
    fn cancelled(&self) -> bool {
        self.cancel.load(Ordering::Relaxed)
    }
    fn wait_if_paused(&self) {
        fsops::wait_while_paused(self, || self.pause.load(Ordering::Relaxed));
    }
    fn advance(&self, bytes: u64, current: &Path) {
        self.done.fetch_add(bytes, Ordering::Relaxed);
        if let Some(n) = current.file_name() {
            *util::lock(&self.current) = n.to_string_lossy().to_string();
        }
        self.publish_soon();
    }
}

#[derive(Clone, Debug)]
enum UndoAction {
    /// (from, to) pairs as performed.
    Rename(Vec<(PathBuf, PathBuf)>),
    /// Items that were created (undo moves them to the trash).
    Create(Vec<PathBuf>),
    /// (from, to) pairs as performed.
    Move(Vec<(PathBuf, PathBuf)>),
    /// (source, created copy) pairs.
    Copy(Vec<(PathBuf, PathBuf)>),
    Trash(Vec<trash::TrashedItem>),
    /// `items` were moved into `archive` (delete-as-you-go).
    Zipped {
        archive: PathBuf,
        /// Inode and length, so a different file under the name is left alone.
        stamp: (u64, u64),
        items: Vec<PathBuf>,
        password: String,
    },
    /// `archive` was turned into files (delete-as-you-go).
    Unzipped {
        archive: PathBuf,
        stamp: (u64, u64),
        into_subfolder: bool,
        entries: Vec<(PathBuf, String)>,
        password: String,
    },
    /// A file or folder renamed inside a zip.
    ZipRename {
        archive: PathBuf,
        from: String,
        to: String,
    },
    /// `items` copied into the folder `dir` of a zip, as `names`.
    ZipAdd {
        archive: PathBuf,
        dir: String,
        items: Vec<PathBuf>,
        names: Vec<String>,
        /// What was added, so later changes are not thrown away.
        made: crate::zipedit::Fingerprint,
        password: String,
    },
}

#[derive(Clone)]
struct UndoEntry {
    label: Message,
    action: UndoAction,
}

struct Outcome {
    ok: bool,
    message: String,
    undo: Option<UndoEntry>,
    result: serde_json::Value,
    /// Push `undo` to the redo stack instead (this op was an undo).
    is_undo: bool,
    /// This op replays a redo entry: keep the redo stack.
    is_redo: bool,
    /// Unfinished part of an undo/redo: goes back onto the stack it came from.
    requeue: Option<UndoEntry>,
    /// The operation was reset: nothing it did is left.
    is_reset: bool,
    /// Suppresses toast, undo history, and `operation_finished` (e.g. no-op move).
    silent: bool,
}

impl Outcome {
    fn ok(message: impl Into<String>) -> Self {
        Outcome {
            ok: true,
            message: message.into(),
            undo: None,
            result: serde_json::Value::Null,
            is_undo: false,
            is_redo: false,
            requeue: None,
            is_reset: false,
            silent: false,
        }
    }
    fn err(message: impl Into<String>) -> Self {
        Outcome {
            ok: false,
            ..Outcome::ok(message)
        }
    }
}

pub struct CoreRust {
    is_dark: bool,
    wallpaper_colors_json: QString,
    palettes_json: QString,
    keybinding_files_json: QString,
    wallpaper_sources_json: QString,
    hostname: QString,
    pc_name: QString,
    device_type: QString,
    pc_icon: QString,
    pc_icon_spec: QString,
    icon_theme: QString,
    drives_json: QString,
    flash_targets_json: QString,
    frequent_dirs_json: QString,
    places_json: QString,
    network_profiles_json: QString,
    smb_profiles_json: QString,
    smb_discovered_json: QString,
    smb_discovery_scanning: bool,
    operations_json: QString,
    busy: bool,
    can_undo: bool,
    can_redo: bool,
    undo_text: QString,
    redo_text: QString,
    trash_empty: bool,
    cloudflared_ready: bool,
    sgdb_status: QString,
    low_end_hardware: bool,

    ops: Vec<Arc<Op>>,
    next_op: u64,
    undo_stack: Vec<UndoEntry>,
    redo_stack: Vec<UndoEntry>,
    /// An undo or redo is running; further requests wait for it.
    history_running: bool,
    block_drives: Vec<drives::Drive>,
    remote_drives: Vec<drives::Drive>,
    remote_drives_loading: bool,
    drive_generation: u64,
    network_generation: Arc<AtomicU64>,
    size_generation: Arc<AtomicU64>,
    pane_tools_cancel: Arc<AtomicBool>,
    disk_usage_generation: Arc<AtomicU64>,
    disk_usage_tree: Option<disk_usage::DiskScanTree>,
    disk_usage_running: bool,
    disk_usage_pending: Option<PathBuf>,
    device_watcher: Option<watcher::DeviceWatcher>,
    palette_watcher: Option<watcher::DirWatcher>,
    keybinding_watcher: Option<watcher::DirWatcher>,
    /// Owns the `gdbus monitor` child; dropping it kills the monitor so no
    /// process is left behind when the core is destroyed.
    theme_monitor: Option<ThemeMonitor>,
}

/// Stop flag and child handle for the system colour-scheme monitor.
struct ThemeMonitor {
    stop: Arc<AtomicBool>,
    child: Option<std::process::Child>,
}

impl Drop for ThemeMonitor {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(child) = self.child.as_mut() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

impl Default for CoreRust {
    fn default() -> Self {
        let imported = state::imported_admin_snapshot();
        let is_dark = imported
            .and_then(|s| s.system_dark)
            .unwrap_or_else(|| state::get_bool("systemDark", false));
        let wallpaper_colors_json = imported
            .and_then(|s| s.wallpaper_colors_json.as_deref())
            .map(QString::from)
            .unwrap_or_else(|| QString::from(&*state::get_or("wallpaperColors", "{}")));
        Self {
            // Last known values: detecting them spawns gsettings/gdbus, which must
            // not block the first frame. refresh_system_theme() corrects them.
            is_dark,
            wallpaper_colors_json,
            // Read here so the saved palette exists when settings load.
            palettes_json: QString::from(&*palette::catalog_json()),
            keybinding_files_json: QString::from(&*palette::keybindings_catalog_json()),
            wallpaper_sources_json: QString::from(&*state::get_or("wallpaperSources", "[]")),
            hostname: QString::from(&*theme::read_system_hostname()),
            pc_name: QString::from(&*state::get("pcName").unwrap_or_default()),
            device_type: QString::from(theme::detect_device_type()),
            pc_icon: QString::from(&*pc_glyph(theme::detect_device_type())),
            pc_icon_spec: QString::from(
                &*pc_icon_spec().map(|v| v.to_string()).unwrap_or_default(),
            ),
            icon_theme: QString::from(&*state::get_or("systemIconTheme", "hicolor")),
            drives_json: QString::from("[]"),
            flash_targets_json: QString::from("[]"),
            frequent_dirs_json: QString::from("[]"),
            places_json: QString::from("[]"),
            network_profiles_json: QString::from("[]"),
            smb_profiles_json: QString::from("[]"),
            smb_discovered_json: QString::from("[]"),
            smb_discovery_scanning: false,
            operations_json: QString::from("[]"),
            busy: false,
            can_undo: false,
            can_redo: false,
            undo_text: QString::default(),
            redo_text: QString::default(),
            trash_empty: true,
            cloudflared_ready: share::is_cloudflared_installed(),
            sgdb_status: q(crate::games::saved_key_status()),
            low_end_hardware: is_low_end_hardware(),
            ops: Vec::new(),
            next_op: 1,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
            history_running: false,
            block_drives: Vec::new(),
            remote_drives: Vec::new(),
            remote_drives_loading: false,
            drive_generation: 0,
            network_generation: Arc::new(AtomicU64::new(0)),
            size_generation: Arc::new(AtomicU64::new(0)),
            pane_tools_cancel: Arc::default(),
            disk_usage_generation: Arc::new(AtomicU64::new(0)),
            disk_usage_tree: None,
            disk_usage_running: false,
            disk_usage_pending: None,
            device_watcher: None,
            palette_watcher: None,
            keybinding_watcher: None,
            theme_monitor: None,
        }
    }
}

fn q(s: &str) -> QString {
    QString::from(s)
}

/// `{"value": ..}` or `{"error": ..}` for the palette calls.
fn palette_reply(result: Result<String, String>) -> QString {
    q(&match result {
        Ok(value) => serde_json::json!({ "value": value }),
        Err(error) => serde_json::json!({ "error": error }),
    }
    .to_string())
}

fn parse_paths(json: &QString) -> Vec<PathBuf> {
    serde_json::from_str::<Vec<String>>(&json.to_string())
        .unwrap_or_default()
        .into_iter()
        .filter(|s| Path::new(s).is_absolute())
        .map(PathBuf::from)
        .collect()
}

fn adb_compress_outcome(
    res: crate::adb::AdbCompressOutcome,
    is_remote_dest: bool,
    open_after: bool,
) -> Outcome {
    if res.ok {
        let display = crate::adb::parse_adb_location(&res.created_path)
            .map(|(_, loc)| loc.title())
            .unwrap_or_else(|| file_name(Path::new(&res.created_path)));
        let mut o = Outcome::ok(
            Message::key(MessageKey::OutcomeCreatedArchive)
                .text(display)
                .to_string(),
        );
        let mut payload = serde_json::json!({
            "created": [res.created_path],
            "mtp": is_remote_dest,
        });
        if open_after && !res.dest_dir.is_empty() {
            payload["open_dir"] = serde_json::json!(res.dest_dir);
        }
        o.result = payload;
        o
    } else if res.cancelled {
        Outcome::ok(Message::key(MessageKey::ArchiveErrorCancelled).to_string())
    } else {
        Outcome::err(
            Message::key(MessageKey::OutcomeArchiveCreateFailed)
                .text(res.error)
                .to_string(),
        )
    }
}

fn validate_archive_destination_json(
    dest_dir: &str,
    archive_name: &str,
    format: &str,
    is_compress: bool,
    sources_json: &str,
) -> serde_json::Value {
    let trimmed = dest_dir.trim();
    let raw_sources = serde_json::from_str::<Vec<String>>(sources_json).unwrap_or_default();
    let has_adb_source = raw_sources.iter().any(|p| crate::adb::is_adb_url(p));
    let has_local_source = raw_sources.iter().any(|p| !crate::adb::is_adb_url(p));
    if is_compress && has_adb_source && has_local_source {
        return serde_json::json!({
            "ok": false,
            "error": "Cannot mix local and ADB source items",
            "resolvedDir": "",
            "resolvedPath": "",
            "pickerStartDir": "",
            "willCreateDir": false,
            "renamed": false,
        });
    }
    let adb_sources: Vec<crate::mtp::Location> = if is_compress && has_adb_source {
        raw_sources
            .iter()
            .filter_map(|p| crate::adb::parse_adb_location(p).map(|(_, loc)| loc))
            .collect()
    } else {
        Vec::new()
    };
    let local_sources: Vec<PathBuf> = if is_compress && !has_adb_source {
        raw_sources
            .iter()
            .filter(|s| Path::new(s).is_absolute())
            .map(PathBuf::from)
            .collect()
    } else {
        Vec::new()
    };

    if is_compress && crate::adb::is_adb_url(trimmed) {
        let Some((_, loc)) = crate::adb::parse_adb_location(trimmed) else {
            return serde_json::json!({
                "ok": false,
                "error": "Invalid ADB destination folder",
                "resolvedDir": "",
                "resolvedPath": "",
                "pickerStartDir": "",
                "willCreateDir": false,
                "renamed": false,
            });
        };
        let canonical = loc.url();
        if loc.is_root() || crate::adb::remote_path(&loc).is_none() {
            return serde_json::json!({
                "ok": false,
                "error": "Choose a folder inside device storage",
                "resolvedDir": "",
                "resolvedPath": "",
                "pickerStartDir": canonical,
                "willCreateDir": false,
                "renamed": false,
            });
        }
        if has_adb_source && crate::adb::remote_dest_inside_sources(&loc, &adb_sources) {
            return serde_json::json!({
                "ok": false,
                "error": "Destination folder cannot be inside a selected source",
                "resolvedDir": canonical,
                "resolvedPath": "",
                "pickerStartDir": canonical,
                "willCreateDir": false,
                "renamed": false,
            });
        }
        // Local->ADB always compresses on the host before pushing, so host tool
        // availability applies to all formats; ADB->ADB tar/tar.gz can run on-device.
        if !has_adb_source || !matches!(format, "tar" | "tar.gz") {
            if let Err(err) = archive::check_format_tool(format) {
                return serde_json::json!({
                    "ok": false,
                    "error": err,
                    "resolvedDir": canonical,
                    "resolvedPath": "",
                    "pickerStartDir": canonical,
                    "willCreateDir": false,
                    "renamed": false,
                });
            }
        }
        let normalized = match archive::normalize_archive_filename(archive_name, format) {
            Ok(name) => name,
            Err(err) => {
                return serde_json::json!({
                    "ok": false,
                    "error": err,
                    "resolvedDir": canonical,
                    "resolvedPath": "",
                    "pickerStartDir": canonical,
                    "willCreateDir": false,
                    "renamed": false,
                });
            }
        };
        let resolved_path = loc
            .child(&normalized)
            .map(|c| c.url())
            .unwrap_or_else(|| format!("{canonical}/{normalized}"));
        return serde_json::json!({
            "ok": true,
            "error": "",
            "resolvedDir": canonical,
            "resolvedPath": resolved_path,
            "pickerStartDir": canonical,
            "willCreateDir": false,
            "renamed": false,
        });
    }

    let check = archive::check_destination_dir(trimmed);
    if !check.ok {
        return serde_json::json!({
            "ok": false,
            "error": check.error,
            "resolvedDir": "",
            "resolvedPath": "",
            "pickerStartDir": check.picker_start_dir.to_string_lossy(),
            "willCreateDir": false,
            "renamed": false,
        });
    }
    if !is_compress {
        return serde_json::json!({
            "ok": true,
            "error": "",
            "resolvedDir": check.resolved_dir.to_string_lossy(),
            "resolvedPath": check.resolved_dir.to_string_lossy(),
            "pickerStartDir": check.picker_start_dir.to_string_lossy(),
            "willCreateDir": check.will_create_dir,
            "renamed": false,
        });
    }
    if !has_adb_source && archive::destination_inside_sources(&check.resolved_dir, &local_sources) {
        return serde_json::json!({
            "ok": false,
            "error": "Destination folder cannot be inside a selected source",
            "resolvedDir": check.resolved_dir.to_string_lossy(),
            "resolvedPath": "",
            "pickerStartDir": check.picker_start_dir.to_string_lossy(),
            "willCreateDir": check.will_create_dir,
            "renamed": false,
        });
    }
    if let Err(err) = archive::check_format_tool(format) {
        return serde_json::json!({
            "ok": false,
            "error": err,
            "resolvedDir": check.resolved_dir.to_string_lossy(),
            "resolvedPath": "",
            "pickerStartDir": check.picker_start_dir.to_string_lossy(),
            "willCreateDir": check.will_create_dir,
            "renamed": false,
        });
    }
    let normalized = match archive::normalize_archive_filename(archive_name, format) {
        Ok(name) => name,
        Err(err) => {
            return serde_json::json!({
                "ok": false,
                "error": err,
                "resolvedDir": check.resolved_dir.to_string_lossy(),
                "resolvedPath": "",
                "pickerStartDir": check.picker_start_dir.to_string_lossy(),
                "willCreateDir": check.will_create_dir,
                "renamed": false,
            });
        }
    };
    let unique = if check.will_create_dir {
        check.resolved_dir.join(&normalized)
    } else {
        fsops::unique_name(&check.resolved_dir, &normalized)
    };
    let renamed =
        unique.file_name().map(|n| n.to_string_lossy()) != Some(normalized.as_str().into());
    serde_json::json!({
        "ok": true,
        "error": "",
        "resolvedDir": check.resolved_dir.to_string_lossy(),
        "resolvedPath": unique.to_string_lossy(),
        "pickerStartDir": check.picker_start_dir.to_string_lossy(),
        "willCreateDir": check.will_create_dir,
        "renamed": renamed,
    })
}

fn file_name(p: &Path) -> String {
    p.file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| p.to_string_lossy().to_string())
}

fn plural(n: usize, one: &str, many: &str) -> String {
    if n == 1 {
        format!("1 {}", one)
    } else {
        format!("{} {}", n, many)
    }
}

/// Valid single path component for a new or renamed item.
pub fn validate_name(name: &str) -> Result<String, String> {
    let n = name.trim();
    if n.is_empty() {
        return Err(Message::key(MessageKey::NameEmpty).to_string());
    }
    if n == "." || n == ".." {
        return Err(Message::key(MessageKey::NameReserved).to_string());
    }
    if n.contains('/') {
        return Err(Message::key(MessageKey::NameSlash).to_string());
    }
    if n.contains('\0') {
        return Err(Message::key(MessageKey::NameInvalid).to_string());
    }
    if n.len() > 255 {
        return Err(Message::key(MessageKey::NameTooLong).to_string());
    }
    Ok(n.to_string())
}

/// Copying to removable media must be flushed before we call it done. The
/// destination is judged as a link, not by following it to a different device.
fn needs_sync(dest: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let dev = match std::fs::symlink_metadata(dest) {
        Ok(m) => m.dev(),
        Err(_) => return false,
    };
    let root = std::fs::metadata("/").map(|m| m.dev()).ok();
    let home = std::fs::metadata(util::home()).map(|m| m.dev()).ok();
    Some(dev) != root && Some(dev) != home
}

/// Under 4 GiB of RAM or at most two CPU threads.
fn is_low_end_hardware() -> bool {
    let mem_kib: u64 = std::fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|m| {
            m.lines()
                .find(|l| l.starts_with("MemTotal:"))
                .and_then(|l| l.split_whitespace().nth(1))
                .and_then(|v| v.parse().ok())
        })
        .unwrap_or(u64::MAX);
    let cpus = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);
    mem_kib < 4 * 1024 * 1024 || cpus <= 2
}

/// Places configuration stored in settings ("placesConfig").
#[derive(serde::Serialize, serde::Deserialize, Default, Clone)]
struct PlacesConfig {
    #[serde(default)]
    order: Vec<String>,
    #[serde(default)]
    hidden: Vec<String>,
    #[serde(default)]
    overrides: std::collections::HashMap<String, (String, String)>,
}

fn places_config() -> PlacesConfig {
    state::get("placesConfig")
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save_places_config(c: &PlacesConfig) {
    state::set(
        "placesConfig",
        &serde_json::to_string(c).unwrap_or_default(),
    );
}

/// Sidebar entry for a non-file (network) GTK bookmark, e.g. a remote
/// URI saved by Nemo/Nautilus. Returns `None` for `file://`
/// bookmarks (handled separately) and for lines that are not URIs.
fn network_place(b: &xdg::Bookmark) -> Option<serde_json::Value> {
    if b.path().is_some() || !b.uri.contains("://") {
        return None;
    }
    Some(serde_json::json!({
        "id": format!("network:{}", b.uri),
        "kind": "network",
        "name": Message::raw(b.display_name()).to_string(),
        "path": b.uri,
        "icon": "network",
        "system_icon": "folder-remote-symbolic",
    }))
}

fn canonical_remote_uri(uri: &str) -> String {
    let Some((scheme, rest)) = uri.split_once("://") else {
        return uri.to_string();
    };
    let authority_end = rest.find('/').unwrap_or(rest.len());
    let (authority, path) = rest.split_at(authority_end);
    let host = authority
        .rsplit_once('@')
        .map_or(authority, |(_, host)| host)
        .to_ascii_lowercase();
    format!(
        "{}://{}{}",
        scheme.to_ascii_lowercase(),
        host,
        path.trim_end_matches('/')
    )
}

/// The icon picked for this computer, if any.
fn pc_icon_spec() -> Option<serde_json::Value> {
    let v: serde_json::Value = serde_json::from_str(&state::get("pcIcon")?).ok()?;
    let valid = matches!(v["kind"].as_str(), Some("glyph" | "theme"))
        && v["name"].as_str().is_some_and(|n| !n.is_empty());
    valid.then_some(v)
}

fn default_pc_glyph(device_type: &str) -> &'static str {
    if device_type == "laptop" {
        "laptop"
    } else {
        "desktop"
    }
}

/// A system theme pick has no glyph, so it keeps the default one.
fn pc_glyph(device_type: &str) -> String {
    pc_icon_spec()
        .filter(|v| v["kind"] == "glyph")
        .and_then(|v| v["name"].as_str().map(String::from))
        .unwrap_or_else(|| default_pc_glyph(device_type).into())
}

/// Every sidebar entry, with a `hidden` flag.
fn build_places(hostname: &str, device_type: &str) -> Vec<serde_json::Value> {
    let cfg = places_config();
    let mut items: Vec<serde_json::Value> = Vec::new();
    let picked = pc_icon_spec().unwrap_or_default();
    let pc_system_icon = picked["name"]
        .as_str()
        .filter(|_| picked["kind"] == "theme")
        .unwrap_or("computer-symbolic");
    let custom_name = state::get("pcName").unwrap_or_default();
    let custom_name = custom_name.trim();
    let pc_name = if !custom_name.is_empty() {
        Message::raw(custom_name).to_string()
    } else if hostname.is_empty() {
        Message::key(MessageKey::PlacePc).to_string()
    } else {
        Message::raw(hostname).to_string()
    };
    items.push(serde_json::json!({"id": "pc", "kind": "pc", "name": pc_name, "path": "", "icon": pc_glyph(device_type), "system_icon": pc_system_icon, "icon_color": picked["color"].as_str().unwrap_or(""), "icon_weight": picked["weight"].as_str().unwrap_or("")}));
    items.push(serde_json::json!({"id": "recent", "kind": "recent", "name": Message::key(MessageKey::PlaceRecent).to_string(), "path": "recent:///", "icon": "clock", "system_icon": "document-open-recent-symbolic"}));
    items.push(serde_json::json!({"id": "starred", "kind": "starred", "name": Message::key(MessageKey::PlaceStarred).to_string(), "path": "starred:///", "icon": "star", "system_icon": "starred-symbolic"}));
    // Paths already shown by a built-in place, so a GTK bookmark pointing at
    // the same folder (e.g. ~/Projects) is not listed twice.
    let mut shown_paths: std::collections::HashSet<String> = std::collections::HashSet::new();
    for p in xdg::default_places() {
        let (name, path) = cfg
            .overrides
            .get(&p.id)
            .cloned()
            .unwrap_or((p.name.clone(), p.path.clone()));
        if !Path::new(&path).is_dir() {
            continue; // only show folders that exist
        }
        shown_paths.insert(path.clone());
        items.push(serde_json::json!({"id": p.id, "kind": "place", "name": if cfg.overrides.contains_key(&p.id) { Message::raw(&name).to_string() } else { name }, "path": path, "icon": p.icon, "system_icon": format!("{}-symbolic", p.system_icon)}));
    }
    for b in xdg::bookmarks() {
        let Some(path) = b.path() else { continue };
        if !shown_paths.insert(path.to_string_lossy().to_string()) {
            continue;
        }
        let exists = path.is_dir();
        items.push(serde_json::json!({
            "id": format!("bookmark:{}", path.to_string_lossy()),
            "kind": "bookmark",
            "name": Message::raw(b.display_name()).to_string(),
            "path": path.to_string_lossy(),
            "icon": "folder-simple",
            "system_icon": "folder-symbolic",
            "missing": !exists,
        }));
    }
    // Network bookmarks (remote URIs) from the shared GTK bookmarks
    // file, e.g. shortcuts saved by Nemo/Nautilus. Loaf can't browse them
    // internally, so they open with the system's default handler.
    let profiles = network::profiles();
    let profile_uris: std::collections::HashSet<String> = profiles
        .iter()
        .map(|p| canonical_remote_uri(&network::uri(p)))
        .collect();
    let mut network_bookmark_uris = std::collections::HashSet::new();
    for b in xdg::bookmarks() {
        if let Some(entry) = network_place(&b) {
            let uri = entry["path"].as_str().unwrap_or_default();
            let canonical_uri = canonical_remote_uri(uri);
            if !profile_uris.contains(&canonical_uri) && network_bookmark_uris.insert(canonical_uri)
            {
                items.push(entry);
            }
        }
    }
    for p in &profiles {
        let state = network::state_for(p);
        items.push(serde_json::json!({
            "id": format!("smb:{}", p.id),
            "kind": "smb",
            "name": Message::raw(&state.label).to_string(),
            "path": state.path,
            "icon": state.icon,
            "system_icon": "folder-remote-symbolic",
            "profile_id": p.id,
            "server": p.server,
            "share": p.share,
            "username": p.username,
            "domain": p.domain,
            "port": p.port,
            "ssl": p.ssl,
            "connected": state.connected,
        }));
    }
    // Automatically discovered servers that are not configured yet. They are
    // shortcuts to the SMB editor (with the server prefilled), not profiles.
    if smb::discovery_enabled() {
        let saved: HashSet<String> = profiles
            .iter()
            .map(|p| smb::normalized_server(&p.server))
            .collect();
        for d in smb::cached_discovered() {
            if d.server.trim().is_empty() || smb::is_ignored(&d.server) {
                continue;
            }
            if saved.contains(&smb::normalized_server(&d.server)) {
                continue;
            }
            items.push(serde_json::json!({
                "id": format!("smb-discovery:{}", d.server),
                "kind": "smb-discovery",
                "name": if d.name.trim().is_empty() { Message::raw(&d.server).to_string() } else { Message::raw(&d.name).to_string() },
                "path": "",
                "icon": "network",
                "system_icon": "folder-remote-symbolic",
                "server": d.server,
                "address": d.address,
                "shares": d.shares,
                "discovered": true,
            }));
        }
    }
    items.push(serde_json::json!({"id": "trash", "kind": "trash", "name": Message::key(MessageKey::PlaceTrash).to_string(), "path": "trash:///", "icon": "trash", "system_icon": "user-trash-symbolic"}));

    // Apply the user's order: listed ids first in that order, then the rest.
    let pos = |id: &str| cfg.order.iter().position(|o| o == id).unwrap_or(usize::MAX);
    let mut indexed: Vec<(usize, usize, serde_json::Value)> = items
        .into_iter()
        .enumerate()
        .map(|(i, v)| (pos(v["id"].as_str().unwrap_or("")), i, v))
        .collect();
    indexed.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
    indexed
        .into_iter()
        .map(|(_, _, mut v)| {
            let id = v["id"].as_str().unwrap_or("").to_string();
            v["hidden"] = serde_json::Value::Bool(cfg.hidden.contains(&id));
            v
        })
        .collect()
}

fn secret_tool() -> Option<PathBuf> {
    util::which("secret-tool")
}

fn secret_store(key: &str, label: &str, secret: &str) {
    if let Some(tool) = secret_tool() {
        let mut cmd = std::process::Command::new(tool);
        cmd.args(["store", "--label", label, "application", "loaf", "key", key]);
        let _ = util::run_capture(cmd, Some(secret.as_bytes()));
    }
}

/// Private folder for files taken out of an archive to look at or open.
/// Changes with the archive, so an old copy is never shown for a new one.
fn archive_temp_dir(file: &Path, purpose: &str) -> PathBuf {
    use std::hash::{Hash, Hasher};
    let runtime = std::env::var("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| std::env::temp_dir());
    let mut h = std::collections::hash_map::DefaultHasher::new();
    // The whole path, not a prefix of it.
    file.hash(&mut h);
    let changed = std::fs::metadata(file).and_then(|m| m.modified()).ok();
    changed.hash(&mut h);
    runtime
        .join("loaf-archives")
        .join(format!("{purpose}-{:016x}", h.finish()))
}

fn secret_get(key: &str) -> String {
    let Some(tool) = secret_tool() else {
        return String::new();
    };
    let mut cmd = std::process::Command::new(tool);
    cmd.args(["lookup", "application", "loaf", "key", key]);
    let (ok, out, _) = util::run_capture(cmd, None);
    if ok {
        out.trim_end_matches('\n').to_string()
    } else {
        String::new()
    }
}

fn disk_usage_scan_id(generation: u64) -> i32 {
    (generation % i32::MAX as u64 + 1) as i32
}

impl qobject::LoafCore {
    fn publish_ops(mut self: Pin<&mut Self>) {
        let list: Vec<serde_json::Value> = self
            .ops
            .iter()
            .map(|op| {
                let total = op.total.load(Ordering::Relaxed);
                let done = op.done.load(Ordering::Relaxed).min(total.max(1));
                let progress = if total > 0 {
                    done as f64 / total as f64
                } else {
                    -1.0
                };
                let is_byte_op =
                    total > 0 && op.kind != "delete" && op.kind != "trash" && op.kind != "video";
                let (speed_text, eta_text) = if is_byte_op {
                    let now_ms = op.started.elapsed().as_millis() as u64;
                    let mut st = util::lock(&op.speed);
                    let dt_ms = now_ms.saturating_sub(st.last_ms);
                    if dt_ms >= 150 && done >= st.last_bytes {
                        let inst_bps = (done - st.last_bytes) as f64 / (dt_ms as f64 / 1000.0);
                        st.ema_bps = if st.ema_bps <= 0.0 {
                            inst_bps
                        } else {
                            st.ema_bps * 0.65 + inst_bps * 0.35
                        };
                        st.last_ms = now_ms;
                        st.last_bytes = done;
                    } else if st.ema_bps <= 0.0 && now_ms >= 200 && done > 0 {
                        st.ema_bps = done as f64 / (now_ms as f64 / 1000.0);
                    }
                    let bps = st.ema_bps;
                    let eta_secs = if bps >= 1.0 && total > done {
                        ((total - done) as f64 / bps).ceil() as u64
                    } else {
                        0
                    };
                    (format_speed(bps), format_eta(eta_secs))
                } else if op.kind == "video" && done > 0 && total > done {
                    // Video export: done/total are milliseconds of output.
                    let elapsed = op.started.elapsed().as_secs_f64();
                    let eta = (elapsed * (total - done) as f64 / done as f64).ceil() as u64;
                    (String::new(), format_eta(eta))
                } else {
                    (String::new(), String::new())
                };
                let clock = |ms: u64| format!("{}:{:02}", ms / 60_000, (ms / 1000) % 60);
                let detail = if op.kind == "video" && total > 0 {
                    format!("{} / {}", clock(done), clock(total))
                } else if is_byte_op {
                    Message::key(MessageKey::OpDetailProgress)
                        .text(util::format_size(done))
                        .text(util::format_size(total))
                        .to_string()
                } else if total > 0 {
                    Message::key(MessageKey::OpDetailProgress)
                        .count(done as usize)
                        .count(total as usize)
                        .to_string()
                } else {
                    String::new()
                };
                serde_json::json!({
                    "id": op.id,
                    "title": op.title,
                    "kind": op.kind,
                    "progress": progress,
                    "detail": detail,
                    "speed": speed_text,
                    "eta": eta_text,
                    "current": util::lock(&op.current).clone(),
                    "seconds": op.started.elapsed().as_secs(),
                    "paused": op.pause.load(Ordering::Relaxed),
                    "can_reset": RESETTABLE.contains(&op.kind.as_str())
                        && op.reset.load(Ordering::Relaxed) == RESET_OPEN,
                    "resetting": op.reset.load(Ordering::Relaxed) == RESET_ASKED,
                })
            })
            .collect();
        let busy = !self.ops.is_empty();
        self.as_mut()
            .set_operations_json(q(&serde_json::to_string(&list).unwrap_or_default()));
        if *self.busy() != busy {
            self.as_mut().set_busy(busy);
        }
    }

    /// Runs `work` on a worker thread as a tracked, cancellable operation.
    fn spawn_op<F>(mut self: Pin<&mut Self>, kind: &str, title: String, work: F)
    where
        F: FnOnce(&Op) -> Outcome + Send + 'static,
    {
        let id = self.next_op;
        self.as_mut().rust_mut().next_op += 1;
        let op = Arc::new(Op {
            id,
            title,
            kind: kind.to_string(),
            total: AtomicU64::new(0),
            done: AtomicU64::new(0),
            cancel: AtomicBool::new(false),
            pause: AtomicBool::new(false),
            reset: AtomicU8::new(RESET_OPEN),
            current: Mutex::new(String::new()),
            last_publish: AtomicU64::new(0),
            speed: Mutex::new(SpeedTracker::default()),
            started: Instant::now(),
            thread: self.qt_thread(),
        });
        self.as_mut().rust_mut().ops.push(op.clone());
        Self::launch(op, Box::new(work));
        self.as_mut().publish_ops();
    }

    fn launch(op: Arc<Op>, work: Box<dyn FnOnce(&Op) -> Outcome + Send>) {
        let id = op.id;
        let kind = op.kind.clone();
        std::thread::spawn(move || {
            let mut outcome = work(&op);
            if op.close_reset() && !outcome.is_reset {
                let left = match &outcome.undo {
                    Some(entry) => take_back(&entry.action, &Resetting(&op)),
                    None => Vec::new(),
                };
                outcome = reset_outcome(left);
            }
            let cancelled = op.cancel.load(Ordering::Relaxed);
            let _ = op
                .thread
                .queue(move |core| core.finish_op(id, kind, outcome, cancelled));
        });
    }

    fn finish_op(
        mut self: Pin<&mut Self>,
        id: u64,
        kind: String,
        outcome: Outcome,
        cancelled: bool,
    ) {
        self.as_mut().rust_mut().ops.retain(|o| o.id != id);
        self.as_mut().publish_ops();
        if outcome.silent {
            return;
        }
        if let Some(entry) = outcome.undo.clone() {
            if outcome.is_undo {
                self.as_mut().rust_mut().redo_stack.push(entry);
            } else {
                self.as_mut().rust_mut().undo_stack.push(entry);
                if self.undo_stack.len() > 100 {
                    self.as_mut().rust_mut().undo_stack.remove(0);
                }
                if !outcome.is_redo {
                    self.as_mut().rust_mut().redo_stack.clear();
                }
            }
        }
        if let Some(entry) = outcome.requeue.clone() {
            if outcome.is_undo {
                self.as_mut().rust_mut().undo_stack.push(entry);
            } else {
                self.as_mut().rust_mut().redo_stack.push(entry);
            }
        }
        // A partly failed undo can requeue entries indefinitely; keep both
        // history stacks bounded like the undo stack above.
        if self.redo_stack.len() > 100 {
            self.as_mut().rust_mut().redo_stack.remove(0);
        }
        if outcome.is_undo || outcome.is_redo {
            self.as_mut().rust_mut().history_running = false;
        }
        // Failures are always reported, even when part of the work succeeded
        // and can be undone.
        if cancelled && outcome.undo.is_none() && !outcome.is_reset {
            self.as_mut().notify(
                q("info"),
                q(&Message::key(MessageKey::NotifyCancelled).to_string()),
            );
        } else if !outcome.message.is_empty() {
            let kind_s = if !outcome.ok {
                "error"
            } else if outcome.undo.is_some() && !outcome.is_undo {
                "undo"
            } else {
                "info"
            };
            self.as_mut().notify(q(kind_s), q(&outcome.message));
        }
        self.as_mut().sync_undo_props();
        if matches!(
            kind.as_str(),
            "trash" | "restore" | "empty" | "delete" | "undo" | "redo"
        ) {
            self.as_mut().update_trash_empty();
        }
        let result = serde_json::to_string(&outcome.result).unwrap_or_else(|_| "null".into());
        self.operation_finished(q(&kind), outcome.ok, q(&result));
    }

    fn record_undo(mut self: Pin<&mut Self>, entry: UndoEntry) {
        self.as_mut().rust_mut().undo_stack.push(entry);
        self.as_mut().rust_mut().redo_stack.clear();
        self.sync_undo_props();
    }

    fn sync_undo_props(mut self: Pin<&mut Self>) {
        let u = self
            .undo_stack
            .last()
            .map(|e| e.label.to_string())
            .unwrap_or_default();
        let r = self
            .redo_stack
            .last()
            .map(|e| e.label.to_string())
            .unwrap_or_default();
        let (cu, cr) = (!self.undo_stack.is_empty(), !self.redo_stack.is_empty());
        self.as_mut().set_can_undo(cu);
        self.as_mut().set_can_redo(cr);
        self.as_mut().set_undo_text(q(&u));
        self.as_mut().set_redo_text(q(&r));
    }

    fn update_trash_empty(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let empty = trash::list().is_empty();
            let _ = thread.queue(move |mut core| {
                if *core.trash_empty() != empty {
                    core.as_mut().set_trash_empty(empty);
                }
            });
        });
    }

    pub fn cancel_operation(mut self: Pin<&mut Self>, id: i32) {
        for op in &self.ops {
            if op.id == id as u64 {
                // Cancel wins over pause: clear the pause flag so the worker
                // wakes from its 50 ms wait loop and can unwind immediately.
                op.pause.store(false, Ordering::Relaxed);
                op.cancel.store(true, Ordering::Relaxed);
            }
        }
        self.as_mut().publish_ops();
    }

    pub fn reset_operation(mut self: Pin<&mut Self>, id: i32) {
        for op in &self.ops {
            if op.id == id as u64
                && RESETTABLE.contains(&op.kind.as_str())
                && op
                    .reset
                    .compare_exchange(RESET_OPEN, RESET_ASKED, Ordering::SeqCst, Ordering::SeqCst)
                    .is_ok()
            {
                op.pause.store(false, Ordering::Relaxed);
                op.cancel.store(true, Ordering::Relaxed);
            }
        }
        self.as_mut().publish_ops();
    }

    pub fn pause_operation(mut self: Pin<&mut Self>, id: i32) {
        for op in &self.ops {
            if op.id == id as u64 {
                op.pause.store(true, Ordering::Relaxed);
            }
        }
        self.as_mut().publish_ops();
    }

    pub fn resume_operation(mut self: Pin<&mut Self>, id: i32) {
        for op in &self.ops {
            if op.id == id as u64 {
                op.pause.store(false, Ordering::Relaxed);
            }
        }
        self.as_mut().publish_ops();
    }
    pub fn get_setting(&self, key: &QString) -> QString {
        q(&state::get(&key.to_string()).unwrap_or_default())
    }

    pub fn set_setting(self: Pin<&mut Self>, key: &QString, value: &QString) {
        state::set(&key.to_string(), &value.to_string());
    }

    pub fn update_status_json(&self) -> QString {
        q(&crate::selfupdate::status_json())
    }

    pub fn diagnostics_json(&self) -> QString {
        q(&crate::diagnostics::diagnostics_json())
    }

    pub fn start_update(self: Pin<&mut Self>, apply: bool) {
        crate::selfupdate::start(apply);
    }

    pub fn fetch_release_notes(self: Pin<&mut Self>) {
        crate::selfupdate::fetch_notes();
    }

    pub fn cache_size_text(&self) -> QString {
        q(&crate::util::format_size(crate::cache::size()))
    }

    pub fn clear_cache(self: Pin<&mut Self>) -> QString {
        crate::cache::clear();
        q(&crate::util::format_size(crate::cache::size()))
    }

    pub fn set_pc_custom_name(mut self: Pin<&mut Self>, name: &QString) {
        let name = name.to_string().trim().to_string();
        state::set("pcName", &name);
        self.as_mut().set_pc_name(q(&name));
        self.load_places();
    }

    pub fn set_pc_custom_icon(mut self: Pin<&mut Self>, spec_json: &QString) {
        state::set("pcIcon", &spec_json.to_string());
        let glyph = pc_glyph(&self.device_type().to_string());
        self.as_mut().set_pc_icon(q(&glyph));
        let spec = pc_icon_spec().map(|v| v.to_string()).unwrap_or_default();
        self.as_mut().set_pc_icon_spec(q(&spec));
        self.load_places();
    }

    pub fn set_language(self: Pin<&mut Self>, locale: &QString) {
        let locale = locale.to_string();
        state::set("language", &locale);
        crate::native::apply_language(&locale);
    }

    pub fn available_languages(&self) -> QString {
        // Someone looking at the list wants newer languages than a daily check gives.
        if !state::is_effective_root() {
            crate::translations::refresh_in_background(std::time::Duration::from_secs(10 * 60));
        }
        q(&crate::native::languages_json())
    }

    pub fn language_overridden_by_env(&self) -> bool {
        crate::env_language().is_some()
    }

    pub fn effective_language(&self) -> QString {
        q(&crate::resolve_language(
            crate::env_language().as_deref(),
            state::get("language").as_deref(),
        ))
    }

    pub fn refresh_system_theme(self: Pin<&mut Self>) {
        if state::imported_admin_snapshot()
            .and_then(|s| s.system_dark)
            .is_some()
        {
            return;
        }
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let dark = theme::detect_system_dark_mode();
            let icon_theme = icons::system_theme();
            let _ = thread.queue(move |mut core| {
                if *core.is_dark() != dark {
                    core.as_mut().set_is_dark(dark);
                    state::set_bool("systemDark", dark);
                }
                if core.icon_theme().to_string() != icon_theme {
                    core.as_mut().set_icon_theme(q(&icon_theme));
                    state::set("systemIconTheme", &icon_theme);
                }
            });
        });
    }

    /// Requests a palette refresh. All probes (and any image decode) run on a
    /// worker thread; the result is queued back to the GUI thread. Returns
    /// true when the refresh was queued.
    pub fn reload_wallpaper_colors(self: Pin<&mut Self>) -> bool {
        icons::reload_system_theme();
        if state::imported_admin_snapshot()
            .and_then(|s| s.wallpaper_colors_json.as_ref())
            .is_some()
        {
            return false;
        }
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let preferred = state::get("wallpaperPaletteSource").unwrap_or_default();
            let content =
                theme::read_wallpaper_colors_source_for(&preferred).map(|(_, content, _)| content);
            let sources = theme::wallpaper_color_sources_json();
            let _ = thread.queue(move |mut core| {
                core.as_mut().rust_mut().wallpaper_sources_json = q(&sources);
                state::set("wallpaperSources", &sources);
                if let Some(content) = content {
                    if core.wallpaper_colors_json().to_string() != content {
                        core.as_mut().set_wallpaper_colors_json(q(&content));
                        state::set("wallpaperColors", &content);
                    }
                }
            });
        });
        true
    }

    #[allow(non_snake_case)]
    pub fn wallpaperPaletteSourcesJson(&self) -> QString {
        self.wallpaper_sources_json.clone()
    }

    pub fn derive_palette_json(&self, hex: &QString) -> QString {
        let payload = serde_json::json!({ "primary": hex.to_string() }).to_string();
        q(&theme::normalize_wallpaper_colors(&payload))
    }

    pub fn reload_palettes(mut self: Pin<&mut Self>) {
        let catalog = palette::catalog_json();
        if self.palettes_json().to_string() != catalog {
            self.as_mut().set_palettes_json(q(&catalog));
        }
    }

    pub fn palette_generate(&self, seed_json: &QString) -> QString {
        q(&palette::generate_json(&seed_json.to_string()))
    }

    pub fn palette_save(mut self: Pin<&mut Self>, id: &QString, draft_json: &QString) -> QString {
        let result = serde_json::from_str::<palette::Draft>(&draft_json.to_string())
            .map_err(|e| e.to_string())
            .and_then(|draft| palette::save(&palette::user_dir(), &id.to_string(), &draft));
        self.as_mut().reload_palettes();
        palette_reply(result)
    }

    pub fn palette_delete(mut self: Pin<&mut Self>, id: &QString) -> QString {
        let result = palette::delete(&palette::user_dir(), &id.to_string()).map(|()| String::new());
        self.as_mut().reload_palettes();
        palette_reply(result)
    }

    pub fn palette_import(mut self: Pin<&mut Self>, path: &QString) -> QString {
        let from = palette::expand_home(&path.to_string());
        let result = palette::import(&palette::user_dir(), &from);
        self.as_mut().reload_palettes();
        palette_reply(result)
    }

    pub fn palette_export(&self, id: &QString, path: &QString) -> QString {
        let to = palette::expand_home(&path.to_string());
        palette_reply(palette::export(&palette::user_dir(), &id.to_string(), &to))
    }

    pub fn palette_folder(&self) -> QString {
        let folder = palette::user_dir();
        let _ = std::fs::create_dir_all(&folder);
        q(&folder.to_string_lossy())
    }

    pub fn loaf_file(&self, path: &QString) -> QString {
        let view = palette::view_file(Path::new(&path.to_string()));
        q(&serde_json::to_string(&view).unwrap_or_else(|_| "{}".to_string()))
    }

    pub fn loaf_save_to(mut self: Pin<&mut Self>, path: &QString, draft_json: &QString) -> QString {
        let result = serde_json::from_str::<palette::Draft>(&draft_json.to_string())
            .map_err(|e| e.to_string())
            .and_then(|draft| palette::save_to_path(Path::new(&path.to_string()), &draft));
        self.as_mut().reload_palettes();
        palette_reply(result)
    }

    pub fn reload_keybinding_files(mut self: Pin<&mut Self>) {
        let catalog = palette::keybindings_catalog_json();
        if self.keybinding_files_json().to_string() != catalog {
            self.as_mut().set_keybinding_files_json(q(&catalog));
        }
    }

    pub fn keybindings_save(
        mut self: Pin<&mut Self>,
        id: &QString,
        draft_json: &QString,
    ) -> QString {
        let result = serde_json::from_str::<palette::KeybindingsDraft>(&draft_json.to_string())
            .map_err(|e| e.to_string())
            .and_then(|draft| {
                palette::keybindings_save(&palette::keybindings_dir(), &id.to_string(), &draft)
            });
        self.as_mut().reload_keybinding_files();
        palette_reply(result)
    }

    pub fn keybindings_delete(mut self: Pin<&mut Self>, id: &QString) -> QString {
        let result = palette::keybindings_delete(&palette::keybindings_dir(), &id.to_string())
            .map(|()| String::new());
        self.as_mut().reload_keybinding_files();
        palette_reply(result)
    }

    pub fn keybindings_import(mut self: Pin<&mut Self>, path: &QString) -> QString {
        let from = palette::expand_home(&path.to_string());
        let result = palette::keybindings_import(&palette::keybindings_dir(), &from);
        self.as_mut().reload_keybinding_files();
        palette_reply(result)
    }

    pub fn keybindings_export(&self, id: &QString, path: &QString) -> QString {
        let to = palette::expand_home(&path.to_string());
        palette_reply(palette::keybindings_export(
            &palette::keybindings_dir(),
            &id.to_string(),
            &to,
        ))
    }

    pub fn keybindings_folder(&self) -> QString {
        let folder = palette::keybindings_dir();
        let _ = std::fs::create_dir_all(&folder);
        q(&folder.to_string_lossy())
    }

    pub fn resolve_icon(&self, theme_name: &QString, name: &QString) -> QString {
        let t = theme_name.to_string();
        let t = match t.as_str() {
            "" | "system" => self.icon_theme().to_string(),
            "adwaita" => "Adwaita".to_string(),
            other => other.to_string(),
        };
        q(&icons::resolve(&t, &name.to_string(), 48))
    }

    pub fn icon_themes_json(&self) -> QString {
        let themes: Vec<serde_json::Value> = icons::installed_themes()
            .into_iter()
            .map(|(id, name)| serde_json::json!({"id": id, "name": name}))
            .collect();
        q(&serde_json::to_string(&themes).unwrap_or_default())
    }
    pub fn load_places(mut self: Pin<&mut Self>) {
        if let Some(imported_places) = state::imported_admin_snapshot()
            .and_then(|s| s.places_json.as_deref())
            .filter(|s| serde_json::from_str::<Vec<serde_json::Value>>(s).is_ok())
        {
            self.as_mut().set_places_json(q(imported_places));
            return;
        }
        let places: Vec<serde_json::Value> = build_places(
            &self.hostname().to_string(),
            &self.device_type().to_string(),
        )
        .into_iter()
        .filter(|p| !p["hidden"].as_bool().unwrap_or(false))
        .collect();
        self.as_mut()
            .set_places_json(q(&serde_json::to_string(&places).unwrap_or_default()));
    }

    pub fn all_places_json(&self) -> QString {
        q(&serde_json::to_string(&build_places(
            &self.hostname().to_string(),
            &self.device_type().to_string(),
        ))
        .unwrap_or_default())
    }

    pub fn imported_admin_font_family(&self) -> QString {
        q(state::imported_admin_snapshot()
            .and_then(|s| s.font_family.as_deref())
            .unwrap_or(""))
    }

    pub fn imported_admin_font_factor(&self) -> f64 {
        state::imported_admin_snapshot()
            .and_then(|s| s.font_factor)
            .unwrap_or(0.0)
    }

    pub fn add_bookmark(mut self: Pin<&mut Self>, path: &QString) {
        match xdg::add_bookmark(Path::new(&path.to_string())) {
            Ok(()) => self.as_mut().notify(
                q("info"),
                q(&Message::key(MessageKey::NotifyBookmarkAdded)
                    .text(file_name(Path::new(&path.to_string())))
                    .to_string()),
            ),
            Err(e) => self.as_mut().notify(q("error"), q(&e.to_string())),
        }
        self.load_places();
    }

    pub fn remove_bookmark(self: Pin<&mut Self>, path: &QString) {
        let _ = xdg::remove_bookmark(Path::new(&path.to_string()));
        self.load_places();
    }

    pub fn rename_bookmark(self: Pin<&mut Self>, path: &QString, label: &QString) {
        let _ = xdg::rename_bookmark(Path::new(&path.to_string()), &label.to_string());
        self.load_places();
    }

    pub fn is_bookmarked(&self, path: &QString) -> bool {
        let p = PathBuf::from(path.to_string());
        xdg::bookmarks()
            .iter()
            .any(|b| b.path().as_deref() == Some(p.as_path()))
    }

    pub fn create_symlink(&self, target: &QString, link_path: &QString) -> bool {
        let t = target.to_string();
        let l = link_path.to_string();
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&t, &l).is_ok()
        }
        #[cfg(not(unix))]
        {
            let _ = (t, l);
            false
        }
    }

    pub fn set_place_hidden(self: Pin<&mut Self>, id: &QString, hidden: bool) {
        let mut c = places_config();
        let id = id.to_string();
        c.hidden.retain(|h| *h != id);
        if hidden {
            c.hidden.push(id);
        }
        save_places_config(&c);
        self.load_places();
    }

    pub fn move_place(self: Pin<&mut Self>, id: &QString, to: i32) {
        let mut c = places_config();
        let mut order: Vec<String> = build_places(
            &self.hostname().to_string(),
            &self.device_type().to_string(),
        )
        .iter()
        .filter_map(|p| p["id"].as_str().map(String::from))
        .collect();
        let id = id.to_string();
        if let Some(from) = order.iter().position(|o| *o == id) {
            let item = order.remove(from);
            order.insert((to.max(0) as usize).min(order.len()), item);
        }
        c.order = order;
        save_places_config(&c);
        self.load_places();
    }

    pub fn edit_place(mut self: Pin<&mut Self>, id: &QString, name: &QString, path: &QString) {
        let id = id.to_string();
        let path_s = path.to_string();
        if !Path::new(&path_s).is_dir() {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyFolderMissing).to_string()),
            );
            return;
        }
        if let Some(bm) = id.strip_prefix("bookmark:") {
            let _ = xdg::remove_bookmark(Path::new(bm));
            let _ = xdg::add_bookmark(Path::new(&path_s));
            let _ = xdg::rename_bookmark(Path::new(&path_s), &name.to_string());
        } else {
            let mut c = places_config();
            c.overrides.insert(id, (name.to_string(), path_s));
            save_places_config(&c);
        }
        self.load_places();
    }

    pub fn reset_places(self: Pin<&mut Self>) {
        save_places_config(&PlacesConfig::default());
        self.load_places();
    }

    pub fn set_starred(mut self: Pin<&mut Self>, paths_json: &QString, on: bool) {
        for p in parse_paths(paths_json) {
            let _ = xdg::set_starred(&p, on);
        }
        self.as_mut().starred_changed();
    }

    pub fn is_starred(&self, path: &QString) -> bool {
        let p = PathBuf::from(path.to_string());
        xdg::starred().contains(&p)
    }

    pub fn refresh_frequent_dirs(mut self: Pin<&mut Self>) {
        let list: Vec<serde_json::Value> = state::frequent(6)
            .into_iter()
            .map(|p| {
                let name = file_name(Path::new(&p));
                serde_json::json!({"name": name, "path": p, "icon": "folder"})
            })
            .collect();
        self.as_mut()
            .set_frequent_dirs_json(q(&serde_json::to_string(&list).unwrap_or_default()));
    }

    pub fn templates_json(&self) -> QString {
        q(&serde_json::to_string(&xdg::templates()).unwrap_or_else(|_| "[]".into()))
    }

    pub fn scripts_json(&self) -> QString {
        q(&serde_json::to_string(&xdg::scripts()).unwrap_or_else(|_| "[]".into()))
    }

    pub fn user_dir(&self, key: &QString) -> QString {
        let k = key.to_string();
        if k == "HOME" {
            return q(&util::home().to_string_lossy());
        }
        q(&xdg::user_dir(&k)
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_default())
    }

    pub fn complete_path(&self, text: &QString, show_hidden: bool) -> QString {
        q(&complete_path(&text.to_string(), show_hidden))
    }

    pub fn request_path_completions(
        self: Pin<&mut Self>,
        text: &QString,
        base: &QString,
        show_hidden: bool,
    ) {
        let (text, base) = (text.to_string(), PathBuf::from(base.to_string()));
        let thread = self.qt_thread();
        crate::complete::submit(Box::new(move || {
            let found = crate::complete::complete(&text, &base, show_hidden);
            let json = serde_json::to_string(&found).unwrap_or_default();
            let _ = thread.queue(move |core| core.path_completions_ready(q(&text), q(&json)));
        }));
    }
    pub fn load_drives(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().drive_generation += 1;
        let requested = self.drive_generation;
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let list = drives::list_block();
            let flash_targets = drives::flash_targets();
            let _ = thread.queue(move |mut core| {
                if core.drive_generation != requested {
                    return;
                }
                core.as_mut().rust_mut().block_drives = list;
                core.as_mut().publish_drives();
                let flash_targets_json =
                    serde_json::to_string(&flash_targets).unwrap_or_else(|_| "[]".into());
                if core.flash_targets_json().to_string() != flash_targets_json {
                    core.as_mut().set_flash_targets_json(q(&flash_targets_json));
                }
            });
        });
        self.load_remote_drives();
    }

    fn load_remote_drives(mut self: Pin<&mut Self>) {
        // Coalesce refreshes while a phone or cloud provider is slow.
        if self.remote_drives_loading {
            return;
        }
        self.as_mut().rust_mut().remote_drives_loading = true;
        let requested = self.drive_generation;
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let list = drives::list_remote();
            let _ = thread.queue(move |mut core| {
                core.as_mut().rust_mut().remote_drives = list;
                core.as_mut().publish_drives();
                core.as_mut().rust_mut().remote_drives_loading = false;
                if core.drive_generation != requested {
                    core.load_remote_drives();
                }
            });
        });
    }

    fn publish_drives(self: Pin<&mut Self>) {
        let list: Vec<_> = self
            .block_drives
            .iter()
            .chain(&self.remote_drives)
            .collect();
        let json = serde_json::to_string(&list).unwrap_or_else(|_| "[]".into());
        if self.drives_json().to_string() != json {
            self.set_drives_json(q(&json));
        }
    }

    /// Reads what a device's page shows, given its sidebar entry: always the
    /// connections, and the slower part (folders, newest files) on request.
    pub fn load_device_page(self: Pin<&mut Self>, drive_json: &QString, with_content: bool) {
        let Ok(device) =
            serde_json::from_str::<crate::device_page::DeviceRef>(&drive_json.to_string())
        else {
            return;
        };
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let key = device.device.clone();
            let Some(status) = crate::device_page::status(&device) else {
                return;
            };
            let json = serde_json::to_string(&status).unwrap_or_else(|_| "{}".into());
            let shown = key.clone();
            let _ = thread
                .queue(move |mut core| core.as_mut().device_status_ready(q(&shown), q(&json)));
            if with_content {
                let content = crate::device_page::content(&device, &status);
                let json = serde_json::to_string(&content).unwrap_or_else(|_| "{}".into());
                let _ = thread
                    .queue(move |mut core| core.as_mut().device_content_ready(q(&key), q(&json)));
            }
        });
    }

    fn drive_job<F>(self: Pin<&mut Self>, title: String, device: String, work: F)
    where
        F: FnOnce() -> Result<serde_json::Value, (String, serde_json::Value)> + Send + 'static,
    {
        self.spawn_op("drive", title, move |_op| match work() {
            Ok(val) => {
                let msg = val
                    .get("message")
                    .and_then(|m| m.as_str())
                    .unwrap_or("")
                    .to_string();
                let mut res = val;
                if let Some(obj) = res.as_object_mut() {
                    obj.insert("reload_drives".to_string(), serde_json::Value::Bool(true));
                    if !obj.contains_key("device") && !device.is_empty() {
                        obj.insert("device".to_string(), serde_json::Value::String(device));
                    }
                } else {
                    res = serde_json::json!({"reload_drives": true, "device": device});
                }
                let mut o = Outcome::ok(msg);
                o.result = res;
                o
            }
            Err((e, mut res)) => {
                if let Some(obj) = res.as_object_mut() {
                    obj.insert("reload_drives".to_string(), serde_json::Value::Bool(true));
                    if !obj.contains_key("device") && !device.is_empty() {
                        obj.insert("device".to_string(), serde_json::Value::String(device));
                    }
                } else {
                    res = serde_json::json!({"reload_drives": true, "device": device});
                }
                let mut o = Outcome::err(e);
                o.result = res;
                o
            }
        });
    }

    pub fn mount_drive(self: Pin<&mut Self>, device: &QString) {
        let dev = device.to_string();
        let dev_clone = dev.clone();
        self.drive_job(
            Message::key(MessageKey::OpMounting)
                .text(dev.clone())
                .to_string(),
            dev,
            move || {
                let result = if let Some(id) = crate::kdeconnect::parse_device_id(&dev_clone) {
                    crate::kdeconnect::mount(id)
                } else if let Some(id) = crate::nectarlink::parse_device_id(&dev_clone) {
                    // The NectarLink app mounts phones itself; open its folder.
                    crate::nectarlink::open_path(id)
                } else if let Some(name) = crate::rclone::parse_device(&dev_clone) {
                    crate::rclone::mount_remote(name)
                } else {
                    drives::mount(&dev_clone)
                };
                match result {
                    Ok(path) => Ok(serde_json::json!({
                        "action": "mount",
                        "device": dev_clone,
                        "mount_point": path
                    })),
                    Err(e) => Err((
                        e,
                        serde_json::json!({
                            "action": "mount",
                            "device": dev_clone
                        }),
                    )),
                }
            },
        );
    }

    pub fn unmount_drive(self: Pin<&mut Self>, device: &QString) {
        let dev = device.to_string();
        let dev_clone = dev.clone();
        self.drive_job(
            Message::key(MessageKey::OpUnmounting)
                .text(dev.clone())
                .to_string(),
            dev,
            move || {
                let result = if let Some(id) = crate::kdeconnect::parse_device_id(&dev_clone) {
                    crate::kdeconnect::unmount(id).map(|_| String::new())
                } else if crate::nectarlink::parse_device_id(&dev_clone).is_some() {
                    // The app owns the mount; leave it alone.
                    Ok(String::new())
                } else if let Some(name) = crate::rclone::parse_device(&dev_clone) {
                    crate::rclone::unmount_remote(name).map(|_| String::new())
                } else {
                    drives::unmount(&dev_clone).map(|_| String::new())
                };
                match result {
                    Ok(_) => Ok(serde_json::json!({
                        "action": "unmount",
                        "device": dev_clone
                    })),
                    Err(e) => Err((
                        e,
                        serde_json::json!({
                            "action": "unmount",
                            "device": dev_clone
                        }),
                    )),
                }
            },
        );
    }

    pub fn eject_drive(self: Pin<&mut Self>, disk: &QString) {
        let disk = disk.to_string();
        let disk_clone = disk.clone();
        let snapshot = self.block_drives.clone();
        self.drive_job(
            Message::key(MessageKey::OpEjecting)
                .text(disk.clone())
                .to_string(),
            disk,
            move || match drives::eject(&disk_clone, &snapshot) {
                Ok(_) => Ok(serde_json::json!({
                    "action": "eject",
                    "disk": disk_clone,
                    "message": Message::key(MessageKey::OutcomeDriveEjected).to_string()
                })),
                Err(e) => Err((
                    e,
                    serde_json::json!({
                        "action": "eject",
                        "disk": disk_clone
                    }),
                )),
            },
        );
    }

    pub fn flash_drive(self: Pin<&mut Self>, image: &QString, disk: &QString) {
        let image = image.to_string();
        let disk = disk.to_string();
        let image_clone = image.clone();
        let disk_clone = disk.clone();
        self.drive_job(
            "Writing image to USB drive".to_string(),
            disk.clone(),
            move || match drives::flash_image(Path::new(&image_clone), &disk_clone) {
                Ok(()) => Ok(serde_json::json!({
                    "action": "flash",
                    "device": disk_clone,
                    "message": "Image written successfully"
                })),
                Err(error) => Err((
                    error,
                    serde_json::json!({
                        "action": "flash",
                        "device": disk_clone
                    }),
                )),
            },
        );
    }

    pub fn format_filesystems_json(&self) -> QString {
        q(&serde_json::to_string(&drives::format_filesystems()).unwrap_or_else(|_| "[]".into()))
    }

    pub fn format_drive(
        self: Pin<&mut Self>,
        device: &QString,
        disk: &QString,
        whole_disk: bool,
        filesystem: &QString,
        label: &QString,
        table: &QString,
        erase: bool,
        size_bytes: f64,
    ) {
        let dev = device.to_string();
        let disk = disk.to_string();
        let filesystem = filesystem.to_string();
        let label = label.to_string();
        let table = table.to_string();
        let size_bytes = if size_bytes.is_finite() && size_bytes > 0.0 {
            size_bytes as u64
        } else {
            0
        };
        let dev_clone = dev.clone();
        let disk_clone = disk.clone();
        let target = if whole_disk {
            disk_clone.clone()
        } else {
            dev_clone.clone()
        };
        self.drive_job(
            format!("Formatting {}", target),
            dev,
            move || match drives::format(drives::FormatRequest {
                device: &dev_clone,
                disk: &disk_clone,
                whole_disk,
                filesystem: &filesystem,
                label: &label,
                table: &table,
                erase,
                size_bytes,
            }) {
                Ok(()) => Ok(serde_json::json!({
                    "action": "format",
                    "device": dev_clone,
                    "message": "Format completed"
                })),
                Err(error) => Err((
                    error,
                    serde_json::json!({
                        "action": "format",
                        "device": dev_clone
                    }),
                )),
            },
        );
    }

    pub fn btrfs_subvolumes(self: Pin<&mut Self>, mount: &QString) {
        let mount = mount.to_string();
        let mount_clone = mount.clone();
        self.spawn_op(
            "drive",
            "Reading Btrfs subvolumes".to_string(),
            move |_op| {
                let result = match crate::btrfs::subvolumes(&mount_clone) {
                    Ok(list) => serde_json::json!({
                        "btrfs_list": true,
                        "mount": mount_clone,
                        "subvolumes": list
                    }),
                    Err(error) => serde_json::json!({
                        "btrfs_list": true,
                        "mount": mount_clone,
                        "subvolumes": [],
                        "error": error
                    }),
                };
                let mut outcome = Outcome::ok(String::new());
                outcome.result = result;
                outcome
            },
        );
    }

    pub fn btrfs_action(
        self: Pin<&mut Self>,
        mount: &QString,
        action: &QString,
        name: &QString,
        source: &QString,
    ) {
        let mount = mount.to_string();
        let action = action.to_string();
        let name = name.to_string();
        let source = source.to_string();
        let mount_clone = mount.clone();
        let action_clone = action.clone();
        let title = match action.as_str() {
            "snapshot" => "Creating Btrfs snapshot",
            "delete" => "Deleting Btrfs subvolume",
            _ => "Creating Btrfs subvolume",
        }
        .to_string();
        self.drive_job(title, mount, move || {
            let result = match action_clone.as_str() {
                "create" => crate::btrfs::create(&mount_clone, &name).map(|_| "Subvolume created"),
                "snapshot" => {
                    crate::btrfs::snapshot(&mount_clone, &source, &name).map(|_| "Snapshot created")
                }
                "delete" => crate::btrfs::remove(&mount_clone, &name).map(|_| "Subvolume deleted"),
                _ => Err("Unsupported Btrfs action".to_string()),
            };
            match result {
                Ok(message) => Ok(serde_json::json!({
                    "btrfs": true,
                    "action": action_clone,
                    "mount": mount_clone,
                    "message": message
                })),
                Err(error) => Err((
                    error,
                    serde_json::json!({
                        "btrfs": true,
                        "action": action_clone,
                        "mount": mount_clone
                    }),
                )),
            }
        });
    }

    pub fn unlock_drive(
        mut self: Pin<&mut Self>,
        device: &QString,
        passphrase: &QString,
        remember: bool,
    ) {
        let dev = device.to_string();
        let mut pass = passphrase.to_string();
        if pass.is_empty() {
            pass = secret_get(&format!("luks:{}", dev));
            if pass.is_empty() {
                self.as_mut().password_required(q(
                    &serde_json::json!({"kind": "luks", "device": dev}).to_string(),
                ));
                return;
            }
        }
        let thread = self.qt_thread();
        let dev_clone = dev.clone();
        self.drive_job(
            Message::key(MessageKey::OpUnlocking)
                .text(dev.clone())
                .to_string(),
            dev,
            move || match drives::unlock(&dev_clone, &pass) {
                Ok(clear) => {
                    if remember {
                        secret_store(
                            &format!("luks:{}", dev_clone),
                            &format!("Loaf: encrypted drive {}", dev_clone),
                            &pass,
                        );
                    }
                    match drives::mount(&clear) {
                        Ok(mount_point) => Ok(serde_json::json!({
                            "action": "unlock",
                            "device": dev_clone,
                            "clear_device": clear,
                            "mount_point": mount_point
                        })),
                        Err(mount_err) => Err((
                            mount_err,
                            serde_json::json!({
                                "action": "unlock",
                                "device": dev_clone,
                                "clear_device": clear
                            }),
                        )),
                    }
                }
                Err(e) => {
                    let dev2 = dev_clone.clone();
                    let _ = thread.queue(move |mut core| {
                        core.as_mut().password_required(q(
                            &serde_json::json!({"kind": "luks", "device": dev2, "error": true})
                                .to_string(),
                        ));
                    });
                    Err((
                        e,
                        serde_json::json!({
                            "action": "unlock",
                            "device": dev_clone
                        }),
                    ))
                }
            },
        );
    }

    pub fn lock_drive(self: Pin<&mut Self>, device: &QString) {
        let dev = device.to_string();
        let dev_clone = dev.clone();
        self.drive_job(
            Message::key(MessageKey::OpLocking)
                .text(dev.clone())
                .to_string(),
            dev,
            move || match drives::lock(&dev_clone) {
                Ok(_) => Ok(serde_json::json!({
                    "action": "lock",
                    "device": dev_clone
                })),
                Err(e) => Err((
                    e,
                    serde_json::json!({
                        "action": "lock",
                        "device": dev_clone
                    }),
                )),
            },
        );
    }

    pub fn rename_drive(self: Pin<&mut Self>, device: &QString, name: &QString) {
        let dev = device.to_string();
        let dev_clone = dev.clone();
        let name = name.to_string();
        self.drive_job(
            Message::key(MessageKey::OpRenamingDrive)
                .text(dev.clone())
                .to_string(),
            dev,
            move || match drives::set_label(&dev_clone, &name) {
                Ok(_) => Ok(serde_json::json!({
                    "action": "rename",
                    "device": dev_clone
                })),
                Err(e) => Err((
                    e,
                    serde_json::json!({
                        "action": "rename",
                        "device": dev_clone
                    }),
                )),
            },
        );
    }

    fn refresh_network(mut self: Pin<&mut Self>) {
        self.as_mut().load_network_profiles();
        self.as_mut().load_places();
    }

    pub fn load_network_profiles(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        let generation = self.network_generation.clone();
        let requested = generation.fetch_add(1, Ordering::Relaxed) + 1;
        std::thread::spawn(move || {
            let json = network::list_json();
            let _ = thread.queue(move |mut core| {
                if generation.load(Ordering::Relaxed) != requested {
                    return;
                }
                if core.network_profiles_json().to_string() != json {
                    core.as_mut().set_network_profiles_json(q(&json));
                }
                if core.smb_profiles_json().to_string() != json {
                    core.as_mut().set_smb_profiles_json(q(&json));
                }
            });
        });
    }

    pub fn rclone_context(&self, path: &QString) -> QString {
        let ctx = crate::rclone::context_for(Path::new(&path.to_string()));
        q(&serde_json::to_string(&ctx).unwrap_or_else(|_| "{}".into()))
    }

    pub fn rclone_action(self: Pin<&mut Self>, action: &QString, path: &QString, extra: &QString) {
        let act = action.to_string();
        let target = PathBuf::from(path.to_string());
        let extra_s = extra.to_string();
        let thread = self.qt_thread();

        if act == "copy_to_remote" || act == "move_to_remote" {
            let is_move = act == "move_to_remote";
            let title = format!(
                "{} {}",
                if is_move { "Moving" } else { "Uploading" },
                target
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_else(|| target.to_string_lossy().to_string())
            );
            self.spawn_op(
                "rclone",
                title,
                move |op| match crate::rclone::transfer_to_remote(&target, &extra_s, is_move, op) {
                    Ok(msg) => Outcome::ok(msg),
                    Err(e) => Outcome::err(e),
                },
            );
            return;
        }

        std::thread::spawn(move || match act.as_str() {
            "copy_link" => match crate::rclone::public_link(&target) {
                Ok(url) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut().rclone_link_ready(q(&url));
                    });
                }
                Err(e) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("error"), q(&format!("rclone link failed: {}", e)));
                    });
                }
            },
            "open_link" => match crate::rclone::public_link(&target) {
                Ok(url) => {
                    if let Some(open) = util::which("xdg-open") {
                        let _ = std::process::Command::new(open).arg(&url).spawn();
                    }
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("info"), q(&format!("Opening {}", url)));
                    });
                }
                Err(e) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("error"), q(&format!("rclone link failed: {}", e)));
                    });
                }
            },
            "refresh_vfs" => match crate::rclone::refresh_vfs(&target) {
                Ok(msg) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut().notify(q("info"), q(&msg));
                    });
                }
                Err(e) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("error"), q(&format!("VFS refresh failed: {}", e)));
                    });
                }
            },
            "about" => match crate::rclone::remote_about(&target) {
                Ok(msg) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut().notify(q("info"), q(&msg));
                    });
                }
                Err(e) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("error"), q(&format!("rclone about failed: {}", e)));
                    });
                }
            },
            "size" => match crate::rclone::remote_size(&target) {
                Ok(msg) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut().notify(q("info"), q(&msg));
                    });
                }
                Err(e) => {
                    let _ = thread.queue(move |mut core| {
                        core.as_mut()
                            .notify(q("error"), q(&format!("rclone size failed: {}", e)));
                    });
                }
            },
            _ => {}
        });
    }

    pub fn save_network_profile(
        mut self: Pin<&mut Self>,
        id: &QString,
        protocol: &QString,
        name: &QString,
        server: &QString,
        share: &QString,
        username: &QString,
        domain: &QString,
        port: i32,
        ssl: bool,
    ) -> QString {
        let server = server.to_string();
        let server = server.trim();
        let share_text = share.to_string();
        let proto_str = protocol.to_string();
        let proto = match proto_str.to_lowercase().as_str() {
            "webdav" | "dav" | "davs" => network::Protocol::Webdav,
            "sftp" | "ssh" => network::Protocol::Sftp,
            "ftp" | "ftps" => network::Protocol::Ftp,
            _ => network::Protocol::Smb,
        };
        let cleaned_share = match proto {
            network::Protocol::Smb => {
                let s = share_text.trim().trim_matches('/');
                s.split('/').next().unwrap_or("").trim().to_string()
            }
            network::Protocol::Webdav | network::Protocol::Sftp | network::Protocol::Ftp => {
                let mut s = share_text.trim().to_string();
                if !s.is_empty() && !s.starts_with('/') {
                    s = format!("/{}", s);
                }
                s
            }
        };

        if server.is_empty() {
            return QString::default();
        }
        if proto == network::Protocol::Smb && cleaned_share.is_empty() {
            return QString::default();
        }

        let current = id.to_string();
        let profile_id = if current.trim().is_empty() {
            network::new_id()
        } else {
            current
        };
        let name = name.to_string();
        let username = username.to_string();
        let domain = domain.to_string();
        let port_u16 = if port > 0 && port <= 65535 {
            Some(port as u16)
        } else {
            None
        };

        let mut list = network::profiles();
        let previous = list.iter().find(|p| p.id == profile_id).cloned();
        let mut profile = network::NetworkProfile {
            id: profile_id.clone(),
            protocol: proto,
            name: name.trim().to_string(),
            server: server.to_string(),
            share: cleaned_share,
            username: username.trim().to_string(),
            domain: domain.trim().to_string(),
            port: port_u16,
            ssl,
            remember: previous.as_ref().map(|p| p.remember).unwrap_or(false),
            auth: previous
                .as_ref()
                .map(|p| p.auth.clone())
                .unwrap_or_default(),
            key_file: previous
                .as_ref()
                .map(|p| p.key_file.clone())
                .unwrap_or_default(),
        };

        let identity_changed = previous
            .as_ref()
            .map(|old| {
                old.protocol != profile.protocol
                    || old.server != profile.server
                    || old.username != profile.username
                    || old.domain != profile.domain
                    || old.port != profile.port
                    || old.ssl != profile.ssl
            })
            .unwrap_or(false);

        if identity_changed {
            profile.remember = false;
            if let Some(old) = previous.as_ref() {
                if old.remember {
                    network::clear_password(old);
                }
            }
        }

        let reconnect = previous
            .as_ref()
            .map(|old| {
                (identity_changed || old.share != profile.share)
                    && network::connected_path(old).is_some()
            })
            .unwrap_or(false);

        if let Some(existing) = list.iter_mut().find(|p| p.id == profile_id) {
            *existing = profile;
        } else {
            list.push(profile);
        }
        network::save(&list);
        self.as_mut().refresh_network();

        if reconnect {
            if let Some(old) = previous {
                let thread = self.qt_thread();
                self.spawn_op(
                    "network",
                    Message::key(MessageKey::OpSmbDisconnecting)
                        .text(old.label())
                        .to_string(),
                    move |_op| match network::unmount(&old) {
                        Ok(()) => {
                            let _ = thread.queue(|mut core| core.as_mut().refresh_network());
                            Outcome::ok(String::new())
                        }
                        Err(e) => Outcome::err(e),
                    },
                );
            }
        }
        q(&profile_id)
    }

    pub fn remove_network_profile(mut self: Pin<&mut Self>, id: &QString) {
        let profile_id = id.to_string();
        let mut list = network::profiles();
        let profile = list.iter().find(|p| p.id == profile_id).cloned();
        list.retain(|p| p.id != profile_id);
        network::save(&list);
        if let Some(profile) = profile {
            if profile.remember {
                network::clear_password(&profile);
            }
            self.as_mut().refresh_network();
            if network::connected_path(&profile).is_some() {
                let thread = self.qt_thread();
                self.spawn_op(
                    "network",
                    Message::key(MessageKey::OpSmbDisconnecting)
                        .text(profile.label())
                        .to_string(),
                    move |_op| match network::unmount(&profile) {
                        Ok(()) => {
                            let _ = thread.queue(|mut core| core.as_mut().refresh_network());
                            Outcome::ok(String::new())
                        }
                        Err(e) => Outcome::err(e),
                    },
                );
            }
        } else {
            self.as_mut().refresh_network();
        }
    }

    pub fn connect_network(
        mut self: Pin<&mut Self>,
        id: &QString,
        password: &QString,
        remember: bool,
    ) {
        let profile_id = id.to_string();
        let Some(profile) = network::profiles().into_iter().find(|p| p.id == profile_id) else {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifySmbMissing).to_string()),
            );
            return;
        };
        let typed = password.to_string();
        let entered = !typed.is_empty();
        let mut pass = typed;
        if pass.is_empty() {
            pass = network::saved_password(&profile);
        }
        if profile.uses_ssh_key() {
            self.connect_with_key(profile, typed_for_key(&pass, entered));
            return;
        }
        if pass.is_empty() && !profile.username.trim().is_empty() {
            let request = serde_json::json!({
                "kind": "network",
                "protocol": profile.protocol.as_str(),
                "id": profile.id,
                "name": profile.label(),
                "server": profile.server,
                "share": profile.share,
                "username": profile.username,
            });
            self.as_mut().password_required(q(&request.to_string()));
            return;
        }
        if entered && !network::store_password(&profile, &pass) {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyKeyringError).to_string()),
            );
            return;
        }
        if entered {
            network::set_remember(&profile_id, remember);
        }
        let temporary = entered && !remember;
        let label = profile.label();
        let thread = self.qt_thread();
        self.spawn_op(
            "network",
            Message::key(MessageKey::OpSmbConnecting)
                .text(label.clone())
                .to_string(),
            move |_op| {
                let result = network::mount(&profile);
                if temporary {
                    network::clear_password(&profile);
                }
                match result {
                    Ok(path) => {
                        let id = profile.id.clone();
                        let mounted = path.clone();
                        let _ = thread.queue(move |mut core| {
                            core.as_mut().refresh_network();
                            core.as_mut().network_mounted(q(&id), q(&mounted.clone()));
                            core.as_mut().smb_mounted(q(&id), q(&mounted));
                        });
                        Outcome::ok(
                            Message::key(MessageKey::OutcomeSmbConnected)
                                .text(profile.label())
                                .to_string(),
                        )
                    }
                    Err(e) => {
                        if e.needs_password && !profile.username.trim().is_empty() {
                            let request = serde_json::json!({
                                "kind": "network",
                                "protocol": profile.protocol.as_str(),
                                "id": profile.id,
                                "name": profile.label(),
                                "server": profile.server,
                                "share": profile.share,
                                "username": profile.username,
                                "error": true,
                            });
                            let _ = thread.queue(move |mut core| {
                                core.as_mut().password_required(q(&request.to_string()));
                            });
                        }
                        Outcome::err(e.message)
                    }
                }
            },
        );
    }

    /// SFTP with SSH keys: puts the chosen key in the agent (asking for its
    /// passphrase when it's locked), then mounts. The passphrase is never
    /// stored; the agent keeps the unlocked key for the session.
    fn connect_with_key(
        self: Pin<&mut Self>,
        profile: network::NetworkProfile,
        passphrase: Option<String>,
    ) {
        let label = profile.label();
        let thread = self.qt_thread();
        self.spawn_op(
            "network",
            Message::key(MessageKey::OpSmbConnecting)
                .text(label.clone())
                .to_string(),
            move |_op| {
                let key = profile.key_file.trim();
                if !key.is_empty() {
                    let key_path = std::path::PathBuf::from(key);
                    match crate::ssh::ensure_in_agent(&key_path, passphrase.as_deref(), None) {
                        Ok(()) => {}
                        Err(e @ (crate::ssh::KeyError::NeedsPassphrase
                        | crate::ssh::KeyError::WrongPassphrase)) => {
                            let request = serde_json::json!({
                                "kind": "network",
                                "protocol": profile.protocol.as_str(),
                                "id": profile.id,
                                "name": profile.label(),
                                "server": profile.server,
                                "username": profile.username,
                                "passphrase": true,
                                "key": key_path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
                                "error": e == crate::ssh::KeyError::WrongPassphrase,
                            });
                            let _ = thread.queue(move |mut core| {
                                core.as_mut().password_required(q(&request.to_string()));
                            });
                            return Outcome::err(e.to_string());
                        }
                        Err(e) => return Outcome::err(e.to_string()),
                    }
                }
                match network::mount(&profile) {
                    Ok(path) => {
                        let id = profile.id.clone();
                        let _ = thread.queue(move |mut core| {
                            core.as_mut().refresh_network();
                            core.as_mut().network_mounted(q(&id), q(&path.clone()));
                            core.as_mut().smb_mounted(q(&id), q(&path));
                        });
                        Outcome::ok(
                            Message::key(MessageKey::OutcomeSmbConnected)
                                .text(profile.label())
                                .to_string(),
                        )
                    }
                    Err(e) if e.needs_password => Outcome::err(
                        "The server didn't accept your SSH key. Check the username, or pick another key in the drive's settings.".to_string(),
                    ),
                    Err(e) => Outcome::err(e.message),
                }
            },
        );
    }

    pub fn ssh_info_json(&self) -> QString {
        q(&crate::ssh::info_json())
    }

    pub fn set_network_ssh(
        mut self: Pin<&mut Self>,
        id: &QString,
        auth: &QString,
        key_file: &QString,
    ) {
        let id = id.to_string();
        let mut list = network::profiles();
        let Some(profile) = list.iter_mut().find(|p| p.id == id) else {
            return;
        };
        let auth = auth.to_string();
        profile.auth = if auth == "key" { auth } else { String::new() };
        profile.key_file = if profile.auth == "key" {
            key_file.to_string().trim().to_string()
        } else {
            String::new()
        };
        network::save(&list);
        self.as_mut().refresh_network();
    }

    pub fn disconnect_network(self: Pin<&mut Self>, id: &QString) {
        let profile_id = id.to_string();
        let Some(profile) = network::profiles().into_iter().find(|p| p.id == profile_id) else {
            return;
        };
        let thread = self.qt_thread();
        self.spawn_op(
            "network",
            Message::key(MessageKey::OpSmbDisconnecting)
                .text(profile.label())
                .to_string(),
            move |_op| match network::unmount(&profile) {
                Ok(()) => {
                    let _ = thread.queue(|mut core| core.as_mut().refresh_network());
                    Outcome::ok(String::new())
                }
                Err(e) => Outcome::err(e),
            },
        );
    }

    pub fn load_smb_discovery(mut self: Pin<&mut Self>) {
        let json = smb::discovered_json();
        if self.smb_discovered_json().to_string() != json {
            self.as_mut().set_smb_discovered_json(q(&json));
        }
    }

    /// Scans the LAN on a worker thread. Concurrent requests share the one
    /// scan already in flight instead of opening many network queries.
    pub fn refresh_smb_discovery(mut self: Pin<&mut Self>) {
        if !smb::discovery_enabled() {
            self.as_mut().set_smb_discovery_scanning(false);
            self.as_mut().load_smb_discovery();
            return;
        }
        if *self.smb_discovery_scanning() {
            return;
        }
        self.as_mut().set_smb_discovery_scanning(true);
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let ran = smb::discover_now().is_some();
            let _ = thread.queue(move |mut core| {
                core.as_mut().set_smb_discovery_scanning(false);
                if ran {
                    core.as_mut().load_smb_discovery();
                    core.as_mut().load_places();
                }
            });
        });
    }

    pub fn set_smb_discovery_enabled(mut self: Pin<&mut Self>, enabled: bool) {
        smb::set_discovery_enabled(enabled);
        if enabled {
            // Show the last scan right away; the refresh below updates it.
            self.as_mut().load_smb_discovery();
            self.as_mut().load_places();
            self.as_mut().refresh_smb_discovery();
        } else {
            self.as_mut().set_smb_discovery_scanning(false);
            self.as_mut().load_places();
        }
    }

    pub fn ignore_smb_server(mut self: Pin<&mut Self>, server: &QString) {
        smb::set_ignored(&server.to_string(), true);
        self.as_mut().load_smb_discovery();
        self.as_mut().load_places();
    }

    pub fn unignore_smb_server(mut self: Pin<&mut Self>, server: &QString) {
        smb::set_ignored(&server.to_string(), false);
        self.as_mut().load_smb_discovery();
        self.as_mut().load_places();
    }

    pub fn ignore_smb_discovered(self: Pin<&mut Self>, server: &QString) {
        self.ignore_smb_server(server);
    }

    pub fn unignore_smb_discovered(self: Pin<&mut Self>, server: &QString) {
        self.unignore_smb_server(server);
    }

    pub fn clear_ignored_smb_servers(mut self: Pin<&mut Self>) {
        smb::clear_ignored();
        self.as_mut().load_smb_discovery();
        self.as_mut().load_places();
    }

    pub fn add_smb_discovered(
        mut self: Pin<&mut Self>,
        server: &QString,
        share: &QString,
    ) -> QString {
        let server_text = server.to_string();
        let share_text = share.to_string();
        let share_text = share_text.trim().trim_matches('/');
        if server_text.trim().is_empty() || share_text.is_empty() {
            return QString::default();
        }
        // Reuse an existing profile instead of creating a duplicate.
        if let Some(existing) = network::profiles().into_iter().find(|p| {
            smb::normalized_server(&p.server) == smb::normalized_server(&server_text)
                && p.share.trim_matches('/').eq_ignore_ascii_case(share_text)
        }) {
            let id = q(&existing.id);
            self.as_mut().connect_smb(&id, &QString::default(), false);
            return id;
        }
        let empty = QString::default();
        let id = self
            .as_mut()
            .save_smb_profile(&empty, &empty, server, share, &empty, &empty);
        if !id.is_empty() {
            self.as_mut().connect_smb(&id, &QString::default(), false);
        }
        id
    }

    // Backwards-compatible SMB aliases
    pub fn load_smb_profiles(self: Pin<&mut Self>) {
        self.load_network_profiles();
    }

    pub fn save_smb_profile(
        self: Pin<&mut Self>,
        id: &QString,
        name: &QString,
        server: &QString,
        share: &QString,
        username: &QString,
        domain: &QString,
    ) -> QString {
        self.save_network_profile(
            id,
            &q("smb"),
            name,
            server,
            share,
            username,
            domain,
            0,
            false,
        )
    }

    pub fn remove_smb_profile(self: Pin<&mut Self>, id: &QString) {
        self.remove_network_profile(id);
    }

    pub fn connect_smb(self: Pin<&mut Self>, id: &QString, password: &QString, remember: bool) {
        self.connect_network(id, password, remember);
    }

    pub fn disconnect_smb(self: Pin<&mut Self>, id: &QString) {
        self.disconnect_network(id);
    }
    pub fn open_item(mut self: Pin<&mut Self>, path: &QString) {
        let p = path.to_string();
        if p.starts_with("mtp:") {
            let thread = self.qt_thread();
            self.spawn_op(
                "open",
                Message::key(MessageKey::OpMtpDownloading).to_string(),
                move |op| match crate::mtp_ops::local_copy(&p, op) {
                    Ok(local) => {
                        let path = local.to_string_lossy().to_string();
                        let _ = thread.queue(move |core| core.open_item(&q(&path)));
                        Outcome::ok(Message::key(MessageKey::OutcomeMtpOpened).to_string())
                    }
                    Err(error) => Outcome::err(error),
                },
            );
            return;
        }
        if p.starts_with(crate::pane::ARCHIVE_SCHEME) {
            return self.open_archive_member(p);
        }
        let path = PathBuf::from(&p);
        let mime = native::mime_type(&path, true);
        // Never "run" a file by double click; desktop entries and scripts
        // open in their default viewer (text editor), like Nautilus does.
        let launched = match apps::default_for(&mime) {
            Some(app) => apps::launch(&app, std::slice::from_ref(&path)).is_ok(),
            None => false,
        };
        if !launched {
            let ok = util::which("xdg-open")
                .map(|b| {
                    let mut c = std::process::Command::new(b);
                    c.arg(&path);
                    util::spawn_detached(c).is_ok()
                })
                .unwrap_or(false);
            if !ok {
                self.as_mut().notify(
                    q("error"),
                    q(&Message::key(MessageKey::NotifyNoAppForFile)
                        .text(file_name(&path))
                        .to_string()),
                );
                return;
            }
        }
        Self::record_used_mime_type(&mime);
        std::thread::spawn(move || xdg::add_recent(&path, &mime));
    }

    /// Extracts a file from an archive to a private temp folder and opens it.
    fn open_archive_member(self: Pin<&mut Self>, url: String) {
        let rest = &url[crate::pane::ARCHIVE_SCHEME.len()..];
        let (file, member) = crate::pane::split_archive_url(rest);
        let runtime = std::env::var("XDG_RUNTIME_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| std::env::temp_dir())
            .join("loaf-archives");
        let target = archive_temp_dir(&file, "open");
        let thread = self.qt_thread();
        let mem_name = Path::new(&member)
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        self.spawn_op(
            "open",
            Message::key(MessageKey::OpOpeningMember)
                .text(mem_name.clone())
                .to_string(),
            move |_op| {
                let pw = secret_get(&format!("archive:{}", file.to_string_lossy()));
                let found = if crate::zipedit::editable(&file) {
                    opened::open(&opened::dir(), &runtime, &file, &member, &pw).and_then(|record| {
                        let saved = opened::Opened::load(&record).ok_or_else(|| {
                            ArchiveError::Failed("the opened copy was not recorded".into())
                        })?;
                        save_back(thread.clone(), record);
                        Ok(saved.local)
                    })
                } else {
                    archive::extract_member(&file, &member, &target, &pw)
                };
                match found {
                    Ok(out) => {
                        let out_s = out.to_string_lossy().to_string();
                        let _ = thread.queue(move |core| core.open_item(&q(&out_s)));
                        Outcome::ok("")
                    }
                    Err(e) => Outcome::err(e.to_string()),
                }
            },
        );
    }

    fn app_entry(app: &apps::DesktopApp, theme_name: &str) -> serde_json::Value {
        // Loaf's own entry always shows the bundled icon, so it matches
        // even when the installed icon theme copy is missing or stale.
        let icon = if app.id == "loaf" || app.id.starts_with("loaf.") {
            "qrc:/loaf/app-icon.svg".to_string()
        } else if app.icon.starts_with('/') && Path::new(&app.icon).is_file() {
            format!("file://{}", trash::encode_path(Path::new(&app.icon)))
        } else {
            icons::resolve(theme_name, &app.icon, 32)
        };
        serde_json::json!({"id": app.id, "name": app.name, "icon": icon})
    }

    fn app_entries(list: Vec<apps::DesktopApp>, theme_name: &str) -> QString {
        let v: Vec<serde_json::Value> = list
            .iter()
            .map(|a| Self::app_entry(a, theme_name))
            .collect();
        q(&serde_json::to_string(&v).unwrap_or_else(|_| "[]".into()))
    }

    pub fn open_with_apps(&self, path: &QString) -> QString {
        let p = PathBuf::from(path.to_string());
        let mime = if p.is_dir() {
            "inode/directory".to_string()
        } else {
            native::mime_type(&p, true)
        };
        Self::app_entries(apps::for_mime(&mime), &self.icon_theme().to_string())
    }

    pub fn open_with_data(&self, path: &QString) -> QString {
        let p = PathBuf::from(path.to_string());
        let mime = if p.is_dir() {
            "inode/directory".to_string()
        } else {
            native::mime_type(&p, false)
        };
        let theme_name = self.icon_theme().to_string();
        static CACHE: Mutex<Option<std::collections::HashMap<(String, String), QString>>> =
            Mutex::new(None);
        let cache_key = (mime.clone(), theme_name.clone());
        if let Ok(mut guard) = CACHE.lock() {
            if let Some(hit) = guard
                .get_or_insert_with(std::collections::HashMap::new)
                .get(&cache_key)
            {
                return hit.clone();
            }
        }

        let installed = apps::all();
        let default_id = apps::default_for_in(&installed, &mime)
            .map(|a| a.id)
            .unwrap_or_default();

        let mut recommended: Vec<&apps::DesktopApp> = installed
            .iter()
            .filter(|a| a.mimes.iter().any(|m| apps::mime_covers(m, &mime)))
            .collect();
        if let Some(pos) = recommended.iter().position(|a| a.id == default_id) {
            let first = recommended.remove(pos);
            recommended.insert(0, first);
        }

        let recent_ids: Vec<String> = state::get("recentOpenApps")
            .unwrap_or_default()
            .split('\u{1}')
            .filter(|s| !s.is_empty() && !s.starts_with("cmd:"))
            .map(String::from)
            .collect();
        let recent: Vec<&apps::DesktopApp> = recent_ids
            .iter()
            .filter_map(|id| installed.iter().find(|a| &a.id == id))
            .collect();

        // "Other Applications" is fetched with all_open_with_apps() only when that
        // submenu opens: resolving ~200 app icons on every right-click is slow.
        let payload = serde_json::json!({
            "mime": mime,
            "defaultId": default_id,
            "recommended": recommended.iter().map(|a| Self::app_entry(a, &theme_name)).collect::<Vec<_>>(),
            "recent": recent.iter().map(|a| Self::app_entry(a, &theme_name)).collect::<Vec<_>>(),
            "hasOthers": installed.iter().any(|a| !a.no_display),
        });
        let res = q(&serde_json::to_string(&payload).unwrap_or_else(|_| "{}".into()));
        if let Ok(mut guard) = CACHE.lock() {
            guard
                .get_or_insert_with(std::collections::HashMap::new)
                .insert(cache_key, res.clone());
        }
        res
    }

    pub fn all_open_with_apps(&self) -> QString {
        Self::app_entries(
            apps::all().into_iter().filter(|a| !a.no_display).collect(),
            &self.icon_theme().to_string(),
        )
    }

    pub fn recent_open_with_apps(&self) -> QString {
        let ids: Vec<String> = state::get("recentOpenApps")
            .unwrap_or_default()
            .split('\u{1}')
            .filter(|s| !s.is_empty() && !s.starts_with("cmd:"))
            .map(String::from)
            .collect();
        let list: Vec<apps::DesktopApp> = ids.iter().filter_map(|id| apps::find(id)).collect();
        Self::app_entries(list, &self.icon_theme().to_string())
    }

    pub fn default_app_for(&self, path: &QString) -> QString {
        let p = PathBuf::from(path.to_string());
        let mime = if p.is_dir() {
            "inode/directory".to_string()
        } else {
            native::mime_type(&p, true)
        };
        q(&apps::default_for(&mime).map(|a| a.id).unwrap_or_default())
    }

    pub fn default_app_for_mime(&self, mime: &QString) -> QString {
        q(&apps::default_for(&mime.to_string())
            .map(|app| app.id)
            .unwrap_or_default())
    }

    pub fn used_mime_types(&self) -> QString {
        // Common types are always listed so their default app can be picked
        // up front; anything more obscure only shows up once a file of that
        // type has been opened in Loaf.
        const COMMON: &[(&str, &str)] = &[
            ("inode/directory", "folder"),
            ("text/plain", "file-text"),
            ("application/pdf", "file-pdf"),
            ("image/png", "file-image"),
            ("image/jpeg", "file-image"),
            ("image/gif", "file-image"),
            ("image/webp", "file-image"),
            ("image/svg+xml", "file-image"),
            ("video/mp4", "file-video"),
            ("video/x-matroska", "file-video"),
            ("video/webm", "file-video"),
            ("audio/mpeg", "file-audio"),
            ("audio/flac", "file-audio"),
            ("audio/ogg", "file-audio"),
            ("text/html", "globe"),
            ("application/zip", "file-zip"),
            ("application/x-tar", "file-zip"),
            ("application/x-compressed-tar", "file-zip"),
            ("application/x-7z-compressed", "file-zip"),
            ("application/vnd.rar", "file-zip"),
        ];
        let opened: Vec<String> = state::get("openedMimeTypes")
            .unwrap_or_default()
            .split('\u{1}')
            .filter(|mime| {
                mime.contains('/') && !mime.contains('*') && !mime.starts_with("x-scheme-handler/")
            })
            .map(String::from)
            .collect();
        let entry = |mime: &str, icon: &str| {
            let comment = native::mime_comment(mime);
            let label = if comment.is_empty() || comment == mime {
                mime.to_string()
            } else {
                comment
            };
            // Types Loaf can browse in-app (see archive::kind_of).
            let archive = icon == "file-zip"
                || matches!(
                    mime,
                    "application/x-xz-compressed-tar"
                        | "application/x-bzip-compressed-tar"
                        | "application/x-bzip2-compressed-tar"
                        | "application/x-zstd-compressed-tar"
                        | "application/x-cpio"
                        | "application/x-iso9660-image"
                        | "application/vnd.ms-cab-compressed"
                        | "application/x-arj"
                        | "application/x-lha"
                        | "application/x-rar"
                );
            serde_json::json!({"mime": mime, "label": label, "icon": icon, "archive": archive})
        };
        let mut entries: Vec<serde_json::Value> = COMMON
            .iter()
            .map(|(mime, icon)| entry(mime, icon))
            .collect();
        for mime in &opened {
            if !COMMON.iter().any(|(m, _)| m == mime) {
                entries.push(entry(mime, "file"));
            }
        }
        q(&serde_json::to_string(&entries).unwrap_or_else(|_| "[]".into()))
    }

    pub fn user_default_app_for_mime(&self, mime: &QString) -> QString {
        q(&apps::user_default(&mime.to_string()).unwrap_or_default())
    }

    pub fn clear_default_mime_app(mut self: Pin<&mut Self>, mime: &QString) -> bool {
        match apps::clear_default(&mime.to_string()) {
            Ok(()) => true,
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e.to_string()));
                false
            }
        }
    }

    pub fn available_terminal_options_json(&self) -> QString {
        q(&apps::available_terminal_options_json(
            &self.icon_theme().to_string(),
        ))
    }

    pub fn apps_for_mime(&self, mime: &QString) -> QString {
        Self::app_entries(
            apps::for_mime(&mime.to_string()),
            &self.icon_theme().to_string(),
        )
    }

    pub fn set_default_mime_app(
        mut self: Pin<&mut Self>,
        mime: &QString,
        app_id: &QString,
    ) -> bool {
        let mime = mime.to_string();
        let app_id = app_id.to_string();
        let app = apps::find(&app_id).filter(|app| {
            app.mimes
                .iter()
                .any(|declared| apps::mime_covers(declared, &mime))
        });
        let Some(app) = app else {
            self.as_mut().notify(
                q("error"),
                q("That application does not support this file type"),
            );
            return false;
        };
        match apps::set_default(&mime, &app_id) {
            Ok(()) => {
                Self::record_used_mime_type(&mime);
                let comment = native::mime_comment(&mime);
                self.as_mut().notify(
                    q("info"),
                    q(&format!("{} now opens {} files", app.name, comment)),
                );
                true
            }
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e.to_string()));
                false
            }
        }
    }

    fn push_recent_app(id: &str) {
        let mut list: Vec<String> = state::get("recentOpenApps")
            .unwrap_or_default()
            .split('\u{1}')
            .filter(|s| !s.is_empty())
            .map(String::from)
            .collect();
        list.retain(|x| x != id);
        list.insert(0, id.to_string());
        list.truncate(8);
        state::set("recentOpenApps", &list.join("\u{1}"));
    }

    fn record_used_mime_type(mime: &str) {
        if !mime.contains('/') || mime.contains('*') || mime.starts_with("x-scheme-handler/") {
            return;
        }
        let mut list: Vec<String> = state::get("openedMimeTypes")
            .unwrap_or_default()
            .split('\u{1}')
            .filter(|value| !value.is_empty())
            .map(String::from)
            .collect();
        if !list.iter().any(|value| value == mime) {
            list.push(mime.to_string());
            list.sort();
            state::set("openedMimeTypes", &list.join("\u{1}"));
        }
    }

    pub fn open_with_app(mut self: Pin<&mut Self>, paths_json: &QString, app_id: &QString) {
        let paths = parse_paths(paths_json);
        let id = app_id.to_string();
        let Some(app) = apps::find(&id) else {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyAppMissing).to_string()),
            );
            return;
        };
        Self::push_recent_app(&id);
        match apps::launch(&app, &paths) {
            Ok(()) => {
                for path in paths {
                    let mime = if path.is_dir() {
                        "inode/directory".to_string()
                    } else {
                        native::mime_type(&path, true)
                    };
                    Self::record_used_mime_type(&mime);
                }
            }
            Err(e) => self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyAppStartError)
                    .text(app.name.clone())
                    .text(e.to_string())
                    .to_string()),
            ),
        }
    }

    pub fn set_default_app(mut self: Pin<&mut Self>, path: &QString, app_id: &QString) {
        let p = PathBuf::from(path.to_string());
        let mime = if p.is_dir() {
            "inode/directory".to_string()
        } else {
            native::mime_type(&p, true)
        };
        match apps::set_default(&mime, &app_id.to_string()) {
            Ok(()) => {
                Self::record_used_mime_type(&mime);
                let comment = native::mime_comment(&mime);
                let name = apps::find(&app_id.to_string())
                    .map(|a| a.name)
                    .unwrap_or_default();
                self.as_mut().notify(
                    q("info"),
                    q(&Message::key(MessageKey::NotifyAppDefaultSet)
                        .text(name.clone())
                        .text(comment.clone())
                        .to_string()),
                );
            }
            Err(e) => self.as_mut().notify(q("error"), q(&e.to_string())),
        }
    }

    pub fn run_custom_command(mut self: Pin<&mut Self>, command: &QString, path: &QString) -> bool {
        let cmd_s = command.to_string();
        let trimmed = cmd_s.trim();
        if trimmed.is_empty() {
            return false;
        }
        Self::push_recent_app(&format!("cmd:{}", trimmed));
        let p = PathBuf::from(path.to_string());
        let mut cmd = std::process::Command::new("sh");
        cmd.arg("-c")
            .arg(apps::command_script(trimmed))
            .arg("sh")
            .arg(&p);
        if let Some(parent) = p.parent().filter(|d| d.is_dir()) {
            cmd.current_dir(parent);
        }
        match util::spawn_detached(cmd) {
            Ok(()) => true,
            Err(e) => {
                self.as_mut().notify(
                    q("error"),
                    q(&Message::key(MessageKey::NotifyCmdError)
                        .text(e.to_string())
                        .to_string()),
                );
                false
            }
        }
    }

    pub fn run_script(
        mut self: Pin<&mut Self>,
        script: &QString,
        dir: &QString,
        paths_json: &QString,
    ) {
        if let Err(e) = xdg::run_script(
            Path::new(&script.to_string()),
            Path::new(&dir.to_string()),
            &parse_paths(paths_json),
        ) {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyScriptError)
                    .text(e.to_string())
                    .to_string()),
            );
        }
    }

    pub fn embedded_shell(&self) -> QString {
        if let Some(path) = kitty_config()
            .shell
            .as_deref()
            .and_then(resolve_shell_candidate)
        {
            return q(&path.to_string_lossy());
        }
        let env_shell = std::env::var("SHELL").ok();
        let passwd_shell = login_shell();
        resolve_embedded_shell(env_shell.as_deref(), passwd_shell.as_deref())
            .map(|path| q(&path.to_string_lossy()))
            .unwrap_or_default()
    }

    pub fn terminal_style(&self) -> QString {
        let kitty = kitty_config();
        q(&serde_json::json!({
            "fontFamily": kitty.font_family,
            "fontSize": kitty.font_size,
            "colors": kitty.colors(),
        })
        .to_string())
    }

    pub fn open_terminal(mut self: Pin<&mut Self>, dir: &QString) {
        if let Err(e) = apps::open_terminal_in(Path::new(&dir.to_string())) {
            self.as_mut().notify(q("error"), q(&e.to_string()));
        }
    }

    pub fn open_as_admin(
        mut self: Pin<&mut Self>,
        path: &QString,
        font_family: &QString,
        font_factor: f64,
    ) {
        let p = PathBuf::from(path.to_string());
        let dir = if p.is_dir() {
            p
        } else {
            p.parent()
                .map(|x| x.to_path_buf())
                .unwrap_or_else(|| PathBuf::from("/"))
        };
        let Some(pkexec) = util::which("pkexec") else {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyPkexecMissing).to_string()),
            );
            return;
        };
        let snapshot_json = match state::build_admin_snapshot(
            Some(self.wallpaper_colors_json().to_string()),
            Some(*self.is_dark()),
            Some(font_family.to_string()),
            Some(font_factor),
            state::filter_local_places_json(&self.places_json().to_string()),
        ) {
            Ok(s) => s,
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e));
                return;
            }
        };
        let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("loaf"));
        let mut cmd = build_admin_command(&pkexec, &exe, &dir, &snapshot_json);
        cmd.stdin(std::process::Stdio::null());
        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e.to_string()));
                return;
            }
        };
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let code = child.wait().ok().and_then(|s| s.code());
            if let Some(msg) = classify_pkexec_exit(code) {
                let _ = thread.queue(move |mut obj| {
                    obj.as_mut().notify(q("error"), q(msg));
                });
            }
        });
    }

    pub fn open_new_window(&self, path: &QString) {
        let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("loaf"));
        let mut cmd = std::process::Command::new(exe);
        cmd.arg("--new-window");
        let p = path.to_string();
        if !p.is_empty() {
            cmd.arg(p);
        }
        let _ = util::spawn_detached(cmd);
    }
    pub fn startup_session(
        &self,
        geometry_only: bool,
        has_paths: bool,
        portal_only: bool,
    ) -> QString {
        q(&crate::startup::startup_session(
            geometry_only,
            has_paths,
            portal_only,
        ))
    }

    pub fn save_session(self: Pin<&mut Self>, session: &QString) {
        crate::startup::save_session(&session.to_string());
    }

    pub fn open_uri(mut self: Pin<&mut Self>, uri: &QString) {
        let u = uri.to_string();
        if !u.contains("://") {
            return;
        }
        let launched = util::which("xdg-open")
            .map(|b| {
                let mut c = std::process::Command::new(b);
                c.arg(&u);
                util::spawn_detached(c).is_ok()
            })
            .unwrap_or(false);
        if !launched {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyNoAppForFile)
                    .text(u.clone())
                    .to_string()),
            );
        }
    }

    /// Runs a file directly (context-menu "Run Executable"). Like launching
    /// from a desktop icon: the child is detached, console output goes
    /// nowhere, and the working directory is the file's folder.
    pub fn run_executable(mut self: Pin<&mut Self>, path: &QString) {
        let p = PathBuf::from(path.to_string());
        let mut cmd = std::process::Command::new(&p);
        if let Some(parent) = p.parent() {
            if parent.is_dir() {
                cmd.current_dir(parent);
            }
        }
        if let Err(e) = util::spawn_detached(cmd) {
            self.as_mut().notify(
                q("error"),
                q(&format!("Could not run “{}”: {}", file_name(&p), e)),
            );
        }
    }

    pub fn check_sgdb_key(mut self: Pin<&mut Self>, changed: bool) {
        static CHECKED: AtomicBool = AtomicBool::new(false);
        if CHECKED.swap(true, Ordering::Relaxed) && !changed {
            return;
        }
        let key = crate::games::sgdb_api_key();
        if changed {
            crate::games::save_key_status("");
        }
        if key.is_empty() {
            crate::games::save_key_status("");
            self.as_mut().set_sgdb_status(q(""));
            return;
        }
        // A key that worked last time counts until SteamGridDB says otherwise.
        if crate::games::saved_key_status() != "ok" {
            self.as_mut().set_sgdb_status(q("checking"));
        }
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let status = crate::games::check_key(&key);
            let _ = thread.queue(move |mut core| {
                // A newer key is being checked: its own answer counts.
                if crate::games::sgdb_api_key() != key {
                    return;
                }
                crate::games::save_key_status(status);
                core.as_mut()
                    .set_sgdb_status(q(crate::games::saved_key_status()));
            });
        });
    }

    pub fn recent_games_json(&self, limit: i32) -> QString {
        q(&crate::games::recent_games_json(limit.max(1) as usize))
    }

    pub fn refresh_recent_games_metadata(self: Pin<&mut Self>, limit: i32) {
        let limit = limit.max(1) as usize;
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            if crate::games::refresh_recent_games_metadata(limit) {
                let _ = thread.queue(move |mut core| {
                    core.as_mut().recent_games_changed();
                });
            }
        });
    }

    pub fn launch_action(mut self: Pin<&mut Self>, kind: &QString, target: &QString) {
        let kind = kind.to_string();
        let target = target.to_string();
        {
            let (k, t) = (kind.clone(), target.clone());
            std::thread::spawn(move || crate::games::record_launch(&k, &t));
        }
        let ok = match kind.as_str() {
            "steam" | "heroic" => util::which("xdg-open")
                .map(|b| {
                    let mut c = std::process::Command::new(b);
                    c.arg(&target);
                    util::spawn_detached(c).is_ok()
                })
                .unwrap_or(false),
            "desktop" => {
                util::which("gio")
                    .map(|b| {
                        let mut c = std::process::Command::new(b);
                        c.arg("launch").arg(&target);
                        util::spawn_detached(c).is_ok()
                    })
                    .unwrap_or(false)
                    || util::which("xdg-open")
                        .map(|b| {
                            let mut c = std::process::Command::new(b);
                            c.arg(&target);
                            util::spawn_detached(c).is_ok()
                        })
                        .unwrap_or(false)
            }
            "exec" => {
                let p = PathBuf::from(&target);
                let mut cmd = std::process::Command::new(&p);
                if let Some(parent) = p.parent() {
                    if parent.is_dir() {
                        cmd.current_dir(parent);
                    }
                }
                util::spawn_detached(cmd).is_ok()
            }
            _ => util::which("xdg-open")
                .map(|b| {
                    let mut c = std::process::Command::new(b);
                    c.arg(&target);
                    util::spawn_detached(c).is_ok()
                })
                .unwrap_or(false),
        };
        if !ok {
            self.as_mut().notify(
                q("error"),
                q(&format!("Could not launch action for {}", target)),
            );
        }
    }
    pub fn preview_mtp(self: Pin<&mut Self>, path: &QString) {
        let path = path.to_string();
        let thread = self.qt_thread();
        self.spawn_op(
            "preview",
            Message::key(MessageKey::OpMtpPreviewing).to_string(),
            move |op| match crate::mtp_ops::local_copy(&path, op) {
                Ok(local) => {
                    let path = local.to_string_lossy().to_string();
                    let _ = thread.queue(move |mut core| core.as_mut().mtp_preview_ready(q(&path)));
                    Outcome::ok("")
                }
                Err(error) => Outcome::err(error),
            },
        );
    }

    pub fn quick_look(&self, path: &QString) -> QString {
        q(
            &serde_json::to_string(&info::quick_look(Path::new(&path.to_string())))
                .unwrap_or_else(|_| "{}".into()),
        )
    }

    pub fn request_quick_look(self: Pin<&mut Self>, path: &QString) {
        let path = path.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let look = if let Some(rest) = path.strip_prefix(crate::pane::ARCHIVE_SCHEME) {
                let (file, _) = crate::pane::split_archive_url(rest);
                let pw = secret_get(&format!("archive:{}", file.to_string_lossy()));
                info::quick_look_member(&path, &archive_temp_dir(&file, "look"), &pw)
            } else {
                info::quick_look(Path::new(&path))
            };
            let json = serde_json::to_string(&look).unwrap_or_else(|_| "{}".into());
            let _ =
                thread.queue(move |mut core| core.as_mut().quick_look_ready(q(&path), q(&json)));
        });
    }

    pub fn document_page(&self, path: &QString, page: i32, width: i32) -> QString {
        let p = info::document_page(
            Path::new(&path.to_string()),
            page.max(1) as u32,
            width.max(320) as u32,
        );
        q(&p)
    }

    pub fn editor_open(&self, path: &QString) -> QString {
        let o = crate::editor::open(Path::new(&path.to_string()));
        // mtime travels as a string: QML numbers are doubles.
        let mut v = serde_json::to_value(&o).unwrap_or_default();
        v["mtime_ns"] = serde_json::Value::String(o.mtime_ns.to_string());
        q(&v.to_string())
    }

    pub fn editor_save(
        &self,
        path: &QString,
        text: &QString,
        line_ending: &QString,
        expected_mtime: &QString,
        force: bool,
    ) -> QString {
        let r = crate::editor::save(
            Path::new(&path.to_string()),
            &text.to_string(),
            &line_ending.to_string(),
            expected_mtime.to_string().parse().unwrap_or(0),
            force,
        );
        let mut v = serde_json::to_value(&r).unwrap_or_default();
        v["mtime_ns"] = serde_json::Value::String(r.mtime_ns.to_string());
        q(&v.to_string())
    }

    pub fn editor_mtime(&self, path: &QString) -> QString {
        q(&crate::editor::stat_mtime(Path::new(&path.to_string())).to_string())
    }

    pub fn editor_kind(&self, path: &QString) -> QString {
        q(crate::editor::openable_kind(Path::new(&path.to_string())))
    }

    pub fn file_icon(&self, path: &QString) -> QString {
        q(&crate::pane::file_icon_json(Path::new(&path.to_string())))
    }

    pub fn epub_open(&self, path: &QString) -> QString {
        q(
            &serde_json::to_string(&crate::epub::open(Path::new(&path.to_string())))
                .unwrap_or_else(|_| "{}".into()),
        )
    }

    pub fn office_open(&self, path: &QString) -> QString {
        q(&crate::office::open_json(Path::new(&path.to_string())))
    }

    pub fn video_probe(&self, path: &QString) -> QString {
        q(
            &serde_json::to_string(&crate::video::probe(Path::new(&path.to_string())))
                .unwrap_or_else(|_| "{}".into()),
        )
    }

    pub fn video_thumbs(&self, path: &QString, count: i32, duration_ms: f64) -> QString {
        let dir = crate::video::thumbs(
            Path::new(&path.to_string()),
            count.clamp(1, 200) as u32,
            duration_ms,
        );
        q(&dir.to_string_lossy())
    }

    pub fn video_export_name(&self, path: &QString) -> QString {
        q(&crate::video::export_name(Path::new(&path.to_string())).to_string_lossy())
    }

    pub fn export_video(
        self: Pin<&mut Self>,
        path: &QString,
        clips_json: &QString,
        dest: &QString,
    ) {
        let src = PathBuf::from(path.to_string());
        let dest = PathBuf::from(dest.to_string());
        let clips: Vec<crate::video::Clip> =
            serde_json::from_str(&clips_json.to_string()).unwrap_or_default();
        let title = format!("Exporting {}", file_name(&dest));
        self.spawn_op("video", title, move |op| {
            let total = crate::video::total_ms(&clips).max(1.0);
            op.total.store(total as u64, Ordering::Relaxed);
            *util::lock(&op.current) = file_name(&dest);
            let res = crate::video::export(
                &src,
                &clips,
                &dest,
                &|done| {
                    op.done
                        .store(done.clamp(0.0, total) as u64, Ordering::Relaxed);
                    op.publish_soon();
                },
                &|| op.cancelled(),
            );
            match res {
                Ok(()) => {
                    let mut o = Outcome::ok(format!("Saved {}", file_name(&dest)));
                    o.result = serde_json::json!({ "path": dest.to_string_lossy() });
                    o
                }
                Err(e) => Outcome::err(e),
            }
        });
    }

    pub fn markdown_blocks(&self, text: &QString, options_json: &QString) -> QString {
        let options: crate::markdown::Options =
            serde_json::from_str(&options_json.to_string()).unwrap_or_default();
        let blocks = crate::markdown::blocks(&text.to_string(), &options);
        q(&serde_json::to_string(&blocks).unwrap_or_else(|_| "[]".into()))
    }

    pub fn save_pdf(&self, src: &QString, dest: &QString, edits_json: &QString) -> QString {
        let res = crate::pdfedit::save(
            Path::new(&src.to_string()),
            Path::new(&dest.to_string()),
            &edits_json.to_string(),
        );
        q(&res.err().unwrap_or_default())
    }

    pub fn pdf_page_info(&self, path: &QString, page: i32) -> QString {
        q(&crate::pdfedit::page_info(
            Path::new(&path.to_string()),
            page.max(1) as u32,
        ))
    }

    pub fn pdf_preview(
        &self,
        path: &QString,
        page: i32,
        elements_json: &QString,
        width: i32,
    ) -> QString {
        let (path, page) = (path.to_string(), page.max(1) as u32);
        let width = width.max(320) as u32;
        match crate::pdfedit::preview(Path::new(&path), page, &elements_json.to_string()).as_str() {
            "" => QString::default(),
            "!" => q(&info::document_page(Path::new(&path), page, width)),
            copy => q(&info::document_page(Path::new(copy), 1, width)),
        }
    }

    pub fn edited_name(&self, path: &QString, ext: &QString) -> QString {
        q(
            &crate::editor::edited_name(Path::new(&path.to_string()), &ext.to_string())
                .to_string_lossy(),
        )
    }

    pub fn audio_waveform(&self, path: &QString, color: &QString) -> QString {
        q(
            &crate::video::waveform(Path::new(&path.to_string()), &color.to_string())
                .to_string_lossy(),
        )
    }

    pub fn open_outside(self: Pin<&mut Self>, path: &QString) {
        let p = PathBuf::from(path.to_string());
        let mime = native::mime_type(&p, true);
        let app = apps::default_for(&mime)
            .into_iter()
            .chain(apps::for_mime(&mime))
            .find(|a| !apps::is_loaf(&a.id));
        match app {
            Some(app) => self.open_with_app(&q(&serde_json::json!([p]).to_string()), &q(&app.id)),
            None => self.notify(
                q("info"),
                q("No other app is installed for this kind of file."),
            ),
        }
    }

    pub fn install_font(&self, path: &QString) -> QString {
        let src = PathBuf::from(path.to_string());
        let dir = util::data_home().join("fonts");
        let res = std::fs::create_dir_all(&dir)
            .and_then(|_| std::fs::copy(&src, dir.join(src.file_name().unwrap_or_default())));
        match res {
            Ok(_) => {
                if let Some(fc) = util::which("fc-cache") {
                    let mut c = std::process::Command::new(fc);
                    c.arg("-f").arg(&dir);
                    let _ = util::spawn_detached(c);
                }
                q("")
            }
            Err(e) => q(&e.to_string()),
        }
    }

    pub fn epub_chapter(&self, path: &QString, width: i32) -> QString {
        let path = path.to_string();
        let html = crate::epub::chapter_html(Path::new(&path));
        q(&crate::epub::fit_images(
            &html,
            Path::new(&path),
            width.max(100) as u32,
            crate::epub::image_width,
        ))
    }

    pub fn open_file_window(&self, path: &QString) {
        let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("loaf"));
        let mut cmd = std::process::Command::new(exe);
        cmd.args(["--new-window", "--edit"]).arg(path.to_string());
        let _ = util::spawn_detached(cmd);
    }

    pub fn get_item_info(&self, path: &QString) -> QString {
        q(&info::item_info(Path::new(&path.to_string())).to_string())
    }

    pub fn probe_path(&self, path: &QString) -> QString {
        q(&info::probe_path(Path::new(&path.to_string())).to_string())
    }

    pub fn start_item_details(self: Pin<&mut Self>, path: &QString) {
        let path = path.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let keys: Vec<String> = crate::metadata::EXTRA_COLUMNS
                .iter()
                .filter(|c| c.category != "File System")
                .map(|c| c.key.to_string())
                .collect();
            let found = crate::metadata::extract_batch(std::slice::from_ref(&path), &keys);
            let mut values = found.get(&path).cloned().unwrap_or_default();
            // Without exiftool, image sizes still come from the file header.
            if values.get("dimensions").is_none_or(|v| v.trim().is_empty()) {
                let dims = crate::native::ffi::image_dimensions(&path);
                if !dims.is_empty() {
                    values.insert("dimensions".into(), dims);
                }
            }
            let values = Some(&values);
            let rows: Vec<serde_json::Value> = crate::metadata::EXTRA_COLUMNS
                .iter()
                .filter_map(|c| {
                    let v = values?.get(c.key)?.trim();
                    (!v.is_empty()).then(|| {
                        serde_json::json!({ "label": c.label, "value": v, "category": c.category })
                    })
                })
                .collect();
            let json = serde_json::Value::Array(rows).to_string();
            let _ =
                thread.queue(move |mut core| core.as_mut().item_details_ready(q(&path), q(&json)));
        });
    }

    pub fn set_custom_icon(self: Pin<&mut Self>, path: &QString, image: &QString) -> QString {
        let image = image.to_string();
        let image =
            crate::portal::uri::file_uri_to_path(&image).unwrap_or_else(|| PathBuf::from(&image));
        match crate::custom_icons::set(&path.to_string(), &image) {
            Ok(()) => QString::default(),
            Err(e) => q(&e),
        }
    }

    pub fn set_custom_icon_spec(
        self: Pin<&mut Self>,
        path: &QString,
        spec_json: &QString,
    ) -> QString {
        match crate::custom_icons::set_spec(&path.to_string(), &spec_json.to_string()) {
            Ok(()) => QString::default(),
            Err(e) => q(&e),
        }
    }

    pub fn file_type_icons_json(&self) -> QString {
        q(
            &serde_json::to_string(&crate::custom_icons::all_type_icons())
                .unwrap_or_else(|_| "{}".into()),
        )
    }

    pub fn set_file_type_icon(
        self: Pin<&mut Self>,
        category: &QString,
        value: &QString,
    ) -> QString {
        let category = category.to_string();
        let value = value.to_string();
        if category.is_empty() {
            return q("missing file type");
        }
        if value != "thumbnail" {
            let v: serde_json::Value = match serde_json::from_str(&value) {
                Ok(v) => v,
                Err(e) => return q(&e.to_string()),
            };
            let kind = v["kind"].as_str().unwrap_or("");
            let name = v["name"].as_str().unwrap_or("");
            if !matches!(kind, "glyph" | "theme") || name.is_empty() {
                return q("invalid icon");
            }
        }
        crate::custom_icons::set_type_icon(&category, &value);
        QString::default()
    }

    pub fn clear_file_type_icon(self: Pin<&mut Self>, category: &QString) {
        crate::custom_icons::clear_type_icon(&category.to_string());
    }

    pub fn theme_icon_names_json(&self, theme_name: &QString) -> QString {
        let t = theme_name.to_string();
        let t = match t.as_str() {
            "" | "system" => self.icon_theme().to_string(),
            "adwaita" => "Adwaita".to_string(),
            other => other.to_string(),
        };
        q(&serde_json::to_string(&icons::theme_icon_names(&t)).unwrap_or_else(|_| "[]".into()))
    }

    pub fn clear_custom_icon(self: Pin<&mut Self>, path: &QString) {
        crate::custom_icons::clear(&path.to_string());
    }

    pub fn start_dir_size(self: Pin<&mut Self>, key: &QString, paths_json: &QString) {
        let gen = self.size_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let gen_ref = self.size_generation.clone();
        let paths = parse_paths(paths_json);
        let key = key.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            struct C(Arc<AtomicU64>, u64);
            impl Monitor for C {
                fn cancelled(&self) -> bool {
                    self.0.load(Ordering::Relaxed) != self.1
                }
                fn advance(&self, _: u64, _: &Path) {}
            }
            let (bytes, count) = fsops::measure(&paths, &C(gen_ref.clone(), gen));
            if gen_ref.load(Ordering::Relaxed) != gen {
                return;
            }
            let items = count.saturating_sub(paths.len() as u64);
            let json = serde_json::json!({
                "bytes": bytes,
                "items": items,
                "text": if bytes >= 1024 {
                    format!("{} ({} bytes), {}", util::format_size(bytes), bytes, plural(items as usize, "item", "items"))
                } else {
                    format!("{}, {}", util::format_size(bytes), plural(items as usize, "item", "items"))
                },
            })
            .to_string();
            let _ = thread.queue(move |mut core| core.as_mut().dir_size_ready(q(&key), q(&json)));
        });
    }

    pub fn cancel_pane_tools(&self) {
        self.pane_tools_cancel.store(true, Ordering::Relaxed);
    }

    pub fn start_pane_tools(
        mut self: Pin<&mut Self>,
        mode: &QString,
        left: &QString,
        right: &QString,
    ) {
        self.cancel_pane_tools();
        let cancel = Arc::new(AtomicBool::new(false));
        self.as_mut().rust_mut().pane_tools_cancel = cancel.clone();
        let thread = self.qt_thread();
        let (mode, left, right) = (mode.to_string(), left.to_string(), right.to_string());
        std::thread::spawn(move || {
            let result = crate::pane_tools::run(&mode, &left, &right, &cancel)
                .and_then(|rows| serde_json::to_string(&rows).map_err(|err| err.to_string()));
            let _ = thread.queue(move |core| {
                if !cancel.load(Ordering::Relaxed) {
                    match result {
                        Ok(json) => core.pane_tools_ready(q(&json), q("")),
                        Err(err) => core.pane_tools_ready(q("[]"), q(&err)),
                    }
                }
            });
        });
    }

    pub fn is_disk_usage_supported(&self, path: &QString) -> bool {
        disk_usage::is_supported_target(Path::new(&path.to_string()))
    }

    pub fn start_disk_usage(mut self: Pin<&mut Self>, path: &QString) -> i32 {
        let raw_gen = self.disk_usage_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let mut state = self.as_mut().rust_mut();
        state.disk_usage_tree = None;
        state.disk_usage_pending = Some(PathBuf::from(path.to_string()));
        self.run_pending_disk_usage();
        disk_usage_scan_id(raw_gen)
    }

    fn run_pending_disk_usage(mut self: Pin<&mut Self>) {
        if self.disk_usage_running {
            return;
        }
        let Some(root) = self.as_mut().rust_mut().disk_usage_pending.take() else {
            return;
        };
        self.as_mut().rust_mut().disk_usage_running = true;
        let raw_gen = self.disk_usage_generation.load(Ordering::SeqCst);
        let scan_id = disk_usage_scan_id(raw_gen);
        let gen_ref = self.disk_usage_generation.clone();
        let thread = self.qt_thread();

        std::thread::spawn(move || {
            let mut progress_cb = |items: u64, alloc: u64, logical: u64, current: &Path| {
                if gen_ref.load(Ordering::Relaxed) != raw_gen {
                    return;
                }
                let payload = serde_json::json!({
                    "scan_id": scan_id,
                    "items": items,
                    "allocated_bytes": alloc,
                    "allocated_str": util::format_size(alloc),
                    "logical_bytes": logical,
                    "logical_str": util::format_size(logical),
                    "current_path": current.to_string_lossy(),
                })
                .to_string();
                let gen_check = gen_ref.clone();
                let _ = thread.queue(move |mut core| {
                    if gen_check.load(Ordering::SeqCst) == raw_gen {
                        core.as_mut().disk_usage_progress(scan_id, q(&payload));
                    }
                });
            };

            let result = disk_usage::scan_tree(
                &root,
                &|| gen_ref.load(Ordering::Relaxed) != raw_gen,
                &mut progress_cb,
            )
            .filter(|_| gen_ref.load(Ordering::SeqCst) == raw_gen)
            .map(|tree| {
                let json = tree.focus_json(scan_id as u64, 0).to_string();
                (tree, json)
            });
            let _ = thread.queue(move |mut core| {
                core.as_mut().rust_mut().disk_usage_running = false;
                if gen_ref.load(Ordering::SeqCst) == raw_gen {
                    if let Some((tree, json)) = result {
                        core.as_mut().rust_mut().disk_usage_tree = Some(tree);
                        core.as_mut().disk_usage_ready(scan_id, q(&json));
                    }
                }
                core.run_pending_disk_usage();
            });
        });
    }

    pub fn cancel_disk_usage(mut self: Pin<&mut Self>) {
        self.disk_usage_generation.fetch_add(1, Ordering::SeqCst);
        let mut state = self.as_mut().rust_mut();
        state.disk_usage_pending = None;
        state.disk_usage_tree = None;
    }

    pub fn focus_disk_usage(&self, scan_id: i32, node_id: i32) -> QString {
        if scan_id <= 0 || node_id < 0 {
            return q(r#"{"valid":false}"#);
        }
        match self.disk_usage_tree.as_ref() {
            Some(tree)
                if disk_usage_scan_id(self.disk_usage_generation.load(Ordering::SeqCst))
                    == scan_id =>
            {
                q(&tree
                    .focus_json(scan_id as u64, node_id as usize)
                    .to_string())
            }
            _ => q(r#"{"valid":false}"#),
        }
    }

    pub fn set_permissions(
        self: Pin<&mut Self>,
        path: &QString,
        mode: i32,
        recursive: bool,
    ) -> QString {
        match info::set_permissions(Path::new(&path.to_string()), mode as u32, recursive) {
            Ok(()) => QString::default(),
            Err(e) => q(&e.to_string()),
        }
    }

    pub fn is_archive_file(&self, path: &QString) -> bool {
        archive::is_archive(Path::new(&path.to_string()))
    }
    pub fn is_adb_url(&self, path: &QString) -> bool {
        crate::adb::is_adb_url(&path.to_string())
    }

    /// True when the file itself can be executed (any execute bit set on a
    /// regular file; symlinks follow their target). Drives the context-menu
    /// "Run Executable" item.
    pub fn is_runnable(&self, path: &QString) -> bool {
        util::is_executable(Path::new(&path.to_string()))
    }

    pub fn mime_type(&self, path: &QString) -> QString {
        q(&native::mime_type(Path::new(&path.to_string()), true))
    }

    pub fn secret_lookup(&self, key: &QString) -> QString {
        q(&secret_get(&key.to_string()))
    }
    pub fn check_conflicts(&self, paths_json: &QString, dest: &QString) -> QString {
        // MTP conflicts are resolved on the transfer worker, never by blocking the GUI.
        let locations =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if dest.to_string().starts_with("mtp:")
            || locations.iter().any(|path| path.starts_with("mtp:"))
        {
            return q("[]");
        }
        let sources = parse_paths(paths_json);
        let dest = PathBuf::from(dest.to_string());
        let out = compute_conflicts(&sources, &dest);
        q(&serde_json::to_string(&out).unwrap_or_else(|_| "[]".into()))
    }

    pub fn check_and_transfer(
        self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &QString,
        mode: &QString,
        from_cut: bool,
    ) {
        let locations =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        let target = dest.to_string();
        if target.starts_with(crate::pane::ARCHIVE_SCHEME)
            || target.starts_with("mtp:")
            || locations.iter().any(|path| path.starts_with("mtp:"))
        {
            return self.transfer(paths_json, dest, mode, &q("rename"));
        }
        let dest_path = lexically_normalize(Path::new(&target));
        let mode_str = mode.to_string();
        let sources =
            filter_local_move_sources(parse_paths(paths_json), &dest_path, &mode_str, false);
        if sources.is_empty() || !dest_path.is_dir() {
            return;
        }
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let sources = filter_local_move_sources(sources, &dest_path, &mode_str, true);
            if sources.is_empty() {
                return;
            }
            let effective_paths = encode_path_list(&sources);
            let conflicts = compute_conflicts(&sources, &dest_path);
            let conflicts_json = serde_json::to_string(&conflicts).unwrap_or_else(|_| "[]".into());
            let _ = thread.queue(move |mut core| {
                if conflicts.is_empty() {
                    core.as_mut().transfer_inner(
                        &q(&effective_paths),
                        &q(&target),
                        &q(&mode_str),
                        &q("rename"),
                        None,
                        None,
                    );
                } else {
                    core.as_mut().conflicts_found(
                        q(&conflicts_json),
                        q(&effective_paths),
                        q(&target),
                        q(&mode_str),
                        from_cut,
                    );
                }
            });
        });
    }

    pub fn transfer(
        self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &QString,
        mode: &QString,
        resolution: &QString,
    ) {
        self.transfer_inner(paths_json, dest, mode, resolution, None, None);
    }

    pub fn transfer_reviewed(
        self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &QString,
        mode: &QString,
        resolutions_json: &QString,
        reviewed_json: &QString,
    ) {
        let resolutions = parse_resolutions(&resolutions_json.to_string());
        self.transfer_inner(
            paths_json,
            dest,
            mode,
            &q("skip"),
            Some(resolutions),
            Some(reviewed_json.to_string()),
        );
    }

    fn transfer_inner(
        self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &QString,
        mode: &QString,
        resolution: &QString,
        resolutions: Option<std::collections::HashMap<PathBuf, String>>,
        reviewed_json: Option<String>,
    ) {
        let locations =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        let target = dest.to_string();
        if target.starts_with(crate::pane::ARCHIVE_SCHEME) {
            return self.add_to_archive(paths_json, &target, "");
        }
        if target.starts_with("mtp:") || locations.iter().any(|path| path.starts_with("mtp:")) {
            let mode = mode.to_string();
            let locations = filter_mtp_move_sources(locations, &target, &mode);
            if locations.is_empty() {
                return;
            }
            self.spawn_op("mtp-transfer", Message::key(MessageKey::OpMtpTransferring).to_string(), move |op| {
                let total = crate::mtp_ops::measure_transfer(&locations, &target, op);
                if total > 0 {
                    op.total.store(total, Ordering::Relaxed);
                }
                let result = crate::mtp_ops::transfer(&locations, &target, &mode, op);
                let mut outcome = match &result {
                    Ok(_) => Outcome::ok(Message::key(MessageKey::OutcomeMtpTransferComplete).to_string()),
                    Err(error) => Outcome::err(error),
                };
                outcome.result = serde_json::json!({"mtp": true, "created": result.ok().unwrap_or_default(), "sources": locations, "mode": mode});
                outcome
            });
            return;
        }
        let dest = lexically_normalize(Path::new(&target));
        let mode = mode.to_string();
        let sources = filter_local_move_sources(parse_paths(paths_json), &dest, &mode, false);
        let res = resolution.to_string();
        if sources.is_empty() || !dest.is_dir() {
            return;
        }
        let title_key = match mode.as_str() {
            "move" => MessageKey::OpMoving,
            "link" => MessageKey::OpLinking,
            _ => MessageKey::OpCopying,
        };
        let title = Message::key(title_key)
            .count(sources.len())
            .text(file_name(&dest))
            .to_string();
        let kind = mode.clone();
        self.spawn_op(&kind, title, move |op| {
            run_transfer(
                op,
                sources,
                dest,
                &mode,
                &res,
                resolutions.as_ref(),
                reviewed_json.as_deref(),
            )
        });
    }

    pub fn trash_items(mut self: Pin<&mut Self>, paths_json: &QString) {
        let locations =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if locations.iter().any(|path| path.starts_with("mtp:")) {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyMtpNoTrash).to_string()),
            );
            return;
        }
        let paths = parse_paths(paths_json);
        if paths.is_empty() {
            return;
        }
        let title = Message::key(MessageKey::OpTrashing)
            .count(paths.len())
            .to_string();
        self.spawn_op("trash", title, move |op| {
            op.total.store(paths.len() as u64, Ordering::Relaxed);
            let mut done = Vec::new();
            let mut failed = Vec::new();
            let mut last_err = String::new();
            for p in &paths {
                if op.cancelled() {
                    break;
                }
                match trash::trash(p) {
                    Ok(item) => done.push(item),
                    Err(e) => {
                        last_err = e.to_string();
                        failed.push(p.to_string_lossy().to_string());
                    }
                }
                op.advance(1, p);
            }
            let n = done.len();
            let mut o = Outcome::ok(if n == 0 {
                String::new()
            } else {
                Message::key(MessageKey::OutcomeTrashed)
                    .count(n)
                    .to_string()
            });
            if n > 0 {
                o.undo = Some(UndoEntry {
                    label: Message::key(MessageKey::UndoTrash),
                    action: UndoAction::Trash(done),
                });
            }
            if !failed.is_empty() {
                // The UI offers to delete these permanently instead.
                o.ok = n > 0;
                o.result = serde_json::json!({"failed": failed, "error": last_err});
            }
            o
        });
    }

    pub fn delete_items(self: Pin<&mut Self>, paths_json: &QString) {
        let locations =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if locations.iter().any(|path| path.starts_with("mtp:")) {
            self.spawn_op(
                "mtp-delete",
                Message::key(MessageKey::OpDeletingPhone).to_string(),
                move |op| {
                    let mut outcome = match crate::mtp_ops::remove(&locations, op) {
                        Ok(()) => {
                            Outcome::ok(Message::key(MessageKey::OutcomeMtpDeleted).to_string())
                        }
                        Err(error) => Outcome::err(error),
                    };
                    outcome.result = serde_json::json!({"mtp": true});
                    outcome
                },
            );
            return;
        }
        if let Some((archive, members)) = picked_members(&locations) {
            self.edit_archive(archive.clone(), None, move |stop| {
                crate::zipedit::remove(&archive, &members, stop).map(|()| None)
            });
            return;
        }
        let paths = parse_paths(paths_json);
        if paths.is_empty() {
            return;
        }
        let title = Message::key(MessageKey::OpDeleting)
            .count(paths.len())
            .to_string();
        self.spawn_op("delete", title, move |op| {
            op.total.store(paths.len() as u64, Ordering::Relaxed);
            let mut errors = 0;
            let mut last = String::new();
            for p in &paths {
                if op.cancelled() {
                    break;
                }
                // Items inside a trash also drop their .trashinfo.
                let res = match trash::lookup(p) {
                    Some(item) => trash::erase(&item),
                    None => fsops::remove_tree(p),
                };
                if let Err(e) = res {
                    errors += 1;
                    last = e.to_string();
                }
                op.advance(1, p);
            }
            if errors > 0 {
                Outcome::err(
                    Message::key(MessageKey::OutcomeDeleteErr)
                        .count(errors)
                        .text(last.clone())
                        .to_string(),
                )
            } else {
                Outcome::ok(
                    Message::key(MessageKey::OutcomeDeleted)
                        .count(paths.len())
                        .to_string(),
                )
            }
        });
    }

    pub fn restore_items(self: Pin<&mut Self>, paths_json: &QString) {
        let paths = parse_paths(paths_json);
        if paths.is_empty() {
            return;
        }
        self.spawn_op(
            "restore",
            Message::key(MessageKey::OpRestoring)
                .count(paths.len())
                .to_string(),
            move |op| {
                let records = trash::list();
                let mut moved = Vec::new();
                let mut renamed = 0;
                let mut errors: Vec<Message> = Vec::new();
                for p in &paths {
                    if op.cancelled() {
                        break;
                    }
                    let Some(item) = records.iter().find(|r| r.trashed == *p) else {
                        errors.push(
                            Message::key(MessageKey::OutcomeRestoreNoRecord).text(file_name(p)),
                        );
                        continue;
                    };
                    match trash::restore(item) {
                        Ok(to) => {
                            if to != item.original {
                                renamed += 1;
                            }
                            moved.push((item.trashed.clone(), to));
                        }
                        Err(e) => errors.push(
                            Message::key(MessageKey::OutcomeRestoreItemFailed)
                                .text(file_name(p))
                                .text(e.to_string()),
                        ),
                    }
                }
                let n = moved.len();
                if !errors.is_empty() {
                    let list = Message::list(errors);
                    if renamed > 0 {
                        return Outcome::err(
                            Message::key(MessageKey::OutcomeRestoreFailedRenamed)
                                .count(n)
                                .count(renamed)
                                .nested(list)
                                .to_string(),
                        );
                    }
                    return Outcome::err(
                        Message::key(MessageKey::OutcomeRestoreFailed)
                            .count(n)
                            .nested(list)
                            .to_string(),
                    );
                }
                let single_name = (n == 1).then(|| file_name(&moved[0].0));
                let msg = restore_success_message(n, renamed, single_name.as_deref());
                Outcome::ok(msg)
            },
        );
    }

    pub fn empty_trash(mut self: Pin<&mut Self>) {
        // Trashed items can't be restored afterwards: drop stale undo steps.
        self.as_mut()
            .rust_mut()
            .undo_stack
            .retain(|e| !matches!(e.action, UndoAction::Trash(_)));
        self.as_mut()
            .rust_mut()
            .redo_stack
            .retain(|e| !matches!(e.action, UndoAction::Trash(_)));
        self.as_mut().sync_undo_props();
        self.spawn_op(
            "empty",
            Message::key(MessageKey::OpEmptyingTrash).to_string(),
            |_op| match trash::empty_all() {
                Ok(()) => Outcome::ok(Message::key(MessageKey::OutcomeTrashEmptied).to_string()),
                Err(e) => Outcome::err(
                    Message::key(MessageKey::OutcomeTrashPartialErr)
                        .text(e.to_string())
                        .to_string(),
                ),
            },
        );
    }

    pub fn archive_extract_defaults(&self, archive_path: &QString) -> QString {
        let arch = PathBuf::from(archive_path.to_string());
        let parent = arch
            .parent()
            .unwrap_or(Path::new("/"))
            .to_string_lossy()
            .to_string();
        q(&serde_json::json!({
            "archiveName": file_name(&arch),
            "baseName": archive::base_name(&arch),
            "defaultDestDir": parent,
        })
        .to_string())
    }

    pub fn archive_compress_defaults(
        &self,
        paths_json: &QString,
        include_advanced: bool,
    ) -> QString {
        let raw_paths =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if raw_paths.iter().any(|p| crate::adb::is_adb_url(p)) {
            let locs: Vec<crate::mtp::Location> = raw_paths
                .iter()
                .filter_map(|p| crate::adb::parse_adb_location(p).map(|(_, loc)| loc))
                .filter(|loc| !loc.is_root() && crate::adb::remote_path(loc).is_some())
                .collect();
            let valid = !locs.is_empty() && locs.len() == raw_paths.len();
            let first = locs.first();
            let parent = first.and_then(|l| l.parent());
            let first_name = first.map(|l| l.title()).unwrap_or_default();
            let default_name = if locs.len() == 1 {
                first_name.clone()
            } else {
                "Archive".into()
            };
            return q(&serde_json::json!({
                "valid": valid,
                "isAdb": true,
                "defaultName": default_name,
                "defaultDestDir": parent.as_ref().map(|p| p.url()).unwrap_or_default(),
                "defaultFormat": "tar.gz",
                "itemCount": locs.len(),
                "firstName": first_name,
                "parentName": parent.as_ref().map(|p| p.title()).unwrap_or_default(),
                "supportsEncryption": true,
                "formats": archive::compress_format_options(include_advanced),
            })
            .to_string());
        }
        let items = parse_paths(paths_json);
        let parent = items
            .first()
            .and_then(|p| p.parent())
            .unwrap_or(Path::new("/"));
        let default_name = match items.len() {
            1 if items[0].is_dir() => file_name(&items[0]),
            1 => {
                let b = archive::base_name(&items[0]);
                if b == file_name(&items[0]) {
                    items[0]
                        .file_stem()
                        .map(|s| s.to_string_lossy().to_string())
                        .unwrap_or(b)
                } else {
                    b
                }
            }
            _ => "Archive".into(),
        };
        q(&serde_json::json!({
            "valid": !items.is_empty(),
            "isAdb": false,
            "defaultName": default_name,
            "defaultDestDir": parent.to_string_lossy(),
            "defaultFormat": "zip",
            "itemCount": items.len(),
            "firstName": items.first().map(|p| file_name(p)).unwrap_or_default(),
            "parentName": file_name(parent),
            "supportsEncryption": true,
            "formats": archive::compress_format_options(include_advanced),
        })
        .to_string())
    }

    pub fn validate_archive_destination(
        &self,
        dest_dir: &QString,
        archive_name: &QString,
        format: &QString,
        is_compress: bool,
        sources_json: &QString,
    ) -> QString {
        q(&validate_archive_destination_json(
            &dest_dir.to_string(),
            &archive_name.to_string(),
            &format.to_string(),
            is_compress,
            &sources_json.to_string(),
        )
        .to_string())
    }

    pub fn compress(
        self: Pin<&mut Self>,
        paths_json: &QString,
        format: &QString,
        password: &QString,
    ) {
        let raw_paths =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        if raw_paths.iter().any(|p| crate::adb::is_adb_url(p)) {
            let Some((_, first)) = raw_paths
                .first()
                .and_then(|p| crate::adb::parse_adb_location(p))
            else {
                return;
            };
            let Some(parent) = first.parent() else {
                return;
            };
            let base = if raw_paths.len() == 1 {
                first.title()
            } else {
                "Archive".into()
            };
            return self.compress_to(
                paths_json,
                &q(&parent.url()),
                &q(&base),
                format,
                password,
                false,
            );
        }
        let items = parse_paths(paths_json);
        if items.is_empty() {
            return;
        }
        let parent = items[0].parent().unwrap_or(Path::new("/")).to_path_buf();
        let base = match items.len() {
            1 if items[0].is_dir() => file_name(&items[0]),
            1 => {
                // "report.pdf" -> "report.zip"; archives keep their stem.
                let b = archive::base_name(&items[0]);
                if b == file_name(&items[0]) {
                    items[0]
                        .file_stem()
                        .map(|s| s.to_string_lossy().to_string())
                        .unwrap_or(b)
                } else {
                    b
                }
            }
            _ => "Archive".into(),
        };
        self.compress_to(
            paths_json,
            &q(&parent.to_string_lossy()),
            &q(&base),
            format,
            password,
            false,
        );
    }

    pub fn compress_to(
        mut self: Pin<&mut Self>,
        paths_json: &QString,
        dest_dir: &QString,
        archive_name: &QString,
        format: &QString,
        password: &QString,
        open_after: bool,
    ) {
        let raw_paths =
            serde_json::from_str::<Vec<String>>(&paths_json.to_string()).unwrap_or_default();
        let dest_str = dest_dir.to_string();
        let dest_trimmed = dest_str.trim();
        let has_adb_source = raw_paths.iter().any(|p| crate::adb::is_adb_url(p));
        let is_remote_dest = crate::adb::is_adb_url(dest_trimmed);
        if has_adb_source {
            let sources: Vec<crate::mtp::Location> = raw_paths
                .iter()
                .filter_map(|p| crate::adb::parse_adb_location(p).map(|(_, loc)| loc))
                .filter(|loc| !loc.is_root() && crate::adb::remote_path(loc).is_some())
                .collect();
            if sources.is_empty() || sources.len() != raw_paths.len() {
                self.as_mut()
                    .notify(q("error"), q("Invalid ADB source items"));
                return;
            }
            let fmt = format.to_string();
            let pass = password.to_string();
            let normalized =
                match archive::normalize_archive_filename(&archive_name.to_string(), &fmt) {
                    Ok(n) => n,
                    Err(e) => {
                        self.as_mut().notify(q("error"), q(&e));
                        return;
                    }
                };
            let (remote_dest_dir, local_dest_dir) = if is_remote_dest {
                let Some((_, loc)) = crate::adb::parse_adb_location(dest_trimmed) else {
                    self.as_mut()
                        .notify(q("error"), q("Invalid ADB destination folder"));
                    return;
                };
                if loc.is_root() || crate::adb::remote_path(&loc).is_none() {
                    self.as_mut()
                        .notify(q("error"), q("Choose a folder inside device storage"));
                    return;
                }
                if crate::adb::remote_dest_inside_sources(&loc, &sources) {
                    self.as_mut().notify(
                        q("error"),
                        q("Destination folder cannot be inside a selected source"),
                    );
                    return;
                }
                (Some(loc), None)
            } else {
                let check = archive::check_destination_dir(dest_trimmed);
                if !check.ok {
                    self.as_mut().notify(q("error"), q(&check.error));
                    return;
                }
                (None, Some(check.resolved_dir))
            };
            let title = Message::key(MessageKey::OpCompressing)
                .text(normalized.clone())
                .to_string();
            let req = crate::adb::AdbCompressRequest {
                sources,
                remote_dest_dir,
                local_dest_dir,
                file_name: normalized,
                format: fmt,
                password: pass,
            };
            self.spawn_op("compress", title, move |op| {
                op.total.store(100, Ordering::Relaxed);
                let res = crate::adb::compress(req, op);
                adb_compress_outcome(res, is_remote_dest, open_after)
            });
            return;
        }
        let items = parse_paths(paths_json);
        if items.is_empty() {
            return;
        }
        let fmt = format.to_string();
        let pass = password.to_string();
        if is_remote_dest {
            let Some((_, loc)) = crate::adb::parse_adb_location(dest_trimmed) else {
                self.as_mut()
                    .notify(q("error"), q("Invalid ADB destination folder"));
                return;
            };
            if loc.is_root() || crate::adb::remote_path(&loc).is_none() {
                self.as_mut()
                    .notify(q("error"), q("Choose a folder inside device storage"));
                return;
            }
            if let Err(err) = archive::check_format_tool(&fmt) {
                self.as_mut().notify(q("error"), q(&err));
                return;
            }
            let normalized =
                match archive::normalize_archive_filename(&archive_name.to_string(), &fmt) {
                    Ok(n) => n,
                    Err(e) => {
                        self.as_mut().notify(q("error"), q(&e));
                        return;
                    }
                };
            let title = Message::key(MessageKey::OpCompressing)
                .text(normalized.clone())
                .to_string();
            let req = crate::adb::LocalToAdbCompressRequest {
                sources: items,
                remote_dest_dir: loc,
                file_name: normalized,
                format: fmt,
                password: pass,
            };
            self.spawn_op("compress", title, move |op| {
                op.total.store(100, Ordering::Relaxed);
                let res = crate::adb::compress_local_to_device(req, op);
                adb_compress_outcome(res, true, open_after)
            });
            return;
        }
        let parent = items[0].parent().unwrap_or(Path::new("/")).to_path_buf();
        let check = archive::check_destination_dir(&dest_dir.to_string());
        if !check.ok {
            self.as_mut().notify(q("error"), q(&check.error));
            return;
        }
        let out_dir = check.resolved_dir;
        if archive::destination_inside_sources(&out_dir, &items) {
            self.as_mut().notify(
                q("error"),
                q("Destination folder cannot be inside a selected source"),
            );
            return;
        }
        let normalized = match archive::normalize_archive_filename(&archive_name.to_string(), &fmt)
        {
            Ok(n) => n,
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e));
                return;
            }
        };
        let target = if check.will_create_dir {
            out_dir.join(&normalized)
        } else {
            fsops::unique_name(&out_dir, &normalized)
        };
        let title = Message::key(MessageKey::OpCompressing)
            .text(file_name(&target))
            .to_string();
        // Engage delete-as-you-go only when compressing into the same parent folder.
        let moving = out_dir == parent
            && fmt == "zip"
            && pass.is_empty()
            && crate::state::get_bool("deleteAsYouGo", false);
        self.spawn_op("compress", title, move |op| {
            // Items from other folders can't share relative names: skip them.
            let items: Vec<PathBuf> = items
                .into_iter()
                .filter(|p| p.parent() == Some(parent.as_path()))
                .collect();
            if let Err(e) = std::fs::create_dir_all(&out_dir) {
                return Outcome::err(
                    Message::key(MessageKey::OutcomeArchiveCreateFailed)
                        .text(e.to_string())
                        .to_string(),
                );
            }
            // A link leading outside would not come back out of the zip.
            if moving && !inplace::links_leave(&parent, &items) {
                // Freed as it goes: there is nothing to reset to.
                op.close_reset();
                let stop = || {
                    op.wait_if_paused();
                    op.cancelled()
                };
                let dir = inplace::jobs_dir();
                let sources = inplace::Sources::Items(&items);
                let result = inplace::compress(&dir, &target, &parent, sources, "", &stop);
                let mut o = moved_outcome(&target, items, result);
                if open_after && o.ok {
                    o.result["open_dir"] = serde_json::json!(out_dir.to_string_lossy());
                }
                return o;
            }
            // Build inside a private staging folder so a cancelled or failed
            // run never leaves a broken archive, and two runs never write
            // into the same file. Then move it to a free name.
            let name = file_name(&target);
            let staging = out_dir.join(format!(".loaf-compress-{}-{}", std::process::id(), op.id));
            if let Err(e) = std::fs::create_dir(&staging) {
                return Outcome::err(
                    Message::key(MessageKey::OutcomeArchiveCreateFailed)
                        .text(e.to_string())
                        .to_string(),
                );
            }
            let built = archive::compress(&staging.join(&name), &items, &fmt, &pass, &|| {
                op.wait_if_paused();
                op.cancelled()
            })
            .and_then(|()| {
                fsops::place_unique(&staging.join(&name), &out_dir, &name)
                    .map_err(|e| ArchiveError::Failed(e.to_string()))
            });
            let _ = fsops::remove_tree(&staging);
            match built {
                Ok(target) => match fsops::sync_filesystem(&target) {
                    Ok(()) => {
                        let mut o = Outcome::ok(
                            Message::key(MessageKey::OutcomeCreatedArchive)
                                .text(file_name(&target))
                                .to_string(),
                        );
                        o.undo = Some(UndoEntry {
                            label: Message::key(MessageKey::UndoCompress),
                            action: UndoAction::Create(vec![target.clone()]),
                        });
                        let mut res = serde_json::json!({"created": [target.to_string_lossy()]});
                        if open_after {
                            res["open_dir"] = serde_json::json!(out_dir.to_string_lossy());
                        }
                        o.result = res;
                        o
                    }
                    Err(e) => Outcome::err(
                        Message::key(MessageKey::OutcomeArchiveCreateErr)
                            .text(e.to_string())
                            .to_string(),
                    ),
                },
                Err(ArchiveError::Cancelled) => Outcome::ok(""),
                Err(e) => Outcome::err(
                    Message::key(MessageKey::OutcomeArchiveCreateErr)
                        .text(e.to_string())
                        .to_string(),
                ),
            }
        });
    }

    /// Continues delete-as-you-go jobs that a crash or shutdown cut off.
    pub fn resume_jobs(mut self: Pin<&mut Self>) {
        // Copies saved while Loaf was closed, and ones still open elsewhere.
        for record in opened::pending(&opened::dir()) {
            save_back(self.qt_thread(), record);
        }
        for job in inplace::interrupted(&inplace::jobs_dir()) {
            // Waits for a missing drive until a later launch.
            if !job.still_matches() {
                continue;
            }
            match job.task().clone() {
                inplace::Task::Extract {
                    archive,
                    into_subfolder,
                    ..
                } => {
                    // The job's lock has to be free for the new run.
                    drop(job);
                    let archive = q(&archive.to_string_lossy());
                    self.as_mut()
                        .extract(&archive, into_subfolder, &QString::default());
                }
                inplace::Task::Transfer { moving, dest, .. } => {
                    let (mode, key) = if moving {
                        ("move", MessageKey::OpMoving)
                    } else {
                        ("copy", MessageKey::OpCopying)
                    };
                    let count = match job.task() {
                        inplace::Task::Transfer { items, .. } => items.len(),
                        _ => 0,
                    };
                    let title = Message::key(key)
                        .count(count)
                        .text(file_name(&dest))
                        .to_string();
                    self.as_mut()
                        .spawn_op(mode, title, move |op| resume_transfer(op, job, &dest, mode));
                }
                inplace::Task::Compress {
                    archive,
                    items,
                    encrypted,
                    ..
                } => {
                    let pass = secret_get(&format!("archive:{}", archive.to_string_lossy()));
                    // Waits until the password is stored.
                    if encrypted && pass.is_empty() {
                        continue;
                    }
                    let title = Message::key(MessageKey::OpCompressing)
                        .text(file_name(&archive))
                        .to_string();
                    self.as_mut().spawn_op("compress", title, move |op| {
                        op.close_reset();
                        let stop = || {
                            op.wait_if_paused();
                            op.cancelled()
                        };
                        let result = inplace::resume_compress(job, &pass, &stop);
                        moved_outcome(&archive, items, result)
                    });
                }
            }
        }
    }

    /// Runs one change to a zip. `request` is what to ask again with a
    /// password, when the change needs one.
    fn edit_archive(
        self: Pin<&mut Self>,
        archive: PathBuf,
        request: Option<serde_json::Value>,
        work: impl FnOnce(&dyn Fn() -> bool) -> Result<Option<UndoEntry>, ArchiveError> + Send + 'static,
    ) {
        let thread = self.qt_thread();
        let title = Message::key(MessageKey::OpArchiveUpdating)
            .text(file_name(&archive))
            .to_string();
        self.spawn_op("archive-edit", title, move |op| {
            // Nothing is changed until the very end, so there is nothing to
            // put back.
            op.close_reset();
            let stop = || {
                op.wait_if_paused();
                op.cancelled()
            };
            match work(&stop) {
                Ok(undo) => {
                    let mut o = Outcome::ok(
                        Message::key(MessageKey::OutcomeArchiveUpdated)
                            .text(file_name(&archive))
                            .to_string(),
                    );
                    o.undo = undo;
                    o
                }
                Err(ArchiveError::NeedPassword) if request.is_some() => {
                    let req = request.unwrap_or_default().to_string();
                    let _ = thread.queue(move |mut core| core.as_mut().password_required(q(&req)));
                    Outcome::ok("")
                }
                Err(ArchiveError::Cancelled) => Outcome::ok(""),
                Err(other) => Outcome::err(
                    Message::key(MessageKey::OutcomeArchiveUpdateErr)
                        .text(file_name(&archive))
                        .text(other.to_string())
                        .to_string(),
                ),
            }
        });
    }

    /// Copies files into a folder inside a zip. The originals stay.
    pub fn add_to_archive(
        mut self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &str,
        password: &str,
    ) {
        let Some(rest) = dest.strip_prefix(crate::pane::ARCHIVE_SCHEME) else {
            return;
        };
        let (archive, inner) = crate::pane::split_archive_url(rest);
        let inner = inner.trim_matches('/').to_string();
        let items = parse_paths(paths_json);
        if items.is_empty() || items.iter().any(|p| !p.is_absolute()) {
            return;
        }
        let mut pass = password.to_string();
        if pass.is_empty() {
            pass = secret_get(&format!("archive:{}", archive.to_string_lossy()));
        }
        let request = serde_json::json!({
            "kind": "archive_add",
            "archive": archive.to_string_lossy(),
            "paths": serde_json::from_str::<serde_json::Value>(&paths_json.to_string())
                .unwrap_or_default(),
            "dest": dest,
            "error": !pass.is_empty(),
        });
        self.as_mut()
            .edit_archive(archive.clone(), Some(request), move |stop| {
                let names = crate::zipedit::add(&archive, &inner, &items, &pass, stop)?;
                let made = crate::zipedit::fingerprint(&archive, &names)?;
                Ok(Some(UndoEntry {
                    label: Message::key(MessageKey::UndoArchiveAdd),
                    action: UndoAction::ZipAdd {
                        archive,
                        dir: inner,
                        items,
                        names,
                        made,
                        password: pass,
                    },
                }))
            });
    }

    pub fn add_to_archive_with_password(
        self: Pin<&mut Self>,
        paths_json: &QString,
        dest: &QString,
        password: &QString,
    ) {
        self.add_to_archive(paths_json, &dest.to_string(), &password.to_string());
    }

    fn rename_in_archive(self: Pin<&mut Self>, rest: &str, new_name: &str) -> QString {
        let name = match validate_name(new_name) {
            Ok(n) => n,
            Err(e) => return q(&e),
        };
        let (archive, member) = crate::pane::split_archive_url(rest);
        if member.rsplit('/').next() == Some(name.as_str()) {
            return QString::default();
        }
        let to = match member.rsplit_once('/') {
            Some((dir, _)) => format!("{}/{}", dir, name),
            None => name.clone(),
        };
        if crate::zipedit::names(&archive).is_ok_and(|all| all.contains(&to)) {
            return q(&Message::key(MessageKey::OutcomeRenameExists)
                .text(name)
                .to_string());
        }
        self.edit_archive(archive.clone(), None, move |stop| {
            let to = crate::zipedit::rename(&archive, &member, &name, stop)?;
            Ok(Some(UndoEntry {
                label: Message::key(MessageKey::UndoArchiveRename),
                action: UndoAction::ZipRename {
                    archive,
                    from: member,
                    to,
                },
            }))
        });
        QString::default()
    }

    pub fn extract_selected(self: Pin<&mut Self>, urls_json: &QString, password: &QString) {
        let urls: Vec<String> = serde_json::from_str(&urls_json.to_string()).unwrap_or_default();
        let Some((arch, members)) = picked_members(&urls) else {
            return;
        };
        let mut pass = password.to_string();
        if pass.is_empty() {
            pass = secret_get(&format!("archive:{}", arch.to_string_lossy()));
        }
        let thread = self.qt_thread();
        let title = Message::key(MessageKey::OpExtracting)
            .text(file_name(&arch))
            .to_string();
        self.spawn_op("extract", title, move |op| {
            let stop = || {
                op.wait_if_paused();
                op.cancelled()
            };
            match extract_picked(&arch, &members, &pass, op.id, &stop) {
                Ok((created, failed)) => {
                    let mut o = match failed {
                        None => Outcome::ok(Message::key(MessageKey::OutcomeExtracted).text(file_name(&arch)).to_string()),
                        Some(e) => Outcome::err(Message::key(MessageKey::OutcomeExtractedPartly).text(file_name(&arch)).text(e).to_string()),
                    };
                    o.result = serde_json::json!({"created": created.iter().map(|p| p.to_string_lossy().to_string()).collect::<Vec<_>>()});
                    if !created.is_empty() {
                        o.undo = Some(UndoEntry { label: Message::key(MessageKey::UndoExtract), action: UndoAction::Create(created) });
                    }
                    o
                }
                Err(ArchiveError::NeedPassword) => {
                    let req = serde_json::json!({"kind": "archive_members", "paths": urls, "archive": arch.to_string_lossy(), "error": !pass.is_empty()}).to_string();
                    let _ = thread.queue(move |mut core| core.as_mut().password_required(q(&req)));
                    Outcome::ok("")
                }
                Err(ArchiveError::Cancelled) => Outcome::ok(""),
                Err(other) => Outcome::err(Message::key(MessageKey::OutcomeExtractErr).text(file_name(&arch)).text(other.to_string()).to_string()),
            }
        });
    }

    pub fn extract(
        self: Pin<&mut Self>,
        archive_path: &QString,
        into_subfolder: bool,
        password: &QString,
    ) {
        let arch = PathBuf::from(archive_path.to_string());
        if !arch.is_file() {
            return;
        }
        let parent = arch
            .parent()
            .unwrap_or(Path::new("/"))
            .to_string_lossy()
            .to_string();
        self.extract_to(archive_path, &q(&parent), into_subfolder, password, false);
    }

    pub fn extract_to(
        mut self: Pin<&mut Self>,
        archive_path: &QString,
        dest_dir: &QString,
        into_subfolder: bool,
        password: &QString,
        open_after: bool,
    ) {
        let arch = PathBuf::from(archive_path.to_string());
        if !arch.is_file() {
            return;
        }
        let check = archive::check_destination_dir(&dest_dir.to_string());
        if !check.ok {
            self.as_mut().notify(q("error"), q(&check.error));
            return;
        }
        let out_dir = check.resolved_dir;
        let mut pass = password.to_string();
        if pass.is_empty() {
            pass = secret_get(&format!("archive:{}", arch.to_string_lossy()));
        }
        let parent = arch.parent().unwrap_or(Path::new("/")).to_path_buf();
        let thread = self.qt_thread();
        let title = Message::key(MessageKey::OpExtracting)
            .text(file_name(&arch))
            .to_string();
        let in_place = crate::state::get_bool("deleteAsYouGo", false);
        self.spawn_op("extract", title, move |op| {
            let stop = || {
                op.wait_if_paused();
                op.cancelled()
            };
            if let Err(e) = std::fs::create_dir_all(&out_dir) {
                return Outcome::err(
                    Message::key(MessageKey::OutcomeExtractErr)
                        .text(file_name(&arch))
                        .text(e.to_string())
                        .to_string(),
                );
            }
            // Only engage in-place extraction when extracting next to the archive.
            let moving = out_dir == parent
                && (inplace::has_job(&inplace::jobs_dir(), &arch)
                    || (in_place && inplace::can_extract(&arch)));
            let mut repack = None;
            let before = stamp(&arch).unwrap_or_default();
            let result = if moving {
                op.close_reset();
                let dir = inplace::jobs_dir();
                inplace::extract(&dir, &arch, into_subfolder, &pass, &stop).map(|out| {
                    repack = Some(UndoAction::Unzipped {
                        archive: arch.clone(),
                        stamp: before,
                        into_subfolder,
                        entries: out.entries,
                        password: pass.clone(),
                    });
                    (out.paths, None)
                })
            } else {
                extract_safely(&arch, &out_dir, into_subfolder, &pass, op.id, &stop)
            };
            match result {
                Ok((created, failed)) => {
                    let mut o = match failed {
                        None => Outcome::ok(Message::key(MessageKey::OutcomeExtracted).text(file_name(&arch)).to_string()),
                        Some(e) => Outcome::err(Message::key(MessageKey::OutcomeExtractedPartly).text(file_name(&arch)).text(e).to_string()),
                    };
                    let mut res = serde_json::json!({"created": created.iter().map(|p| p.to_string_lossy().to_string()).collect::<Vec<_>>()});
                    if open_after {
                        let open_target = if into_subfolder && created.len() == 1 && created[0].is_dir() {
                            created[0].to_string_lossy().to_string()
                        } else {
                            out_dir.to_string_lossy().to_string()
                        };
                        res["open_dir"] = serde_json::json!(open_target);
                    }
                    o.result = res;
                    let action = repack.or_else(|| (!created.is_empty()).then_some(UndoAction::Create(created)));
                    o.undo = action.map(|action| UndoEntry { label: Message::key(MessageKey::UndoExtract), action });
                    o
                }
                Err(ArchiveError::NeedPassword) => {
                    let req = serde_json::json!({
                        "kind": "archive",
                        "archive": arch.to_string_lossy(),
                        "destination": out_dir.to_string_lossy(),
                        "into_subfolder": into_subfolder,
                        "open_after": open_after,
                        "error": !pass.is_empty(),
                    })
                    .to_string();
                    let _ = thread.queue(move |mut core| core.as_mut().password_required(q(&req)));
                    Outcome::ok("")
                }
                Err(ArchiveError::Cancelled) => Outcome::ok(""),
                Err(other) => Outcome::err(Message::key(MessageKey::OutcomeExtractErr).text(file_name(&arch)).text(other.to_string()).to_string()),
            }
        });
    }

    fn create_item(
        mut self: Pin<&mut Self>,
        dir: &QString,
        name: &QString,
        is_dir: bool,
    ) -> QString {
        let name = match validate_name(&name.to_string()) {
            Ok(n) => n,
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e));
                return QString::default();
            }
        };
        if dir.to_string().starts_with("mtp:") {
            let parent = dir.to_string();
            self.spawn_op("mtp-create", Message::key(MessageKey::OpMtpCreating).text(name.clone()).to_string(), move |op| {
                let result = if is_dir {
                    crate::mtp_ops::mkdir(&parent, &name).map(|path| vec![path])
                } else {
                    // Use a private, uniquely created staging directory for an empty file upload.
                    let unique = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos();
                    let stage = std::env::temp_dir().join(format!("loaf-mtp-empty-{}-{}", std::process::id(), unique));
                    let mut owned = false;
                    let result = (|| -> Result<Vec<String>, String> {
                        use std::os::unix::fs::DirBuilderExt;
                        std::fs::DirBuilder::new().mode(0o700).create(&stage).map_err(|e| e.to_string())?;
                        owned = true;
                        let local = stage.join(&name);
                        std::fs::OpenOptions::new().write(true).create_new(true).open(&local).map_err(|e| e.to_string())?;
                        crate::mtp_ops::transfer(&[local.to_string_lossy().to_string()], &parent, "copy", op)
                    })();
                    if owned { let _ = std::fs::remove_dir_all(&stage); }
                    result
                };
                let mut outcome = match &result { Ok(_) => Outcome::ok(Message::key(MessageKey::OutcomeMtpCreated).to_string()), Err(error) => Outcome::err(error) };
                outcome.result = serde_json::json!({"mtp": true, "created": result.ok().unwrap_or_default()});
                outcome
            });
            return QString::default();
        }
        if let Some(rest) = dir.to_string().strip_prefix(crate::pane::ARCHIVE_SCHEME) {
            let (archive, inner) = crate::pane::split_archive_url(rest);
            let password = secret_get(&format!("archive:{}", archive.to_string_lossy()));
            self.edit_archive(archive.clone(), None, move |_stop| {
                crate::zipedit::create(&archive, inner.trim_matches('/'), &name, is_dir, &password)
                    .map(|_| None)
            });
            return QString::default();
        }
        let target = PathBuf::from(dir.to_string()).join(&name);
        if std::fs::symlink_metadata(&target).is_ok() {
            self.as_mut().notify(
                q("error"),
                q(&Message::key(MessageKey::NotifyAlreadyExists)
                    .text(name.clone())
                    .to_string()),
            );
            return QString::default();
        }
        let res = if is_dir {
            std::fs::create_dir(&target)
        } else {
            std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&target)
                .map(|_| ())
        };
        match res {
            Ok(()) => {
                self.as_mut().record_undo(UndoEntry {
                    label: if is_dir {
                        Message::key(MessageKey::UndoNewFolder)
                    } else {
                        Message::key(MessageKey::UndoNewFile)
                    },
                    action: UndoAction::Create(vec![target.clone()]),
                });
                q(&target.to_string_lossy())
            }
            Err(e) => {
                self.as_mut().notify(
                    q("error"),
                    q(&Message::key(MessageKey::NotifyCreateError)
                        .text(name.clone())
                        .text(e.to_string())
                        .to_string()),
                );
                QString::default()
            }
        }
    }

    pub fn create_folder(self: Pin<&mut Self>, dir: &QString, name: &QString) -> QString {
        self.create_item(dir, name, true)
    }

    pub fn create_file(self: Pin<&mut Self>, dir: &QString, name: &QString) -> QString {
        self.create_item(dir, name, false)
    }

    pub fn create_from_template(
        mut self: Pin<&mut Self>,
        template_path: &QString,
        dir: &QString,
    ) -> QString {
        let tpl = PathBuf::from(template_path.to_string());
        let target = fsops::unique_name(Path::new(&dir.to_string()), &file_name(&tpl));
        match fsops::copy_tree(&tpl, &target, &fsops::Silent) {
            Ok(()) => {
                // A new document should look new, not inherit the template's age.
                let _ = std::fs::File::options()
                    .write(true)
                    .open(&target)
                    .and_then(|f| f.set_modified(std::time::SystemTime::now()));
                self.as_mut().record_undo(UndoEntry {
                    label: Message::key(MessageKey::UndoNewDocument),
                    action: UndoAction::Create(vec![target.clone()]),
                });
                q(&target.to_string_lossy())
            }
            Err(e) => {
                self.as_mut().notify(q("error"), q(&e.to_string()));
                QString::default()
            }
        }
    }

    pub fn rename_item(mut self: Pin<&mut Self>, path: &QString, new_name: &QString) -> QString {
        if path.to_string().starts_with("mtp:") {
            let name = match validate_name(&new_name.to_string()) {
                Ok(name) => name,
                Err(error) => return q(&error),
            };
            let source = path.to_string();
            self.spawn_op("mtp-rename", Message::key(MessageKey::OpMtpRenaming).to_string(), move |_op| {
                let result = crate::mtp_ops::rename(&source, &name);
                let mut outcome = match &result { Ok(_) => Outcome::ok(Message::key(MessageKey::OutcomeMtpRenamed).to_string()), Err(error) => Outcome::err(error) };
                outcome.result = serde_json::json!({"mtp": true, "created": result.ok().into_iter().collect::<Vec<_>>()});
                outcome
            });
            return QString::default();
        }
        if let Some(rest) = path.to_string().strip_prefix(crate::pane::ARCHIVE_SCHEME) {
            return self.rename_in_archive(rest, &new_name.to_string());
        }
        let from = PathBuf::from(path.to_string());
        let name = match validate_name(&new_name.to_string()) {
            Ok(n) => n,
            Err(e) => return q(&e),
        };
        let Some(parent) = from.parent() else {
            return q(&Message::key(MessageKey::OutcomeRenameNoParent).to_string());
        };
        let to = parent.join(&name);
        if to == from {
            return QString::default();
        }
        let mut case_only = false;
        match std::fs::symlink_metadata(&to) {
            Ok(existing) => {
                // Case-only renames on case-insensitive drives hit the same file.
                case_only = std::fs::symlink_metadata(&from)
                    .map(|m| {
                        std::os::unix::fs::MetadataExt::ino(&m)
                            == std::os::unix::fs::MetadataExt::ino(&existing)
                    })
                    .unwrap_or(false);
                if !case_only {
                    return q(&Message::key(MessageKey::OutcomeRenameExists)
                        .text(name)
                        .to_string());
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return q(&e.to_string()),
        }
        let renamed = if case_only {
            std::fs::rename(&from, &to)
        } else {
            fsops::rename_noreplace(&from, &to)
        };
        match renamed {
            Ok(()) => {
                if xdg::starred().contains(&from) {
                    let _ = xdg::set_starred(&from, false);
                    let _ = xdg::set_starred(&to, true);
                }
                crate::custom_icons::moved(&from.to_string_lossy(), &to.to_string_lossy());
                self.as_mut().record_undo(UndoEntry {
                    label: Message::key(MessageKey::UndoRename),
                    action: UndoAction::Rename(vec![(from, to)]),
                });
                QString::default()
            }
            Err(e) => q(&e.to_string()),
        }
    }

    pub fn batch_rename(mut self: Pin<&mut Self>, renames_json: &QString) -> QString {
        #[derive(serde::Deserialize)]
        struct R {
            path: String,
            name: String,
        }
        let list: Vec<R> = match serde_json::from_str(&renames_json.to_string()) {
            Ok(l) => l,
            Err(_) => return q(&Message::key(MessageKey::OutcomeRenameInvalidList).to_string()),
        };
        let mut pairs = Vec::new();
        for r in &list {
            let from = PathBuf::from(&r.path);
            let name = match validate_name(&r.name) {
                Ok(n) => n,
                Err(e) => {
                    return q(&Message::key(MessageKey::OutcomeItemFailed)
                        .text(r.name.clone())
                        .text(e)
                        .to_string())
                }
            };
            let to = from.parent().unwrap_or(Path::new("/")).join(name);
            if to != from {
                pairs.push((from, to));
            }
        }
        match batch_rename_pairs(&pairs) {
            Ok(()) => {
                if !pairs.is_empty() {
                    let n = pairs.len();
                    self.as_mut().record_undo(UndoEntry {
                        label: Message::key(MessageKey::UndoRename),
                        action: UndoAction::Rename(pairs),
                    });
                    self.as_mut().notify(
                        q("undo"),
                        q(&Message::key(MessageKey::NotifyRenamed).count(n).to_string()),
                    );
                }
                QString::default()
            }
            Err(e) => q(&e),
        }
    }

    pub fn undo(self: Pin<&mut Self>) {
        self.undo_or_redo(true);
    }

    pub fn redo(self: Pin<&mut Self>) {
        self.undo_or_redo(false);
    }

    /// One undo/redo at a time: steps depend on each other ("rename a→b"
    /// then "move b→dir/b" must be reverted in order).
    fn undo_or_redo(mut self: Pin<&mut Self>, is_undo: bool) {
        if self.history_running {
            return;
        }
        let entry = if is_undo {
            self.as_mut().rust_mut().undo_stack.pop()
        } else {
            self.as_mut().rust_mut().redo_stack.pop()
        };
        let Some(entry) = entry else { return };
        self.as_mut().rust_mut().history_running = true;
        self.as_mut().sync_undo_props();
        let label = entry.label.clone();
        let (kind, doing_key, done_key, fail_key) = if is_undo {
            (
                "undo",
                MessageKey::NotifyUndoing,
                MessageKey::NotifyUndone,
                MessageKey::NotifyUndoFailed,
            )
        } else {
            (
                "redo",
                MessageKey::NotifyRedoing,
                MessageKey::NotifyRedone,
                MessageKey::NotifyRedoFailed,
            )
        };
        let doing = Message::key(doing_key).nested(label.clone()).to_string();
        self.spawn_op(kind, doing, move |op| {
            let p = if is_undo {
                invert(&entry.action, op)
            } else {
                replay(&entry.action, op)
            };
            let mut o = match &p.error {
                None => Outcome::ok(Message::key(done_key).nested(label.clone()).to_string()),
                Some(e) => Outcome::err(
                    Message::key(fail_key)
                        .nested(label.clone())
                        .text(e.clone())
                        .to_string(),
                ),
            };
            o.undo = p.reverse.map(|a| UndoEntry {
                label: label.clone(),
                action: a,
            });
            o.requeue = p.rest.map(|a| UndoEntry {
                label: label.clone(),
                action: a,
            });
            o.is_undo = is_undo;
            o.is_redo = !is_undo;
            o
        });
    }

    pub fn is_cloudflared_installed(&self) -> bool {
        share::is_cloudflared_installed()
    }

    pub fn install_cloudflared(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        share::ensure_cloudflared_installed(Box::new(move |ok, msg| {
            let _ = thread.queue(move |mut core| {
                core.as_mut().set_cloudflared_ready(ok);
                core.as_mut().cloudflared_status_changed(ok);
                if ok {
                    core.as_mut().notify(
                        q("info"),
                        q(&Message::key(MessageKey::NotifyCloudflaredInstalled).to_string()),
                    );
                } else if !msg.is_empty() {
                    core.as_mut().notify(
                        q("error"),
                        q(&Message::key(MessageKey::NotifyCloudflaredInstallFailed)
                            .text(msg.clone())
                            .to_string()),
                    );
                }
            });
        }));
    }

    pub fn start_share(self: Pin<&mut Self>, paths_json: &QString) {
        let paths = parse_paths(paths_json);
        if paths.is_empty() {
            return;
        }
        let compress_folders = !matches!(
            self.get_setting(&q("shareCompressFolders"))
                .to_string()
                .as_str(),
            "false"
        );
        let compress_files = matches!(
            self.get_setting(&q("shareCompressFiles"))
                .to_string()
                .as_str(),
            "true"
        );
        let format = match self
            .get_setting(&q("shareCompressFormat"))
            .to_string()
            .as_str()
        {
            "7z" => "7z".to_string(),
            "tar.gz" => "tar.gz".to_string(),
            _ => "zip".to_string(),
        };
        let password = self.get_setting(&q("sharePassword")).to_string();
        let expiration_hours = self
            .get_setting(&q("shareExpirationHours"))
            .to_string()
            .parse::<u32>()
            .unwrap_or(24);
        let throttle_kbps = self
            .get_setting(&q("shareThrottleKbps"))
            .to_string()
            .parse::<u32>()
            .unwrap_or(0);

        let params = share::CreateShareParams {
            paths,
            compress_folders,
            compress_files,
            format,
            password,
            expiration_hours,
            throttle_kbps,
        };

        let thread = self.qt_thread();
        share::start_share_pipeline(params, move |event| {
            let _ = thread.queue(move |mut core| match event {
                share::ShareEvent::Ready { share_id, url } => {
                    core.as_mut().share_link_ready(q(&share_id), q(&url));
                }
                share::ShareEvent::Changed { share_id } => {
                    core.as_mut().share_links_changed(q(&share_id));
                }
                share::ShareEvent::Error { message } => {
                    core.as_mut().share_link_error(q(&message));
                }
            });
        });
    }

    pub fn set_share_colors(&self, json: &QString) {
        crate::share_server::set_theme(&json.to_string());
    }

    pub fn list_shares_json(&self) -> QString {
        q(&share::get_manager().list_shares_json())
    }

    /// Why a share has no internet link (a Rust message key, or empty).
    pub fn share_error(&self, share_id: &QString) -> QString {
        q(&share::get_manager().error_of(&share_id.to_string()))
    }

    /// Links of one share, each with a QR matrix for the share dialog.
    pub fn share_links_json(&self, share_id: &QString) -> QString {
        let links = share::get_manager().links_of(&share_id.to_string());
        let out: Vec<serde_json::Value> = links
            .iter()
            .map(|l| {
                serde_json::json!({
                    "label": l.label,
                    "kind": l.kind,
                    "url": l.url,
                    "qr": crate::qr::matrix_json(&l.url),
                })
            })
            .collect();
        q(&serde_json::Value::Array(out).to_string())
    }

    pub fn stop_share(self: Pin<&mut Self>, share_id: &QString) -> bool {
        share::get_manager().stop_share(&share_id.to_string())
    }

    pub fn remove_share(self: Pin<&mut Self>, share_id: &QString) -> bool {
        share::get_manager().remove_share(&share_id.to_string())
    }

    pub fn localsend_discover(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let devices = crate::localsend::discover(std::time::Duration::from_secs(3));
            let json = crate::localsend::devices_json(&devices);
            let _ = thread.queue(move |mut core| core.as_mut().localsend_devices_ready(q(&json)));
        });
    }

    pub fn localsend_find(self: Pin<&mut Self>, input: &QString) {
        let input = input.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let (json, error) = match crate::localsend::find_device(&input) {
                Ok(device) => {
                    let list = crate::localsend::devices_json(std::slice::from_ref(&device));
                    let one = serde_json::from_str::<serde_json::Value>(&list)
                        .ok()
                        .and_then(|v| v.get(0).cloned())
                        .unwrap_or_default();
                    (one.to_string(), String::new())
                }
                Err(e) => (String::new(), e),
            };
            let _ = thread
                .queue(move |mut core| core.as_mut().localsend_device_found(q(&json), q(&error)));
        });
    }

    pub fn localsend_send(
        self: Pin<&mut Self>,
        device_id: &QString,
        name: &QString,
        paths_json: &QString,
        pin: &QString,
    ) {
        use crate::localsend::SendError;
        let id = device_id.to_string();
        let name = name.to_string();
        let paths_json = paths_json.to_string();
        let pin = pin.to_string();
        let paths: Vec<String> = serde_json::from_str::<Vec<String>>(&paths_json)
            .unwrap_or_default()
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect();
        let title = format!("Sending to {name}");
        self.spawn_op("send", title, move |op| {
            op.total
                .store(crate::localsend::total_bytes(&paths), Ordering::Relaxed);
            *util::lock(&op.current) = format!("Waiting for {name} to accept");
            op.publish_soon();
            let pin_arg = (!pin.is_empty()).then_some(pin.as_str());
            match crate::localsend::send_files(&id, &paths, pin_arg, op) {
                Ok(1) => Outcome::ok(format!("Sent 1 file to {name}")),
                Ok(n) => Outcome::ok(format!("Sent {n} files to {name}")),
                Err(e @ (SendError::PinNeeded | SendError::PinWrong)) => {
                    let wrong = e == SendError::PinWrong;
                    let _ = op.thread.queue(move |mut core| {
                        core.as_mut()
                            .localsend_pin_needed(q(&id), q(&name), q(&paths_json), wrong)
                    });
                    Outcome::ok("")
                }
                Err(SendError::Cancelled) => Outcome::ok(""),
                Err(e) => Outcome::err(e.to_string()),
            }
        });
    }

    pub fn cloud_providers_json(&self) -> QString {
        q(&crate::accounts::providers_json())
    }

    pub fn cloud_accounts(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let json = crate::accounts::accounts_json();
            let _ = thread.queue(move |mut core| core.as_mut().cloud_accounts_ready(q(&json)));
        });
    }

    pub fn cloud_add(self: Pin<&mut Self>, provider: &QString, fields_json: &QString) {
        let provider = provider.to_string();
        let fields: serde_json::Value =
            serde_json::from_str(&fields_json.to_string()).unwrap_or_default();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let oauth = crate::accounts::provider(&provider).is_some_and(|p| p.oauth);
            let client = crate::accounts::client_from(&fields);
            let token = fields
                .get("token")
                .and_then(|t| t.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let result = if oauth && !token.is_empty() {
                crate::accounts::add_with_token(&provider, &token, client)
            } else if oauth {
                let url_thread = thread.clone();
                crate::accounts::add_oauth(&provider, client, move |url| {
                    let _ =
                        url_thread.queue(move |mut core| core.as_mut().cloud_sign_in_url(q(&url)));
                })
            } else {
                crate::accounts::add_with_fields(&provider, &fields)
            };
            let json = crate::accounts::accounts_json();
            let _ = thread.queue(move |mut core| {
                let (name, error) = match result {
                    Ok(name) => (name, String::new()),
                    Err(e) => (String::new(), e),
                };
                core.as_mut().cloud_add_done(q(&name), q(&error));
                core.as_mut().cloud_accounts_ready(q(&json));
                core.as_mut().load_drives();
            });
        });
    }

    pub fn cloud_add_in_terminal(self: Pin<&mut Self>, provider: &QString) -> QString {
        crate::accounts::cancel_sign_in();
        let result = crate::accounts::add_in_terminal(&provider.to_string());
        q(&serde_json::json!(match result {
            Ok(name) => serde_json::json!({ "name": name }),
            Err(e) => serde_json::json!({ "error": e }),
        })
        .to_string())
    }

    pub fn cloud_cancel_add(self: Pin<&mut Self>) {
        crate::accounts::cancel_sign_in();
    }

    pub fn cloud_remove(self: Pin<&mut Self>, source: &QString, id: &QString) {
        let source = source.to_string();
        let id = id.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let result = match source.as_str() {
                "rclone" => crate::accounts::delete(&id),
                "gnome" => crate::accounts::remove_gnome_account(&id),
                _ => Err("Unknown account".to_string()),
            };
            let json = crate::accounts::accounts_json();
            let _ = thread.queue(move |mut core| {
                if let Err(e) = result {
                    core.as_mut().notify(q("error"), q(&e));
                }
                core.as_mut().cloud_accounts_ready(q(&json));
                core.as_mut().load_drives();
            });
        });
    }

    pub fn cloud_open_gnome_settings(mut self: Pin<&mut Self>) {
        if let Err(e) = crate::accounts::open_gnome_settings() {
            self.as_mut().notify(q("error"), q(&e));
        }
    }

    pub fn cloud_open_gnome(self: Pin<&mut Self>, uri: &QString) {
        let uri = uri.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let (path, error) = match crate::accounts::mount_gnome_files(&uri) {
                Ok(p) => (p, String::new()),
                Err(e) => (String::new(), e),
            };
            let _ = thread.queue(move |mut core| core.as_mut().cloud_opened(q(&path), q(&error)));
        });
    }

    pub fn git_status(self: Pin<&mut Self>, path: &QString) {
        let path = path.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let json = crate::git::status_json(&path).to_string();
            let _ =
                thread.queue(move |mut core| core.as_mut().git_status_ready(q(&path), q(&json)));
        });
    }

    /// Clones a repository into a new folder inside `dest`.
    pub fn git_clone(self: Pin<&mut Self>, url: &QString, dest: &QString) {
        let url = url.to_string();
        let dest = dest.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let result = crate::git::clone(&url, &dest);
            let _ = thread.queue(move |mut core| match result {
                Ok(path) => {
                    let name = Path::new(&path)
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .unwrap_or(path);
                    core.as_mut()
                        .notify(q("info"), q(&format!("Cloned {name}")));
                }
                Err(e) => core.as_mut().notify(q("error"), q(&e)),
            });
        });
    }

    /// Fetch, pull (fast-forward only) or push the repository holding `path`.
    pub fn git_sync(self: Pin<&mut Self>, path: &QString, action: &QString) {
        let path = path.to_string();
        let action = action.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let result = crate::git::sync(&path, &action);
            let json = crate::git::status_json(&path).to_string();
            let _ = thread.queue(move |mut core| {
                match result {
                    Ok(_) => {
                        let done = match action.as_str() {
                            "fetch" => "Fetched",
                            "pull" => "Pulled",
                            "publish" => "Branch published",
                            _ => "Pushed",
                        };
                        core.as_mut().notify(q("info"), q(done));
                    }
                    Err(e) => core.as_mut().notify(q("error"), q(&e)),
                }
                core.as_mut().git_status_ready(q(&path), q(&json));
            });
        });
    }

    pub fn rclone_installed(&self) -> bool {
        util::which("rclone").is_some()
    }

    pub fn syncthing_installed(&self) -> bool {
        crate::syncthing::installed()
    }

    pub fn qr_matrix_json(&self, text: &QString) -> QString {
        q(&crate::qr::matrix_json(&text.to_string()).to_string())
    }

    pub fn syncthing_overview(self: Pin<&mut Self>) {
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let json = crate::syncthing::overview_json().to_string();
            let _ = thread.queue(move |mut core| core.as_mut().syncthing_overview_ready(q(&json)));
        });
    }

    pub fn syncthing_manage(self: Pin<&mut Self>, action: &QString, args_json: &QString) {
        let action = action.to_string();
        let args: serde_json::Value =
            serde_json::from_str(&args_json.to_string()).unwrap_or_default();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            use crate::syncthing as st;
            let s = |k: &str| {
                args.get(k)
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string()
            };
            let list = |k: &str| -> Vec<String> {
                args.get(k)
                    .and_then(|v| v.as_array())
                    .map(|a| {
                        a.iter()
                            .filter_map(|x| x.as_str().map(str::to_string))
                            .collect()
                    })
                    .unwrap_or_default()
            };
            let (result, done) = match action.as_str() {
                "add_folder" => {
                    let id = s("id");
                    (
                        st::add_folder(
                            &s("path"),
                            &s("label"),
                            &list("devices"),
                            (!id.is_empty()).then_some(id.as_str()),
                        ),
                        "Folder added to Syncthing",
                    )
                }
                "remove_folder" => (
                    st::remove_folder(&s("id")),
                    "Stopped syncing; the files are still there",
                ),
                "folder_devices" => (st::set_folder_devices(&s("id"), &list("devices")), ""),
                "pause_folder" => (st::set_paused(&s("id"), true), ""),
                "resume_folder" => (st::set_paused(&s("id"), false), ""),
                "rescan" => (st::rescan(&s("id")), ""),
                "add_device" => (st::add_device(&s("id"), &s("name")), "Device added"),
                "remove_device" => (st::remove_device(&s("id")), ""),
                "dismiss_device" => (st::dismiss_pending(&s("id"), None), ""),
                "dismiss_folder" => (st::dismiss_pending(&s("device"), Some(&s("id"))), ""),
                "start" => (st::start(), ""),
                other => (Err(format!("Unknown Syncthing action: {other}")), ""),
            };
            if action == "start" {
                // Give it a moment to come up before asking again.
                std::thread::sleep(std::time::Duration::from_secs(3));
            }
            let json = st::overview_json().to_string();
            let _ = thread.queue(move |mut core| {
                let error = result.as_ref().err().cloned().unwrap_or_default();
                match result {
                    Ok(()) if !done.is_empty() => core.as_mut().notify(q("info"), q(done)),
                    Ok(()) => {}
                    Err(e) => core.as_mut().notify(q("error"), q(&e)),
                }
                core.as_mut().syncthing_action_done(q(&action), q(&error));
                core.as_mut().syncthing_overview_ready(q(&json));
            });
        });
    }

    pub fn syncthing_status(self: Pin<&mut Self>, path: &QString) {
        let path = path.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let json = crate::syncthing::status_json(&path).to_string();
            let _ = thread
                .queue(move |mut core| core.as_mut().syncthing_status_ready(q(&path), q(&json)));
        });
    }

    pub fn syncthing_rescan(self: Pin<&mut Self>, folder_id: &QString, path: &QString) {
        let id = folder_id.to_string();
        self.syncthing_action(path, move || crate::syncthing::rescan(&id));
    }

    pub fn syncthing_set_paused(
        self: Pin<&mut Self>,
        folder_id: &QString,
        paused: bool,
        path: &QString,
    ) {
        let id = folder_id.to_string();
        self.syncthing_action(path, move || crate::syncthing::set_paused(&id, paused));
    }

    /// Runs a Syncthing request off the UI thread, then refreshes the state
    /// shown for `path`, or reports why it failed.
    fn syncthing_action(
        self: Pin<&mut Self>,
        path: &QString,
        action: impl FnOnce() -> Result<(), String> + Send + 'static,
    ) {
        let path = path.to_string();
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let result = action();
            let json = crate::syncthing::status_json(&path).to_string();
            let _ = thread.queue(move |mut core| {
                if let Err(error) = result {
                    core.as_mut().notify(q("error"), q(&error));
                }
                core.as_mut().syncthing_status_ready(q(&path), q(&json));
            });
        });
    }

    pub fn share_to_kdeconnect(self: Pin<&mut Self>, device_id: &QString, paths_json: &QString) {
        self.share_to_device(&q("kdeconnect"), device_id, paths_json);
    }

    pub fn share_to_device(
        mut self: Pin<&mut Self>,
        provider: &QString,
        device_id: &QString,
        paths_json: &QString,
    ) {
        let provider = provider.to_string();
        let id = device_id.to_string();
        let paths: Vec<String> = serde_json::from_str::<Vec<String>>(&paths_json.to_string())
            .unwrap_or_default()
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect();
        if paths.is_empty() {
            self.as_mut().notify(q("error"), q("No files to share"));
            return;
        }
        let provider_name = match provider.as_str() {
            "nectarlink" => "NectarLink",
            "kdeconnect" => "KDE Connect",
            "localsend" => "LocalSend",
            _ => "device",
        };
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            // LocalSend says how many files went, folders opened up.
            // "auto": the drive entry's connections, best first, until one works.
            let routes: Vec<(String, String)> = if provider == "auto" {
                crate::drives::list()
                    .into_iter()
                    .find(|d| d.device == id)
                    .map(|d| d.routes)
                    .unwrap_or_default()
            } else {
                vec![(provider.clone(), id.clone())]
            };
            let mut used = provider.clone();
            let mut result = Err("This device can't receive files".to_string());
            for (route, route_id) in &routes {
                result = send_via(route, route_id, &paths);
                used = route.clone();
                if result.is_ok() {
                    break;
                }
            }
            let provider_name = match used.as_str() {
                "nectarlink" => "NectarLink",
                "kdeconnect" => "KDE Connect",
                "localsend" => "LocalSend",
                "adb" => "USB",
                _ => provider_name,
            };
            let provider = used;
            let _ = thread.queue(move |mut core| match result {
                Ok(n) => {
                    let what = if provider == "localsend" {
                        "file"
                    } else {
                        "item"
                    };
                    let msg = if n == 1 {
                        format!("Sent 1 {what} with {provider_name}")
                    } else {
                        format!("Sent {n} {what}s with {provider_name}")
                    };
                    core.as_mut().notify(q("info"), q(&msg));
                }
                Err(e) => {
                    core.as_mut().notify(q("error"), q(&e));
                }
            });
        });
    }
}

/// Sends `paths` over one connection. Ok holds how many items went (LocalSend
/// counts the files inside folders).
fn send_via(provider: &str, id: &str, paths: &[String]) -> Result<usize, String> {
    match provider {
        "kdeconnect" => crate::kdeconnect::share_files(id, paths).map(|_| paths.len()),
        "nectarlink" => crate::nectarlink::send_files(id, paths).map(|_| paths.len()),
        "localsend" => crate::localsend::send_files(id, paths, None, &crate::fsops::Silent)
            .map_err(|e| e.to_string()),
        "adb" => crate::adb::send_files(id, paths).map(|_| paths.len()),
        _ => Err(format!("Unknown device provider: {provider}")),
    }
}

/// Completes the folder name being typed at the end of `text`.
pub fn complete_path(text: &str, show_hidden: bool) -> String {
    let expanded = if text == "~" {
        format!("{}/", util::home().to_string_lossy())
    } else if let Some(rest) = text.strip_prefix("~/") {
        format!("{}/{}", util::home().to_string_lossy(), rest)
    } else {
        text.to_string()
    };
    let (dir, prefix) = match expanded.rfind('/') {
        Some(i) => (&expanded[..=i], &expanded[i + 1..]),
        None => return text.to_string(),
    };
    let Ok(rd) = std::fs::read_dir(dir) else {
        return text.to_string();
    };
    let lower = prefix.to_lowercase();
    let mut names: Vec<String> = rd
        .flatten()
        .filter(|e| e.path().is_dir())
        .map(|e| e.file_name().to_string_lossy().to_string())
        .filter(|n| {
            (show_hidden || !n.starts_with('.') || prefix.starts_with('.'))
                && n.to_lowercase().starts_with(&lower)
        })
        .collect();
    names.sort();
    match names.len() {
        0 => text.to_string(),
        1 => format!("{}{}/", dir, names[0]),
        _ => {
            // Longest common prefix (case-insensitive match, keep first's case).
            let first: Vec<char> = names[0].chars().collect();
            let mut len = first.len();
            for n in &names[1..] {
                let c: Vec<char> = n.chars().collect();
                len = len.min(c.len());
                for i in 0..len {
                    if first[i].to_lowercase().ne(c[i].to_lowercase()) {
                        len = i;
                        break;
                    }
                }
            }
            let common: String = first[..len.max(prefix.chars().count()).min(first.len())]
                .iter()
                .collect();
            format!("{}{}", dir, common)
        }
    }
}

/// Inode and length of a file.
fn stamp(path: &Path) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    std::fs::metadata(path).ok().map(|m| (m.ino(), m.len()))
}

fn moved_outcome(target: &Path, items: Vec<PathBuf>, result: Result<(), ArchiveError>) -> Outcome {
    match result {
        Ok(()) => {
            let mut o = Outcome::ok(
                Message::key(MessageKey::OutcomeCreatedArchive)
                    .text(file_name(target))
                    .to_string(),
            );
            o.result = serde_json::json!({"created": [target.to_string_lossy()]});
            // A resumed undo has no items of its own to undo.
            o.undo = stamp(target)
                .filter(|_| !items.is_empty())
                .map(|stamp| UndoEntry {
                    label: Message::key(MessageKey::UndoCompress),
                    action: UndoAction::Zipped {
                        archive: target.to_path_buf(),
                        stamp,
                        items,
                        password: String::new(),
                    },
                });
            o
        }
        Err(ArchiveError::Cancelled) => Outcome::ok(""),
        Err(e) => Outcome::err(
            Message::key(MessageKey::OutcomeArchiveCreateErr)
                .text(e.to_string())
                .to_string(),
        ),
    }
}

/// Extracts into a private staging folder next to the archive, then moves
/// the result into place under free names, so nothing that already exists
/// is ever overwritten and a failed run leaves nothing behind.
///
/// * into_subfolder: a single top-level folder is used as is (no
///   "demo/demo" nesting); several entries get a folder named after the
///   archive.
/// * otherwise every top-level entry lands next to the archive.
fn extract_safely(
    arch: &Path,
    parent: &Path,
    into_subfolder: bool,
    pass: &str,
    tag: u64,
    cancelled: &dyn Fn() -> bool,
) -> Result<(Vec<PathBuf>, Option<String>), ArchiveError> {
    let staging = parent.join(format!(".loaf-extract-{}-{}", std::process::id(), tag));
    let result = archive::extract(arch, &staging, pass, cancelled);
    if let Err(e) = result {
        let _ = fsops::remove_tree(&staging);
        return Err(e);
    }
    let entries: Vec<PathBuf> = std::fs::read_dir(&staging)
        .map(|r| r.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    let mut created = Vec::new();
    let mut failed: Option<String> = None;
    let mut place = |from: &Path, name: &str| match fsops::place_unique(from, parent, name) {
        Ok(to) => created.push(to),
        Err(e) => {
            failed.get_or_insert(
                Message::key(MessageKey::OutcomeItemFailed)
                    .text(name.to_string())
                    .text(e.to_string())
                    .to_string(),
            );
        }
    };
    if into_subfolder && !(entries.len() == 1 && entries[0].is_dir()) {
        // Several entries (or one file): wrap them in a folder.
        place(&staging, &archive::base_name(arch));
    } else {
        // Keep going after a failure so everything that did land is
        // reported and can be undone.
        for e in &entries {
            place(e, &file_name(e));
        }
    }
    let _ = fsops::remove_tree(&staging);
    if let Err(e) = fsops::sync_filesystem(parent) {
        failed.get_or_insert(
            Message::key(MessageKey::OutcomeItemFailed)
                .text(file_name(parent))
                .text(e.to_string())
                .to_string(),
        );
    }
    Ok((created, failed))
}

/// Watches an opened member and writes it back into the archive when the
/// program it was opened with saves it.
fn save_back(thread: cxx_qt::CxxQtThread<qobject::LoafCore>, record: PathBuf) {
    // One watcher per copy, across windows too.
    let Some(lock) = inplace::lock(&record) else {
        return;
    };
    std::thread::spawn(move || {
        let _lock = lock;
        let mut previous = None;
        let mut tried = None;
        while let Some(saved) = opened::Opened::load(&record) {
            let archive = saved.archive;
            // Gone or on a drive that left: picked up again later.
            if !archive.is_file() {
                break;
            }
            let current = opened::stamp(&saved.local);
            // Wait until a save has stopped changing the file.
            let settled = current.is_some() && current == previous;
            previous = current;
            std::thread::sleep(std::time::Duration::from_secs(1));
            if !settled || current == Some(saved.stamp) || current == tried {
                continue;
            }
            tried = current;
            let password = secret_get(&format!("archive:{}", archive.to_string_lossy()));
            let (kind, message) = match opened::sync(&record, &password) {
                Ok(opened::Synced::Unchanged) => continue,
                Ok(opened::Synced::Written) => (
                    "info",
                    Message::key(MessageKey::OutcomeArchiveUpdated).text(file_name(&archive)),
                ),
                Ok(opened::Synced::Aside(path)) => (
                    "error",
                    Message::key(MessageKey::OutcomeArchiveEditAside)
                        .text(file_name(&archive))
                        .text(file_name(&path)),
                ),
                Err(e) => (
                    "error",
                    Message::key(MessageKey::OutcomeArchiveUpdateErr)
                        .text(file_name(&archive))
                        .text(e.to_string()),
                ),
            };
            let message = message.to_string();
            let _ = thread.queue(move |mut core| {
                core.as_mut().notify(q(kind), q(&message));
                core.operation_finished(q("archive-edit"), kind == "info", q("null"));
            });
        }
    });
}

/// The archive and member paths behind `archive://` URLs from one listing.
fn picked_members(urls: &[String]) -> Option<(PathBuf, Vec<String>)> {
    let mut picked = urls
        .iter()
        .filter_map(|u| u.strip_prefix(crate::pane::ARCHIVE_SCHEME))
        .map(crate::pane::split_archive_url)
        .filter(|(_, member)| !member.is_empty())
        .peekable();
    let archive = picked.peek()?.0.clone();
    let members = picked
        .filter(|(file, _)| *file == archive)
        .map(|(_, member)| member)
        .collect();
    Some((archive, members))
}

/// Extracts `members` next to the archive, each under its own name, without
/// the folders that led to it. The archive is left as it is.
fn extract_picked(
    arch: &Path,
    members: &[String],
    pass: &str,
    tag: u64,
    cancelled: &dyn Fn() -> bool,
) -> Result<(Vec<PathBuf>, Option<String>), ArchiveError> {
    // Nothing may name a place outside the staging folder.
    let relative = members
        .iter()
        .map(|m| crate::zipfile::safe_relative(m))
        .collect::<Result<Vec<_>, _>>()?;
    let parent = arch.parent().unwrap_or(Path::new("/"));
    let staging = parent.join(format!(".loaf-extract-{}-{}", std::process::id(), tag));
    let result = archive::extract_members(arch, members, &staging, pass, cancelled);
    let inside = std::fs::canonicalize(&staging);
    let (Ok(()), Ok(inside)) = (&result, inside) else {
        let _ = fsops::remove_tree(&staging);
        return Err(result
            .err()
            .unwrap_or_else(|| ArchiveError::Failed(file_name(&staging))));
    };
    let mut created = Vec::new();
    let mut failed = None;
    for rel in relative {
        let from = staging.join(&rel);
        let name = file_name(&from);
        // A link in the archive must not lead the move to a file elsewhere.
        let placed = from
            .parent()
            .and_then(|p| std::fs::canonicalize(p).ok())
            .filter(|p| p.starts_with(&inside))
            .ok_or_else(|| std::io::Error::from(std::io::ErrorKind::NotFound))
            .and_then(|_| fsops::place_unique(&from, parent, &name));
        match placed {
            Ok(to) => created.push(to),
            Err(e) => {
                failed.get_or_insert(
                    Message::key(MessageKey::OutcomeItemFailed)
                        .text(name)
                        .text(e.to_string())
                        .to_string(),
                );
            }
        }
    }
    let _ = fsops::remove_tree(&staging);
    if let Err(e) = fsops::sync_filesystem(parent) {
        failed.get_or_insert(
            Message::key(MessageKey::OutcomeItemFailed)
                .text(file_name(parent))
                .text(e.to_string())
                .to_string(),
        );
    }
    Ok((created, failed))
}

/// Renames several items at once; swaps (a->b, b->a) work because every
/// item first moves to a temporary name.
pub fn batch_rename_pairs(pairs: &[(PathBuf, PathBuf)]) -> Result<(), String> {
    let sources: std::collections::HashSet<&PathBuf> = pairs.iter().map(|(f, _)| f).collect();
    let mut targets = std::collections::HashSet::new();
    for (_, to) in pairs {
        if !targets.insert(to) {
            return Err(Message::key(MessageKey::OutcomeRenameDuplicate)
                .text(file_name(to))
                .to_string());
        }
        match std::fs::symlink_metadata(to) {
            Ok(_) if !sources.contains(to) => {
                return Err(Message::key(MessageKey::OutcomeRenameExists)
                    .text(file_name(to))
                    .to_string());
            }
            Ok(_) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.to_string()),
        }
    }
    let mut staged: Vec<(PathBuf, PathBuf, PathBuf)> = Vec::new();
    for (i, (from, to)) in pairs.iter().enumerate() {
        let tmp = from.with_file_name(format!(".loaf-rename-{}-{}", std::process::id(), i));
        if let Err(e) = fsops::rename_noreplace(from, &tmp) {
            for (f, t, _) in staged.iter().rev() {
                let _ = fsops::rename_noreplace(t, f);
            }
            return Err(Message::key(MessageKey::OutcomeItemFailed)
                .text(file_name(from))
                .text(e.to_string())
                .to_string());
        }
        staged.push((from.clone(), tmp, to.clone()));
    }
    let mut finished: Vec<(PathBuf, PathBuf)> = Vec::new();
    for (from, tmp, to) in &staged {
        if let Err(e) = fsops::rename_noreplace(tmp, to) {
            // Roll everything back to the original names.
            for (f, t) in finished.iter().rev() {
                let _ = fsops::rename_noreplace(t, f);
            }
            for (f, t, _) in &staged {
                if t.exists() {
                    let _ = fsops::rename_noreplace(t, f);
                }
            }
            return Err(Message::key(MessageKey::OutcomeItemFailed)
                .text(file_name(from))
                .text(e.to_string())
                .to_string());
        }
        finished.push((from.clone(), to.clone()));
    }
    Ok(())
}

/// A successful move stays undoable even when it replaced an item: the moved
/// data can go back to its source. (The overwritten copy itself is gone.)
fn undoable_pair(mode: &str, overwrite: bool) -> bool {
    !overwrite || mode == "move"
}

/// Builds the undo entry that `finish_op` turns into `can_undo`. Kept pure so
/// a partially completed transfer is covered by unit tests.
fn transfer_undo(mode: &str, pairs: Vec<(PathBuf, PathBuf)>) -> Option<UndoEntry> {
    if pairs.is_empty() {
        return None;
    }
    let action = match mode {
        "move" => UndoAction::Move(pairs),
        "link" => UndoAction::Create(pairs.into_iter().map(|(_, t)| t).collect()),
        _ => UndoAction::Copy(pairs),
    };
    let label = match mode {
        "move" => Message::key(MessageKey::UndoMove),
        "link" => Message::key(MessageKey::UndoLink),
        _ => Message::key(MessageKey::UndoCopy),
    };
    Some(UndoEntry { label, action })
}

/// One item a transfer put in place, and the item it replaced, set aside.
struct Placed {
    from: PathBuf,
    to: PathBuf,
    old: Option<PathBuf>,
}

fn drop_replaced(placed: &mut [Placed]) {
    for p in placed {
        if let Some(old) = p.old.take() {
            fsops::drop_old(&p.to, &old);
        }
    }
}

/// Whether what is left to write still fits next to the items set aside.
fn room_for_rest(op: &Op, dest: &Path) -> bool {
    let left = op
        .total
        .load(Ordering::Relaxed)
        .saturating_sub(op.done.load(Ordering::Relaxed));
    match crate::drives::statvfs(&dest.to_string_lossy()) {
        Some((_, free)) => free > left + left / 20 + 64 * 1024 * 1024,
        None => false,
    }
}

fn not_put_back(path: &Path, e: std::io::Error) -> Message {
    Message::key(MessageKey::OutcomeItemFailed)
        .text(file_name(path))
        .text(e.to_string())
}

/// Puts back what a transfer did, last item first. Returns what went wrong.
fn take_back_transfer(placed: &[Placed], mode: &str, mon: &dyn Monitor) -> Vec<Message> {
    let mut errors = Vec::new();
    for p in placed.iter().rev() {
        let gone = if mode == "move" {
            fsops::move_path(&p.to, &p.from, mon)
        } else {
            fsops::remove_tree(&p.to)
        };
        let back = gone.and_then(|()| match &p.old {
            Some(old) => fsops::rename_noreplace(old, &p.to),
            None => Ok(()),
        });
        if let Err(e) = back {
            errors.push(not_put_back(&p.to, e));
        }
    }
    errors
}

/// Puts back what a finished or stopped operation did. Unlike `invert`, new
/// items are removed for good: they only hold what the operation just wrote.
fn take_back(action: &UndoAction, mon: &dyn Monitor) -> Vec<Message> {
    let mut errors = Vec::new();
    let mut note = |path: &Path, result: std::io::Result<()>| {
        if let Err(e) = result {
            errors.push(not_put_back(path, e));
        }
    };
    match action {
        UndoAction::Create(paths) => {
            for p in paths {
                note(p, fsops::remove_tree(p));
            }
        }
        UndoAction::Copy(pairs) => {
            for (_, to) in pairs {
                note(to, fsops::remove_tree(to));
            }
        }
        UndoAction::Move(pairs) | UndoAction::Rename(pairs) => {
            for (from, to) in pairs.iter().rev() {
                note(to, fsops::move_path(to, from, mon));
            }
        }
        UndoAction::Trash(items) => {
            for item in items {
                note(&item.original, trash::restore(item).map(|_| ()));
            }
        }
        UndoAction::Zipped {
            archive, password, ..
        } => {
            let back = unzip(archive, false, password, u64::MAX, mon);
            note(archive, back.map(|_| ()).map_err(std::io::Error::other));
        }
        UndoAction::ZipRename { archive, from, to } => {
            let back = zip_rename(archive, to, from);
            note(archive, back.map_err(std::io::Error::other));
        }
        UndoAction::ZipAdd { archive, names, .. } => {
            let back = crate::zipedit::remove(archive, names, &|| false);
            note(
                archive,
                back.map_err(|e| std::io::Error::other(e.to_string())),
            );
        }
        UndoAction::Unzipped {
            archive,
            entries,
            password,
            ..
        } => {
            let back = pack(archive, inplace::Sources::Entries(entries), password, mon);
            note(archive, back.map(|_| ()).map_err(std::io::Error::other));
        }
    }
    errors
}

fn reset_outcome(errors: Vec<Message>) -> Outcome {
    let mut o = if errors.is_empty() {
        Outcome::ok(Message::key(MessageKey::NotifyReset).to_string())
    } else {
        Outcome::err(
            Message::key(MessageKey::NotifyResetFailed)
                .nested(Message::list(errors))
                .to_string(),
        )
    };
    o.is_reset = true;
    o.result = serde_json::json!({"created": []});
    o
}

fn destination_version(meta: &std::fs::Metadata) -> String {
    use std::os::unix::fs::MetadataExt;
    format!(
        "{}:{}:{}:{}",
        meta.dev(),
        meta.ino(),
        meta.ctime(),
        meta.ctime_nsec()
    )
}

fn is_same_mtp_destination(src: &str, dest_loc: &crate::mtp::Location) -> bool {
    let Some(src_loc) = crate::mtp::Location::parse(src) else {
        return false;
    };
    if src_loc.is_root() {
        return false;
    }
    src_loc.parent().as_ref() == Some(dest_loc)
        || dest_loc
            .child(&src_loc.title())
            .is_some_and(|candidate| candidate == src_loc)
}

fn filter_mtp_move_sources(locations: Vec<String>, dest: &str, mode: &str) -> Vec<String> {
    if mode != "move" {
        return locations;
    }
    let Some(dest_loc) = crate::mtp::Location::parse(dest) else {
        return locations;
    };
    locations
        .into_iter()
        .filter(|src| !is_same_mtp_destination(src, &dest_loc))
        .collect()
}

fn lexically_normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for comp in path.components() {
        match comp {
            std::path::Component::CurDir => {}
            std::path::Component::ParentDir => {
                if matches!(
                    out.components().next_back(),
                    Some(std::path::Component::Normal(_))
                ) {
                    out.pop();
                } else if !out.has_root() {
                    out.push(comp);
                }
            }
            _ => out.push(comp),
        }
    }
    out
}

fn is_lexically_same_destination(raw_src: &Path, raw_dest_dir: &Path) -> bool {
    let src = lexically_normalize(raw_src);
    let dst = lexically_normalize(raw_dest_dir);
    let Some(name) = src.file_name() else {
        return false;
    };
    src == dst.join(name)
}

fn is_same_local_destination(raw_src: &Path, raw_dest_dir: &Path) -> bool {
    if is_lexically_same_destination(raw_src, raw_dest_dir) {
        return true;
    }
    let src = lexically_normalize(raw_src);
    if src.file_name().is_none() {
        return false;
    }
    let Some(src_parent) = src.parent() else {
        return false;
    };
    let Ok(canon_parent) = std::fs::canonicalize(src_parent) else {
        return false;
    };
    let Ok(canon_dest) = std::fs::canonicalize(raw_dest_dir) else {
        return false;
    };
    canon_parent == canon_dest
}

fn filter_local_move_sources(
    sources: Vec<PathBuf>,
    dest: &Path,
    mode: &str,
    canonical: bool,
) -> Vec<PathBuf> {
    if mode != "move" {
        return sources;
    }
    sources
        .into_iter()
        .filter(|src| {
            if canonical {
                !is_same_local_destination(src, dest)
            } else {
                !is_lexically_same_destination(src, dest)
            }
        })
        .collect()
}

fn encode_path_list(paths: &[PathBuf]) -> String {
    let raw: Vec<String> = paths
        .iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    serde_json::to_string(&raw).unwrap_or_else(|_| "[]".into())
}

fn compute_conflicts(sources: &[PathBuf], dest: &Path) -> Vec<serde_json::Value> {
    let dest = lexically_normalize(dest);
    let mut out = Vec::new();
    for raw_src in sources {
        let src = lexically_normalize(raw_src);
        if is_same_local_destination(&src, &dest) {
            continue; // same folder: becomes a duplicate on copy or a no-op on move, not a conflict
        }
        let Some(name) = src.file_name() else {
            continue;
        };
        let target = dest.join(name);
        // Only a confirmed absence means there is no conflict. A denied
        // stat must be surfaced, never mistaken for a free name.
        let (dmeta, dest_error) = match std::fs::symlink_metadata(&target) {
            Ok(m) => (Some(m), None),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => (None, Some(e.to_string())),
        };
        let smeta = std::fs::symlink_metadata(&src).ok();
        let mtime = |m: &std::fs::Metadata| std::os::unix::fs::MetadataExt::mtime(m);
        out.push(serde_json::json!({
            "name": name.to_string_lossy(),
            "src_path": src.to_string_lossy(),
            "dest_path": target.to_string_lossy(),
            "dest_version": dmeta.as_ref().map(destination_version).unwrap_or_default(),
            "src_size": smeta
                .as_ref()
                .map(|m| if m.is_dir() { "-".to_string() } else { util::format_size(m.len()) })
                .unwrap_or_default(),
            "dest_size": dmeta
                .as_ref()
                .map(|m| if m.is_dir() { "-".to_string() } else { util::format_size(m.len()) })
                .or(dest_error)
                .unwrap_or_default(),
            "src_modified": smeta.as_ref().map(mtime).unwrap_or_default(),
            "dest_modified": dmeta.as_ref().map(mtime).unwrap_or_default(),
            "is_dir": dmeta.as_ref().is_some_and(|m| m.is_dir()),
            "src_is_dir": smeta.map(|m| m.is_dir()).unwrap_or(false),
        }));
    }
    out
}

fn parse_resolutions(resolutions_json: &str) -> std::collections::HashMap<PathBuf, String> {
    serde_json::from_str::<std::collections::HashMap<String, String>>(resolutions_json)
        .unwrap_or_default()
        .into_iter()
        .map(|(path, resolution)| (PathBuf::from(path), resolution))
        .collect()
}

fn parse_approved_versions(reviewed_json: &str) -> std::collections::HashMap<PathBuf, String> {
    let mut approved = std::collections::HashMap::new();
    let Ok(items) = serde_json::from_str::<Vec<serde_json::Value>>(reviewed_json) else {
        return approved;
    };
    for item in items {
        let Some(dst) = item
            .get("dest_path")
            .or_else(|| item.get("dst"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
        else {
            continue;
        };
        let version = item
            .get("dest_version")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string();
        approved.insert(PathBuf::from(dst), version);
    }
    approved
}

fn destination_matches_approved(
    target: &Path,
    approved: &mut std::collections::HashMap<PathBuf, String>,
) -> bool {
    let Some(expected) = approved.remove(target) else {
        return false;
    };
    if expected.is_empty() {
        return false;
    }
    std::fs::symlink_metadata(target)
        .map(|meta| destination_version(&meta) == expected)
        .unwrap_or(false)
}

fn run_transfer(
    op: &Op,
    sources: Vec<PathBuf>,
    dest: PathBuf,
    mode: &str,
    res: &str,
    resolutions: Option<&std::collections::HashMap<PathBuf, String>>,
    reviewed_json: Option<&str>,
) -> Outcome {
    let dest = lexically_normalize(&dest);
    let sources = filter_local_move_sources(sources, &dest, mode, true);
    if mode == "move" && sources.is_empty() {
        return Outcome {
            silent: true,
            ..Outcome::ok(String::new())
        };
    }
    let mut approved = reviewed_json.map(parse_approved_versions);
    let (bytes, _) = if mode == "link" {
        (0, 0)
    } else {
        fsops::measure(&sources, op)
    };
    op.total.store(bytes.max(1), Ordering::Relaxed);
    let mut pairs: Vec<(PathBuf, PathBuf)> = Vec::new();
    let mut errors: Vec<Message> = Vec::new();
    let mut skipped = 0;
    let mut placed: Vec<Placed> = Vec::new();
    let mut planned: Vec<transfer::Item> = Vec::new();
    // Names promised to earlier items: not on disk yet, but not free.
    let mut promised: std::collections::HashSet<PathBuf> = Default::default();
    for raw_src in &sources {
        if op.cancelled() {
            break;
        }
        let src = lexically_normalize(raw_src);
        let name = file_name(&src);
        let same_dir = is_same_local_destination(&src, &dest);
        if mode == "move" && same_dir {
            continue;
        }
        if fsops::is_inside(&dest, &src) && mode != "link" {
            errors.push(Message::key(MessageKey::OutcomeInsideItself).text(name.clone()));
            continue;
        }
        let plain = dest.join(&name);
        let exists = match std::fs::symlink_metadata(&plain) {
            Ok(_) => true,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
            // A destination we cannot stat is a recorded error, not a free name.
            Err(e) => {
                errors.push(
                    Message::key(MessageKey::OutcomeItemFailed)
                        .text(name.clone())
                        .text(e.to_string()),
                );
                continue;
            }
        };
        let twice = promised.contains(&plain);
        let item_res = resolutions
            .and_then(|map| map.get(raw_src).or_else(|| map.get(&src)))
            .map(String::as_str)
            .unwrap_or(res);
        let (target, overwrite) = if twice || same_dir || (exists && item_res == "rename") {
            let free = fsops::unique_name_avoiding(&dest, &name, &|p| promised.contains(p));
            (free, false)
        } else if exists && item_res == "skip" {
            skipped += 1;
            continue;
        } else if exists && item_res == "overwrite" {
            if let Some(reviewed) = approved.as_mut() {
                // Another tab or process may have changed this path while the
                // conflict dialog was open.
                if !destination_matches_approved(&plain, reviewed) {
                    errors.push(
                        Message::key(MessageKey::OutcomeItemFailed)
                            .text(name.clone())
                            .text("Destination changed during review".to_string()),
                    );
                    skipped += 1;
                    continue;
                }
            }
            (plain, true)
        } else if exists {
            skipped += 1;
            continue;
        } else {
            (plain, false)
        };
        if mode != "link" {
            promised.insert(target.clone());
            planned.push(transfer::Item::new(src, target, overwrite));
            continue;
        }
        let result = if overwrite {
            fsops::replace_with_link(&src, &target).map(Some)
        } else {
            std::os::unix::fs::symlink(&src, &target).map(|()| None)
        };
        match result {
            Ok(old) => {
                if !overwrite || old.is_some() {
                    placed.push(Placed {
                        from: src.clone(),
                        to: target.clone(),
                        old,
                    });
                }
                if undoable_pair(mode, overwrite) {
                    pairs.push((src, target));
                }
            }
            Err(e) => errors.push(
                Message::key(MessageKey::OutcomeItemFailed)
                    .text(name.clone())
                    .text(e.to_string()),
            ),
        }
    }
    if !planned.is_empty() && !op.cancelled() {
        let moving = mode == "move";
        let run = transfer::start(
            &inplace::jobs_dir(),
            moving,
            &dest,
            planned,
            op,
            &mut |items| make_room(op, &dest, items),
        );
        match run {
            Ok(run) => collect_run(mode, run, &mut placed, &mut pairs, &mut errors),
            Err(e) => errors.push(
                Message::key(MessageKey::OutcomeItemFailed)
                    .text(file_name(&dest))
                    .text(e.to_string()),
            ),
        }
    }
    transfer_outcome(op, &dest, mode, &sources, placed, pairs, errors, skipped)
}

/// Replaced items take up space until the end. When the rest needs it, they
/// go and the operation can't be reset anymore.
fn make_room(op: &Op, dest: &Path, items: &mut [transfer::Item]) {
    if items.iter().any(|i| i.old.is_some()) && !room_for_rest(op, dest) && !op.close_reset() {
        transfer::drop_replaced(items);
    }
}

fn collect_run(
    mode: &str,
    run: transfer::Run,
    placed: &mut Vec<Placed>,
    pairs: &mut Vec<(PathBuf, PathBuf)>,
    errors: &mut Vec<Message>,
) {
    for i in run.items.iter().filter(|i| i.done) {
        if !i.overwrite || i.old.is_some() {
            placed.push(Placed {
                from: i.from.clone(),
                to: i.to.clone(),
                old: i.old.clone(),
            });
        }
    }
    pairs.extend(
        run.items
            .into_iter()
            .filter(|i| i.done && undoable_pair(mode, i.overwrite))
            .map(|i| (i.from, i.to)),
    );
    errors.extend(run.errors.into_iter().map(|(from, e)| {
        Message::key(MessageKey::OutcomeItemFailed)
            .text(file_name(&from))
            .text(e.to_string())
    }));
}

fn transfer_outcome(
    op: &Op,
    dest: &Path,
    mode: &str,
    sources: &[PathBuf],
    mut placed: Vec<Placed>,
    pairs: Vec<(PathBuf, PathBuf)>,
    mut errors: Vec<Message>,
    skipped: usize,
) -> Outcome {
    if mode != "link" && !pairs.is_empty() && needs_sync(dest) {
        *util::lock(&op.current) = Message::key(MessageKey::OpWritingDrive).to_string();
        op.publish_soon();
        if let Err(e) = fsops::sync_filesystem(dest) {
            errors.push(
                Message::key(MessageKey::OutcomeItemFailed)
                    .text(file_name(dest))
                    .text(e.to_string()),
            );
        }
    }
    if op.close_reset() {
        return reset_outcome(take_back_transfer(&placed, mode, &Resetting(op)));
    }
    drop_replaced(&mut placed);
    let created: Vec<String> = pairs
        .iter()
        .map(|(_, t)| t.to_string_lossy().to_string())
        .collect();
    let n = pairs.len();
    let verb_key = match mode {
        "move" => MessageKey::OutcomeVerbMoved,
        "link" => MessageKey::OutcomeVerbLinked,
        _ => MessageKey::OutcomeVerbCopied,
    };
    let mut o = if errors.is_empty() {
        Outcome::ok(transfer_success_message(mode, verb_key, n, skipped))
    } else {
        let err_count = errors.len();
        let list = Message::list(errors);
        Outcome::err(
            Message::key(MessageKey::OutcomeTransferFailed)
                .nested(Message::key(verb_key))
                .count(n)
                .count(err_count)
                .nested(list)
                .to_string(),
        )
    };
    o.undo = transfer_undo(mode, pairs);
    let src_list: Vec<String> = sources
        .iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    o.result = serde_json::json!({"created": created, "mode": mode, "sources": src_list});
    if mode == "move" && n == 0 && skipped == 0 && o.ok && !op.cancelled() {
        o.silent = true;
    }
    o
}

fn resume_transfer(op: &Op, job: inplace::Job, dest: &Path, mode: &str) -> Outcome {
    let sources: Vec<PathBuf> = match job.task() {
        inplace::Task::Transfer { items, .. } => items
            .iter()
            .map(|i| if i.from.exists() { &i.from } else { &i.to })
            .cloned()
            .collect(),
        _ => Vec::new(),
    };
    let (bytes, _) = fsops::measure(&sources, op);
    op.total.store(bytes.max(1), Ordering::Relaxed);
    let (mut placed, mut pairs, mut errors) = (Vec::new(), Vec::new(), Vec::new());
    match transfer::resume(job, op, &mut |items| make_room(op, dest, items)) {
        Ok(run) => collect_run(mode, run, &mut placed, &mut pairs, &mut errors),
        Err(e) => errors.push(
            Message::key(MessageKey::OutcomeItemFailed)
                .text(file_name(dest))
                .text(e.to_string()),
        ),
    }
    transfer_outcome(op, dest, mode, &sources, placed, pairs, errors, 0)
}

/// Result of undoing or redoing an action that may stop partway.
struct Partial {
    /// Reverses what was done (goes to the opposite stack).
    reverse: Option<UndoAction>,
    /// The part that was not processed (goes back onto the same stack).
    rest: Option<UndoAction>,
    error: Option<String>,
}

impl Partial {
    fn done(reverse: UndoAction) -> Self {
        Partial {
            reverse: Some(reverse),
            rest: None,
            error: None,
        }
    }
    fn stopped(reverse: Option<UndoAction>, rest: Option<UndoAction>, error: String) -> Self {
        Partial {
            reverse,
            rest,
            error: Some(error),
        }
    }
}

fn some_if<T>(v: Vec<T>, wrap: impl FnOnce(Vec<T>) -> UndoAction) -> Option<UndoAction> {
    if v.is_empty() {
        None
    } else {
        Some(wrap(v))
    }
}

/// Turns a zip back into files, freeing it on the way where the drive can.
/// Returns the top level paths and, for an in place run, every path's name.
fn unzip(
    archive: &Path,
    into_subfolder: bool,
    password: &str,
    tag: u64,
    mon: &dyn Monitor,
) -> Result<inplace::Extracted, String> {
    let stop = || {
        mon.wait_if_paused();
        mon.cancelled()
    };
    let dir = inplace::jobs_dir();
    let result = if inplace::has_job(&dir, archive) || inplace::can_extract(archive) {
        inplace::extract(&dir, archive, into_subfolder, password, &stop)
    } else {
        let parent = archive.parent().unwrap_or(Path::new("/"));
        extract_safely(archive, parent, into_subfolder, password, tag, &stop).and_then(
            |(paths, failed)| match failed {
                Some(e) => Err(ArchiveError::Failed(e)),
                None => {
                    std::fs::remove_file(archive)
                        .map_err(|e| ArchiveError::Failed(e.to_string()))?;
                    Ok(inplace::Extracted {
                        paths,
                        entries: Vec::new(),
                    })
                }
            },
        )
    };
    result.map_err(|e| history_error(archive, e.to_string()))
}

/// Moves files back into a zip. Returns its stamp.
fn pack(
    archive: &Path,
    sources: inplace::Sources,
    password: &str,
    mon: &dyn Monitor,
) -> Result<(u64, u64), String> {
    let stop = || {
        mon.wait_if_paused();
        mon.cancelled()
    };
    let parent = archive.parent().unwrap_or(Path::new("/"));
    if std::fs::symlink_metadata(archive).is_ok() {
        return Err(Message::key(MessageKey::OutcomeExistsAgain)
            .text(file_name(archive))
            .to_string());
    }
    inplace::compress(
        &inplace::jobs_dir(),
        archive,
        parent,
        sources,
        password,
        &stop,
    )
    .map_err(|e| history_error(archive, e.to_string()))?;
    stamp(archive).ok_or_else(|| history_error(archive, "missing".into()))
}

fn history_error(path: &Path, error: String) -> String {
    Message::key(MessageKey::OutcomeItemFailed)
        .text(file_name(path))
        .text(error)
        .to_string()
}

/// Undoes a `Zipped` or redoes an `Unzipped`, and the other way round.
fn swap_archive(action: &UndoAction, undoing: bool, op: &Op) -> Partial {
    let failed = |e: String| Partial::stopped(None, Some(action.clone()), e);
    match action {
        UndoAction::Zipped {
            archive,
            stamp: made,
            items,
            password,
        } => {
            if undoing {
                if stamp(archive) != Some(*made) {
                    return failed(history_error(archive, "changed since".into()));
                }
                match unzip(archive, false, password, op.id, op) {
                    Ok(out) => Partial::done(UndoAction::Zipped {
                        archive: archive.clone(),
                        stamp: *made,
                        items: out.paths,
                        password: password.clone(),
                    }),
                    Err(e) => failed(e),
                }
            } else {
                match pack(archive, inplace::Sources::Items(items), password, op) {
                    Ok(made) => Partial::done(UndoAction::Zipped {
                        archive: archive.clone(),
                        stamp: made,
                        items: items.clone(),
                        password: password.clone(),
                    }),
                    Err(e) => failed(e),
                }
            }
        }
        UndoAction::Unzipped {
            archive,
            stamp: made,
            into_subfolder,
            entries,
            password,
        } => {
            let next = |made, entries| UndoAction::Unzipped {
                archive: archive.clone(),
                stamp: made,
                into_subfolder: *into_subfolder,
                entries,
                password: password.clone(),
            };
            if undoing {
                match pack(archive, inplace::Sources::Entries(entries), password, op) {
                    Ok(made) => Partial::done(next(made, entries.clone())),
                    Err(e) => failed(e),
                }
            } else {
                if stamp(archive) != Some(*made) {
                    return failed(history_error(archive, "changed since".into()));
                }
                match unzip(archive, *into_subfolder, password, op.id, op) {
                    Ok(out) => Partial::done(next(*made, out.entries)),
                    Err(e) => failed(e),
                }
            }
        }
        _ => failed(String::new()),
    }
}

fn zip_rename(archive: &Path, from: &str, to: &str) -> Result<(), String> {
    let name = to.rsplit('/').next().unwrap_or(to);
    crate::zipedit::rename(archive, from, name, &|| false)
        .map(|_| ())
        .map_err(|e| history_error(archive, e.to_string()))
}

/// Reverses an action.
fn invert(action: &UndoAction, op: &Op) -> Partial {
    match action {
        UndoAction::Zipped { .. } | UndoAction::Unzipped { .. } => swap_archive(action, true, op),
        UndoAction::ZipRename { archive, from, to } => match zip_rename(archive, to, from) {
            Ok(()) => Partial::done(action.clone()),
            Err(e) => Partial::stopped(None, Some(action.clone()), e),
        },
        UndoAction::ZipAdd {
            archive,
            names,
            made,
            ..
        } => match crate::zipedit::remove_unchanged(archive, names, made, &|| op.cancelled()) {
            Ok(()) => Partial::done(action.clone()),
            Err(e) => Partial::stopped(
                None,
                Some(action.clone()),
                history_error(archive, e.to_string()),
            ),
        },
        UndoAction::Rename(pairs) => {
            let back: Vec<(PathBuf, PathBuf)> =
                pairs.iter().map(|(f, t)| (t.clone(), f.clone())).collect();
            match batch_rename_pairs(&back) {
                Ok(()) => Partial::done(action.clone()),
                Err(e) => Partial::stopped(None, Some(action.clone()), e),
            }
        }
        UndoAction::Create(paths) => {
            // Never destroy data on undo: created items go to the trash.
            for (i, p) in paths.iter().enumerate() {
                if std::fs::symlink_metadata(p).is_ok() {
                    if let Err(e) = trash::trash(p) {
                        return Partial::stopped(
                            some_if(paths[..i].to_vec(), UndoAction::Create),
                            some_if(paths[i..].to_vec(), UndoAction::Create),
                            Message::key(MessageKey::OutcomeItemFailed)
                                .text(file_name(p))
                                .text(e.to_string())
                                .to_string(),
                        );
                    }
                }
            }
            Partial::done(action.clone())
        }
        UndoAction::Copy(pairs) => {
            for (i, (_, t)) in pairs.iter().enumerate() {
                if std::fs::symlink_metadata(t).is_ok() {
                    if let Err(e) = trash::trash(t) {
                        return Partial::stopped(
                            some_if(pairs[..i].to_vec(), UndoAction::Copy),
                            some_if(pairs[i..].to_vec(), UndoAction::Copy),
                            Message::key(MessageKey::OutcomeItemFailed)
                                .text(file_name(t))
                                .text(e.to_string())
                                .to_string(),
                        );
                    }
                }
            }
            Partial::done(action.clone())
        }
        UndoAction::Move(pairs) => {
            for idx in (0..pairs.len()).rev() {
                let (from, to) = &pairs[idx];
                let err = if std::fs::symlink_metadata(from).is_ok() {
                    Some(
                        Message::key(MessageKey::OutcomeExistsAgain)
                            .text(file_name(from))
                            .to_string(),
                    )
                } else {
                    transfer::move_one(&inplace::jobs_dir(), to, from, op)
                        .err()
                        .map(|e| {
                            Message::key(MessageKey::OutcomeItemFailed)
                                .text(file_name(to))
                                .text(e.to_string())
                                .to_string()
                        })
                };
                if let Some(e) = err {
                    return Partial::stopped(
                        some_if(pairs[idx + 1..].to_vec(), UndoAction::Move),
                        some_if(pairs[..=idx].to_vec(), UndoAction::Move),
                        e,
                    );
                }
            }
            Partial::done(action.clone())
        }
        UndoAction::Trash(items) => {
            let mut restored = Vec::new();
            for (i, it) in items.iter().enumerate() {
                match trash::restore(it) {
                    // Remember where it really landed ("a (2).txt" when the
                    // old name was taken) so Redo trashes this file, not
                    // whatever now lives at the old name.
                    Ok(to) => restored.push(trash::TrashedItem {
                        original: to,
                        ..it.clone()
                    }),
                    Err(e) => {
                        return Partial::stopped(
                            some_if(restored, UndoAction::Trash),
                            some_if(items[i..].to_vec(), UndoAction::Trash),
                            Message::key(MessageKey::OutcomeItemFailed)
                                .text(file_name(&it.original))
                                .text(e.to_string())
                                .to_string(),
                        )
                    }
                }
            }
            Partial::done(UndoAction::Trash(restored))
        }
    }
}

/// Performs an action again.
fn replay(action: &UndoAction, op: &Op) -> Partial {
    match action {
        UndoAction::Zipped { .. } | UndoAction::Unzipped { .. } => swap_archive(action, false, op),
        UndoAction::ZipRename { archive, from, to } => match zip_rename(archive, from, to) {
            Ok(()) => Partial::done(action.clone()),
            Err(e) => Partial::stopped(None, Some(action.clone()), e),
        },
        UndoAction::ZipAdd {
            archive,
            dir,
            items,
            password,
            ..
        } => match crate::zipedit::add(archive, dir, items, password, &|| op.cancelled())
            .and_then(|names| Ok((crate::zipedit::fingerprint(archive, &names)?, names)))
        {
            Ok((made, names)) => Partial::done(UndoAction::ZipAdd {
                made,
                archive: archive.clone(),
                dir: dir.clone(),
                items: items.clone(),
                names,
                password: password.clone(),
            }),
            Err(e) => Partial::stopped(
                None,
                Some(action.clone()),
                history_error(archive, e.to_string()),
            ),
        },
        UndoAction::Rename(pairs) => match batch_rename_pairs(pairs) {
            Ok(()) => Partial::done(action.clone()),
            Err(e) => Partial::stopped(None, Some(action.clone()), e),
        },
        UndoAction::Create(paths) => {
            // Bring the created items back out of the trash when possible.
            let records = trash::list();
            let mut back = Vec::new();
            for p in paths {
                if let Some(rec) = records
                    .iter()
                    .filter(|r| &r.original == p)
                    .max_by(|a, b| a.deleted.cmp(&b.deleted))
                {
                    if let Ok(to) = trash::restore(rec) {
                        back.push(to);
                    }
                }
            }
            if back.is_empty() {
                return Partial::stopped(
                    None,
                    None,
                    Message::key(MessageKey::OutcomeRedoNotInTrash).to_string(),
                );
            }
            Partial::done(UndoAction::Create(back))
        }
        UndoAction::Copy(pairs) => {
            let mut made = Vec::new();
            for (i, (src, dst)) in pairs.iter().enumerate() {
                let target = if std::fs::symlink_metadata(dst).is_ok() {
                    fsops::unique_name(dst.parent().unwrap_or(Path::new("/")), &file_name(dst))
                } else {
                    dst.clone()
                };
                if let Err(e) = fsops::copy_tree(src, &target, op) {
                    return Partial::stopped(
                        some_if(made, UndoAction::Copy),
                        some_if(pairs[i..].to_vec(), UndoAction::Copy),
                        Message::key(MessageKey::OutcomeItemFailed)
                            .text(file_name(src))
                            .text(e.to_string())
                            .to_string(),
                    );
                }
                made.push((src.clone(), target));
            }
            Partial::done(UndoAction::Copy(made))
        }
        UndoAction::Move(pairs) => {
            for (i, (from, to)) in pairs.iter().enumerate() {
                if let Err(e) = transfer::move_one(&inplace::jobs_dir(), from, to, op) {
                    return Partial::stopped(
                        some_if(pairs[..i].to_vec(), UndoAction::Move),
                        some_if(pairs[i..].to_vec(), UndoAction::Move),
                        Message::key(MessageKey::OutcomeItemFailed)
                            .text(file_name(from))
                            .text(e.to_string())
                            .to_string(),
                    );
                }
            }
            Partial::done(action.clone())
        }
        UndoAction::Trash(items) => {
            let mut again = Vec::new();
            for (i, it) in items.iter().enumerate() {
                match trash::trash(&it.original) {
                    Ok(t) => again.push(t),
                    Err(e) => {
                        return Partial::stopped(
                            some_if(again, UndoAction::Trash),
                            some_if(items[i..].to_vec(), UndoAction::Trash),
                            Message::key(MessageKey::OutcomeItemFailed)
                                .text(file_name(&it.original))
                                .text(e.to_string())
                                .to_string(),
                        )
                    }
                }
            }
            Partial::done(UndoAction::Trash(again))
        }
    }
}

impl cxx_qt::Initialize for qobject::LoafCore {
    fn initialize(mut self: Pin<&mut Self>) {
        self.as_mut().refresh_system_theme();
        // Show the last scan immediately; the background refresh below
        // updates it once the network has been queried.
        smb::load_cached_discovery();
        self.as_mut().load_places();
        self.as_mut().load_network_profiles();
        self.as_mut().load_smb_discovery();
        self.as_mut().refresh_smb_discovery();
        self.as_mut().refresh_frequent_dirs();
        self.as_mut().update_trash_empty();
        // Warm the application cache and wallpaper palette off the UI thread.
        // The probe shells out to hyprctl/awww/gsettings and may decode an image;
        // doing it in the GUI constructor delayed the first frame.
        let t_warm = self.qt_thread();
        std::thread::spawn(move || {
            let _ = apps::all();
            games::warm_library_indexes();
            let preferred = state::get("wallpaperPaletteSource").unwrap_or_default();
            let colors = theme::read_wallpaper_colors_for(&preferred);
            let sources = theme::wallpaper_color_sources_json();
            let _ = t_warm.queue(move |mut core| {
                core.as_mut().rust_mut().wallpaper_sources_json = q(&sources);
                state::set("wallpaperSources", &sources);
                if core.wallpaper_colors_json().to_string() != colors {
                    core.as_mut().set_wallpaper_colors_json(q(&colors));
                    state::set("wallpaperColors", &colors);
                }
            });
        });
        let t = self.qt_thread();
        let dw = watcher::DeviceWatcher::new(move || {
            let _ = t.queue(|core| core.load_drives());
        });
        self.as_mut().rust_mut().device_watcher = dw;
        let folder = palette::user_dir();
        if !state::is_effective_root() && std::fs::create_dir_all(&folder).is_ok() {
            let t = self.qt_thread();
            let watcher = watcher::DirWatcher::new(move || {
                let _ = t.queue(|core| core.reload_palettes());
            });
            if let Some(watcher) = &watcher {
                watcher.watch(&folder);
            }
            self.as_mut().rust_mut().palette_watcher = watcher;
        }
        let kb_folder = palette::keybindings_dir();
        if !state::is_effective_root() && std::fs::create_dir_all(&kb_folder).is_ok() {
            let t = self.qt_thread();
            let watcher = watcher::DirWatcher::new(move || {
                let _ = t.queue(|core| core.reload_keybinding_files());
            });
            if let Some(watcher) = &watcher {
                watcher.watch(&kb_folder);
            }
            self.as_mut().rust_mut().keybinding_watcher = watcher;
        }
        // The device watcher only reports later changes.
        // Populate the sidebar on a fresh launch, before the first hotplug or
        // mount-table event. Discovery runs off the GUI thread.
        self.as_mut().load_drives();
        // Follow system color-scheme changes (portal and gsettings).
        let t_portal = self.qt_thread();
        let t_monitor = self.qt_thread();
        let stop = Arc::new(AtomicBool::new(false));
        let thread_stop = stop.clone();
        std::thread::Builder::new()
            .name("loaf-theme-monitor".into())
            .spawn(move || {
                // Portal SettingChanged signal.
                if let Ok(mut child) = std::process::Command::new("gdbus")
                    .args([
                        "monitor",
                        "--session",
                        "--dest",
                        "org.freedesktop.portal.Desktop",
                        "--object-path",
                        "/org/freedesktop/portal/desktop",
                    ])
                    .stdout(std::process::Stdio::piped())
                    .stderr(std::process::Stdio::null())
                    .spawn()
                {
                    let stdout = child.stdout.take();
                    // The core owns the child; dropping it stops the monitor.
                    let _ = t_monitor.queue(move |mut core| {
                        core.as_mut().rust_mut().theme_monitor = Some(ThemeMonitor {
                            stop,
                            child: Some(child),
                        });
                    });
                    use std::io::{BufRead, BufReader};
                    if let Some(stdout) = stdout {
                        let reader = BufReader::new(stdout);
                        for line in reader.lines().map_while(Result::ok) {
                            if thread_stop.load(Ordering::Relaxed) {
                                break;
                            }
                            if line.contains("color-scheme") || line.contains("SettingChanged") {
                                let dark = theme::detect_system_dark_mode();
                                let _ = t_portal.queue(move |mut core| {
                                    if *core.is_dark() != dark {
                                        core.as_mut().set_is_dark(dark);
                                    }
                                });
                            }
                        }
                    }
                }
            })
            .ok();
    }
}

fn restore_success_message(n: usize, renamed: usize, single_name: Option<&str>) -> String {
    let _ = single_name;
    if renamed > 0 {
        Message::key(MessageKey::OutcomeRestoredRenamed)
            .count(n)
            .count(renamed)
            .to_string()
    } else {
        Message::key(MessageKey::OutcomeRestored)
            .count(n)
            .to_string()
    }
}

fn transfer_success_message(mode: &str, verb_key: MessageKey, n: usize, skipped: usize) -> String {
    if n == 0 && skipped > 0 {
        return Message::key(MessageKey::OutcomeSkippedOnly)
            .count(skipped)
            .to_string();
    }
    if n == 0 {
        return String::new();
    }
    if skipped > 0 {
        return Message::key(MessageKey::OutcomeTransferredSkipped)
            .nested(Message::key(verb_key))
            .count(n)
            .count(skipped)
            .to_string();
    }
    let key = match mode {
        "move" => MessageKey::OutcomeMoved,
        "link" => MessageKey::OutcomeLinked,
        _ => MessageKey::OutcomeCopied,
    };
    Message::key(key).count(n).to_string()
}

fn build_admin_command(
    pkexec: &Path,
    exe: &Path,
    dir: &Path,
    snapshot_json: &str,
) -> std::process::Command {
    let mut cmd = std::process::Command::new(pkexec);
    cmd.arg("env");
    // A root GUI needs to reach the user's display server.
    for var in [
        "DISPLAY",
        "WAYLAND_DISPLAY",
        "XDG_RUNTIME_DIR",
        "XAUTHORITY",
        "QT_QPA_PLATFORM",
        "XDG_CURRENT_DESKTOP",
        "LANG",
    ] {
        if let Ok(v) = std::env::var(var) {
            cmd.arg(format!("{}={}", var, v));
        }
    }
    cmd.arg("LOAF_ADMIN=1")
        .arg(format!("{}={}", state::ADMIN_SETTINGS_ENV, snapshot_json))
        .arg(exe)
        .arg("--new-window")
        .arg(dir);
    cmd
}

fn classify_pkexec_exit(code: Option<i32>) -> Option<&'static str> {
    match code {
        Some(0) => None,
        Some(126) => Some("Administrator authentication was cancelled."),
        Some(127) => Some("Administrator authentication failed."),
        Some(_) | None => Some("Could not start administrator window."),
    }
}

/// What a key profile got from the password prompt: its passphrase.
fn typed_for_key(pass: &str, entered: bool) -> Option<String> {
    (entered && !pass.is_empty()).then(|| pass.to_string())
}

// The embedded terminal looks and behaves like the user's kitty when there is one.
#[derive(Default)]
struct KittyConfig {
    shell: Option<String>,
    font_family: Option<String>,
    font_size: Option<f64>,
    palette: [Option<String>; 16],
}

impl KittyConfig {
    fn colors(&self) -> Vec<String> {
        self.palette
            .iter()
            .cloned()
            .collect::<Option<Vec<_>>>()
            .unwrap_or_default()
    }

    // Later lines win, and includes are read where they appear, as kitty does.
    fn read(&mut self, file: &Path, depth: u8) {
        let Ok(text) = std::fs::read_to_string(file) else {
            return;
        };
        for line in text.lines() {
            let Some((key, value)) = line.trim().split_once(char::is_whitespace) else {
                continue;
            };
            let value = value.trim();
            match key {
                "include" if depth < 4 => {
                    let target = match value.strip_prefix("~/") {
                        Some(rest) => util::home().join(rest),
                        None => file.parent().unwrap_or(Path::new("/")).join(value),
                    };
                    self.read(&target, depth + 1);
                }
                "shell" => {
                    self.shell = value
                        .split_whitespace()
                        .next()
                        .filter(|s| *s != ".")
                        .map(str::to_owned)
                }
                "font_family" => self.font_family = Some(value.to_owned()),
                "font_size" => self.font_size = value.parse().ok(),
                _ => {
                    let index = key
                        .strip_prefix("color")
                        .and_then(|n| n.parse::<usize>().ok());
                    if let Some(slot) = index.and_then(|i| self.palette.get_mut(i)) {
                        *slot = Some(value.to_owned());
                    }
                }
            }
        }
    }
}

fn kitty_config() -> KittyConfig {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| util::home().join(".config"));
    let mut config = KittyConfig::default();
    config.read(&base.join("kitty/kitty.conf"), 0);
    config
}

fn login_shell() -> Option<String> {
    let uid = unsafe { libc::geteuid() };
    let mut pwd = std::mem::MaybeUninit::<libc::passwd>::uninit();
    let mut buf = vec![0u8; 1024];
    let mut res: *mut libc::passwd = std::ptr::null_mut();
    loop {
        let rc = unsafe {
            libc::getpwuid_r(
                uid,
                pwd.as_mut_ptr(),
                buf.as_mut_ptr().cast(),
                buf.len(),
                &mut res,
            )
        };
        if rc == libc::ERANGE && buf.len() < 16384 {
            buf.resize(buf.len() * 2, 0);
            continue;
        }
        if rc != 0 || res.is_null() {
            return None;
        }
        let pw_shell = unsafe { (*res).pw_shell };
        if pw_shell.is_null() {
            return None;
        }
        return unsafe { std::ffi::CStr::from_ptr(pw_shell) }
            .to_str()
            .ok()
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
    }
}

fn resolve_shell_candidate(raw: &str) -> Option<PathBuf> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let p = Path::new(s);
    if p.is_absolute() {
        util::is_executable(p).then(|| p.to_path_buf())
    } else {
        util::which(s)
    }
}

fn resolve_embedded_shell(env_shell: Option<&str>, passwd_shell: Option<&str>) -> Option<PathBuf> {
    env_shell
        .and_then(resolve_shell_candidate)
        .or_else(|| passwd_shell.and_then(resolve_shell_candidate))
        .or_else(|| util::which("sh"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kitty_config_follows_includes_in_order() {
        let dir = std::env::temp_dir().join(format!("loaf-kitty-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("theme.conf"), "color0 #111111\nfont_size 9\n").unwrap();
        std::fs::write(
            dir.join("kitty.conf"),
            "include theme.conf\nshell fish --login\nfont_family Mono Nerd\nfont_size 11.0\n",
        )
        .unwrap();
        let mut config = KittyConfig::default();
        config.read(&dir.join("kitty.conf"), 0);
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(config.shell.as_deref(), Some("fish"));
        assert_eq!(config.font_family.as_deref(), Some("Mono Nerd"));
        assert_eq!(config.font_size, Some(11.0));
        assert_eq!(config.palette[0].as_deref(), Some("#111111"));
        assert!(config.colors().is_empty());
    }

    #[test]
    fn file_operations_accept_only_local_paths() {
        let paths = parse_paths(&q(
            r#"["/tmp/local.txt", "mtp://2f74657374/Internal%20storage/file.txt", "relative.txt"]"#,
        ));
        assert_eq!(paths, vec![PathBuf::from("/tmp/local.txt")]);
    }

    #[test]
    fn restore_and_transfer_messages_report_counters() {
        let key = |text: &str| {
            serde_json::from_str::<serde_json::Value>(text).unwrap()["key"]
                .as_str()
                .unwrap()
                .to_string()
        };
        assert_eq!(
            key(&restore_success_message(3, 1, None)),
            "outcome.restored-renamed"
        );
        assert_eq!(
            key(&restore_success_message(1, 0, Some("a.txt"))),
            "outcome.restored"
        );
        assert_eq!(
            key(&transfer_success_message(
                "move",
                MessageKey::OutcomeVerbMoved,
                2,
                1
            )),
            "outcome.transferred-skipped"
        );
        assert_eq!(
            key(&transfer_success_message(
                "move",
                MessageKey::OutcomeVerbMoved,
                0,
                2
            )),
            "outcome.skipped-only"
        );
        assert_eq!(
            key(&transfer_success_message(
                "move",
                MessageKey::OutcomeVerbMoved,
                2,
                0
            )),
            "outcome.moved"
        );
        let failed = Message::key(MessageKey::OutcomeRestoreFailedRenamed)
            .count(3)
            .count(1)
            .nested(Message::list(vec![Message::key(
                MessageKey::OutcomeItemFailed,
            )
            .text("a.txt")
            .text("denied")]))
            .to_string();
        let parsed: serde_json::Value = serde_json::from_str(&failed).unwrap();
        assert_eq!(parsed["key"], "outcome.restore-failed-renamed");
    }
    #[test]
    fn network_bookmark_places() {
        // Non-file bookmarks (e.g. remote URIs) become "network" entries.
        let remote = xdg::Bookmark {
            uri: "sftp://user@example-nas/media".to_string(),
            label: "Media".to_string(),
        };
        let v = network_place(&remote).expect("network bookmark should produce a place");
        assert_eq!(v["kind"], "network");
        assert_eq!(v["id"], "network:sftp://user@example-nas/media");
        assert_eq!(v["name"], Message::raw("Media").to_string());
        assert_eq!(v["path"], "sftp://user@example-nas/media");
        // Without a label the URI itself is shown.
        let bare = xdg::Bookmark {
            uri: "ftp://nas/share".to_string(),
            label: String::new(),
        };
        assert_eq!(
            network_place(&bare).unwrap()["name"],
            Message::raw("ftp://nas/share").to_string()
        );
        // file:// bookmarks and non-URIs are not network entries.
        let local = xdg::Bookmark {
            uri: "file:///home/x".to_string(),
            label: String::new(),
        };
        assert!(network_place(&local).is_none());
        let junk = xdg::Bookmark {
            uri: "not a uri".to_string(),
            label: String::new(),
        };
        assert!(network_place(&junk).is_none());
    }

    #[test]
    fn canonical_remote_uri_normalizes_scheme_host_and_trailing_slash() {
        assert_eq!(
            canonical_remote_uri("SMB://Alice@NAS.EXAMPLE/share/"),
            canonical_remote_uri("smb://Alice@nas.example/share")
        );
        assert_ne!(
            canonical_remote_uri("smb://nas.example/share"),
            canonical_remote_uri("smb://nas.example/other")
        );
    }

    #[test]
    fn extraction_never_nests_or_overwrites() {
        let d = std::env::temp_dir().join(format!("loaf-extract-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("src/demo/sub")).unwrap();
        std::fs::write(d.join("src/demo/sub/a.txt"), b"new").unwrap();
        let arch = d.join("demo.tar.gz");
        archive::compress(&arch, &[d.join("src/demo")], "tar.gz", "", &|| false).unwrap();
        let out = d.join("out");
        std::fs::create_dir_all(out.join("demo/sub")).unwrap();
        std::fs::write(out.join("demo/sub/a.txt"), b"precious").unwrap();
        std::fs::rename(&arch, out.join("demo.tar.gz")).unwrap();
        let arch = out.join("demo.tar.gz");

        // Extract Here next to an existing "demo": the old one is untouched.
        let here = extract_safely(&arch, &out, false, "", 1, &|| false)
            .unwrap()
            .0;
        assert_eq!(
            std::fs::read(out.join("demo/sub/a.txt")).unwrap(),
            b"precious"
        );
        assert_eq!(here, vec![out.join("demo (2)")]);
        assert_eq!(
            std::fs::read(out.join("demo (2)/sub/a.txt")).unwrap(),
            b"new"
        );

        // Extract to Folder with a single top-level folder: no demo/demo.
        let sub = extract_safely(&arch, &out, true, "", 2, &|| false)
            .unwrap()
            .0;
        assert_eq!(sub, vec![out.join("demo (3)")]);
        assert!(out.join("demo (3)/sub/a.txt").exists());
        // No staging folders are left behind.
        assert!(!std::fs::read_dir(&out)
            .unwrap()
            .flatten()
            .any(|e| e.file_name().to_string_lossy().starts_with(".loaf-extract")));
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn path_completion() {
        let d = std::env::temp_dir().join(format!("loaf-complete-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("Documents")).unwrap();
        std::fs::create_dir_all(d.join("Downloads")).unwrap();
        std::fs::create_dir_all(d.join("Music")).unwrap();
        std::fs::write(d.join("Mfile"), b"").unwrap();
        let base = d.to_string_lossy().to_string();
        assert_eq!(
            complete_path(&format!("{}/mu", base), false),
            format!("{}/Music/", base)
        );
        assert_eq!(
            complete_path(&format!("{}/Do", base), false),
            format!("{}/Do", base)
        );
        assert_eq!(
            complete_path(&format!("{}/Doc", base), false),
            format!("{}/Documents/", base)
        );
        assert_eq!(
            complete_path(&format!("{}/zz", base), false),
            format!("{}/zz", base)
        );
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn names_are_validated() {
        assert!(validate_name("").is_err());
        assert!(validate_name("a/b").is_err());
        assert!(validate_name("..").is_err());
        assert_eq!(validate_name("  ok.txt ").unwrap(), "ok.txt");
    }

    #[test]
    fn partial_overwrite_moves_remain_undoable() {
        let pairs = vec![(PathBuf::from("/tmp/src/a"), PathBuf::from("/tmp/dst/a"))];
        assert!(
            undoable_pair("move", true),
            "overwrite move still has an undo pair"
        );
        assert!(undoable_pair("move", false));
        assert!(!undoable_pair("copy", true));
        // An undo entry is what makes finish_op set can_undo.
        let undo = transfer_undo("move", pairs.clone()).expect("can_undo");
        assert!(matches!(undo.action, UndoAction::Move(p) if p == pairs));
        assert!(
            transfer_undo("move", vec![]).is_none(),
            "nothing done: nothing to undo"
        );
    }

    #[test]
    fn a_reset_transfer_leaves_no_trace() {
        for mode in ["copy", "move"] {
            let d = std::env::temp_dir().join(format!("loaf-reset-{mode}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&d);
            let (from, to) = (d.join("from"), d.join("to"));
            std::fs::create_dir_all(from.join("folder")).unwrap();
            std::fs::create_dir_all(&to).unwrap();
            std::fs::write(from.join("folder/x"), b"x").unwrap();
            std::fs::write(from.join("same"), b"new").unwrap();
            std::fs::write(to.join("same"), b"old").unwrap();

            let mut placed = Vec::new();
            for name in ["folder", "same"] {
                let (src, dst) = (from.join(name), to.join(name));
                let old = match (mode, name) {
                    (_, "same") => {
                        fsops::replace_keeping(&src, &dst, mode == "move", &fsops::Silent).unwrap()
                    }
                    ("move", _) => {
                        fsops::move_path(&src, &dst, &fsops::Silent).unwrap();
                        None
                    }
                    _ => {
                        fsops::copy_tree(&src, &dst, &fsops::Silent).unwrap();
                        None
                    }
                };
                placed.push(Placed {
                    from: src,
                    to: dst,
                    old,
                });
            }
            assert_eq!(std::fs::read(to.join("same")).unwrap(), b"new");
            assert!(take_back_transfer(&placed, mode, &fsops::Silent).is_empty());
            assert_eq!(std::fs::read(to.join("same")).unwrap(), b"old");
            assert_eq!(std::fs::read_dir(&to).unwrap().count(), 1);
            assert_eq!(std::fs::read(from.join("same")).unwrap(), b"new");
            assert_eq!(std::fs::read(from.join("folder/x")).unwrap(), b"x");
            std::fs::remove_dir_all(&d).unwrap();
        }
    }

    #[test]
    fn batch_rename_handles_swaps_and_rolls_back() {
        let d = std::env::temp_dir().join(format!("loaf-batch-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(d.join("a"), b"A").unwrap();
        std::fs::write(d.join("b"), b"B").unwrap();
        batch_rename_pairs(&[(d.join("a"), d.join("b")), (d.join("b"), d.join("a"))]).unwrap();
        assert_eq!(std::fs::read(d.join("a")).unwrap(), b"B");
        assert_eq!(std::fs::read(d.join("b")).unwrap(), b"A");
        std::fs::write(d.join("c"), b"C").unwrap();
        let err = batch_rename_pairs(&[(d.join("a"), d.join("x")), (d.join("b"), d.join("c"))]);
        assert!(err.is_err());
        assert!(d.join("a").exists() && d.join("b").exists() && !d.join("x").exists());
        let dup = batch_rename_pairs(&[(d.join("a"), d.join("y")), (d.join("b"), d.join("y"))]);
        assert!(dup.is_err());
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn format_speed_and_eta_readable() {
        assert_eq!(format_speed(0.0), "");
        assert_eq!(format_speed(512.0), "512 B/s");
        assert_eq!(format_speed(2048.0), "2 KB/s");
        assert_eq!(format_speed(15.5 * 1024.0 * 1024.0), "15.5 MB/s");
        assert_eq!(format_eta(0), "");
        assert_eq!(format_eta(42), "42s left");
        assert_eq!(format_eta(125), "2m 5s left");
        assert_eq!(format_eta(3660), "1h 1m left");
    }

    #[test]
    fn admin_command_preserves_spaces_and_unicode_without_shell() {
        let pkexec = Path::new("/usr/bin/pkexec");
        let exe = Path::new("/tmp/my loaf/loaf");
        let dir = Path::new("/tmp/café folder/日本語");
        let snap = r#"{"version":1,"settings":{}}"#;
        let cmd = build_admin_command(pkexec, exe, dir, snap);
        let args: Vec<String> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert_eq!(args.first().map(String::as_str), Some("env"));
        assert!(args.contains(&format!("{}={}", state::ADMIN_SETTINGS_ENV, snap)));
        let n = args.len();
        assert_eq!(args[n - 3], "/tmp/my loaf/loaf");
        assert_eq!(args[n - 2], "--new-window");
        assert_eq!(args[n - 1], "/tmp/café folder/日本語");
    }

    #[test]
    fn pkexec_exit_codes_are_classified() {
        assert_eq!(classify_pkexec_exit(Some(0)), None);
        assert!(classify_pkexec_exit(Some(126)).is_some());
        assert!(classify_pkexec_exit(Some(127)).is_some());
        assert!(classify_pkexec_exit(Some(1)).is_some());
        assert!(classify_pkexec_exit(None).is_some());
    }

    #[test]
    fn embedded_shell_prefers_env_then_passwd_then_sh() {
        let sh = util::which("sh").expect("sh should exist");
        let sh_str = sh.to_string_lossy();
        assert_eq!(
            resolve_embedded_shell(Some(&sh_str), Some("/nonexistent/shell")),
            Some(sh.clone())
        );
        assert_eq!(
            resolve_embedded_shell(Some("/nonexistent/shell"), Some(&sh_str)),
            Some(sh.clone())
        );
        assert_eq!(
            resolve_embedded_shell(Some("  "), Some("/nonexistent/shell")),
            Some(sh)
        );
    }

    #[test]
    fn conflicts_capture_dest_version_and_reject_stale_overwrite() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("clock")
            .as_nanos();
        let root =
            std::env::temp_dir().join(format!("loaf-toctou-{}-{unique}", std::process::id()));
        let src_dir = root.join("src");
        let dst_dir = root.join("dst");
        std::fs::create_dir_all(&src_dir).unwrap();
        std::fs::create_dir_all(&dst_dir).unwrap();

        let src_file = src_dir.join("note.txt");
        let dst_file = dst_dir.join("note.txt");
        std::fs::write(&src_file, "incoming").unwrap();
        std::fs::write(&dst_file, "original").unwrap();

        let conflicts = compute_conflicts(std::slice::from_ref(&src_file), &dst_dir);
        assert_eq!(conflicts.len(), 1);
        let version = conflicts[0]["dest_version"].as_str().unwrap();
        assert!(!version.is_empty());

        let resolutions = parse_resolutions(r#"{"note.txt":"overwrite","other.txt":"skip"}"#);
        assert_eq!(
            resolutions.get(Path::new("note.txt")).map(String::as_str),
            Some("overwrite")
        );
        assert_eq!(
            resolutions.get(Path::new("other.txt")).map(String::as_str),
            Some("skip")
        );
        assert!(parse_resolutions("not json").is_empty());

        let reviewed_json = serde_json::to_string(&conflicts).unwrap();
        let mut approved = parse_approved_versions(&reviewed_json);
        assert!(destination_matches_approved(&dst_file, &mut approved));
        // Each reviewed destination version is consumed once.
        assert!(!destination_matches_approved(&dst_file, &mut approved));

        // Replacing the destination with a new inode invalidates the reviewed version.
        let mut approved_stale = parse_approved_versions(&reviewed_json);
        let replacement = dst_dir.join("replacement.txt");
        std::fs::write(&replacement, "newer-file").unwrap();
        std::fs::rename(&replacement, &dst_file).unwrap();
        assert!(!destination_matches_approved(
            &dst_file,
            &mut approved_stale
        ));

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn validate_archive_destination_rejects_self_nesting_and_supports_local_to_adb() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("clock")
            .as_nanos();
        let root =
            std::env::temp_dir().join(format!("loaf-archive-val-{}-{unique}", std::process::id()));
        let src_dir = root.join("folder");
        let sub_dir = src_dir.join("inner");
        let sibling_dir = root.join("folder2");
        std::fs::create_dir_all(&sub_dir).unwrap();
        std::fs::create_dir_all(&sibling_dir).unwrap();

        let local_sources = serde_json::to_string(&[src_dir.to_string_lossy()]).unwrap();

        // Local source compressed into itself or its subdir must fail validation.
        let same = validate_archive_destination_json(
            &src_dir.to_string_lossy(),
            "backup",
            "zip",
            true,
            &local_sources,
        );
        assert_eq!(same["ok"], false, "{same}");
        assert!(same["error"]
            .as_str()
            .unwrap_or("")
            .contains("inside a selected source"));

        let nested = validate_archive_destination_json(
            &sub_dir.to_string_lossy(),
            "backup",
            "zip",
            true,
            &local_sources,
        );
        assert_eq!(nested["ok"], false, "{nested}");

        // Sibling and parent remain valid.
        let sib = validate_archive_destination_json(
            &sibling_dir.to_string_lossy(),
            "backup",
            "zip",
            true,
            &local_sources,
        );
        assert_eq!(sib["ok"], true, "{sib}");

        // Local source -> ADB destination passes validation (with host tool check).
        let phone_dl = crate::adb::root("SERX")
            .unwrap()
            .child("Internal storage")
            .unwrap()
            .child("Download")
            .unwrap();
        let local_to_adb = validate_archive_destination_json(
            &phone_dl.url(),
            "backup",
            "zip",
            true,
            &local_sources,
        );
        assert_eq!(local_to_adb["ok"], true, "{local_to_adb}");
        assert_eq!(
            local_to_adb["resolvedPath"],
            phone_dl.child("backup.zip").unwrap().url()
        );

        // ADB source compressed into itself or a child folder must fail validation.
        let phone_dcim = crate::adb::root("SERX")
            .unwrap()
            .child("Internal storage")
            .unwrap()
            .child("DCIM")
            .unwrap();
        let phone_cam = phone_dcim.child("Camera").unwrap();
        let adb_sources = serde_json::to_string(&[phone_dcim.url()]).unwrap();

        let adb_nested = validate_archive_destination_json(
            &phone_cam.url(),
            "photos",
            "tar.gz",
            true,
            &adb_sources,
        );
        assert_eq!(adb_nested["ok"], false, "{adb_nested}");
        assert!(adb_nested["error"]
            .as_str()
            .unwrap_or("")
            .contains("inside a selected source"));

        let adb_sibling = validate_archive_destination_json(
            &phone_dl.url(),
            "photos",
            "tar.gz",
            true,
            &adb_sources,
        );
        assert_eq!(adb_sibling["ok"], true, "{adb_sibling}");

        // Mixing local and ADB sources must be rejected.
        let mixed =
            serde_json::to_string(&[src_dir.to_string_lossy().to_string(), phone_dcim.url()])
                .unwrap();
        let mixed_res =
            validate_archive_destination_json(&phone_dl.url(), "mix", "zip", true, &mixed);
        assert_eq!(mixed_res["ok"], false, "{mixed_res}");

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn mtp_move_filters_same_directory_sources() {
        let dl = crate::adb::root("SER1")
            .unwrap()
            .child("Internal storage")
            .unwrap()
            .child("Download")
            .unwrap();
        let dcim = crate::adb::root("SER1")
            .unwrap()
            .child("Internal storage")
            .unwrap()
            .child("DCIM")
            .unwrap();
        let same_file = dl.child("a.txt").unwrap();
        let other_file = dcim.child("b.txt").unwrap();

        assert!(filter_mtp_move_sources(vec![same_file.url()], &dl.url(), "move").is_empty());
        assert_eq!(
            filter_mtp_move_sources(vec![same_file.url(), other_file.url()], &dl.url(), "move"),
            vec![other_file.url()]
        );
        // Copy in the same directory is preserved.
        assert_eq!(
            filter_mtp_move_sources(vec![same_file.url()], &dl.url(), "copy"),
            vec![same_file.url()]
        );
    }

    #[test]
    fn same_directory_local_move_is_noop_while_copy_duplicates() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("clock")
            .as_nanos();
        let base =
            std::env::temp_dir().join(format!("loaf-same-dir-{}-{unique}", std::process::id()));
        let real = base.join("real");
        let other = base.join("other");
        let linked = base.join("linked");
        std::fs::create_dir_all(real.join("folder")).unwrap();
        std::fs::create_dir_all(&other).unwrap();
        std::os::unix::fs::symlink(&real, &linked).unwrap();
        let doc = real.join("doc.txt");
        let nested = real.join("folder/inside.txt");
        let extra = other.join("extra.txt");
        let clash = other.join("doc.txt");
        std::fs::write(&doc, b"keep").unwrap();
        std::fs::write(&nested, b"nested").unwrap();
        std::fs::write(&extra, b"move-me").unwrap();
        std::fs::write(&clash, b"other").unwrap();

        let folder_trailing = PathBuf::from(format!("{}/folder/", real.display()));
        let real_trailing = PathBuf::from(format!("{}/", real.display()));

        // Lexical checks handle trailing slashes and dot-segments.
        assert!(is_lexically_same_destination(&doc, &real));
        assert!(is_lexically_same_destination(
            &folder_trailing,
            &real_trailing
        ));
        assert!(is_lexically_same_destination(&doc, &real.join("folder/..")));
        assert!(!is_lexically_same_destination(&doc, &linked));

        // Canonical checks also catch symlinked directory aliases without false positives.
        assert!(is_same_local_destination(&doc, &linked));
        assert!(is_same_local_destination(&folder_trailing, &linked));
        assert!(!is_same_local_destination(&extra, &real));
        assert!(!is_same_local_destination(&nested, &real));

        // Conflict checks ignore same-directory items (including symlinked dest)
        // while still flagging real collisions from another folder.
        assert!(
            compute_conflicts(&[doc.clone(), folder_trailing.clone()], &real_trailing).is_empty()
        );
        assert!(compute_conflicts(std::slice::from_ref(&doc), &linked).is_empty());
        let real_conflicts = compute_conflicts(std::slice::from_ref(&clash), &real);
        assert_eq!(real_conflicts.len(), 1);
        assert_eq!(real_conflicts[0]["name"], "doc.txt");

        // Move filtering skips same-directory items (including symlinks) and keeps external items.
        assert!(filter_local_move_sources(
            vec![doc.clone(), folder_trailing],
            &real,
            "move",
            false
        )
        .is_empty());
        assert!(filter_local_move_sources(vec![doc.clone()], &linked, "move", true).is_empty());
        assert_eq!(
            filter_local_move_sources(vec![doc.clone(), extra.clone()], &linked, "move", true),
            vec![extra.clone()]
        );

        // Copy in the same directory or symlink alias stays intact so unique_name duplicates it.
        assert_eq!(
            filter_local_move_sources(vec![doc.clone()], &real, "copy", true),
            vec![doc.clone()]
        );
        assert_eq!(
            filter_local_move_sources(vec![doc.clone()], &linked, "copy", true),
            vec![doc]
        );

        std::fs::remove_dir_all(&base).unwrap();
    }
}

#[cfg(test)]
mod picked_tests {
    use super::*;

    #[test]
    fn extracts_only_what_was_picked_without_its_folders() {
        let d = std::env::temp_dir().join(format!("loaf-picked-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("src/top/sub")).unwrap();
        for name in ["a", "b", "sub/c"] {
            std::fs::write(d.join("src/top").join(name), name).unwrap();
        }
        std::fs::write(d.join("a"), "taken").unwrap();
        // zip is read by Loaf, tar.gz by the tar tool.
        for fmt in ["zip", "tar.gz"] {
            let arch = d.join(format!("x.{fmt}"));
            archive::compress(&arch, &[d.join("src/top")], fmt, "", &|| false).unwrap();
            let url = |m: &str| format!("archive://{}#{m}", arch.display());
            let (file, members) = picked_members(&[url("top/a"), url("top/sub")]).unwrap();
            assert_eq!(file, arch);
            let (created, failed) = extract_picked(&file, &members, "", 1, &|| false).unwrap();
            assert_eq!(failed, None, "{fmt}");
            assert_eq!(created.len(), 2);
            assert_eq!(std::fs::read(&created[0]).unwrap(), b"a");
            assert_eq!(std::fs::read(created[1].join("c")).unwrap(), b"sub/c");
            assert!(!d.join("b").exists() && !d.join("top").exists());
            assert_eq!(std::fs::read(d.join("a")).unwrap(), b"taken");
            assert!(arch.exists());
            for path in created {
                fsops::remove_tree(&path).unwrap();
            }
        }
        std::fs::remove_dir_all(&d).unwrap();
    }
}
