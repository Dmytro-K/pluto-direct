# SPDX-License-Identifier: BSD-2-Clause
# Tests of the completion module, with the made-up program "cpltest".

# The shells of COMPLETE_SHELLS, which the tests expect: blank separated for the shell tests,
# a header for complete_test.
get_property(complete_shells GLOBAL PROPERTY COMPLETE_SHELLS)
set(shell_names "")
set(shell_lines "")
set(shell_choices "")
foreach(entry IN LISTS complete_shells)
    string(REPLACE "|" ";" fields "${entry}")
    list(GET fields 0 name)
    string(APPEND shell_names " ${name}")
    string(APPEND shell_lines "${name}\\n")
    string(APPEND shell_choices "{\"${name}\", NULL}, ")
endforeach()
string(STRIP "${shell_names}" shell_names)
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/complete_test_shells.h"
    CONTENT "/* Generated from COMPLETE_SHELLS: the shells with a wrapper. */
/* their names, one per line */
#define COMPLETE_TEST_SHELLS \"${shell_lines}\"
/* cpl_choice_t initializers */
#define COMPLETE_TEST_SHELL_CHOICES ${shell_choices}
" @ONLY)

add_executable(complete_test complete_test.c cpltest_desc.c)
add_executable(cpltest cpltest.c cpltest_desc.c)
foreach(target complete_test cpltest)
    target_link_libraries(${target} PRIVATE complete)
    target_include_directories(${target} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
    set_target_properties(${target} PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
    if(CMAKE_C_COMPILER_ID MATCHES "GNU|Clang")
        target_compile_options(${target} PRIVATE -Wall -Wextra -Wconversion -Wsign-conversion)
    endif()
endforeach()

add_test(NAME complete.protocol COMMAND complete_test)

# Templates with CRLF line ends (a checkout with core.autocrlf) give the same embedded scripts.
add_test(NAME complete.crlf COMMAND "${CMAKE_COMMAND}"
    "-DLIST=${CMAKE_CURRENT_BINARY_DIR}/../complete_shells.cmake"
    "-DEMBED=${CMAKE_CURRENT_SOURCE_DIR}/../cmake/complete_embed.cmake"
    "-DWORK=${CMAKE_CURRENT_BINARY_DIR}/crlf_work"
    -P "${CMAKE_CURRENT_SOURCE_DIR}/crlf_check.cmake")

# The wrappers as complete_install() writes them; the shell tests check that
# "cpltest completion <shell>" prints the same.
complete_generate(cpltest "${CMAKE_CURRENT_BINARY_DIR}/generated" generated)

# The shells run cpltest of this build: not for a cross build.
if(CMAKE_CROSSCOMPILING OR WIN32)
    return()
endif()

find_program(COMPLETE_BASH bash)
if(COMPLETE_BASH)
    add_test(NAME complete.bash
        COMMAND "${COMPLETE_BASH}" --norc --noprofile "${CMAKE_CURRENT_SOURCE_DIR}/bash_test.sh"
            "$<TARGET_FILE_DIR:cpltest>" "${CMAKE_CURRENT_BINARY_DIR}/generated/bash/cpltest"
            "${CMAKE_CURRENT_BINARY_DIR}/bash_work" "${shell_names}")
endif()

find_program(COMPLETE_ZSH zsh)
if(COMPLETE_ZSH)
    add_test(NAME complete.zsh
        COMMAND "${COMPLETE_ZSH}" -f "${CMAKE_CURRENT_SOURCE_DIR}/zsh_test.zsh"
            "$<TARGET_FILE_DIR:cpltest>" "${CMAKE_CURRENT_BINARY_DIR}/generated/zsh/_cpltest"
            "${CMAKE_CURRENT_BINARY_DIR}/zsh_work" "${shell_names}")
endif()

foreach(name complete.bash complete.zsh)
    if(TEST ${name})
        set_tests_properties(${name} PROPERTIES TIMEOUT 120)
    endif()
endforeach()
