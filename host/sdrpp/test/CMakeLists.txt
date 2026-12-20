# SPDX-License-Identifier: BSD-2-Clause
# Linux only. The board is played by fake_board_server on localhost.
set(IQNET_BUILD "${CMAKE_CURRENT_SOURCE_DIR}/../../../build/soapy-test" CACHE PATH
    "Build directory of SoapyPlutoPAPR with its tests (-DTEZUKA_BUILD_TESTS=ON)")
set(fake_iio "${IQNET_BUILD}/test/libfake_iio.so")
find_program(SDRPP_EXECUTABLE sdrpp DOC "SDR++ for the test of the module in its server mode")
find_package(Python3 REQUIRED COMPONENTS Interpreter)

add_test(NAME sdrpp_install COMMAND Python3::Interpreter
    "${CMAKE_CURRENT_SOURCE_DIR}/test_install.py")

add_test(NAME sdrpp_server COMMAND Python3::Interpreter
    "${CMAKE_CURRENT_SOURCE_DIR}/test_server.py" --sdrpp "${SDRPP_EXECUTABLE}"
    --module $<TARGET_FILE:pluto_direct_source>)
set_tests_properties(sdrpp_server PROPERTIES TIMEOUT 180 SKIP_RETURN_CODE 77
    ENVIRONMENT "IQNET_BUILD=${IQNET_BUILD}")

if(NOT EXISTS "${IQNET_BUILD}/test/fake_board_server")
    message(WARNING "No test/fake_board_server in IQNET_BUILD (${IQNET_BUILD}): "
        "build the tests of SoapyPlutoPAPR first. Only the installer is tested now.")
    return()
endif()

add_executable(test_receiver test_receiver.cpp ../src/receiver.cpp
    "${SDRPP_SOURCE_DIR}/core/src/utils/flog.cpp")
set_target_properties(test_receiver PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON)
target_include_directories(test_receiver PRIVATE ../src)
target_include_directories(test_receiver SYSTEM PRIVATE ../src/shim "${SDRPP_SOURCE_DIR}/core/src")
target_link_libraries(test_receiver PRIVATE pluto_direct_iqnet)
target_compile_options(test_receiver PRIVATE -Wall -Wextra -pedantic)
set_source_files_properties("${SDRPP_SOURCE_DIR}/core/src/utils/flog.cpp" PROPERTIES
    COMPILE_OPTIONS -w)
add_test(NAME sdrpp_receiver COMMAND "${IQNET_BUILD}/test/fake_board_server" --
    $<TARGET_FILE:test_receiver>)
set_tests_properties(sdrpp_receiver PROPERTIES TIMEOUT 120 ENVIRONMENT
    "IQNET_LIBIIO=${fake_iio};IQNET_LIBAD9361=${fake_iio}")
