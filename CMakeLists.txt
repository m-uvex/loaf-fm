cmake_minimum_required(VERSION 3.28)

project(
    loaf
    VERSION 0.6.0
    DESCRIPTION "Material 3 Expressive file manager in C++26, Qt 6, QML, and GLSL"
    LANGUAGES CXX
)

# Drop Nix store dirs from implicit include lists so compile_commands.json keeps
# real target includes explicit while re-injecting the GCC/glibc toolchain dirs.
set(LOAF_TOOLCHAIN_REGEX "nix/store.*(gcc|glibc)")
set(LOAF_NIX_TOOLCHAIN_DIRS ${CMAKE_CXX_IMPLICIT_INCLUDE_DIRECTORIES})
list(FILTER LOAF_NIX_TOOLCHAIN_DIRS INCLUDE REGEX "${LOAF_TOOLCHAIN_REGEX}")
list(FILTER CMAKE_CXX_IMPLICIT_INCLUDE_DIRECTORIES EXCLUDE REGEX "nix/store")
foreach(LOAF_DIR IN LISTS LOAF_NIX_TOOLCHAIN_DIRS)
    add_compile_options(-isystem${LOAF_DIR})
endforeach()

set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
set(CMAKE_AUTORCC ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_AUTOGEN_ORIGIN_DEPENDS OFF)
set(CMAKE_AUTOGEN_PARALLEL AUTO)

# Enforce GCC 16+
if(NOT CMAKE_CXX_COMPILER_ID STREQUAL "GNU" OR CMAKE_CXX_COMPILER_VERSION VERSION_LESS "16.0")
    message(FATAL_ERROR
        "loaf requires GCC 16 or newer (found ${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION})."
    )
endif()

# Build options
option(LOAF_PRODUCTION "Enable production defaults (LTO, contracts=ignore)" OFF)
option(LOAF_ENABLE_TESTS "Build Qt Test unit test suite" ON)
option(LOAF_ENABLE_SANITIZERS "Enable ASan and UBSan" OFF)
option(LOAF_ENABLE_ANALYZER "Enable GCC -fanalyzer static analysis" OFF)
option(LOAF_ENABLE_WERROR "Treat compiler warnings as errors (CI)" OFF)
set(LOAF_CONTRACTS "auto" CACHE STRING "C++26 contracts semantic (auto, enforce, observe, ignore, quick_enforce)")
set_property(CACHE LOAF_CONTRACTS PROPERTY STRINGS auto enforce observe ignore quick_enforce)

if(LOAF_CONTRACTS STREQUAL "auto")
    if(LOAF_PRODUCTION)
        set(LOAF_CONTRACTS_SEMANTIC "ignore")
    else()
        set(LOAF_CONTRACTS_SEMANTIC "enforce")
    endif()
else()
    set(LOAF_CONTRACTS_SEMANTIC "${LOAF_CONTRACTS}")
endif()

# Optional ccache & mold for fast iteration
find_program(CCACHE_PROGRAM ccache)
if(CCACHE_PROGRAM AND NOT CMAKE_CXX_COMPILER_LAUNCHER)
    set(CMAKE_CXX_COMPILER_LAUNCHER "${CCACHE_PROGRAM}")
endif()

find_program(MOLD_LINKER mold)
if(MOLD_LINKER)
    add_link_options(-fuse-ld=mold)
endif()

if(LOAF_PRODUCTION)
    include(CheckIPOSupported)
    check_ipo_supported(RESULT ipo_supported OUTPUT ipo_error)
    if(ipo_supported)
        set(CMAKE_INTERPROCEDURAL_OPTIMIZATION ON)
    endif()
endif()

# Build metadata (channel + short git commit)
if(DEFINED ENV{LOAF_CHANNEL} AND NOT "$ENV{LOAF_CHANNEL}" STREQUAL "")
    set(LOAF_CHANNEL "$ENV{LOAF_CHANNEL}")
else()
    set(LOAF_CHANNEL "stable")
endif()

if(DEFINED ENV{LOAF_BUILD_COMMIT} AND NOT "$ENV{LOAF_BUILD_COMMIT}" STREQUAL "")
    set(LOAF_BUILD_COMMIT "$ENV{LOAF_BUILD_COMMIT}")
