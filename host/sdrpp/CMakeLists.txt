# SPDX-License-Identifier: BSD-2-Clause
# Source module of SDR++ for pluto-direct. Only headers of SDR++ are used, SDR++ is not built.
# See README.md for the commands.
cmake_minimum_required(VERSION 3.16)
project(pluto_direct_source VERSION 1.0.0 LANGUAGES C CXX)

set(SDRPP_SOURCE_DIR "" CACHE PATH "Source tree of SDR++, commit of 2024-04-27 or later")
set(SDRPP_DIR "" CACHE PATH "Windows: the unpacked SDR++ release, with sdrpp.exe")
set(IQNET_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../SoapyPlutoPAPR/iqnet" CACHE PATH
    "Sources of the iqnet library, linked into the module")
set(IQNET_LIBRARY "" CACHE FILEPATH
    "Use this built iqnet library instead (Windows: the import library iqnet.lib)")
set(IQNET_INCLUDE_DIR "${IQNET_SOURCE_DIR}" CACHE PATH "Directory of iqnet.h for IQNET_LIBRARY")
set(LIBUV_SOURCE_DIR "" CACHE PATH
    "Sources of libuv, linked into the module; empty: look for an installed libuv")

foreach(path SDRPP_SOURCE_DIR SDRPP_DIR IQNET_SOURCE_DIR IQNET_LIBRARY IQNET_INCLUDE_DIR
        LIBUV_SOURCE_DIR)
    file(TO_CMAKE_PATH "${${path}}" ${path})  # typed with backslashes
endforeach()

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
if(NOT EXISTS "${SDRPP_SOURCE_DIR}/core/src/module.h")
    message(FATAL_ERROR "Set SDRPP_SOURCE_DIR to the source tree of SDR++: "
        "git clone --depth 1 https://github.com/AlexandreRouma/SDRPlusPlus")
endif()
if(WIN32 AND NOT MSVC)
    message(FATAL_ERROR "SDR++ for Windows is built with Visual Studio. A module of another "
        "compiler (MinGW) cannot work with it.")
endif()
if(MSVC)
    set(CMAKE_CONFIGURATION_TYPES Release CACHE STRING "" FORCE)  # as SDR++: no debug runtime
    set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreadedDLL)
    # For iqnet too: SDR++ may bring an older msvcp140.dll than the one this compiler expects,
    # and that takes a mutex without a constructor call for a null pointer.
    add_compile_definitions(_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR)
endif()

# --- iqnet ---

add_library(pluto_direct_iqnet INTERFACE)
if(IQNET_LIBRARY)
    if(NOT EXISTS "${IQNET_INCLUDE_DIR}/iqnet.h")
        message(FATAL_ERROR "no iqnet.h in IQNET_INCLUDE_DIR (${IQNET_INCLUDE_DIR})")
    endif()
    target_link_libraries(pluto_direct_iqnet INTERFACE "${IQNET_LIBRARY}")
    target_include_directories(pluto_direct_iqnet INTERFACE "${IQNET_INCLUDE_DIR}")
else()
    if(NOT EXISTS "${IQNET_SOURCE_DIR}/iqnet.h")
        message(FATAL_ERROR "no iqnet.h in IQNET_SOURCE_DIR (${IQNET_SOURCE_DIR}): "
            "git submodule update --init SoapyPlutoPAPR")
    endif()
    if(LIBUV_SOURCE_DIR)
        set(LIBUV_BUILD_SHARED OFF CACHE BOOL "" FORCE)
        add_subdirectory("${LIBUV_SOURCE_DIR}" libuv EXCLUDE_FROM_ALL)
        set_target_properties(uv_a PROPERTIES POSITION_INDEPENDENT_CODE ON)
        # find_package(libuv CONFIG) of iqnet finds the target of this build
        if(NOT TARGET libuv::uv_a)
            add_library(libuv::uv_a ALIAS uv_a)
        endif()
        file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/libuv-config/libuvConfig.cmake" "# target uv_a\n")
        set(libuv_DIR "${CMAKE_CURRENT_BINARY_DIR}/libuv-config" CACHE PATH "" FORCE)
    endif()
    set(IQNET_SHARED OFF)
    add_subdirectory("${IQNET_SOURCE_DIR}" iqnet EXCLUDE_FROM_ALL)
    target_link_libraries(pluto_direct_iqnet INTERFACE iqnet_static)
endif()

# --- module ---

# The word "source" has to stay in the name: the server mode of SDR++ loads only such files.
add_library(pluto_direct_source MODULE src/pluto_direct_source.cpp src/receiver.cpp)
set_target_properties(pluto_direct_source PROPERTIES PREFIX "" CXX_STANDARD 17
    CXX_STANDARD_REQUIRED ON CXX_EXTENSIONS OFF CXX_VISIBILITY_PRESET default)
target_include_directories(pluto_direct_source SYSTEM PRIVATE src/shim
    "${SDRPP_SOURCE_DIR}/core/src" "${SDRPP_SOURCE_DIR}/core/src/imgui")
target_link_libraries(pluto_direct_source PRIVATE pluto_direct_iqnet)

if(MSVC)
    target_compile_definitions(pluto_direct_source PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN
        _CRT_SECURE_NO_WARNINGS)
    target_compile_options(pluto_direct_source PRIVATE /W3 /EHsc /utf-8)
    include(cmake/ImportLibrary.cmake)
    foreach(dll sdrpp_core volk)
        add_import_library("${SDRPP_DIR}/${dll}.dll" import_library)
        target_link_libraries(pluto_direct_source PRIVATE "${import_library}")
    endforeach()
elseif(APPLE)
    target_compile_options(pluto_direct_source PRIVATE -Wall -Wextra -pedantic)
    set_target_properties(pluto_direct_source PROPERTIES SUFFIX ".dylib")
    target_link_options(pluto_direct_source PRIVATE -undefined dynamic_lookup)
else()
    # The symbols of sdrpp_core and VOLK stay undefined: the program that loads the module has
    # them. So the module does not depend on the version of libvolk.
    target_compile_options(pluto_direct_source PRIVATE -Wall -Wextra -pedantic)
    set_target_properties(pluto_direct_source PROPERTIES
        LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/exports.map")
    target_link_options(pluto_direct_source PRIVATE
        "LINKER:--version-script=${CMAKE_CURRENT_SOURCE_DIR}/src/exports.map")
endif()

if(NOT WIN32)
    include(GNUInstallDirs)
    install(TARGETS pluto_direct_source LIBRARY DESTINATION lib/sdrpp/plugins)
endif()

# --- tests ---

option(PLUTO_DIRECT_BUILD_TESTS "Build the tests" OFF)
if(PLUTO_DIRECT_BUILD_TESTS)
    enable_testing()
    add_subdirectory(test)
endif()
