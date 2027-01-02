use cxx_qt_build::{CxxQtBuilder, QmlModule};
use std::path::PathBuf;

fn xml_escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

// Compiles translations/*.ts to .qm with lrelease and embeds them under :/i18n.
// A missing translations/ directory or failure to compile is a build failure in release mode.
fn compile_translations() -> Option<PathBuf> {
    let is_release = std::env::var("PROFILE").as_deref() == Ok("release");
    let fail = |step: &str, detail: &str| -> Option<PathBuf> {
        let message = format!("translations: {step} failed: {detail}");
        if is_release {
            panic!("{message}");
        }
        println!("cargo:warning={message}");
        None
    };
    let out_dir = std::env::var("OUT_DIR").ok()?;
    let mut catalogues: Vec<PathBuf> = Vec::new();
    match std::fs::read_dir("translations") {
        Ok(entries) => {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) == Some("ts") {
                    catalogues.push(path);
                }
            }
        }
        Err(error) => return fail("read translations directory", &error.to_string()),
    }
    if catalogues.is_empty() {
        return None;
    }
    let check_candidate = |bin: &str| -> bool {
        std::process::Command::new(bin)
            .arg("--version")
            .output()
            .map(|out| {
                let text = String::from_utf8_lossy(&out.stdout);
                text.contains("lrelease") || out.status.success()
            })
            .unwrap_or(false)
    };
    let lrelease = if let Some(env_lrelease) = std::env::var("LRELEASE")
        .ok()
        .filter(|v| !v.trim().is_empty())
    {
        if !check_candidate(&env_lrelease) {
            return fail(
                "find lrelease",
                &format!("LRELEASE='{env_lrelease}' is not runnable"),
            );
        }
        env_lrelease
    } else {
        const CANDIDATES: &[&str] = &["lrelease", "lrelease-qt6", "lrelease6"];
        let mut found = None;
        for &candidate in CANDIDATES {
            if check_candidate(candidate) {
                found = Some(candidate.to_string());
                break;
            }
        }
        match found {
            Some(binary) => binary,
            None => {
                return fail("find lrelease", "executable not found or not runnable (tried lrelease, lrelease-qt6, lrelease6)");
            }
        }
    };
    let qm_dir = PathBuf::from(&out_dir).join("i18n");
    if let Err(error) = std::fs::create_dir_all(&qm_dir) {
        return fail("create i18n output directory", &error.to_string());
    }
    let mut qrc = String::from("<RCC>\n  <qresource prefix=\"/i18n\">\n");
    for catalogue in &catalogues {
        let Some(stem) = catalogue.file_stem().and_then(|s| s.to_str()) else {
            return fail("read catalogue file stem", &catalogue.display().to_string());
        };
        let stem = stem.to_string();
        let qm = qm_dir.join(format!("{stem}.qm"));
        let status = match std::process::Command::new(&lrelease)
            .arg(catalogue)
            .arg("-qm")
            .arg(&qm)
            .status()
        {
            Ok(status) => status,
            Err(error) => return fail("run lrelease", &error.to_string()),
        };
        if !status.success() {
            return fail(
                "compile catalogue",
                &format!("lrelease failed for {}", catalogue.display()),
            );
        }
        qrc.push_str(&format!(
            "    <file alias=\"{}.qm\">{}</file>\n",
            xml_escape(&stem),
            xml_escape(&qm.to_string_lossy())
        ));
    }
    qrc.push_str("  </qresource>\n</RCC>\n");
    let qrc_path = PathBuf::from(&out_dir).join("i18n.qrc");
    if let Err(error) = std::fs::write(&qrc_path, qrc) {
        return fail("write i18n qrc", &error.to_string());
    }
    println!("cargo:rerun-if-changed=translations");
    println!("cargo:rerun-if-env-changed=LRELEASE");
    Some(qrc_path)
}

