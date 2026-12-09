cmake_minimum_required(VERSION 3.24)
# CI passes -DMW_VERSION=<tag> so the exe, installer and About text agree.
set(MW_VERSION "1.3.0" CACHE STRING "Gigvanta version (MAJOR.MINOR.PATCH)")
# macOS 12 is the oldest version Qt 6.5+ supports. Must be set before project().
set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0" CACHE STRING "Minimum macOS version")
project(gigvanta VERSION ${MW_VERSION} LANGUAGES CXX)

# Online accounts (Supabase). Empty = offline/demo only. The anon key is meant
# to be public; row-level security on the server protects the data.
set(MW_SUPABASE_URL "" CACHE STRING "Supabase project URL, e.g. https://xyz.supabase.co")
set(MW_SUPABASE_ANON_KEY "" CACHE STRING "Supabase anon (public) API key")
# The app's website links (shared jobs and profiles, the verification and
# privacy pages, About, the bot check) all start here. Local builds use the
# real site, as release builds do; -DMW_WEBSITE_URL= builds one without a
# website (those links are then left out).
set(MW_WEBSITE_URL "https://gigvanta.eu/" CACHE STRING "Public website of the app, e.g. https://gigvanta.eu/")

# ----------------------------------------------------------------------------
# Qt / C++
# ----------------------------------------------------------------------------
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_INCLUDE_CURRENT_DIR ON)

if(POLICY CMP0071)
    cmake_policy(SET CMP0071 NEW)
endif()

find_package(Qt6 6.4 REQUIRED COMPONENTS
    Core Gui Qml Quick QuickControls2 Sql Network Svg
)

qt_standard_project_setup(REQUIRES 6.4)
# Qt 6.5+: put the QML module under qrc:/qt/qml/ (where loadFromModule looks).
# Without this Qt 6.5-6.8 keep the old qrc:/ layout and "Main" isn't found.
if(QT_KNOWN_POLICY_QTP0001)
    qt_policy(SET QTP0001 NEW)
endif()

# ----------------------------------------------------------------------------
# Source collection
#
# Globs are used with CONFIGURE_DEPENDS so adding a new .cpp/.h/.qml file
# triggers a reconfigure, so a new file only has to go in the right
# subdirectory; this file needs no edit.
# ----------------------------------------------------------------------------
file(GLOB_RECURSE MW_SOURCES CONFIGURE_DEPENDS
    "src/*.cpp"
    "src/*.h"
)
file(GLOB_RECURSE MW_QML_FILES
     RELATIVE ${CMAKE_CURRENT_SOURCE_DIR}
     CONFIGURE_DEPENDS "qml/*.qml")

# Qt 6.5+ auto-detects pragma Singleton, but 6.4 and some generator paths need
# the source-file property set explicitly. Safe to set on both.
set_source_files_properties(qml/themes/Theme.qml qml/themes/Labels.qml qml/themes/Icons.qml PROPERTIES
    QT_QML_SINGLETON_TYPE TRUE
)
# Relative paths: Qt 6.8 refuses absolute paths in QML module resources.
file(GLOB_RECURSE MW_SEED_SQL CONFIGURE_DEPENDS RELATIVE "${CMAKE_CURRENT_SOURCE_DIR}"
    "seed/*.sql"
)

# ----------------------------------------------------------------------------
# Executable + QML module
# ----------------------------------------------------------------------------
qt_add_executable(gigvanta
    main.cpp
    ${MW_SOURCES}
)

# The QML module URI stays "MicroWork": it is an internal import name (QML
# files say `import MicroWork`), never shown to anyone.
qt_add_qml_module(gigvanta
    URI MicroWork
    VERSION 1.0
    QML_FILES ${MW_QML_FILES}
    RESOURCES ${MW_SEED_SQL}
)

target_compile_definitions(gigvanta PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:MW_VERSION_STRING="${PROJECT_VERSION}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_SUPABASE_URL="${MW_SUPABASE_URL}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_SUPABASE_ANON_KEY="${MW_SUPABASE_ANON_KEY}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_WEBSITE_URL="${MW_WEBSITE_URL}">
)