else()
    find_package(Git QUIET)
    if(GIT_FOUND)
        execute_process(
            COMMAND "${GIT_EXECUTABLE}" rev-parse --short=7 HEAD
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
            OUTPUT_VARIABLE LOAF_BUILD_COMMIT
            OUTPUT_STRIP_TRAILING_WHITESPACE
            ERROR_QUIET
        )
    endif()
    if(NOT LOAF_BUILD_COMMIT)
        set(LOAF_BUILD_COMMIT "unknown")
    endif()
endif()

# Qt 6.12 & system dependencies
set(CMAKE_CXX_STANDARD 26)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Qt6 6.12 REQUIRED COMPONENTS
    Core
    Gui
    Qml
    Quick
    QuickControls2
    DBus
    Network
    Concurrent
    ShaderTools
    LinguistTools
)

if(LOAF_ENABLE_TESTS)
    find_package(Qt6 6.12 REQUIRED COMPONENTS Test)
endif()

find_package(PkgConfig REQUIRED)
pkg_check_modules(QRENCODE REQUIRED IMPORTED_TARGET libqrencode)
pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil libswscale)
pkg_check_modules(MUPDF REQUIRED IMPORTED_TARGET mupdf)
pkg_check_modules(LIBPNG REQUIRED IMPORTED_TARGET libpng)

qt_standard_project_setup(REQUIRES 6.12)

# Shared compile/link flags for Loaf targets
add_library(loaf_compile_options INTERFACE)
target_compile_options(loaf_compile_options INTERFACE
    -freflection
    -fcontracts
    -fcontract-evaluation-semantic=${LOAF_CONTRACTS_SEMANTIC}
    -Wall
    -Wextra
    -Wpedantic
    -Wshadow
    -Wnon-virtual-dtor
    -Woverloaded-virtual
    -Wformat=2
    -Werror=return-type
)
target_link_libraries(loaf_compile_options INTERFACE stdc++exp)
target_compile_definitions(loaf_compile_options INTERFACE
    LOAF_VERSION="${PROJECT_VERSION}"
    LOAF_CHANNEL="${LOAF_CHANNEL}"
    LOAF_BUILD_COMMIT="${LOAF_BUILD_COMMIT}"
    LOAF_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}"
)

if(LOAF_ENABLE_WERROR)
    target_compile_options(loaf_compile_options INTERFACE -Werror)
endif()

if(LOAF_ENABLE_ANALYZER)
    target_compile_options(loaf_compile_options INTERFACE
        -fanalyzer
        -Wno-analyzer-malloc-leak
    )
endif()

if(LOAF_ENABLE_SANITIZERS)
    target_compile_options(loaf_compile_options INTERFACE
        -fsanitize=address,undefined
        -fno-omit-frame-pointer
    )
    target_link_options(loaf_compile_options INTERFACE
        -fsanitize=address,undefined
    )
endif()

include(cmake/pch.cmake)

# Pure C++ backend static library (linked directly by unit tests without QML AOT)
qt_add_library(loaf_core_lib STATIC)

