# SPDX-License-Identifier: BSD-2-Clause
# iqnet, the command line tool of pluto-direct: configures the board, receives and transmits.
# One program; libiqnet is linked in, libiio and libad9361 are loaded at run time. See README.md.
#
#   cmake -G Ninja -S host/iqnet -B build/iqnet && cmake --build build/iqnet
#   ctest --test-dir build/iqnet --output-on-failure
cmake_minimum_required(VERSION 3.22)
project(iqnet_tool VERSION 1.0.0 LANGUAGES C CXX)

set(IQNET_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../SoapyPlutoPAPR/iqnet" CACHE PATH
    "Sources of the iqnet library, linked into the program")
option(IQNET_USE_INSTALLED "Link an installed libiqnet instead of building it from its sources"
    OFF)
set(LIBUV_SOURCE_DIR "" CACHE PATH
    "Sources of libuv, linked into the program; empty: look for an installed libuv")
option(IQNET_TOOL_BUILD_TESTS "Build the tests (they need the test model of the board)" ON)

# paths may be typed with backslashes; a normal variable of the same name would hide the cache
file(TO_CMAKE_PATH "${IQNET_SOURCE_DIR}" iqnet_source_dir)
file(TO_CMAKE_PATH "${LIBUV_SOURCE_DIR}" libuv_source_dir)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
if(MSVC)
    message(FATAL_ERROR "getopt-plus needs getopt_long of glibc or MinGW: build with MinGW "
        "(MSYS2 UCRT64) or the zig toolchain, see README.md")
endif()

find_package(Threads REQUIRED)

# --- iqnet library ---

add_library(iqnet_tool_lib INTERFACE)
if(IQNET_USE_INSTALLED)
    # a value given with -D is kept (with forward slashes); find_*() search only without one
    set(library_doc "With IQNET_USE_INSTALLED: the library (Windows: the import library)")
    set(include_doc "With IQNET_USE_INSTALLED: directory of iqnet.h")
    if(IQNET_LIBRARY)
        file(TO_CMAKE_PATH "${IQNET_LIBRARY}" path)
        set(IQNET_LIBRARY "${path}" CACHE FILEPATH "${library_doc}" FORCE)
    endif()
    if(IQNET_INCLUDE_DIR)
        file(TO_CMAKE_PATH "${IQNET_INCLUDE_DIR}" path)
        set(IQNET_INCLUDE_DIR "${path}" CACHE PATH "${include_doc}" FORCE)
    endif()
    find_library(IQNET_LIBRARY NAMES iqnet libiqnet DOC "${library_doc}" REQUIRED)
    find_path(IQNET_INCLUDE_DIR iqnet.h DOC "${include_doc}" REQUIRED)
    target_link_libraries(iqnet_tool_lib INTERFACE "${IQNET_LIBRARY}")
    target_include_directories(iqnet_tool_lib INTERFACE "${IQNET_INCLUDE_DIR}")
    message(STATUS "iqnet: ${IQNET_LIBRARY}")
else()
    if(NOT EXISTS "${iqnet_source_dir}/iqnet.h")
        message(FATAL_ERROR "no iqnet.h in IQNET_SOURCE_DIR (${iqnet_source_dir}): "
            "git submodule update --init SoapyPlutoPAPR")
    endif()
    if(libuv_source_dir)
        set(LIBUV_BUILD_SHARED OFF CACHE BOOL "" FORCE)
        set(LIBUV_BUILD_TESTS OFF CACHE BOOL "" FORCE)
        add_subdirectory("${libuv_source_dir}" libuv EXCLUDE_FROM_ALL)
        # find_package(libuv CONFIG) of iqnet finds the target of this build
        if(NOT TARGET libuv::uv_a)
            add_library(libuv::uv_a ALIAS uv_a)
        endif()
        file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/libuv-config/libuvConfig.cmake" "# target uv_a\n")
        set(libuv_DIR "${CMAKE_CURRENT_BINARY_DIR}/libuv-config" CACHE PATH "" FORCE)
    endif()
    set(IQNET_SHARED OFF)
    add_subdirectory("${iqnet_source_dir}" libiqnet EXCLUDE_FROM_ALL)
    target_link_libraries(iqnet_tool_lib INTERFACE iqnet_static)
endif()

# --- getopt-plus and the completion module ---