# Icons at a fixed resource prefix (":/icons/..."), independent of the QML
# module's resource layout, which differs between Qt 6.4 and 6.5+.
qt_add_resources(gigvanta "mw_icons"
    PREFIX "/icons"
    BASE assets/icons
    FILES assets/icons/gigvanta.svg assets/icons/gigvanta.png
)

# Bundled OFL fonts (":/fonts/..."), registered in main.cpp before QML loads.
# In qrc so every build (Windows, macOS, Linux) carries them; the licences too.
qt_add_resources(gigvanta "mw_fonts"
    PREFIX "/fonts"
    BASE assets/fonts
    FILES assets/fonts/Inter-Regular.ttf assets/fonts/Inter-Medium.ttf
          assets/fonts/Inter-SemiBold.ttf assets/fonts/Inter-Bold.ttf
          assets/fonts/SpaceGrotesk-Medium.ttf assets/fonts/SpaceGrotesk-SemiBold.ttf
          assets/fonts/SpaceGrotesk-Bold.ttf
          assets/fonts/Inter-OFL.txt assets/fonts/SpaceGrotesk-OFL.txt
)

if(WIN32)
    # VERSIONINFO wants four plain numbers: 1,2,3,0
    string(REGEX MATCH "^([0-9]+)\\.([0-9]+)\\.([0-9]+)" _mw_ver "${MW_VERSION}")
    if(NOT _mw_ver)
        message(FATAL_ERROR "MW_VERSION must look like 1.2.3 (got '${MW_VERSION}')")
    endif()
    set(MW_RC_VERSION "${CMAKE_MATCH_1},${CMAKE_MATCH_2},${CMAKE_MATCH_3},0")
    configure_file(assets/icons/gigvanta.rc.in ${CMAKE_CURRENT_BINARY_DIR}/gigvanta.rc @ONLY)
    target_sources(gigvanta PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/gigvanta.rc)
endif()

target_include_directories(gigvanta PRIVATE
    ${CMAKE_SOURCE_DIR}/src
    ${CMAKE_SOURCE_DIR}/src/core
    ${CMAKE_SOURCE_DIR}/src/services
    ${CMAKE_SOURCE_DIR}/src/models
    ${CMAKE_SOURCE_DIR}/src/database
    ${CMAKE_SOURCE_DIR}/src/controllers
    ${CMAKE_SOURCE_DIR}/src/utils
    ${CMAKE_SOURCE_DIR}/src/online
)

target_link_libraries(gigvanta PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Sql
    Qt6::Network
    Qt6::Svg
)

# Windows: hide the console window for the release GUI build but keep it for
# debug so qDebug() output is visible while developing.
if(WIN32)
    set_target_properties(gigvanta PROPERTIES
        WIN32_EXECUTABLE $<NOT:$<CONFIG:Debug>>
    )
endif()

# ----------------------------------------------------------------------------
# Launcher: what the shortcuts open. Checks MW_UPDATE_URL for a newer release,
# installs it, then starts gigvanta. Empty URL = no update checks.
# CI sets it to https://github.com/<owner>/<repo>/releases/latest/download/update.json
# ----------------------------------------------------------------------------
set(MW_UPDATE_URL "" CACHE STRING "Update manifest URL used by the launcher")

qt_add_executable(gigvanta-launcher
    launcher/main.cpp
    launcher/Updater.cpp
    launcher/Updater.h
)
qt_add_resources(gigvanta-launcher "launcher_ui"
    PREFIX "/launcher"
    BASE launcher
    FILES launcher/Launcher.qml
)
qt_add_resources(gigvanta-launcher "launcher_icons"
    PREFIX "/icons"
    BASE assets/icons
    FILES assets/icons/gigvanta.svg assets/icons/gigvanta.png
)
# The splash's wordmark and text use the same OFL fonts as the app.
qt_add_resources(gigvanta-launcher "launcher_fonts"
    PREFIX "/fonts"
    BASE assets/fonts
    FILES assets/fonts/Inter-Regular.ttf assets/fonts/Inter-Medium.ttf
          assets/fonts/SpaceGrotesk-Bold.ttf
          assets/fonts/Inter-OFL.txt assets/fonts/SpaceGrotesk-OFL.txt
)
target_compile_definitions(gigvanta-launcher PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:MW_VERSION_STRING="${PROJECT_VERSION}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_UPDATE_URL="${MW_UPDATE_URL}">
)
target_include_directories(gigvanta-launcher PRIVATE ${CMAKE_SOURCE_DIR}/src)   # core/AppLinks.h
target_link_libraries(gigvanta-launcher PRIVATE
    Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::Network Qt6::Svg
)
if(WIN32)
    target_sources(gigvanta-launcher PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/gigvanta.rc)
    set_target_properties(gigvanta-launcher PROPERTIES WIN32_EXECUTABLE TRUE)
