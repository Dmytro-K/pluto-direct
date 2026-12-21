# SPDX-License-Identifier: BSD-2-Clause
# Source module of SDR++ for pluto-direct. Only headers of SDR++ are used, SDR++ is not built.
# See README.md for the commands.
cmake_minimum_required(VERSION 3.18)
project(pluto_direct_source VERSION 1.0.0 LANGUAGES C CXX)

set(SDRPP_SOURCE_DIR "" CACHE PATH
    "Source tree of SDR++, commit of 2024-04-27 or later; empty: cloned into thirdparty/")
set(SDRPP_GIT_TAG "master" CACHE STRING
    "What is cloned of SDR++ without SDRPP_SOURCE_DIR; it has to fit the installed SDR++")
set(SDRPP_DIR "" CACHE PATH "Windows: the unpacked SDR++ release, with sdrpp.exe")
set(IQNET_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../SoapyPlutoPAPR/iqnet" CACHE PATH
    "Sources of the iqnet library, linked into the module")
set(IQNET_LIBRARY "" CACHE FILEPATH
    "Use this built iqnet library instead (Windows: the import library iqnet.lib)")
set(IQNET_INCLUDE_DIR "${IQNET_SOURCE_DIR}" CACHE PATH "Directory of iqnet.h for IQNET_LIBRARY")
set(LIBUV_SOURCE_DIR "" CACHE PATH
    "Sources of libuv, linked into the module; empty: cloned into thirdparty/")
set(LIBUV_GIT_TAG "v1.53.0" CACHE STRING "What is cloned of libuv without LIBUV_SOURCE_DIR")
option(PLUTO_DIRECT_SYSTEM_LIBUV "Link the installed libuv instead of building one" OFF)

foreach(path SDRPP_SOURCE_DIR SDRPP_DIR IQNET_SOURCE_DIR IQNET_LIBRARY IQNET_INCLUDE_DIR
        LIBUV_SOURCE_DIR)
    file(TO_CMAKE_PATH "${${path}}" ${path})  # typed with backslashes
endforeach()

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
# What is not given is cloned at configure time into <build>/thirdparty. FetchContent does it with
# the download step of ExternalProject; the sources have to be there before the build, as only the
# headers of SDR++ are used and libuv goes into the module with add_subdirectory().
include(FetchContent)
set(FETCHCONTENT_BASE_DIR "${CMAKE_BINARY_DIR}/thirdparty")
# fetch(<name> <repository> <tag> <variable that gets the source directory>)
function(fetch name repository tag result)
    FetchContent_Declare(${name} GIT_REPOSITORY "${repository}" GIT_TAG "${tag}" GIT_SHALLOW ON
        SOURCE_DIR "${FETCHCONTENT_BASE_DIR}/${name}"
        SOURCE_SUBDIR not-built)  # no CMakeLists.txt there: only the sources are wanted
    FetchContent_MakeAvailable(${name})
    message(STATUS "${name}: ${FETCHCONTENT_BASE_DIR}/${name} (${tag})")
    set(${result} "${FETCHCONTENT_BASE_DIR}/${name}" PARENT_SCOPE)
endfunction()
if(NOT SDRPP_SOURCE_DIR)
    fetch(SDRPlusPlus https://github.com/AlexandreRouma/SDRPlusPlus "${SDRPP_GIT_TAG}"
        SDRPP_SOURCE_DIR)
endif()
if(NOT LIBUV_SOURCE_DIR AND NOT PLUTO_DIRECT_SYSTEM_LIBUV AND NOT IQNET_LIBRARY)
    fetch(libuv https://github.com/libuv/libuv "${LIBUV_GIT_TAG}" LIBUV_SOURCE_DIR)
endif()
if(NOT EXISTS "${SDRPP_SOURCE_DIR}/core/src/module.h")
    message(FATAL_ERROR "no core/src/module.h in SDRPP_SOURCE_DIR (${SDRPP_SOURCE_DIR})")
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
if(WIN32)
    target_sources(pluto_direct_source PRIVATE src/volk_windows.cpp)
endif()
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
    # VOLK is not linked: src/volk_windows.cpp finds it at run time
    add_import_library("${SDRPP_DIR}/sdrpp_core.dll" import_library)
    target_link_libraries(pluto_direct_source PRIVATE "${import_library}")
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

# cmake --build <dir> [--config Release] --target install_module: install.py copies the module
# into SDR++ and adds the source to its config.json. SDR++ has to be closed.
set(SDRPP_INSTALL_OPTIONS "" CACHE STRING
    "More options of install.py for install_module, e.g. --root DIR or --plugins DIR")
find_package(Python3 COMPONENTS Interpreter)
if(Python3_FOUND)
    set(install_options ${SDRPP_INSTALL_OPTIONS})
    if(WIN32)
        list(PREPEND install_options --sdrpp "${SDRPP_DIR}")
    endif()
    add_custom_target(install_module
        COMMAND Python3::Interpreter "${CMAKE_CURRENT_SOURCE_DIR}/install.py"
            "$<TARGET_FILE:pluto_direct_source>" ${install_options}
        DEPENDS pluto_direct_source USES_TERMINAL VERBATIM)
endif()

# --- tests ---

option(PLUTO_DIRECT_BUILD_TESTS "Build the tests" OFF)
if(PLUTO_DIRECT_BUILD_TESTS)
    enable_testing()
    add_subdirectory(test)
endif()