fn main() {
    // Channel and commit shown in About and used by the in-app updater.
    // Nightly release and source-package builds set LOAF_CHANNEL=nightly.
    println!("cargo:rerun-if-env-changed=LOAF_CHANNEL");
    println!("cargo:rerun-if-env-changed=LOAF_BUILD_COMMIT");
    println!("cargo:rerun-if-changed=.git/HEAD");
    let channel = std::env::var("LOAF_CHANNEL").unwrap_or_else(|_| "stable".to_string());
    println!("cargo:rustc-env=LOAF_CHANNEL={channel}");
    let commit = std::env::var("LOAF_BUILD_COMMIT")
        .ok()
        .filter(|c| !c.is_empty())
        .or_else(|| {
            std::process::Command::new("git")
                .args(["rev-parse", "--short=7", "HEAD"])
                .output()
                .ok()
                .filter(|o| o.status.success())
                .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        })
        .unwrap_or_else(|| "unknown".to_string());
    println!("cargo:rustc-env=LOAF_BUILD_COMMIT={commit}");

    let builder = CxxQtBuilder::new_qml_module(
        QmlModule::new("app.loaf")
            .qml_file("qml/TerminalPanel.qml")
            .qml_file("qml/main.qml")
            .qml_file("qml/Theme.qml")
            .qml_file("qml/Messages.qml")
            .qml_file("qml/LoafIcon.qml")
            .qml_file("qml/SettingsView.qml")
            .qml_file("qml/PCView.qml")
            .qml_file("qml/DeviceView.qml")
            .qml_file("qml/PaneTools.qml")
            .qml_file("qml/FilePane.qml")
            .qml_file("qml/Sidebar.qml")
            .qml_file("qml/PickerWindow.qml")
            .qml_file("qml/QuickLook.qml")
            .qml_file("qml/PropertiesDialog.qml")
            .qml_file("qml/IconPickerDialog.qml")
            .qml_file("qml/BatchRenameDialog.qml")
            .qml_file("qml/FlashImageDialog.qml")
            .qml_file("qml/FormatDriveDialog.qml")
            .qml_file("qml/BtrfsDialog.qml")
            .qml_file("qml/ConflictDialog.qml")
            .qml_file("qml/ExtractDialog.qml")
            .qml_file("qml/CompressDialog.qml")
            .qml_file("qml/ShareLinkDialog.qml")
            .qml_file("qml/CloudAccountsDialog.qml")
            .qml_file("qml/LocalSendDialog.qml")
            .qml_file("qml/SyncthingDialog.qml")
            .qml_file("qml/UpdateNotesDialog.qml")
            .qml_file("qml/UpdateAvailableDialog.qml")
            .qml_file("qml/OperationsPanel.qml")
            .qml_file("qml/OperationCard.qml")
            .qml_file("qml/NotificationsPopup.qml")
            .qml_file("qml/Toast.qml")
            .qml_file("qml/editor/FileTabView.qml")
            .qml_file("qml/editor/LoafFileView.qml")
            .qml_file("qml/editor/FileIcon.qml")
            .qml_file("qml/editor/MarkdownText.qml")
            .qml_file("qml/editor/MarkdownBlock.qml")
            .qml_file("qml/editor/MarkdownView.qml")
            .qml_file("qml/editor/ReleaseNotesView.qml")
            .qml_file("qml/editor/TextEditorView.qml")
            .qml_file("qml/editor/PdfDocumentView.qml")
            .qml_file("qml/editor/ImageFileView.qml")
            .qml_file("qml/editor/UnsavedChangesDialog.qml")
            .qml_file("qml/editor/FileViewHeader.qml")
            .qml_file("qml/editor/ToolGroup.qml")
            .qml_file("qml/editor/ZoomGroup.qml")
            .qml_file("qml/editor/AudioPlayerView.qml")
            .qml_file("qml/editor/FontView.qml")
            .qml_file("qml/editor/EpubReaderView.qml")
            .qml_file("qml/editor/EpubPages.qml")
            .qml_file("qml/editor/OfficeView.qml")
            .qml_file("qml/editor/OfficeSlide.qml")
            .qml_file("qml/editor/SlideWords.qml")
            .qml_file("qml/editor/SlideMotion.qml")
            .qml_file("qml/editor/SlideShow.qml")
            .qml_file("qml/editor/OfficeSheet.qml")
            .qml_file("qml/editor/OfficeFileView.qml")
            .qml_file("qml/editor/TimelineClip.qml")
            .qml_file("qml/editor/CropFrame.qml")
            .qml_file("qml/editor/CropPointer.qml")
            .qml_file("qml/editor/VideoEditorView.qml")
            .qml_file("qml/editor/PdfElements.qml")
            .qml_file("qml/editor/VideoTimeline.qml")
            .qml_file("qml/editor/EditHistory.qml")
            .qml_file("qml/editor/AnnotationLayer.qml")
            .qml_file("qml/editor/AnnotationBar.qml")
            .qml_file("qml/components/FileGridCard.qml")
            .qml_file("qml/components/DiscCard.qml")
            .qml_file("qml/components/GameLaunchCarousel.qml")
            .qml_file("qml/components/InlineRename.qml")
            .qml_file("qml/components/LoafCheckBox.qml")
            .qml_file("qml/components/LoafRadio.qml")
            .qml_file("qml/components/LoafTextField.qml")
            .qml_file("qml/components/LoafPopup.qml")
            .qml_file("qml/components/LoafMenuItem.qml")
            .qml_file("qml/components/LoafMenu.qml")
            .qml_file("qml/components/LoafSelect.qml")
            .qml_file("qml/components/LoafSegmented.qml")
            .qml_file("qml/components/LoafQrCode.qml")
            .qml_file("qml/components/LoafShapeLoader.qml")
            .qml_file("qml/components/LoafSwitch.qml")
            .qml_file("qml/components/LoafSlider.qml")
            .qml_file("qml/components/LoafButton.qml")
            .qml_file("qml/components/LoafButtonGroup.qml")
            .qml_file("qml/components/SideRoundedRect.qml")
            .qml_file("qml/components/LoafCard.qml")
            .qml_file("qml/components/SectionHeader.qml")
            .qml_file("qml/components/PageDecoration.qml")
            .qml_file("qml/components/OpenWithDialog.qml")
            .qml_file("qml/components/ArrangeList.qml")
            .qml_file("qml/components/MenuCatalog.qml")
            .qml_file("qml/components/LoafDialog.qml")
            .qml_file("qml/components/ArchiveDirectoryTree.qml")
            .qml_file("qml/components/LoafColorPicker.qml")
            .qml_file("qml/components/GestureRecognizer.qml")
            .qml_file("qml/components/LoafTextPrompt.qml")
            .qml_file("qml/components/UsageBar.qml")
            .qml_file("qml/components/DiskUsageView.qml")
            .qml_file("qml/components/LoafListGroup.qml")
            .qml_file("qml/components/LoafSegmentBg.qml")
            .qml_file("qml/components/LoafJoinedRect.qml")
            .qml_file("qml/components/LoafCornerRect.qml")
            .qml_file("qml/components/LoafSegmentColumn.qml")
            .qml_file("qml/components/LoafListRow.qml")
            .qml_file("qml/components/DriveCard.qml")
            .qml_file("qml/components/RemoteCard.qml")
            .qml_file("qml/components/PathCompletions.qml")
            .qml_file("qml/components/TopIconButton.qml")
            .qml_file("qml/components/LoafTooltip.qml")
            .qml_file("qml/settings/PaletteEditorDialog.qml")
            .qml_file("qml/settings/PalettePreview.qml")
            .qml_file("qml/settings/PaletteStudio.qml")
            .qml_file("qml/settings/KeyList.qml")
            .qml_file("qml/settings/PaletteFiles.qml")
            .qml_file("qml/settings/SettingDivider.qml")
            .qml_file("qml/settings/SettingRow.qml")
            .qml_file("qml/settings/SettingCard.qml")
            .qml_file("qml/settings/AppearanceTab.qml")
            .qml_file("qml/settings/SidebarEditor.qml")
            .qml_file("qml/settings/TopBarEditor.qml")
            .qml_file("qml/settings/TextTab.qml")
            .qml_file("qml/settings/FilesTab.qml")
            .qml_file("qml/settings/DefaultAppsTab.qml")
            .qml_file("qml/settings/BehaviorTab.qml")
            .qml_file("qml/settings/AccessibilityTab.qml")
            .qml_file("qml/settings/ExperimentalTab.qml")
            .qml_file("qml/settings/ShareTab.qml")
            .qml_file("qml/settings/NetworkTab.qml")
            .qml_file("qml/settings/SyncTab.qml")
            .qml_file("qml/settings/ShortcutsTab.qml")
            .qml_file("qml/settings/AboutTab.qml")
            .qml_file("qml/settings/DevOptionsTab.qml")
            .qml_file("qml/settings/DevGallery.qml"),
    )
    .qt_module("DBus")
    .qt_module("Quick")
    .qt_module("Multimedia")
    .qrc("assets/resources.qrc")
    .file("src/native.rs")
    .file("src/pane.rs")
    .file("src/core.rs")
    .file("src/directory_tree.rs")
    .file("src/portal_bridge.rs")
    .cpp_file("cpp/loaf/native.h")
    .cpp_file("cpp/loaf/portal.h")
    .cpp_file("cpp/loaf/thumbnails.h")
    .cpp_file("cpp/loaf/highlighter.h")
    .cpp_file("cpp/loaf/annotations.h")
    .cpp_file("cpp/loaf/sharetray.h")
    .cpp_file("cpp/m3shapes/cubic.h")
    .cpp_file("cpp/m3shapes/corner_rounding.h")
    .cpp_file("cpp/m3shapes/feature.h")
    .cpp_file("cpp/m3shapes/rounded_polygon.h")
    .cpp_file("cpp/m3shapes/float_mapping.h")
    .cpp_file("cpp/m3shapes/morph.h")
    .cpp_file("cpp/m3shapes/shapes.h")
    .cpp_file("cpp/m3shapes/material_shape.h")
    .cpp_file("cpp/native.cpp")
    .cpp_file("cpp/portal.cpp")
    .cpp_file("cpp/thumbnails.cpp")
    .cpp_file("cpp/highlighter.cpp")
    .cpp_file("cpp/annotations.cpp")
    .cpp_file("cpp/sharetray.cpp")
    .cpp_file("cpp/m3shapes/cubic.cpp")
    .cpp_file("cpp/m3shapes/rounded_polygon.cpp")
    .cpp_file("cpp/m3shapes/float_mapping.cpp")
    .cpp_file("cpp/m3shapes/morph.cpp")
    .cpp_file("cpp/m3shapes/shapes.cpp")
    .cpp_file("cpp/m3shapes/material_shape.cpp");
    let builder = match compile_translations() {
        Some(qrc) => builder.qrc(qrc),
        None => builder,
    };
    // Our own headers live in cpp/ ("loaf/native.h").
    let builder = unsafe {
        builder.cc_builder(|cc| {
            cc.include("cpp");
        })
    };
    builder.build();
    let rustflags = std::env::var("CARGO_ENCODED_RUSTFLAGS").unwrap_or_default();
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux")
        && !rustflags.contains("-fuse-ld")
        && mold_is_usable()
    {
        println!("cargo:rustc-link-arg=-fuse-ld=mold");
    }
    println!("cargo:rerun-if-env-changed=CARGO_ENCODED_RUSTFLAGS");
    // Our C++ code in the cxx-qt static library uses these modules; with
    // --as-needed the early -l flags are dropped, so repeat them last.
    for lib in [
        "Qt6Quick",
        "Qt6Qml",
        "Qt6Multimedia",
        "Qt6MultimediaQuick",
        "Qt6DBus",
        "Qt6Gui",
        "Qt6Core",
    ] {
        println!("cargo:rustc-link-arg=-l{lib}");
    }
}

// mold 1.x (Ubuntu 22.04 ships 1.0.3) drops the static initializers that
// register the QML module, so the binary starts without main.qml. Only
// newer mold is trusted; otherwise the default linker is used.
fn mold_is_usable() -> bool {
    let Ok(out) = std::process::Command::new("mold").arg("--version").output() else {
        return false;
    };
    if !out.status.success() {
        return false;
    }
    let text = String::from_utf8_lossy(&out.stdout);
    text.split_whitespace()
        .nth(1)
        .and_then(|v| v.split('.').next())
        .and_then(|major| major.parse::<u32>().ok())
        .is_some_and(|major| major >= 2)
}