target_sources(loaf_core_lib PRIVATE
    cpp/src/core/error.hpp
    cpp/src/core/reflection_util.hpp
    cpp/src/core/util.hpp
    cpp/src/core/util.cpp
    cpp/src/core/message.hpp
    cpp/src/core/message.cpp
    cpp/src/core/settings_store.hpp
    cpp/src/core/settings_store.cpp
    cpp/src/core/startup.hpp
    cpp/src/core/startup.cpp
    cpp/src/core/undo_stack.hpp
    cpp/src/core/undo_stack.cpp
    cpp/src/core/core_helpers.hpp
    cpp/src/core/core_helpers.cpp
    cpp/src/core/loaf_core.hpp
    cpp/src/core/loaf_core.cpp
    cpp/src/fs/directory_scanner.hpp
    cpp/src/fs/directory_scanner.cpp
    cpp/src/fs/folder_watcher.hpp
    cpp/src/fs/folder_watcher.cpp
    cpp/src/fs/size_totals.hpp
    cpp/src/fs/size_totals.cpp
    cpp/src/fs/file_operation_runner.hpp
    cpp/src/fs/file_operation_runner.cpp
    cpp/src/fs/trash_service.hpp
    cpp/src/fs/trash_service.cpp
    cpp/src/fs/archive_service.hpp
    cpp/src/fs/archive_service.cpp
    cpp/src/fs/search_service.hpp
    cpp/src/fs/search_service.cpp
    cpp/src/fs/file_pane_model.hpp
    cpp/src/fs/file_pane_model.cpp
    cpp/src/desktop/theme_engine.hpp
    cpp/src/desktop/theme_engine.cpp
    cpp/src/desktop/native_bridge.hpp
    cpp/src/desktop/native_bridge.cpp
    cpp/src/desktop/mime_matcher.hpp
    cpp/src/desktop/mime_matcher.cpp
    cpp/src/desktop/thumbnail_renderer.hpp
    cpp/src/desktop/ffmpeg_thumbnail_renderer.hpp
    cpp/src/desktop/ffmpeg_thumbnail_renderer.cpp
    cpp/src/desktop/mupdf_thumbnail_renderer.hpp
    cpp/src/desktop/mupdf_thumbnail_renderer.cpp
    cpp/src/desktop/thumbnail_provider.hpp
    cpp/src/desktop/thumbnail_provider.cpp
    cpp/src/desktop/icon_resolver.hpp
    cpp/src/desktop/icon_resolver.cpp
    cpp/src/desktop/desktop_integration.hpp
    cpp/src/desktop/desktop_integration.cpp
    cpp/src/desktop/drive_manager.hpp
    cpp/src/desktop/drive_manager.cpp
    cpp/src/desktop/file_info_provider.hpp
    cpp/src/desktop/file_info_provider.cpp
    cpp/src/desktop/portal_service.hpp
    cpp/src/desktop/portal_service.cpp
    cpp/src/network/network_service.hpp
    cpp/src/network/network_service.cpp
    cpp/src/network/mtp_service.hpp
    cpp/src/network/mtp_service.cpp
    cpp/src/network/share_service.hpp
    cpp/src/network/share_service.cpp
    cpp/src/graphics/qr_code_item.hpp
    cpp/src/graphics/qr_code_item.cpp
    cpp/src/graphics/selection_overlay_item.hpp
    cpp/src/graphics/selection_overlay_item.cpp
    cpp/src/ui/batch_rename_model.hpp
    cpp/src/ui/batch_rename_model.cpp
    cpp/src/ui/keymap_registry.hpp
    cpp/src/ui/keymap_registry.cpp
    cpp/src/ui/loaf_format.hpp
    cpp/src/ui/loaf_format.cpp
    cpp/src/ui/theme_palette.hpp
    cpp/src/ui/theme_palette.cpp
)

target_include_directories(loaf_core_lib
    PUBLIC
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/src"
)

target_link_libraries(loaf_core_lib
    PUBLIC
        Qt6::Core
        Qt6::Gui
        Qt6::Qml
        Qt6::Quick
        Qt6::DBus
        Qt6::Network
        Qt6::Concurrent
        PkgConfig::QRENCODE
    PRIVATE
        PkgConfig::FFMPEG
        PkgConfig::MUPDF
        PkgConfig::LIBPNG
        loaf_compile_options
)

qt_extract_metatypes(loaf_core_lib)
loaf_pch(loaf_core_lib)

# Acyclic QML sub-modules:
# Loaf.Core -> Loaf.Theme -> Loaf.Shaders -> Loaf.Components -> {Loaf.FilePane, Loaf.Dialogs, Loaf.Settings} -> Loaf.App -> Loaf
set(QT_QML_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}")

qt_add_library(loaf_qml_core STATIC)
target_link_libraries(loaf_qml_core PUBLIC loaf_core_lib PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_core)
qt_add_qml_module(loaf_qml_core
    URI Loaf.Core
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Core"
    DEPENDENCIES QtQuick
    SOURCES
        cpp/src/qml_types.hpp
)

