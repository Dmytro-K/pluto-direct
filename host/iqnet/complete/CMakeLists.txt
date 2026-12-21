# SPDX-License-Identifier: BSD-2-Clause
# Shell completion for programs that parse their arguments with getopt-plus: the static library
# "complete" with the wrapper scripts of the shells embedded, and complete_install() to install
# the wrappers. Builds on its own too (with its tests):
#   cmake -G Ninja -S host/iqnet/complete -B build/complete && cmake --build build/complete
#   ctest --test-dir build/complete --output-on-failure
cmake_minimum_required(VERSION 3.22)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    project(complete LANGUAGES C)
    set(complete_tests_default ON)
else()
    set(complete_tests_default OFF)
endif()
option(COMPLETE_BUILD_TESTS "Build the tests of the completion module" ${complete_tests_default})
set(COMPLETE_GETOPT_PLUS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../getopt-plus" CACHE PATH
    "Directory with getopt-plus/getopt-plus.h")

# The shells with a wrapper: "<name>|<template in shells/>|<install path or empty>". The install
# path is relative to the install prefix; @CPL_PROGRAM@ stands for the program name.
# Adding a shell is adding its template and one line here. PowerShell has no directory for
# completions: share/<program>/<program>.ps1 is for $PROFILE to load.
set(COMPLETE_SHELLS
    "bash|complete.bash|share/bash-completion/completions/@CPL_PROGRAM@"
    "zsh|complete.zsh|share/zsh/site-functions/_@CPL_PROGRAM@"
    "powershell|complete.ps1|share/@CPL_PROGRAM@/@CPL_PROGRAM@.ps1"
)
set_property(GLOBAL PROPERTY COMPLETE_SHELLS "${COMPLETE_SHELLS}")
set_property(GLOBAL PROPERTY COMPLETE_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}")

set(embed_list "")
set(templates "")
foreach(entry IN LISTS COMPLETE_SHELLS)
    string(REPLACE "|" ";" fields "${entry}")
    list(GET fields 0 name)
    list(GET fields 1 file)
    list(APPEND templates "${CMAKE_CURRENT_SOURCE_DIR}/shells/${file}")
    string(APPEND embed_list "    \"${name}=${CMAKE_CURRENT_SOURCE_DIR}/shells/${file}\"\n")
endforeach()
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/complete_shells.cmake"
    CONTENT "set(COMPLETE_EMBED\n${embed_list})\n" @ONLY)

add_custom_command(
    OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/complete_scripts.c"
    COMMAND "${CMAKE_COMMAND}" "-DLIST=${CMAKE_CURRENT_BINARY_DIR}/complete_shells.cmake"
        "-DOUT=${CMAKE_CURRENT_BINARY_DIR}/complete_scripts.c"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/complete_embed.cmake"
    DEPENDS ${templates} "${CMAKE_CURRENT_SOURCE_DIR}/cmake/complete_embed.cmake"
        "${CMAKE_CURRENT_BINARY_DIR}/complete_shells.cmake"
    COMMENT "Embedding the shell completion wrappers"
    VERBATIM)

add_library(complete STATIC complete.c complete.h complete_scripts.h
    "${CMAKE_CURRENT_BINARY_DIR}/complete_scripts.c")
target_include_directories(complete PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}"
    "${COMPLETE_GETOPT_PLUS_DIR}")
set_target_properties(complete PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
if(CMAKE_C_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(complete PRIVATE -Wall -Wextra -Wconversion -Wsign-conversion)
endif()

# complete_generate(<program> <directory> <variable>): write the wrappers of <program> into
# <directory>, under their install names; <variable> gets "<file>|<install directory>" per
# wrapper that has an install path. Done at configure time, so no program has to run on the
# build machine (cross builds).
function(complete_generate program directory variable)
    get_property(shells GLOBAL PROPERTY COMPLETE_SHELLS)
    get_property(source_dir GLOBAL PROPERTY COMPLETE_SOURCE_DIR)
    string(MAKE_C_IDENTIFIER "${program}" ident)
    set(result "")
    foreach(entry IN LISTS shells)
        string(REPLACE "|" ";" fields "${entry}")
        list(GET fields 0 name)
        list(GET fields 1 file)
        list(LENGTH fields fields_n)
        set(destination "")
        if(fields_n GREATER 2)
            list(GET fields 2 destination)
        endif()
        if(destination STREQUAL "")
            set(destination "${name}/${file}")
            set(install_dir "")
        else()
            string(REPLACE "@CPL_PROGRAM@" "${program}" destination "${destination}")
            get_filename_component(install_dir "${destination}" DIRECTORY)
        endif()
        get_filename_component(output_name "${destination}" NAME)

        set(template "${source_dir}/shells/${file}")
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${template}")
        file(READ "${template}" text)
        string(REPLACE "\r" "" text "${text}") # a checkout with CRLF line ends
        string(REPLACE "@CPL_PROGRAM@" "${program}" text "${text}")
        string(REPLACE "@CPL_IDENT@" "${ident}" text "${text}")
        set(output "${directory}/${name}/${output_name}")
        set(old "")
        if(EXISTS "${output}")
            file(READ "${output}" old)
        endif()
        if(NOT old STREQUAL text)
            file(WRITE "${output}" "${text}")
        endif()
        if(NOT install_dir STREQUAL "")
            list(APPEND result "${output}|${install_dir}")
        endif()
    endforeach()
    set(${variable} "${result}" PARENT_SCOPE)
endfunction()

# complete_install(<program>): install the wrappers of <program> where the shells look for them
# (bash-completion and zsh site-functions under the install prefix, share/<program> for
# PowerShell).
function(complete_install program)
    complete_generate("${program}" "${CMAKE_CURRENT_BINARY_DIR}/completion" files)
    foreach(entry IN LISTS files)
        string(REPLACE "|" ";" fields "${entry}")
        list(GET fields 0 file)
        list(GET fields 1 install_dir)
        install(FILES "${file}" DESTINATION "${install_dir}")
    endforeach()
endfunction()

if(COMPLETE_BUILD_TESTS)
    enable_testing()
    add_subdirectory(test)
endif()
