//! Rust declarations for the C++ helpers in `cpp/native.cpp`.

#[cxx_qt::bridge]
pub mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qqmlapplicationengine.h");
        type QQmlApplicationEngine = cxx_qt_lib::QQmlApplicationEngine;
    }

    #[namespace = "loaf"]
    unsafe extern "C++" {
        include!("loaf/native.h");

        /// Hands `paths` to an already running Loaf. True when it accepted.
        fn forward_to_running_instance(paths: &Vec<String>, mode: &str) -> bool;

        /// Registers D-Bus services, the `native` QML context property, the
        /// thumbnail image provider and translations.
        fn setup_engine(engine: Pin<&mut QQmlApplicationEngine>, paths: &Vec<String>, mode: &str);

        /// MIME type via shared-mime-info (QMimeDatabase).
        fn mime_type_for(path: &str, sniff: bool) -> String;

        type MimeFilterMatcher;
        fn new_mime_filter_matcher(filter_mimes: &Vec<String>) -> UniquePtr<MimeFilterMatcher>;
        fn matches(self: &MimeFilterMatcher, file_name: &str) -> bool;

        /// Human readable description of a MIME type ("PNG image").
        fn mime_comment_for(mime: &str) -> String;

        /// Dominant vivid colour of an image ("#rrggbb"), empty on failure.
        fn image_seed_color(path: &str) -> String;

        /// "W × H" pixel size of an image, read from its header (empty when
        /// Qt can't read the format).
        fn image_dimensions(path: &str) -> String;

        include!("loaf/annotations.h");
        /// Draws markup into a PDF with one page per entry ([{w, h, items}],
        /// in points). Returns an error message, empty on success.
        fn annotation_pdf(dest: &str, pages_json: &str) -> String;
        /// Whether Qt can write this file's image format.
        fn image_writable(path: &str) -> bool;

        /// Sets the application name / desktop file id (Wayland app id, X11
        /// WM_CLASS) to `window_class`.
        fn set_application_identity(version: &str, window_class: &str);

        /// Stores the override locale chosen before the application object
        /// exists (empty = follow the system locale).
        fn set_application_language(locale_name: &str);

        /// Switches the running UI to the requested locale (empty = system).
        fn apply_language(locale_name: &str);

        fn languages_json() -> String;
        fn list_kmtp_devices_json() -> String;
        fn list_mtp_directory(url: &str) -> String;
        fn mtp_operation_json(action: &str, url: &str, argument: &str) -> String;
        fn udisks_open_device_json(device: &str, mode: &str, flags: i32) -> String;
        fn udisks_format_block_json(
            device: &str,
            fs_type: &str,
            label: &str,
            erase: bool,
            update_partition_type: bool,
            encrypt_passphrase: &str,
        ) -> String;
        fn udisks_create_partition_and_format_json(
            disk: &str,
            offset: u64,
            size: u64,
            name: &str,
            fs_type: &str,
            label: &str,
            encrypt_passphrase: &str,
        ) -> String;
        fn udisks_active_job_json(device: &str) -> String;
        fn udisks_cancel_job_json(job_path: &str) -> String;
        fn verify_m3shapes() -> bool;

        /// Tells the share tray the active links changed. Any thread.
        fn share_tray_changed();

        /// Cancels queued/in-flight thumbnail requests belonging to `dir`.
        fn cancel_thumbnails_for_dir(dir: &str);
    }

    #[namespace = "loaf_share"]
    extern "Rust" {
        /// Active shares for the tray: `[{id, name, expires_at, starting,
        /// internet_state, links: [{kind, label, url}]}]`.
        fn share_tray_links_json() -> String;
        fn share_tray_stop(id: &str);
        fn share_tray_stop_all();
    }
}

fn share_tray_links_json() -> String {
    crate::share::get_manager().tray_links_json()
}

fn share_tray_stop(id: &str) {
    crate::share::get_manager().stop_share(id);
}

