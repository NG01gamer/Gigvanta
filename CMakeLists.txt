cmake_minimum_required(VERSION 3.24)
# CI passes -DMW_VERSION=<tag> so the exe, installer and About text agree.
set(MW_VERSION "1.0.0" CACHE STRING "MicroWork version (MAJOR.MINOR.PATCH)")
# macOS 12 is the oldest version Qt 6.5+ supports. Must be set before project().
set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0" CACHE STRING "Minimum macOS version")
project(microwork VERSION ${MW_VERSION} LANGUAGES CXX)

# Online accounts (Supabase). Empty = offline/demo only. The anon key is meant
# to be public; row-level security on the server protects the data.
set(MW_SUPABASE_URL "" CACHE STRING "Supabase project URL, e.g. https://xyz.supabase.co")
set(MW_SUPABASE_ANON_KEY "" CACHE STRING "Supabase anon (public) API key")
set(MW_WEBSITE_URL "" CACHE STRING "Public website used for share links, e.g. https://owner.github.io/microwork/")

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
# triggers a reconfigure. This keeps the parallel-agent workflow clean:
# each agent only drops files in the right subdirectory — no edits here.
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
qt_add_executable(microwork
    main.cpp
    ${MW_SOURCES}
)

qt_add_qml_module(microwork
    URI MicroWork
    VERSION 1.0
    QML_FILES ${MW_QML_FILES}
    RESOURCES ${MW_SEED_SQL}
)

target_compile_definitions(microwork PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:MW_VERSION_STRING="${PROJECT_VERSION}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_SUPABASE_URL="${MW_SUPABASE_URL}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_SUPABASE_ANON_KEY="${MW_SUPABASE_ANON_KEY}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_WEBSITE_URL="${MW_WEBSITE_URL}">
)

# Icons at a fixed resource prefix (":/icons/..."), independent of the QML
# module's resource layout, which differs between Qt 6.4 and 6.5+.
qt_add_resources(microwork "mw_icons"
    PREFIX "/icons"
    BASE assets/icons
    FILES assets/icons/microwork.svg assets/icons/microwork.png
)

# Bundled OFL fonts (":/fonts/..."), registered in main.cpp before QML loads.
# In qrc so every build (Windows, macOS, Linux) carries them; the licences too.
qt_add_resources(microwork "mw_fonts"
    PREFIX "/fonts"
    BASE assets/fonts
    FILES assets/fonts/InstrumentSans-Regular.ttf assets/fonts/InstrumentSans-Medium.ttf
          assets/fonts/InstrumentSans-SemiBold.ttf assets/fonts/InstrumentSans-Bold.ttf
          assets/fonts/BricolageGrotesque-SemiBold.ttf assets/fonts/BricolageGrotesque-Bold.ttf
          assets/fonts/BricolageGrotesque-ExtraBold.ttf
          assets/fonts/InstrumentSans-OFL.txt assets/fonts/BricolageGrotesque-OFL.txt
)

if(WIN32)
    # VERSIONINFO wants four plain numbers: 1,2,3,0
    string(REGEX MATCH "^([0-9]+)\\.([0-9]+)\\.([0-9]+)" _mw_ver "${MW_VERSION}")
    if(NOT _mw_ver)
        message(FATAL_ERROR "MW_VERSION must look like 1.2.3 (got '${MW_VERSION}')")
    endif()
    set(MW_RC_VERSION "${CMAKE_MATCH_1},${CMAKE_MATCH_2},${CMAKE_MATCH_3},0")
    configure_file(assets/icons/microwork.rc.in ${CMAKE_CURRENT_BINARY_DIR}/microwork.rc @ONLY)
    target_sources(microwork PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/microwork.rc)
endif()

target_include_directories(microwork PRIVATE
    ${CMAKE_SOURCE_DIR}/src
    ${CMAKE_SOURCE_DIR}/src/core
    ${CMAKE_SOURCE_DIR}/src/services
    ${CMAKE_SOURCE_DIR}/src/models
    ${CMAKE_SOURCE_DIR}/src/database
    ${CMAKE_SOURCE_DIR}/src/controllers
    ${CMAKE_SOURCE_DIR}/src/utils
    ${CMAKE_SOURCE_DIR}/src/online
)