qt_add_library(loaf_qml_theme STATIC)
target_link_libraries(loaf_qml_theme PUBLIC loaf_qml_core PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_theme)
qt_add_qml_module(loaf_qml_theme
    URI Loaf.Theme
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Theme"
    DEPENDENCIES Loaf.Core
    QML_FILES
        qml/theme/Messages.qml
        qml/theme/Theme.qml
)

qt_add_library(loaf_qml_shaders STATIC)
target_link_libraries(loaf_qml_shaders PUBLIC Qt6::Qml Qt6::Quick PRIVATE loaf_compile_options)
qt_add_qml_module(loaf_qml_shaders
    URI Loaf.Shaders
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Shaders"
    QML_FILES
        qml/shaders/CircularProgress.qml
        qml/shaders/RoundedImage.qml
        qml/shaders/WavyUsageBar.qml
)
qt_add_shaders(loaf_qml_shaders "loaf_shaders"
    PREFIX "/qt/qml/Loaf/Shaders"
    BASE "${CMAKE_CURRENT_SOURCE_DIR}"
    FILES
        shaders/wavy_usage_bar.frag
        shaders/rounded_image.frag
        shaders/circular_progress.frag
    GLSL "100 es,120,150"
    HLSL 50
    MSL 12
)

# M3Shapes QML plugin module (preserved as a plugin per architecture rules)
qt_add_library(m3shapes_lib STATIC)
qt_add_qml_module(m3shapes_lib
    URI M3Shapes
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/M3Shapes"
    SOURCES
        cpp/m3shapes/corner_rounding.h
        cpp/m3shapes/cubic.h
        cpp/m3shapes/cubic.cpp
        cpp/m3shapes/feature.h
        cpp/m3shapes/float_mapping.h
        cpp/m3shapes/float_mapping.cpp
        cpp/m3shapes/rounded_polygon.h
        cpp/m3shapes/rounded_polygon.cpp
        cpp/m3shapes/morph.h
        cpp/m3shapes/morph.cpp
        cpp/m3shapes/shapes.h
        cpp/m3shapes/shapes.cpp
        cpp/m3shapes/material_shape.h
        cpp/m3shapes/material_shape.cpp
)
target_include_directories(m3shapes_lib
    PUBLIC
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp"
    PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/m3shapes"
)
target_link_libraries(m3shapes_lib PUBLIC Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick)

qt_add_library(loaf_qml_components STATIC)
target_link_libraries(loaf_qml_components PUBLIC loaf_qml_core loaf_qml_theme loaf_qml_shaders m3shapes_lib PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_components)
qt_add_qml_module(loaf_qml_components
    URI Loaf.Components
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Components"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders M3Shapes
    QML_FILES
        qml/components/ExpressiveSpinner.qml
        qml/components/InlineRename.qml
        qml/components/LazyOverlayLoader.qml
        qml/components/LoafButton.qml
        qml/components/LoafButtonGroup.qml
        qml/components/LoafCheckBox.qml
        qml/components/LoafDialog.qml
        qml/components/LoafIcon.qml
        qml/components/LoafListGroup.qml
        qml/components/LoafListRow.qml
        qml/components/LoafMenu.qml
        qml/components/LoafMenuItem.qml
        qml/components/LoafPopup.qml
        qml/components/LoafQrCode.qml
        qml/components/LoafRadio.qml
        qml/components/LoafScrollBar.qml
        qml/components/LoafSegmented.qml
        qml/components/LoafSelect.qml
        qml/components/LoafSlider.qml
        qml/components/LoafSwitch.qml
        qml/components/LoafTextField.qml
        qml/components/LoafTextPrompt.qml
        qml/components/LoafTooltip.qml
        qml/components/PopInBehavior.qml
        qml/components/SectionHeader.qml
        qml/components/ThemedIcon.qml
        qml/components/TopIconButton.qml
        qml/components/UsageBar.qml
)

