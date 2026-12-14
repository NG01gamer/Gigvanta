find_package(Qt6 REQUIRED COMPONENTS Test Network Sql Qml Gui)

# Everything except the QML front end, for tests that drive the real services.
file(GLOB_RECURSE MW_LIB_SOURCES CONFIGURE_DEPENDS "${CMAKE_SOURCE_DIR}/src/*.cpp")

file(GLOB MW_TEST_SOURCES CONFIGURE_DEPENDS "tst_*.cpp")

foreach(tst_file IN LISTS MW_TEST_SOURCES)
    get_filename_component(tst_name ${tst_file} NAME_WE)
    qt_add_executable(${tst_name} ${tst_file})
    target_include_directories(${tst_name} PRIVATE
        ${CMAKE_SOURCE_DIR}/src
    )
    target_compile_definitions(${tst_name} PRIVATE MW_VERSION_STRING="${PROJECT_VERSION}")

    # Pull in the handful of source files each test actually needs.
    # Globbing all of src/ into every test would force every test to depend
    # on the entire app; keep test binaries minimal instead.
    if(tst_name STREQUAL "tst_password_hasher")
        target_sources(${tst_name} PRIVATE
            ${CMAKE_SOURCE_DIR}/src/utils/PasswordHasher.cpp
        )
    elseif(tst_name STREQUAL "tst_local_network")
        find_package(Qt6 REQUIRED COMPONENTS Quick)
        target_sources(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/src/utils/LocalOnlyNetwork.cpp)
        target_link_libraries(${tst_name} PRIVATE Qt6::Quick)
    elseif(tst_name STREQUAL "tst_updater")
        target_sources(${tst_name} PRIVATE
            ${CMAKE_SOURCE_DIR}/launcher/Updater.cpp
            ${CMAKE_SOURCE_DIR}/launcher/Updater.h
        )
        target_include_directories(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/launcher)
        # make_update_manifest.py is run by the manifest test.
        target_compile_definitions(${tst_name} PRIVATE MW_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
        # It also loads the launcher's splash (launcher/Launcher.qml).
        find_package(Qt6 REQUIRED COMPONENTS Quick)
        target_link_libraries(${tst_name} PRIVATE Qt6::Gui Qt6::Quick)
    elseif(tst_name STREQUAL "tst_human_check")
        target_sources(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/src/online/HumanCheck.cpp)
    elseif(tst_name STREQUAL "tst_schedule")
        target_sources(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/src/utils/Schedule.cpp)
        # It reads the website's filter cases (supabase/tests/fixtures).
        target_compile_definitions(${tst_name} PRIVATE MW_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
    elseif(tst_name STREQUAL "tst_listing_quality")
        target_sources(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/src/utils/ListingQuality.cpp
                                           ${CMAKE_SOURCE_DIR}/src/utils/Schedule.cpp)
        # It reads the listing cases the server and the website share (supabase/tests/fixtures).
        target_compile_definitions(${tst_name} PRIVATE MW_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
    elseif(tst_name STREQUAL "tst_legacy_data")
        target_sources(${tst_name} PRIVATE ${CMAKE_SOURCE_DIR}/src/core/LegacyData.cpp)
    elseif(tst_name STREQUAL "tst_workflow" OR tst_name STREQUAL "tst_online" OR tst_name STREQUAL "tst_links")
        target_sources(${tst_name} PRIVATE ${MW_LIB_SOURCES})
    endif()

    target_link_libraries(${tst_name} PRIVATE
        Qt6::Core Qt6::Gui Qt6::Test Qt6::Network Qt6::Sql Qt6::Qml
    )
    add_test(NAME ${tst_name} COMMAND ${tst_name})
    # No display on CI servers; the tests don't draw anything.
    # QT_FORCE_STDERR_LOGGING: on Windows, without a console (as on the CI
    # runners), Qt Test otherwise writes its whole report and every warning
    # to the debugger log, so a failing test showed no output at all.
    set_tests_properties(${tst_name} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_FORCE_STDERR_LOGGING=1")
    # Its first-start check empties the same test data folder the smoke tests
    # use (organisation and app both "Gigvanta"); run alongside them it
    # deleted the smoke test's database mid-run ("disk I/O error").
    if(tst_name STREQUAL "tst_legacy_data")
        set_tests_properties(${tst_name} PROPERTIES RESOURCE_LOCK smoke_data_dir)
    endif()
    # The splash test fails on any warning. On Windows the offscreen platform
    # reads fonts from a folder (Qt's lib/fonts, which Qt doesn't ship) and
    # warns that it is missing; point it at the splash's own fonts instead.
    # Linux (fontconfig) and macOS (Core Text) don't use this folder.
    if(tst_name STREQUAL "tst_updater")
        set_property(TEST ${tst_name} APPEND PROPERTY ENVIRONMENT
                     "QT_QPA_FONTDIR=${CMAKE_SOURCE_DIR}/assets/fonts")
    endif()
endforeach()
