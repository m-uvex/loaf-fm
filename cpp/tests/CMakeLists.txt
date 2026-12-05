add_custom_target(loaf_tests)

function(loaf_add_test target_name source_file)
    add_executable(${target_name} ${source_file})
    target_link_libraries(${target_name}
        PRIVATE
            loaf_core_lib
            m3shapes_lib
            loaf_compile_options
            Qt6::Test
    )
    loaf_pch(${target_name})
    add_dependencies(loaf_tests ${target_name})
    add_test(NAME ${target_name} COMMAND ${target_name})
    set_tests_properties(${target_name} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endfunction()

loaf_add_test(CCoreSkeletonTest test_core_skeleton.cpp)
loaf_add_test(CMessageAndUtilTest test_message_and_util.cpp)
loaf_add_test(CSettingsStoreTest test_settings_store.cpp)
loaf_add_test(CThemeEngineTest test_theme_engine.cpp)
loaf_add_test(CApplicationStartupTest test_application_startup.cpp)
loaf_add_test(CDirectoryScannerTest test_directory_scanner.cpp)
loaf_add_test(CFolderWatcherTest test_folder_watcher.cpp)
loaf_add_test(CSizeTotalsTest test_size_totals.cpp)
loaf_add_test(CFilePaneModelTest test_file_pane_model.cpp)
loaf_add_test(CNativeAndShapesTest test_native_and_shapes.cpp)
loaf_add_test(CFileOperationsTest test_file_operations.cpp)
loaf_add_test(CTrashServiceTest test_trash_service.cpp)
loaf_add_test(CLoafCoreTest test_loaf_core.cpp)
loaf_add_test(CArchiveServiceTest test_archive_service.cpp)
loaf_add_test(CSearchServiceTest test_search_service.cpp)
loaf_add_test(CDesktopIntegrationTest test_desktop_integration.cpp)
loaf_add_test(CIconResolverTest test_icon_resolver.cpp)
loaf_add_test(CDriveManagerTest test_drive_manager.cpp)
loaf_add_test(CFileInfoProviderTest test_file_info_provider.cpp)
loaf_add_test(CPortalServiceTest test_portal_service.cpp)
loaf_add_test(CNetworkServiceTest test_network_service.cpp)
loaf_add_test(CMtpServiceTest test_mtp_service.cpp)
loaf_add_test(CUiModelsTest test_ui_models.cpp)
loaf_add_test(CUndoAndServicesTest test_undo_and_services.cpp)
loaf_add_test(CThumbnailRenderersTest test_thumbnail_renderers.cpp)
