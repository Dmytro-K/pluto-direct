# SPDX-License-Identifier: BSD-2-Clause
# Tests of iqnet. Without a board: number parsing, file formats and generators (iqnet_unit),
# the command line (iqnet.cli.*). With the test model of the board, built here from the sources
# of SoapyPlutoPAPR/test: every command against fake_board_server and the fake libiio
# (iqnet.board.*, Python).

set(IQNET_TEST_SOURCE_DIR "${iqnet_source_dir}/../test" CACHE PATH
    "SoapyPlutoPAPR/test: the fake board and the fake libiio")
set(IQCMP_PY "${CMAKE_CURRENT_SOURCE_DIR}/../../../tezuka_fw/app/iqnet_rx/iqcmp.py" CACHE
    FILEPATH "iqcmp.py of tezuka_fw, for the check of the TX pattern")

# No test may search the network for boards: every test gets IQNET_HOST, also those added after
# a return() below. Tests with the board model remove it where they use the fake libiio.
function(iqnet_tests_no_scan)
    get_property(tests DIRECTORY PROPERTY TESTS)
    foreach(test IN LISTS tests)
        set_property(TEST ${test} APPEND PROPERTY ENVIRONMENT "IQNET_HOST=127.0.0.1")
    endforeach()
endfunction()
cmake_language(DEFER CALL iqnet_tests_no_scan)

# --- unit tests ---