qt_add_library(loaf_qml_filepane STATIC)
target_link_libraries(loaf_qml_filepane PUBLIC loaf_qml_components PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_filepane)
qt_add_qml_module(loaf_qml_filepane
    URI Loaf.FilePane
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/FilePane"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders Loaf.Components M3Shapes
    QML_FILES
        qml/filepane/FileGridCard.qml
        qml/filepane/FilePane.qml
)

qt_add_library(loaf_qml_dialogs STATIC)
target_link_libraries(loaf_qml_dialogs PUBLIC loaf_qml_components PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_dialogs)
qt_add_qml_module(loaf_qml_dialogs
    URI Loaf.Dialogs
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Dialogs"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders Loaf.Components M3Shapes
    QML_FILES
        qml/dialogs/BatchRenameDialog.qml
        qml/dialogs/ConfirmDialog.qml
        qml/dialogs/ConflictDialog.qml
        qml/dialogs/IconPickerDialog.qml
        qml/dialogs/NetworkDriveDialog.qml
        qml/dialogs/PasswordDialog.qml
        qml/dialogs/PlaceEditDialog.qml
        qml/dialogs/PropertiesDialog.qml
        qml/dialogs/QuickLook.qml
        qml/dialogs/QuickLookFallbackView.qml
        qml/dialogs/QuickLookImageView.qml
        qml/dialogs/QuickLookTextView.qml
        qml/dialogs/ShareLinkDialog.qml
)