endif()

# macOS: Gigvanta.app
#   Contents/MacOS/gigvanta-launcher    bundle entry point (CFBundleExecutable)
#   Contents/MacOS/Gigvanta             the app the launcher starts
#   Contents/MacOS/microwork-launcher   symlink to gigvanta-launcher: the 1.0.0
#                                       (MicroWork) launcher only accepts an
#                                       update whose bundle has this file
#   Contents/Resources/gigvanta.icns
if(APPLE)
    set(MW_ICNS ${CMAKE_SOURCE_DIR}/assets/icons/gigvanta.icns)
    set_source_files_properties(${MW_ICNS} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
    target_sources(gigvanta PRIVATE ${MW_ICNS})
    set_target_properties(gigvanta PROPERTIES
        OUTPUT_NAME "Gigvanta"
        MACOSX_BUNDLE TRUE
        MACOSX_BUNDLE_INFO_PLIST ${CMAKE_SOURCE_DIR}/cmake/Info.plist.in
        MACOSX_BUNDLE_GUI_IDENTIFIER "eu.gigvanta.app"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    )
    # Put the launcher inside the bundle, next to the app.
    add_dependencies(gigvanta-launcher gigvanta)
    add_custom_command(TARGET gigvanta-launcher POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:gigvanta-launcher>
                $<TARGET_BUNDLE_CONTENT_DIR:gigvanta>/MacOS/gigvanta-launcher
        COMMAND ${CMAKE_COMMAND} -E create_symlink gigvanta-launcher
                $<TARGET_BUNDLE_CONTENT_DIR:gigvanta>/MacOS/microwork-launcher
        COMMENT "Copying the launcher into Gigvanta.app")
endif()

# ----------------------------------------------------------------------------
# Install (so `cmake --install build` on Windows produces a runnable folder)
# ----------------------------------------------------------------------------
include(GNUInstallDirs)
install(TARGETS gigvanta gigvanta-launcher
    BUNDLE  DESTINATION .
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
)

if(WIN32)
    qt_generate_deploy_qml_app_script(
        TARGET gigvanta
        OUTPUT_SCRIPT deploy_script
        NO_UNSUPPORTED_PLATFORM_ERROR
    )
    install(SCRIPT ${deploy_script})
endif()

# ----------------------------------------------------------------------------
# Tests
# ----------------------------------------------------------------------------
option(MW_BUILD_TESTS "Build tests" ON)
if(MW_BUILD_TESTS)
    enable_testing()
    add_subdirectory(tests)

    # End-to-end UI check: signs in as worker + employer, visits every page,
    # fails on any Qt/QML warning. Uses an isolated data directory, shared by
    # both smoke tests, so they hold one lock and never run at the same time.
    # Its steps run 0.4 s apart, so it takes a fixed 2.5 minutes or so.
    add_test(NAME smoke_ui COMMAND gigvanta --smoke-test)
    set_tests_properties(smoke_ui PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software"
        RESOURCE_LOCK smoke_data_dir
        TIMEOUT 300)

    # The same, run from an empty folder (on macOS the bundle already is one).
    # Catches QML that only loads because build/ happens to sit next to the exe.
    # It runs at 200% display scaling, where some sizing bugs only show (an
    # icon in a layout drawn twice its size).
    if(NOT APPLE)
        add_test(NAME smoke_ui_relocated
                 COMMAND ${CMAKE_COMMAND} -DEXE=$<TARGET_FILE:gigvanta>
                         -DDIR=${CMAKE_CURRENT_BINARY_DIR}/relocated-smoke
                         -P ${CMAKE_SOURCE_DIR}/cmake/RunRelocated.cmake)
        set_tests_properties(smoke_ui_relocated PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software;QT_SCALE_FACTOR=2"
            RESOURCE_LOCK smoke_data_dir
            TIMEOUT 300)
    endif()
endif()