add_executable(iqnet_unit_test unit_test.c)
target_link_libraries(iqnet_unit_test PRIVATE iqnet_tool_common iqnet_tool_options)
set_target_properties(iqnet_unit_test PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
add_test(NAME iqnet.unit COMMAND iqnet_unit_test)

# which entries of a scan are one board (device.c without the rest of the program)
add_executable(iqnet_device_test device_test.c ../src/device.c)
target_link_libraries(iqnet_device_test PRIVATE iqnet_tool_common getopt-plus complete
    iqnet_tool_options)
set_target_properties(iqnet_device_test PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
add_test(NAME iqnet.device COMMAND iqnet_device_test)

# --- the command line, without a board: also under wine ---

# iqnet_cli_test(<name> <exit status> <regex of the output> <arguments>...)
# An empty argument is written as <empty>. With IQNET_CLI_FAKE_IIO set, the program searches for
# boards with this fake libiio.
function(iqnet_cli_test name status regex)
    string(REPLACE ";" "|" args "${ARGN}")  # a list would be cut into arguments of cmake
    string(REPLACE ";" "|" emulator "${CMAKE_CROSSCOMPILING_EMULATOR}")
    add_test(NAME iqnet.cli.${name} COMMAND "${CMAKE_COMMAND}"
        "-DPROGRAM=$<TARGET_FILE:iqnet>" "-DEMULATOR=${emulator}"
        "-DSTATUS=${status}" "-DREGEX=${regex}" "-DARGS=${args}"
        "-DFAKE_IIO=${IQNET_CLI_FAKE_IIO}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/cli_check.cmake")
endfunction()

iqnet_cli_test(help 0 "Usage: iqnet .*Commands:.*rx .*tx " --help)
iqnet_cli_test(help_command 0 "Usage: iqnet rx .*--freq.*--format" help rx)
iqnet_cli_test(help_help 0 "Usage: iqnet help .*COMMAND" help help)
# an abbreviated global option with its value in the next word; nothing listens on port 1
iqnet_cli_test(global_abbreviated 1 "cannot open the board at 127\\.0\\.0\\.1"
    --ho 127.0.0.1 --ctrl 1 --no-radio info)
# the guard against a search of the network: IQNET_HOST of the test environment
iqnet_cli_test(host_from_environment 1 "cannot open the board at 127\\.0\\.0\\.1"
    --ctrl-port 1 --no-radio info)
iqnet_cli_test(rx_help 0 "--samples.*--sigmf" rx --help)
iqnet_cli_test(version 0 "^iqnet [0-9]" --version)
iqnet_cli_test(no_command 2 "Usage: iqnet .*Commands:")
iqnet_cli_test(unknown_command 2 "unknown command 'nope'" nope)
iqnet_cli_test(unknown_option 2 "(unrecognized|unknown) option.*Usage: iqnet rx" rx --bogus x)
iqnet_cli_test(missing_file 2 "FILE is missing" rx -f 1G)
iqnet_cli_test(bad_frequency 2 "invalid --freq '1x'" rx -f 1x out)
iqnet_cli_test(bad_gain 2 "invalid --gain '90'" tx -g 90 --wave tone)
iqnet_cli_test(too_many 2 "unexpected argument 'b'" rx a b)
iqnet_cli_test(tx_two_sources 2 "either a FILE or --wave" tx --wave tone file)
iqnet_cli_test(completion_bash 0 "__complete bash" completion bash)
iqnet_cli_test(completion_zsh 0 "#compdef iqnet" completion zsh)
iqnet_cli_test(completion_powershell 0 "Register-ArgumentCompleter" completion powershell)
iqnet_cli_test(completion_unknown 2 "no-such-shell" completion no-such-shell)
iqnet_cli_test(complete_commands 0 "rx\treceive.*tx\ttransmit.*:" __complete bash -- iqnet <empty>)
iqnet_cli_test(complete_format 0 "cs16.*cf32.*:" __complete bash -- iqnet rx --format <empty>)
iqnet_cli_test(complete_shell 0 "bash.*zsh.*powershell"
    __complete bash -- iqnet completion <empty>)

# --- completion of iqnet in a real bash and zsh, under a pseudo terminal ---

find_package(Python3 COMPONENTS Interpreter)
if(NOT CMAKE_CROSSCOMPILING AND NOT WIN32 AND Python3_FOUND)
    foreach(shell bash zsh)
        add_test(NAME iqnet.completion.${shell} COMMAND "${Python3_EXECUTABLE}"
            "${CMAKE_CURRENT_SOURCE_DIR}/test_completion.py" ${shell})
        set_tests_properties(iqnet.completion.${shell} PROPERTIES SKIP_RETURN_CODE 77
            TIMEOUT 120 ENVIRONMENT
            "IQNET_TOOL=$<TARGET_FILE:iqnet>;IQNET_COMPLETION_DIR=${IQNET_COMPLETION_DIR};IQNET_TEST_WORK=${CMAKE_CURRENT_BINARY_DIR}/completion")
    endforeach()
endif()

# --- against the test model of the board ---

find_path(IQNET_TEST_IIO_INCLUDE_DIR iio.h)
find_path(IQNET_TEST_AD9361_INCLUDE_DIR ad9361.h)
if(NOT EXISTS "${IQNET_TEST_SOURCE_DIR}/fake_board_server.cpp")
    message(STATUS "iqnet: no tests with the board model: no ${IQNET_TEST_SOURCE_DIR}")
    return()
endif()
if(NOT IQNET_TEST_IIO_INCLUDE_DIR OR NOT IQNET_TEST_AD9361_INCLUDE_DIR)
    message(STATUS "iqnet: no tests with the board model: they need iio.h and ad9361.h")
    return()
endif()
if(CMAKE_CROSSCOMPILING OR NOT Python3_FOUND)
    message(STATUS "iqnet: no tests with the board model: they need Python on this computer")
    return()
endif()

# on Windows the server handles Ctrl+C through libuv, which only the build from sources has here
if(WIN32 AND NOT TARGET iqnet_uv)
    message(STATUS "iqnet: no tests with the board model: on Windows they need IQNET_SOURCE_DIR")
    return()
endif()

# built as in SoapyPlutoPAPR/test/CMakeLists.txt
add_library(iqnet_fake_board STATIC "${IQNET_TEST_SOURCE_DIR}/fake_board.cpp"
    "${IQNET_TEST_SOURCE_DIR}/sockets.cpp")
target_include_directories(iqnet_fake_board PUBLIC "${IQNET_TEST_SOURCE_DIR}"
    PRIVATE "${IQNET_TEST_SOURCE_DIR}/..")
target_link_libraries(iqnet_fake_board PUBLIC Threads::Threads)
add_executable(fake_board_server "${IQNET_TEST_SOURCE_DIR}/fake_board_server.cpp")
target_link_libraries(fake_board_server PRIVATE iqnet_fake_board)
add_library(fake_iio MODULE "${IQNET_TEST_SOURCE_DIR}/fake_iio.cpp")
target_include_directories(fake_iio PRIVATE "${IQNET_TEST_IIO_INCLUDE_DIR}"
    "${IQNET_TEST_AD9361_INCLUDE_DIR}")
if(WIN32)
    target_compile_definitions(iqnet_fake_board PRIVATE _USE_MATH_DEFINES)  # M_PI
    target_link_libraries(iqnet_fake_board PUBLIC ws2_32)
    target_link_libraries(fake_board_server PRIVATE iqnet_uv)
    target_compile_definitions(fake_iio PRIVATE _USE_MATH_DEFINES LIBIIO_EXPORTS
        LIBAD9361_EXPORTS)
endif()
foreach(target iqnet_fake_board fake_board_server fake_iio)
    set_target_properties(${target} PROPERTIES CXX_STANDARD 11 CXX_STANDARD_REQUIRED ON)
endforeach()

# without --host: the one board the (fake) search finds is used; nothing listens on port 1
set(IQNET_CLI_FAKE_IIO "$<TARGET_FILE:fake_iio>")
iqnet_cli_test(scan_one_board 1
    "using the board at 127\\.0\\.0\\.1.*cannot open the board at 127\\.0\\.0\\.1"
    --ctrl-port 1 --no-radio info)
unset(IQNET_CLI_FAKE_IIO)

set(environment
    "IQNET_TOOL=$<TARGET_FILE:iqnet>"
    "FAKE_BOARD_SERVER=$<TARGET_FILE:fake_board_server>"
    "FAKE_IIO=$<TARGET_FILE:fake_iio>"
    "IQCMP_PY=${IQCMP_PY}"
    "IQNET_TEST_WORK=${CMAKE_CURRENT_BINARY_DIR}/work")
set(groups Info Errors Busy OneChannel Rx RxLoss Tx TxPattern Interrupt)
foreach(group IN LISTS groups)
    add_test(NAME iqnet.board.${group} COMMAND "${Python3_EXECUTABLE}"
        "${CMAKE_CURRENT_SOURCE_DIR}/test_iqnet.py" -v ${group})
    set_tests_properties(iqnet.board.${group} PROPERTIES SKIP_RETURN_CODE 77 TIMEOUT 300
        ENVIRONMENT "${environment}")
endforeach()