fn share_tray_stop_all() {
    crate::share::get_manager().stop_all();
}

pub fn list_kmtp_devices_json() -> String {
    ffi::list_kmtp_devices_json()
}

pub fn list_mtp_directory(url: &str) -> String {
    if crate::adb::is_adb_url(url) {
        return crate::adb::list_json(url);
    }
    ffi::list_mtp_directory(url)
}

pub fn set_application_language(locale: &str) {
    ffi::set_application_language(locale);
}

pub fn apply_language(locale: &str) {
    ffi::apply_language(locale);
}

pub fn languages_json() -> String {
    ffi::languages_json()
}

pub fn mtp_operation_json(action: &str, url: &str, argument: &str) -> String {
    if crate::adb::is_adb_url(url) {
        return crate::adb::operation_json(action, url, argument);
    }
    ffi::mtp_operation_json(action, url, argument)
}

pub fn udisks_open_device_json(device: &str, mode: &str, flags: i32) -> String {
    ffi::udisks_open_device_json(device, mode, flags)
}

pub fn udisks_format_block_json(
    device: &str,
    fs_type: &str,
    label: &str,
    erase: bool,
    update_partition_type: bool,
    encrypt_passphrase: &str,
) -> String {
    ffi::udisks_format_block_json(
        device,
        fs_type,
        label,
        erase,
        update_partition_type,
        encrypt_passphrase,
    )
}

pub fn udisks_create_partition_and_format_json(
    disk: &str,
    offset: u64,
    size: u64,
    name: &str,
    fs_type: &str,
    label: &str,
    encrypt_passphrase: &str,
) -> String {
    ffi::udisks_create_partition_and_format_json(
        disk,
        offset,
        size,
        name,
        fs_type,
        label,
        encrypt_passphrase,
    )
}

pub fn udisks_active_job_json(device: &str) -> String {
    ffi::udisks_active_job_json(device)
}

pub fn udisks_cancel_job_json(job_path: &str) -> String {
    ffi::udisks_cancel_job_json(job_path)
}

pub fn mime_type(path: &std::path::Path, sniff: bool) -> String {
    ffi::mime_type_for(&path.to_string_lossy(), sniff)
}

pub fn mime_comment(mime: &str) -> String {
    ffi::mime_comment_for(mime)
}

#[cfg(test)]
mod tests {
    use super::{ffi, mime_type};
    use std::path::Path;

    #[test]
    fn mime_matcher_distinguishes_compound_extensions() {
        let filter_mimes = vec!["application/x-compressed-tar".to_string()];
        let matcher = ffi::new_mime_filter_matcher(&filter_mimes);
        let matcher = matcher.as_ref().expect("matcher is constructed");
        assert!(matcher.matches("a.tar.gz"));
        assert!(!matcher.matches("b.gz"));
    }

    #[test]
    fn mime_matcher_uses_mime_inheritance() {
        let filter_mimes = vec!["text/plain".to_string()];
        let matcher = ffi::new_mime_filter_matcher(&filter_mimes);
        assert!(matcher
            .as_ref()
            .expect("matcher is constructed")
            .matches("notes.md"));
    }

    #[test]
    fn mime_matcher_handles_extensionless_names() {
        let filter_mimes = vec![mime_type(Path::new("Makefile"), false)];
        let matcher = ffi::new_mime_filter_matcher(&filter_mimes);
        assert!(matcher
            .as_ref()
            .expect("matcher is constructed")
            .matches("Makefile"));
    }

    #[test]
    fn mime_matcher_rejects_unknown_filter_types() {
        let filter_mimes = vec!["application/x-loaf-unknown-filter".to_string()];
        let matcher = ffi::new_mime_filter_matcher(&filter_mimes);
        assert!(!matcher
            .as_ref()
            .expect("matcher is constructed")
            .matches("file.png"));
    }

    #[test]
    fn m3shapes_catalog_and_morph_are_valid() {
        assert!(ffi::verify_m3shapes());
    }
}
