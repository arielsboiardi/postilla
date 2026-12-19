# SPDX-License-Identifier: GPL-3.0-or-later
cmake_minimum_required(VERSION 3.21)

project(Postilla VERSION 0.6.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# QtQuick.Shapes is only imported from QML, so it needs no CMake package (Qt 6.10 has none).
find_package(Qt6 6.9 REQUIRED COMPONENTS Quick QuickControls2 QuickDialogs2 Svg Widgets PrintSupport)
qt_standard_project_setup(REQUIRES 6.9)

# ---- MuPDF ------------------------------------------------------------------
# Found as an installed library: Homebrew on macOS, libmupdf-dev on Debian/Ubuntu,
# mupdf on Fedora/Arch, vcpkg on Windows. Point MUPDF_ROOT at a custom install.
find_path(MUPDF_INCLUDE_DIR mupdf/fitz.h HINTS ${MUPDF_ROOT} PATH_SUFFIXES include)
find_library(MUPDF_LIBRARY NAMES mupdf libmupdf HINTS ${MUPDF_ROOT} PATH_SUFFIXES lib)
find_library(MUPDF_THIRD_LIBRARY NAMES mupdf-third libmupdf-third HINTS ${MUPDF_ROOT} PATH_SUFFIXES lib)
if(NOT MUPDF_INCLUDE_DIR OR NOT MUPDF_LIBRARY)
    message(FATAL_ERROR "MuPDF not found. Install it (see desktop/README.md) or set MUPDF_ROOT.")
endif()

add_library(mupdf::mupdf INTERFACE IMPORTED)
target_include_directories(mupdf::mupdf INTERFACE ${MUPDF_INCLUDE_DIR})
target_link_libraries(mupdf::mupdf INTERFACE ${MUPDF_LIBRARY})
if(MUPDF_THIRD_LIBRARY)
    target_link_libraries(mupdf::mupdf INTERFACE ${MUPDF_THIRD_LIBRARY})
endif()

# MuPDF's Visual Studio solution (platform/win32/mupdf.sln) leaves its bundled libraries
# (libthirdparty.lib, libharfbuzz.lib, ...) as separate files next to libmupdf.lib.
if(MSVC)
    get_filename_component(MUPDF_LIBRARY_DIR ${MUPDF_LIBRARY} DIRECTORY)
    file(GLOB MUPDF_EXTRA_LIBRARIES ${MUPDF_LIBRARY_DIR}/lib*.lib)
    list(FILTER MUPDF_EXTRA_LIBRARIES EXCLUDE REGEX "/libmupdf\\.lib$|/libmutool\\.lib$")
    target_link_libraries(mupdf::mupdf INTERFACE ${MUPDF_EXTRA_LIBRARIES} advapi32 gdi32 user32)
endif()

# A static libmupdf (as Linux distributions ship it) doesn't carry its dependencies.
if(MUPDF_LIBRARY MATCHES "\\.a$")
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(MUPDF_DEPS REQUIRED IMPORTED_TARGET
        freetype2 harfbuzz libopenjp2 libjpeg zlib)
    pkg_check_modules(MUPDF_OPTIONAL_DEPS IMPORTED_TARGET gumbo)
    find_library(JBIG2DEC_LIBRARY jbig2dec REQUIRED)
    find_library(MUJS_LIBRARY mujs)
    target_link_libraries(mupdf::mupdf INTERFACE PkgConfig::MUPDF_DEPS ${JBIG2DEC_LIBRARY} m)
    if(MUPDF_OPTIONAL_DEPS_FOUND)
        target_link_libraries(mupdf::mupdf INTERFACE PkgConfig::MUPDF_OPTIONAL_DEPS)
    endif()
    if(MUJS_LIBRARY)
        target_link_libraries(mupdf::mupdf INTERFACE ${MUJS_LIBRARY})
    endif()
endif()

# ---- QWindowKit (Windows and Linux) ----------------------------------------------
# Lets the tabs share the title bar, with the window buttons drawn by the app, while
# keeping the system's snapping, shadow and resizing. (On macOS the window uses Qt's own
# ExpandedClientAreaHint and the system's buttons.) An installed copy is used if found;
# otherwise a pinned release is downloaded at configure time.
if(NOT APPLE)
    find_package(QWindowKit 1.5 QUIET COMPONENTS Quick)
    if(NOT TARGET QWindowKit::Quick)
        # QWindowKit uses Qt's private APIs; Qt 6.10+ wants those asked for by name.
        # (That ties the build to this Qt version, as Qt warns; the app ships with its Qt.)
        set(QT_NO_PRIVATE_MODULE_WARNING ON)
        find_package(Qt6 REQUIRED COMPONENTS CorePrivate GuiPrivate QuickPrivate)
        # Its CMake files predate this policy and rely on the old behaviour.
        set(CMAKE_POLICY_DEFAULT_CMP0219 OLD)
        include(FetchContent)
        set(QWINDOWKIT_BUILD_STATIC ON CACHE BOOL "" FORCE)
        set(QWINDOWKIT_BUILD_WIDGETS OFF CACHE BOOL "" FORCE)
        set(QWINDOWKIT_BUILD_QUICK ON CACHE BOOL "" FORCE)
        set(QWINDOWKIT_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
        set(QWINDOWKIT_INSTALL OFF CACHE BOOL "" FORCE)
        set(QWINDOWKIT_ENABLE_STYLE_AGENT OFF CACHE BOOL "" FORCE)
        FetchContent_Declare(qwindowkit
            GIT_REPOSITORY https://github.com/stdware/qwindowkit.git
            GIT_TAG 35e88f3655720ed0537c7dd1dde243bf4a70c94c # 1.5.0
            GIT_SUBMODULES_RECURSE ON
            GIT_SHALLOW OFF
            SYSTEM)
        FetchContent_MakeAvailable(qwindowkit)
    endif()
endif()

# ---- Core: everything but main(), shared by the app and the tests ------------
qt_add_library(postilla_core STATIC)

set_source_files_properties(qml/Theme.qml qml/AppSettings.qml qml/Shortcuts.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(postilla_core
    URI Postilla
    VERSION 1.0
    OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/Postilla
    QML_FILES
        qml/Main.qml
        qml/Theme.qml
        qml/AppSettings.qml
        qml/Shortcuts.qml
        qml/Icon.qml
        qml/Island.qml
        qml/ChromeButton.qml
        qml/SplitButton.qml
        qml/EmptyPanel.qml
        qml/TabBar.qml
        qml/HomeView.qml
        qml/DocumentPane.qml
        qml/DocumentView.qml
        qml/BarFade.qml
        qml/TopBar.qml
        qml/ModeSwitch.qml
        qml/PageIsland.qml
        qml/StylePopup.qml
        qml/LineStyleControls.qml
        qml/PercentSlider.qml
        qml/Caption.qml
        qml/PanelButton.qml
        qml/FormatBar.qml
        qml/ColorWell.qml
        qml/ToolTipStyle.qml
        qml/Sidebar.qml
        qml/PageThumbnail.qml
        qml/PageOverview.qml
        qml/LinkPreview.qml
        qml/NoteCard.qml
        qml/PostItIcon.qml
        qml/DocumentInfoWindow.qml
        qml/AppActions.qml
        qml/AppMenus.qml
        qml/Menu.qml
        qml/MenuItem.qml
        qml/MenuSeparator.qml
        qml/WindowButtons.qml
        qml/UnlockView.qml
        qml/AlertDialog.qml
        qml/PageRangeDialog.qml
        qml/PrintDialog.qml
        qml/ToggleSwitch.qml
        qml/PreferencesWindow.qml
        qml/DialogButton.qml
        qml/ColorChoice.qml
        qml/StampMenuItem.qml
        qml/StampMenu.qml
        qml/SignatureDialog.qml
        qml/TextStampDialog.qml
        qml/Presentation.qml
    SOURCES
        src/PdfDocument.h src/PdfDocument.cpp
        src/PageImageProvider.h src/PageImageProvider.cpp
        src/PageAppearance.h src/PageAppearance.cpp
        src/LinkPreviewer.h src/LinkPreviewer.cpp
        src/TextSelection.h src/TextSelection.cpp
        src/FixedLineHeight.h src/FixedLineHeight.cpp
        src/SystemFonts.h src/SystemFonts.cpp
        src/DocumentRegistry.h src/DocumentRegistry.cpp
        src/engine/AnnotationExport.h src/engine/AnnotationExport.cpp
        src/engine/MuDocument.h src/engine/MuDocument.cpp
        src/engine/Spline.h src/engine/Spline.cpp
        src/engine/TextLayout.h src/engine/TextLayout.cpp
        src/Workspace.h src/Workspace.cpp
        src/RecentFiles.h src/RecentFiles.cpp
        src/ReadingPositions.h src/ReadingPositions.cpp
        src/OutlineModel.h src/OutlineModel.cpp
        src/SearchModel.h src/SearchModel.cpp
        src/IconProvider.h src/IconProvider.cpp
        src/FileThumbnailProvider.h src/FileThumbnailProvider.cpp
        src/Platform.h src/Platform.cpp
        src/WindowFrame.h src/WindowFrame.cpp
        src/Printing.h src/Printing.cpp
        src/Stamps.h src/Stamps.cpp
)

file(GLOB POSTILLA_ICONS RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} CONFIGURE_DEPENDS icons/*.svg)
qt_add_resources(postilla_core "icons" PREFIX "/" FILES ${POSTILLA_ICONS})

target_include_directories(postilla_core PUBLIC src)
# PrintSupport (QPrinter) is built on Widgets.
target_link_libraries(postilla_core PUBLIC Qt6::Gui Qt6::Quick Qt6::QuickControls2 Qt6::Svg
    Qt6::Widgets Qt6::PrintSupport mupdf::mupdf)
if(TARGET QWindowKit::Quick)
    target_link_libraries(postilla_core PUBLIC QWindowKit::Quick)
    target_compile_definitions(postilla_core PRIVATE POSTILLA_HAS_QWINDOWKIT)
endif()

if(CMAKE_CXX_COMPILER_ID MATCHES "Clang|GNU")
    target_compile_options(postilla_core PRIVATE -Wall -Wextra)
endif()

# Windows: the printer driver's own settings window (DocumentProperties), its settings
# handed to Qt's print engine.
if(WIN32)
    find_package(Qt6 REQUIRED COMPONENTS PrintSupportPrivate)
    target_sources(postilla_core PRIVATE src/PrintersWin.cpp)
    target_link_libraries(postilla_core PRIVATE Qt6::PrintSupportPrivate winspool)
endif()

# Linux: the printer driver's options (its PPD, through CUPS) for Printer Settings….
# POSTILLA_CUPS_ON_MAC builds that on macOS too, to run its tests there (macOS has CUPS,
# but Qt prints through the system there and leaves the options out).
option(POSTILLA_CUPS_ON_MAC "Build the Linux printer settings on macOS, for its tests" OFF)
if((UNIX AND NOT APPLE) OR POSTILLA_CUPS_ON_MAC)
    find_package(Cups REQUIRED)
    target_sources(postilla_core PRIVATE src/PrintersCups.cpp)
    target_link_libraries(postilla_core PRIVATE Cups::Cups)
    target_compile_definitions(postilla_core PUBLIC POSTILLA_HAS_CUPS)
endif()

# macOS: the system's own alerts (NSAlert), as in the Apple app.
if(APPLE)
    enable_language(OBJCXX)
    target_sources(postilla_core PRIVATE src/MacAlert.h src/MacAlert.mm)
    set_source_files_properties(src/MacAlert.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
    target_link_libraries(postilla_core PUBLIC "-framework AppKit")
endif()

# ---- App --------------------------------------------------------------------
qt_add_executable(postilla src/main.cpp)

set_target_properties(postilla PROPERTIES
    OUTPUT_NAME Postilla
    MACOSX_BUNDLE ON
    WIN32_EXECUTABLE ON
)

target_link_libraries(postilla PRIVATE postilla_core postilla_coreplugin)

# Windows: the executable's icon and version details.
if(WIN32)
    configure_file(platform/windows/Postilla.rc.in ${CMAKE_CURRENT_BINARY_DIR}/Postilla.rc @ONLY)
    target_sources(postilla PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/Postilla.rc)
endif()

# On Linux the executable, Postilla, would have the name of the QML module's folder.
if(UNIX AND NOT APPLE)
    set_target_properties(postilla PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/bin)
endif()

# ---- Tests ------------------------------------------------------------------
option(POSTILLA_BUILD_TESTS "Build the tests" ON)
if(POSTILLA_BUILD_TESTS)
    enable_testing()
    find_package(Qt6 REQUIRED COMPONENTS Test)
    foreach(name selection workspace annotating forms fillsign)
        qt_add_executable(tst_${name} tests/tst_${name}.cpp)
        target_link_libraries(tst_${name} PRIVATE postilla_core postilla_coreplugin Qt6::Test)
        target_compile_definitions(tst_${name} PRIVATE
            POSTILLA_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/tests/data")
        # Its own folder: Qt searches the executable's folder for QML modules, and the
        # build folder's contents (e.g. "qml/" on case-insensitive file systems) can
        # shadow Qt's.
        set_target_properties(tst_${name} PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/tests)
        add_test(NAME ${name} COMMAND tst_${name})
        set_tests_properties(${name} PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software")
        if(APPLE)
            # The same, with the Windows and Linux shortcuts, menus and window buttons.
            add_test(NAME ${name}-other COMMAND tst_${name})
            set_tests_properties(${name}-other PROPERTIES
                ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software;POSTILLA_PLATFORM=other")
            add_test(NAME ${name}-linux COMMAND tst_${name})
            set_tests_properties(${name}-linux PROPERTIES
                ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software;POSTILLA_PLATFORM=linux")
        endif()
    endforeach()

    # The engine alone: no interface, so no platform variants.
    qt_add_executable(tst_annotations tests/tst_annotations.cpp)
    target_link_libraries(tst_annotations PRIVATE postilla_core Qt6::Test)
    target_compile_definitions(tst_annotations PRIVATE
        POSTILLA_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/tests/data")
    set_target_properties(tst_annotations PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/tests)
    add_test(NAME annotations COMMAND tst_annotations)
    set_tests_properties(annotations PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")

    # Export Annotations, on the Apple app's test documents (apple/TestData), so both apps
    # are checked against the same files. What it exports goes to tests/output.
    qt_add_executable(tst_export tests/tst_export.cpp)
    target_link_libraries(tst_export PRIVATE postilla_core Qt6::Test)
    target_compile_definitions(tst_export PRIVATE
        POSTILLA_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/tests/data"
        POSTILLA_SHARED_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/../apple/TestData"
        POSTILLA_TEST_OUTPUT="${CMAKE_CURRENT_SOURCE_DIR}/tests/output")
    set_target_properties(tst_export PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/tests)
    add_test(NAME export COMMAND tst_export)
    set_tests_properties(export PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()

include(GNUInstallDirs)
install(TARGETS postilla
    BUNDLE DESTINATION .
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
)