set_source_files_properties(qml/settings/SettingsSearch.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_library(loaf_qml_settings STATIC)
target_link_libraries(loaf_qml_settings PUBLIC loaf_qml_components PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_settings)
qt_add_qml_module(loaf_qml_settings
    URI Loaf.Settings
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/Settings"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders Loaf.Components M3Shapes
    QML_FILES
        qml/settings/AboutTab.qml
        qml/settings/AccessibilityTab.qml
        qml/settings/AppearanceTab.qml
        qml/settings/BehaviorTab.qml
        qml/settings/DefaultAppsTab.qml
        qml/settings/ExperimentalTab.qml
        qml/settings/FilesTab.qml
        qml/settings/NetworkTab.qml
        qml/settings/SettingCard.qml
        qml/settings/SettingDivider.qml
        qml/settings/SettingRow.qml
        qml/settings/SettingsNavButton.qml
        qml/settings/SettingsSearch.qml
        qml/settings/SettingsView.qml
        qml/settings/ShareTab.qml
        qml/settings/ShortcutsTab.qml
        qml/settings/TextTab.qml
)

qt_add_library(loaf_qml_app STATIC)
target_link_libraries(loaf_qml_app PUBLIC loaf_qml_filepane loaf_qml_dialogs loaf_qml_settings PRIVATE loaf_compile_options)
loaf_pch(loaf_qml_app)
qt_add_qml_module(loaf_qml_app
    URI Loaf.App
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf/App"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders Loaf.Components Loaf.FilePane Loaf.Dialogs Loaf.Settings M3Shapes
    QML_FILES
        qml/app/DriveCard.qml
        qml/app/OperationsPanel.qml
        qml/app/PCView.qml
        qml/app/PickerWindow.qml
        qml/app/RemoteCard.qml
        qml/app/Sidebar.qml
        qml/app/Toast.qml
)

# Entry QML module ("Loaf") — main.qml + translations
qt_add_library(loaf_backend STATIC)
target_link_libraries(loaf_backend
    PUBLIC
        loaf_qml_app
    PRIVATE
        loaf_compile_options
)
loaf_pch(loaf_backend)

qt_add_qml_module(loaf_backend
    URI Loaf
    VERSION 1.0
    RESOURCE_PREFIX /qt/qml
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Loaf"
    DEPENDENCIES Loaf.Core Loaf.Theme Loaf.Shaders Loaf.Components Loaf.FilePane Loaf.Dialogs Loaf.Settings Loaf.App M3Shapes
    QML_FILES
        qml/main.qml
)

# Translations (translations/*.ts -> embedded under :/i18n)
file(GLOB LOAF_TS_FILES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/translations/*.ts")
if(LOAF_TS_FILES)
    qt_add_translations(loaf_backend
        TS_FILES ${LOAF_TS_FILES}
        RESOURCE_PREFIX "/i18n"
    )
endif()

# Main executable
qt_add_executable(loaf
    cpp/src/main.cpp
    assets/resources.qrc
)

target_link_libraries(loaf
    PRIVATE
        loaf_backend
        loaf_backendplugin
        loaf_qml_core
        loaf_qml_coreplugin
        loaf_qml_theme
        loaf_qml_themeplugin
        loaf_qml_shaders
        loaf_qml_shadersplugin
        loaf_qml_components
        loaf_qml_componentsplugin
        loaf_qml_filepane
        loaf_qml_filepaneplugin
        loaf_qml_dialogs
        loaf_qml_dialogsplugin
        loaf_qml_settings
        loaf_qml_settingsplugin
        loaf_qml_app
        loaf_qml_appplugin
        m3shapes_lib
        m3shapes_libplugin
        loaf_compile_options
        Qt6::QuickControls2
)
loaf_pch(loaf)

# Unit tests
if(LOAF_ENABLE_TESTS)
    enable_testing()
    add_subdirectory(cpp/tests)
endif()

# Install rules
include(GNUInstallDirs)
install(TARGETS loaf RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(FILES packaging/assets/loaf.desktop DESTINATION "${CMAKE_INSTALL_DATADIR}/applications")
install(FILES packaging/assets/loaf.portal DESTINATION "${CMAKE_INSTALL_DATADIR}/xdg-desktop-portal/portals")
install(DIRECTORY packaging/assets/icons/hicolor DESTINATION "${CMAKE_INSTALL_DATADIR}/icons")

install(CODE "
    file(READ \"${CMAKE_CURRENT_SOURCE_DIR}/packaging/assets/org.freedesktop.impl.portal.desktop.loaf.service\" LOAF_DBUS_CONTENT)
    string(REPLACE \"Exec=/usr/bin/loaf\" \"Exec=\${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_BINDIR}/loaf\" LOAF_DBUS_CONTENT \"\${LOAF_DBUS_CONTENT}\")
    set(LOAF_DBUS_DIR \"\$ENV{DESTDIR}\${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_DATADIR}/dbus-1/services\")
    file(MAKE_DIRECTORY \"\${LOAF_DBUS_DIR}\")
    file(WRITE \"\${LOAF_DBUS_DIR}/org.freedesktop.impl.portal.desktop.loaf.service\" \"\${LOAF_DBUS_CONTENT}\")
")

# Convenience format-check target
find_program(CLANG_FORMAT_PROGRAM clang-format)
if(CLANG_FORMAT_PROGRAM)
    file(GLOB_RECURSE LOAF_CPP_SOURCES CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/src/*.hpp"
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/src/*.cpp"
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/pch/*.hpp"
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/tests/*.hpp"
        "${CMAKE_CURRENT_SOURCE_DIR}/cpp/tests/*.cpp"
    )
    add_custom_target(format_check
        COMMAND "${CLANG_FORMAT_PROGRAM}" --dry-run --Werror ${LOAF_CPP_SOURCES}
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Checking C++ formatting with clang-format"
    )
endif()

find_program(QMLFORMAT_PROGRAM qmlformat)
if(QMLFORMAT_PROGRAM)
    add_custom_target(qml_format_check
        COMMAND "${CMAKE_COMMAND}"
            "-DQMLFORMAT_PROGRAM=${QMLFORMAT_PROGRAM}"
            "-DSOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/check_qmlformat.cmake"
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        COMMENT "Checking QML formatting with qmlformat"
    )
endif()

message(STATUS "loaf ${PROJECT_VERSION} (${LOAF_CHANNEL}, commit ${LOAF_BUILD_COMMIT})")
message(STATUS "  Compiler:   ${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION}")
message(STATUS "  Qt:         ${Qt6_VERSION}")
message(STATUS "  PCH disabled: ${LOAF_NO_PCH}")
message(STATUS "  Contracts:  ${LOAF_CONTRACTS_SEMANTIC}")
message(STATUS "  Sanitizers: ${LOAF_ENABLE_SANITIZERS}")
message(STATUS "  Analyzer:   ${LOAF_ENABLE_ANALYZER}")
