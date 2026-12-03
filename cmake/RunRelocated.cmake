# Runs a copy of the app from an empty folder, like an installed copy, so the
# QML module must come from the executable's resources and not from build/.
# Usage: cmake -DEXE=<path> -DDIR=<scratch dir> -P RunRelocated.cmake
file(REMOVE_RECURSE "${DIR}")
file(MAKE_DIRECTORY "${DIR}")
file(COPY "${EXE}" DESTINATION "${DIR}")
get_filename_component(name "${EXE}" NAME)
execute_process(COMMAND "${DIR}/${name}" --smoke-test
                WORKING_DIRECTORY "${DIR}"
                RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "relocated app failed (${rc})")
endif()