# Only the library source: the top level of getopt-plus sets -march=native and -flto. Static also
# with BUILD_SHARED_LIBS: the program is installed alone.
add_library(getopt-plus STATIC getopt-plus/getopt-plus/getopt-plus.c)
target_include_directories(getopt-plus PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/getopt-plus")
set_target_properties(getopt-plus PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
if(IQNET_TOOL_BUILD_TESTS)
    enable_testing()
endif()
if(NOT TARGET complete)
    # its tests too, when ours are built (option() keeps this value)
    set(COMPLETE_BUILD_TESTS ${IQNET_TOOL_BUILD_TESTS})
    add_subdirectory(complete)
endif()

# --- the program ---

set(IQNET_TOOL_COMMON
    src/blockq.c
    src/format.c
    src/gen.c
    src/num.c
)
set(IQNET_TOOL_SOURCES
    src/control.c
    src/device.c
    src/main.c
    src/opts.c
    src/opts_control.c
    src/opts_rx.c
    src/opts_tx.c
    src/radio.c
    src/rx.c
    src/sigmf.c
    src/status.c
    src/tx.c
)
if(WIN32)
    list(APPEND IQNET_TOOL_COMMON src/platform_win.c)
    # the manifest makes argv, fopen() and the console UTF-8
    list(APPEND IQNET_TOOL_SOURCES src/iqnet.rc)
else()
    list(APPEND IQNET_TOOL_COMMON src/platform_posix.c)
endif()

# warnings of all our C code
add_library(iqnet_tool_options INTERFACE)
target_compile_definitions(iqnet_tool_options INTERFACE
    "IQNET_TOOL_VERSION=\"${PROJECT_VERSION}\"")
if(CMAKE_C_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(iqnet_tool_options INTERFACE -Wall -Wextra -Wconversion
        -Wsign-conversion -Wshadow -Wstrict-prototypes)
endif()
if(WIN32)
    target_compile_definitions(iqnet_tool_options INTERFACE WIN32_LEAN_AND_MEAN NOMINMAX
        __USE_MINGW_ANSI_STDIO=0)
endif()

# the parts without the network, also for the unit test
add_library(iqnet_tool_common STATIC ${IQNET_TOOL_COMMON})
target_include_directories(iqnet_tool_common PUBLIC src)
target_link_libraries(iqnet_tool_common PUBLIC iqnet_tool_lib Threads::Threads
    PRIVATE iqnet_tool_options)
if(NOT WIN32)
    target_link_libraries(iqnet_tool_common PUBLIC m)
endif()

add_executable(iqnet ${IQNET_TOOL_SOURCES})
target_link_libraries(iqnet PRIVATE iqnet_tool_common getopt-plus complete iqnet_tool_options)
foreach(target iqnet iqnet_tool_common)
    set_target_properties(${target} PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON
        C_EXTENSIONS OFF)
endforeach()
if(MINGW AND CMAKE_CXX_COMPILER_ID STREQUAL "GNU")
    # no libstdc++-6.dll and libgcc_s beside the program
    target_link_options(iqnet PRIVATE -static-libgcc -static-libstdc++)
endif()

include(GNUInstallDirs)
install(TARGETS iqnet RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
complete_install(iqnet)

# On Windows the install also takes libiio, libad9361 and the DLLs they and iqnet.exe need, so
# that bin/ works without MSYS2. On Linux and macOS the package manager provides them.
if(WIN32)
    option(IQNET_INSTALL_RUNTIME "Install libiio, libad9361 and the DLLs they need beside iqnet"
        ON)
    set(IQNET_RUNTIME_DIRS "" CACHE STRING
        "Folders with DLLs for the install, searched before the folder of the compiler")
endif()
if(WIN32 AND IQNET_INSTALL_RUNTIME)
    get_filename_component(compiler_dir "${CMAKE_C_COMPILER}" DIRECTORY)
    set(search ${IQNET_RUNTIME_DIRS})
    foreach(dir IN LISTS CMAKE_PREFIX_PATH CMAKE_FIND_ROOT_PATH)
        list(APPEND search "${dir}/bin")
    endforeach()
    list(APPEND search "${compiler_dir}")
    list(TRANSFORM search REPLACE "\\\\" "/")
    if(MSVC)
        set(objdump dumpbin)
    elseif(CMAKE_OBJDUMP)
        set(objdump "${CMAKE_OBJDUMP}")
    else()
        find_program(IQNET_OBJDUMP NAMES objdump llvm-objdump REQUIRED)
        set(objdump "${IQNET_OBJDUMP}")
    endif()
    install(CODE "
        set(IQNET_EXE \"$<TARGET_FILE:iqnet>\")
        set(IQNET_SEARCH \"${search}\")
        set(IQNET_OBJDUMP \"${objdump}\")
        set(IQNET_BINDIR \"${CMAKE_INSTALL_BINDIR}\")")
    install(SCRIPT cmake/install_runtime.cmake)
endif()
# the same files, for the tests of the completion in real shells
set(IQNET_COMPLETION_DIR "${CMAKE_CURRENT_BINARY_DIR}/completion")
complete_generate(iqnet "${IQNET_COMPLETION_DIR}" completion_files)

# --- tests ---

if(IQNET_TOOL_BUILD_TESTS)
    add_subdirectory(test)
endif()