target_link_libraries(microwork PRIVATE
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
    set_target_properties(microwork PROPERTIES
        WIN32_EXECUTABLE $<NOT:$<CONFIG:Debug>>
    )
endif()

# ----------------------------------------------------------------------------
# Launcher: what the shortcuts open. Checks MW_UPDATE_URL for a newer release,
# installs it, then starts microwork. Empty URL = no update checks.
# CI sets it to https://github.com/<owner>/<repo>/releases/latest/download/update.json
# ----------------------------------------------------------------------------
set(MW_UPDATE_URL "" CACHE STRING "Update manifest URL used by the launcher")

qt_add_executable(microwork-launcher
    launcher/main.cpp
    launcher/Updater.cpp
    launcher/Updater.h
)
qt_add_resources(microwork-launcher "launcher_ui"
    PREFIX "/launcher"
    BASE launcher
    FILES launcher/Launcher.qml
)
qt_add_resources(microwork-launcher "launcher_icons"
    PREFIX "/icons"
    BASE assets/icons
    FILES assets/icons/microwork.svg assets/icons/microwork.png
)
target_compile_definitions(microwork-launcher PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:MW_VERSION_STRING="${PROJECT_VERSION}">
    $<$<COMPILE_LANGUAGE:CXX>:MW_UPDATE_URL="${MW_UPDATE_URL}">
)
target_link_libraries(microwork-launcher PRIVATE
    Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::Network Qt6::Svg
)
if(WIN32)
    target_sources(microwork-launcher PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/microwork.rc)
    set_target_properties(microwork-launcher PROPERTIES WIN32_EXECUTABLE TRUE)
endif()

# macOS: MicroWork.app
#   Contents/MacOS/microwork-launcher   bundle entry point (CFBundleExecutable)
#   Contents/MacOS/MicroWork            the app the launcher starts
#   Contents/Resources/microwork.icns
if(APPLE)
    set(MW_ICNS ${CMAKE_SOURCE_DIR}/assets/icons/microwork.icns)
    set_source_files_properties(${MW_ICNS} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
    target_sources(microwork PRIVATE ${MW_ICNS})
    set_target_properties(microwork PROPERTIES
        OUTPUT_NAME "MicroWork"
        MACOSX_BUNDLE TRUE
        MACOSX_BUNDLE_INFO_PLIST ${CMAKE_SOURCE_DIR}/cmake/Info.plist.in
        MACOSX_BUNDLE_GUI_IDENTIFIER "cz.microwork.app"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    )
    # Put the launcher inside the bundle, next to the app.
    add_dependencies(microwork-launcher microwork)
    add_custom_command(TARGET microwork-launcher POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:microwork-launcher>
                $<TARGET_BUNDLE_CONTENT_DIR:microwork>/MacOS/microwork-launcher
        COMMENT "Copying the launcher into MicroWork.app")
endif()

# ----------------------------------------------------------------------------
# Install (so `cmake --install build` on Windows produces a runnable folder)
# ----------------------------------------------------------------------------
include(GNUInstallDirs)
install(TARGETS microwork microwork-launcher
    BUNDLE  DESTINATION .
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR}
)

if(WIN32)
    qt_generate_deploy_qml_app_script(
        TARGET microwork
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
    # fails on any Qt/QML warning. Uses an isolated data directory.
    add_test(NAME smoke_ui COMMAND microwork --smoke-test)
    set_tests_properties(smoke_ui PROPERTIES
        ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software"
        TIMEOUT 120)

    # The same, run from an empty folder (on macOS the bundle already is one).
    # Catches QML that only loads because build/ happens to sit next to the exe.
    if(NOT APPLE)
        add_test(NAME smoke_ui_relocated
                 COMMAND ${CMAKE_COMMAND} -DEXE=$<TARGET_FILE:microwork>
                         -DDIR=${CMAKE_CURRENT_BINARY_DIR}/relocated-smoke
                         -P ${CMAKE_SOURCE_DIR}/cmake/RunRelocated.cmake)
        set_tests_properties(smoke_ui_relocated PROPERTIES
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software"
            TIMEOUT 120)
    endif()
endif()
