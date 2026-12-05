cmake_minimum_required(VERSION 3.28)
project(loaf_thumb_prototypes LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 26)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Qt6 6.12 REQUIRED COMPONENTS Core Gui Pdf Multimedia)
find_package(PkgConfig REQUIRED)
pkg_check_modules(FFMPEG REQUIRED IMPORTED_TARGET libavformat libavcodec libavutil libswscale)
pkg_check_modules(MUPDF REQUIRED IMPORTED_TARGET mupdf)
pkg_check_modules(POPPLER_QT6 REQUIRED IMPORTED_TARGET poppler-qt6)

add_library(thumb_renderers STATIC
    thumbnail_renderer.hpp
    ffmpeg_thumbnail_renderer.hpp
    ffmpeg_thumbnail_renderer.cpp
    pdf_thumbnail_renderers.hpp
    pdf_thumbnail_renderers.cpp
    external_thumbnail_renderer.hpp
    external_thumbnail_renderer.cpp
    qtmultimedia_thumbnail_renderer.hpp
    qtmultimedia_thumbnail_renderer.cpp
)
target_compile_options(thumb_renderers PRIVATE -O2 -g -Wall -Wextra -Wpedantic)
target_link_libraries(thumb_renderers PUBLIC
    Qt6::Core
    Qt6::Gui
    Qt6::Pdf
    Qt6::Multimedia
    PkgConfig::FFMPEG
    PkgConfig::MUPDF
    PkgConfig::POPPLER_QT6
)

add_executable(loaf_thumb_worker thumb_worker_main.cpp)
target_compile_options(loaf_thumb_worker PRIVATE -O2 -g -Wall -Wextra -Wpedantic)
target_link_libraries(loaf_thumb_worker PRIVATE thumb_renderers)

add_executable(thumb_bench thumb_bench_main.cpp)
target_compile_options(thumb_bench PRIVATE -O2 -g -Wall -Wextra -Wpedantic)
target_link_libraries(thumb_bench PRIVATE thumb_renderers)
