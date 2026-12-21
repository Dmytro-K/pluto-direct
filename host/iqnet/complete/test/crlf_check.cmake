# SPDX-License-Identifier: BSD-2-Clause
# Script mode: complete_embed.cmake gives the same C source for the templates with CRLF line
# ends as for them with LF, so a checkout with core.autocrlf still embeds working scripts.
#   cmake -DLIST=<complete_shells.cmake> -DEMBED=<complete_embed.cmake> -DWORK=<dir> -P <this>
cmake_minimum_required(VERSION 3.22)

include("${LIST}")

file(MAKE_DIRECTORY "${WORK}")
set(lf_list "")
set(crlf_list "")
foreach(entry IN LISTS COMPLETE_EMBED)
    string(FIND "${entry}" "=" split)
    string(SUBSTRING "${entry}" 0 ${split} name)
    math(EXPR split "${split} + 1")
    string(SUBSTRING "${entry}" ${split} -1 file)

    file(READ "${file}" text)
    string(REPLACE "\r\n" "\n" text "${text}")
    file(WRITE "${WORK}/${name}.lf" "${text}")
    string(REPLACE "\n" "\r\n" text "${text}")
    file(WRITE "${WORK}/${name}.crlf" "${text}")
    string(APPEND lf_list "    \"${name}=${WORK}/${name}.lf\"\n")
    string(APPEND crlf_list "    \"${name}=${WORK}/${name}.crlf\"\n")
endforeach()

foreach(kind lf crlf)
    file(WRITE "${WORK}/${kind}.cmake" "set(COMPLETE_EMBED\n${${kind}_list})\n")
    execute_process(COMMAND "${CMAKE_COMMAND}" "-DLIST=${WORK}/${kind}.cmake"
        "-DOUT=${WORK}/${kind}.c" -P "${EMBED}" RESULT_VARIABLE status)
    if(NOT status EQUAL 0)
        message(FATAL_ERROR "complete_embed.cmake failed for the ${kind} templates")
    endif()
    file(READ "${WORK}/${kind}.c" ${kind}_c)
endforeach()

if(NOT lf_c STREQUAL crlf_c)
    message(FATAL_ERROR "CRLF templates give other scripts than LF ones")
endif()
string(FIND "${lf_c}" "0x0d," cr)
if(NOT cr EQUAL -1)
    message(FATAL_ERROR "a carriage return in the embedded scripts")
endif()
message(STATUS "CRLF and LF templates give the same scripts")
