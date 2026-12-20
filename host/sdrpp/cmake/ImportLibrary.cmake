# SPDX-License-Identifier: BSD-2-Clause
# The release of SDR++ for Windows has neither headers nor import libraries. An import library
# needs only the names a DLL exports, so it is made from the DLL itself. If the SDR++ is too old
# or too new for the headers, the linker then names the missing symbol.

get_filename_component(_tools "${CMAKE_LINKER}" DIRECTORY)
find_program(DUMPBIN dumpbin HINTS "${_tools}")
find_program(LIB_TOOL NAMES lib llvm-lib HINTS "${_tools}")

# add_import_library(<dll> <variable that gets the path of the .lib>)
function(add_import_library dll result)
    if(NOT EXISTS "${dll}")
        message(FATAL_ERROR "${dll} not found: set SDRPP_DIR to the folder with sdrpp.exe")
    endif()
    if(NOT DUMPBIN OR NOT LIB_TOOL)
        message(FATAL_ERROR "dumpbin.exe or lib.exe of Visual Studio not found")
    endif()
    get_filename_component(name "${dll}" NAME_WE)
    set(def "${CMAKE_CURRENT_BINARY_DIR}/${name}.def")
    set(lib "${CMAKE_CURRENT_BINARY_DIR}/${name}.lib")

    execute_process(COMMAND "${DUMPBIN}" /nologo /exports "${dll}"
        OUTPUT_VARIABLE text RESULT_VARIABLE status)
    if(NOT status EQUAL 0)
        message(FATAL_ERROR "dumpbin cannot read ${dll}")
    endif()
    # "  ordinal hint RVA name"; nothing in a decorated name is special to a list of CMake
    string(REGEX MATCHALL "\n +[0-9]+ +[0-9A-F]+ +[0-9A-F]+ +[^][ \r\n;]+" lines "${text}")
    set(exports "")
    foreach(line IN LISTS lines)
        string(REGEX REPLACE "^.* ([^ ]+)$" "\\1" symbol "${line}")
        string(APPEND exports "  ${symbol}\n")
    endforeach()
    list(LENGTH lines count)
    if(count EQUAL 0)
        message(FATAL_ERROR "no exports found in ${dll}")
    endif()
    file(WRITE "${def}" "LIBRARY ${name}.dll\nEXPORTS\n${exports}")

    execute_process(COMMAND "${LIB_TOOL}" /nologo "/def:${def}" /machine:x64 "/out:${lib}"
        OUTPUT_VARIABLE text ERROR_VARIABLE text RESULT_VARIABLE status)
    if(NOT status EQUAL 0)
        message(FATAL_ERROR "cannot make ${lib}: ${text}")
    endif()
    message(STATUS "${name}.lib: ${count} symbols of ${dll}")
    set(${result} "${lib}" PARENT_SCOPE)
endfunction()
