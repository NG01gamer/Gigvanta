# Cross-compile MicroWork for 64-bit Windows from Linux with MinGW-w64.
#
#   cmake -S . -B build-win -G Ninja -DCMAKE_BUILD_TYPE=Release \
#         -DCMAKE_TOOLCHAIN_FILE=cmake/mingw-w64-cross.cmake \
#         -DCMAKE_PREFIX_PATH=<Qt>/6.5.3/mingw_64 \
#         -DQT_HOST_PATH=<Qt>/6.5.3/gcc_64
#
# Use the POSIX-threads compiler variant: Qt's official MinGW builds use
# posix threads + SEH, and the runtime DLLs must match.
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)

set(MW_MINGW_PREFIX x86_64-w64-mingw32)
set(CMAKE_C_COMPILER   ${MW_MINGW_PREFIX}-gcc-posix)
set(CMAKE_CXX_COMPILER ${MW_MINGW_PREFIX}-g++-posix)
set(CMAKE_RC_COMPILER  ${MW_MINGW_PREFIX}-windres)

set(CMAKE_FIND_ROOT_PATH /usr/${MW_MINGW_PREFIX} ${CMAKE_PREFIX_PATH})
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE BOTH)
