option(LOAF_NO_PCH "Disable precompiled headers" OFF)

if(LOAF_ENABLE_ANALYZER)
    set(LOAF_NO_PCH ON)
endif()

if(NOT LOAF_NO_PCH)
    file(GENERATE
        OUTPUT "${CMAKE_BINARY_DIR}/pchstub.cpp"
        CONTENT "// intentionally empty\n"
    )
endif()

function(loaf_add_pchset arg_SETNAME)
    if(LOAF_NO_PCH)
        return()
    endif()

    cmake_parse_arguments(PARSE_ARGV 1 arg "" "" "HEADERS;DEPENDENCIES;LIBRARIES")

    set(LIBNAME "loaf-pchset-${arg_SETNAME}")

    add_library(${LIBNAME} STATIC EXCLUDE_FROM_ALL "${CMAKE_BINARY_DIR}/pchstub.cpp")
    set_target_properties(${LIBNAME} PROPERTIES AUTOMOC OFF)
    target_link_libraries(${LIBNAME} PRIVATE ${arg_LIBRARIES})
    foreach(dep IN LISTS arg_DEPENDENCIES)
        target_include_directories(${LIBNAME} SYSTEM PUBLIC
            $<TARGET_PROPERTY:${dep},INTERFACE_INCLUDE_DIRECTORIES>
        )
    endforeach()
    target_precompile_headers(${LIBNAME} PUBLIC ${arg_HEADERS})
endfunction()

function(loaf_pch arg_TARGET)
    if(LOAF_NO_PCH)
        return()
    endif()

    cmake_parse_arguments(PARSE_ARGV 1 arg "" "SET" "")

    set(PCH_TARGET "loaf-pchset-common")
    if(arg_SET AND TARGET "loaf-pchset-${arg_SET}")
        set(PCH_TARGET "loaf-pchset-${arg_SET}")
    endif()

    target_include_directories(${arg_TARGET} SYSTEM PRIVATE
        $<TARGET_PROPERTY:${PCH_TARGET},INTERFACE_INCLUDE_DIRECTORIES>
    )
    target_precompile_headers(${arg_TARGET} REUSE_FROM "${PCH_TARGET}")
endfunction()

loaf_add_pchset(common
    DEPENDENCIES
        Qt6::Core
        Qt6::Gui
        Qt6::Qml
        Qt6::Quick
        Qt6::DBus
        Qt6::Network
        Qt6::Concurrent
        Qt6::Svg
    LIBRARIES
        loaf_compile_options
        Qt6::Core
        Qt6::Gui
        Qt6::Qml
        Qt6::Quick
        Qt6::DBus
        Qt6::Network
        Qt6::Concurrent
        Qt6::Svg
    HEADERS
        "${CMAKE_SOURCE_DIR}/cpp/pch/loaf_pch.hpp"
)
