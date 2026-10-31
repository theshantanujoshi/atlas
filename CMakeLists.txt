cmake_minimum_required(VERSION 3.20)
project(hybrid_whp VERSION 0.1.0 LANGUAGES CXX)

if(NOT WIN32 OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "The approved prototype requires a Windows x64 toolchain.")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
    add_compile_options(/W4 /permissive- /EHsc)
else()
    add_compile_options(-Wall -Wextra -Wpedantic)
endif()

add_library(hybrid_policy STATIC src/config.cpp src/payload.cpp)
target_include_directories(hybrid_policy PUBLIC include)

add_library(hybrid_backend STATIC src/backend.cpp src/vm.cpp src/diagnostics.cpp)
target_link_libraries(hybrid_backend PUBLIC hybrid_policy WinHvPlatform)
target_compile_definitions(hybrid_backend PUBLIC NOMINMAX WIN32_LEAN_AND_MEAN)

add_library(hybrid_control STATIC src/wire.cpp src/worker_vm.cpp src/worker_server.cpp src/worker_transport.cpp)
target_link_libraries(hybrid_control PUBLIC hybrid_backend Psapi)
add_executable(hybrid_vmm src/main.cpp)
target_link_libraries(hybrid_vmm PRIVATE hybrid_control)
add_executable(hybrid_benchmark src/benchmark.cpp)
target_link_libraries(hybrid_benchmark PRIVATE hybrid_control)
add_dependencies(hybrid_benchmark hybrid_vmm)
if(MSVC)
    # Release candidates must compare byte-for-byte across clean rebuilds.
    target_link_options(hybrid_vmm PRIVATE $<$<CONFIG:Release>:/Brepro>)
    target_link_options(hybrid_benchmark PRIVATE $<$<CONFIG:Release>:/Brepro>)
endif()

include(CTest)
if(BUILD_TESTING)
    add_executable(policy_tests tests/policy_tests.cpp)
    target_link_libraries(policy_tests PRIVATE hybrid_policy)
    add_test(NAME policy COMMAND policy_tests)
    set_tests_properties(policy PROPERTIES TIMEOUT 15 LABELS "policy")
    add_executable(wire_tests tests/wire_tests.cpp)
    target_link_libraries(wire_tests PRIVATE hybrid_control)
    add_test(NAME wire COMMAND wire_tests)
    set_tests_properties(wire PROPERTIES TIMEOUT 15 LABELS "policy")
    add_executable(wire_fuzz tests/wire_fuzz.cpp)
    target_link_libraries(wire_fuzz PRIVATE hybrid_control)
    add_test(NAME wire_fuzz COMMAND wire_fuzz)
    set_tests_properties(wire_fuzz PROPERTIES TIMEOUT 60 LABELS "policy;fuzz")
    add_executable(worker_tests tests/worker_tests.cpp)
    target_link_libraries(worker_tests PRIVATE hybrid_control)
    target_include_directories(worker_tests PRIVATE src)
    add_executable(worker_fixture tests/worker_fixture.cpp)
    target_link_libraries(worker_fixture PRIVATE hybrid_control)
    target_include_directories(worker_fixture PRIVATE src)
    add_executable(worker_launch_tests tests/worker_launch_tests.cpp)
    target_link_libraries(worker_launch_tests PRIVATE hybrid_control)
    target_include_directories(worker_launch_tests PRIVATE src)
    add_test(NAME worker_launch COMMAND worker_launch_tests)
    set_tests_properties(worker_launch PROPERTIES TIMEOUT 15 LABELS "policy;process")
    add_dependencies(worker_tests hybrid_vmm worker_fixture)
    add_test(NAME workers COMMAND worker_tests)
    set_tests_properties(workers PROPERTIES TIMEOUT 45 LABELS "hardware;process")
    add_test(NAME worker_faults COMMAND worker_tests faults)
    set_tests_properties(worker_faults PROPERTIES TIMEOUT 60 LABELS "hardware;process")
    add_test(NAME worker_terminal_replies COMMAND worker_tests terminal-replies)
    set_tests_properties(worker_terminal_replies PROPERTIES TIMEOUT 15 LABELS "policy;process")
    add_test(NAME recovery_timeout COMMAND worker_tests recovery-timeout)
    set_tests_properties(recovery_timeout PROPERTIES TIMEOUT 20 LABELS "hardware;process;recovery")
    add_executable(hardware_tests tests/hardware_tests.cpp)
    target_link_libraries(hardware_tests PRIVATE hybrid_control Psapi)
    add_dependencies(hardware_tests hybrid_vmm)
    add_test(NAME whp_setup COMMAND hardware_tests)
    set_tests_properties(whp_setup PROPERTIES TIMEOUT 30 LABELS "hardware")
    add_test(NAME whp_smoke COMMAND hardware_tests smoke)
    set_tests_properties(whp_smoke PROPERTIES TIMEOUT 15 LABELS "hardware")
    add_test(NAME whp_io COMMAND hardware_tests io)
    set_tests_properties(whp_io PROPERTIES TIMEOUT 30 LABELS "hardware")
    add_test(NAME whp_lifecycle COMMAND hardware_tests lifecycle)
    set_tests_properties(whp_lifecycle PROPERTIES TIMEOUT 30 LABELS "hardware")
    add_test(NAME whp_isolation COMMAND hardware_tests isolation)
    set_tests_properties(whp_isolation PROPERTIES TIMEOUT 30 LABELS "hardware")
    # The test scripts use PowerShell 7 APIs; Windows PowerShell 5.1 would run
    # them and fail with misleading errors instead of a missing-tool message.
    # Older build directories may cache powershell.exe from the former fallback.
    # Discard that value before searching so reconfiguration selects pwsh.
    if(POWERSHELL_EXECUTABLE)
        get_filename_component(_powershell_name "${POWERSHELL_EXECUTABLE}" NAME)
        string(TOLOWER "${_powershell_name}" _powershell_name)
        if(_powershell_name STREQUAL "powershell.exe")
            unset(POWERSHELL_EXECUTABLE CACHE)
            unset(POWERSHELL_EXECUTABLE)
        endif()
    endif()
    find_program(POWERSHELL_EXECUTABLE NAMES pwsh)
    if(NOT POWERSHELL_EXECUTABLE)
        message(FATAL_ERROR "PowerShell 7 (pwsh) is required for the test suite; "
                            "install it or configure with -DBUILD_TESTING=OFF.")
    endif()
    execute_process(COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -NonInteractive
        -Command "$PSVersionTable.PSVersion.Major"
        OUTPUT_VARIABLE _powershell_major OUTPUT_STRIP_TRAILING_WHITESPACE
        ERROR_QUIET RESULT_VARIABLE _powershell_result)
    if(NOT _powershell_result STREQUAL "0" OR NOT _powershell_major MATCHES "^[0-9]+$")
        message(FATAL_ERROR "Cannot determine the PowerShell version from ${POWERSHELL_EXECUTABLE}.")
    endif()
    if(_powershell_major LESS 7)
        message(FATAL_ERROR "PowerShell 7 or newer is required for the test suite; "
                            "selected ${POWERSHELL_EXECUTABLE} reports version ${_powershell_major}.")
    endif()
    add_test(NAME cli COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/cli-tests.ps1"
        -Executable "$<TARGET_FILE:hybrid_vmm>"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/cli fixtures")
    set_tests_properties(cli PROPERTIES TIMEOUT 45 LABELS "hardware;cli")
    add_test(NAME diagnostics COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/diagnostic-tests.ps1"
        -Executable "$<TARGET_FILE:hybrid_vmm>"
        -WorkerTests "$<TARGET_FILE:worker_tests>"
        -HardwareTests "$<TARGET_FILE:hardware_tests>"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/diagnostic fixtures")
    set_tests_properties(diagnostics PROPERTIES TIMEOUT 45 LABELS "hardware;process;diagnostics")
    add_test(NAME supervisor_death COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/supervisor-death.ps1" -Executable "$<TARGET_FILE:hybrid_vmm>")
    set_tests_properties(supervisor_death PROPERTIES TIMEOUT 20 LABELS "hardware;process")
    add_test(NAME recovery_drill COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/recovery-drill.ps1"
        -Executable "$<TARGET_FILE:hybrid_vmm>"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/recovery fixtures")
    set_tests_properties(recovery_drill PROPERTIES TIMEOUT 45 LABELS "hardware;process;recovery")
    add_test(NAME recovery_tabletop COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/recovery-tabletop-tests.ps1"
        -Recorder "${CMAKE_CURRENT_SOURCE_DIR}/tools/recovery-tabletop.ps1"
        -Executable "$<TARGET_FILE:hybrid_vmm>"
        -PowerShellExecutable "${POWERSHELL_EXECUTABLE}"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/tabletop fixtures")
    set_tests_properties(recovery_tabletop PROPERTIES TIMEOUT 20 LABELS "policy;recovery")
    add_test(NAME whp_probe_contract COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/probe-whp-tests.ps1"
        -Probe "${CMAKE_CURRENT_SOURCE_DIR}/tools/probe-whp.ps1"
        -PowerShellExecutable "${POWERSHELL_EXECUTABLE}")
    set_tests_properties(whp_probe_contract PROPERTIES TIMEOUT 20 LABELS "policy")
    add_test(NAME benchmark_schema COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/benchmark-schema.ps1" -Executable "$<TARGET_FILE:hybrid_benchmark>")
    set_tests_properties(benchmark_schema PROPERTIES TIMEOUT 30 LABELS "hardware;benchmark")
    add_test(NAME benchmark_acceptance COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/benchmark-acceptance.ps1"
        -Summary "${CMAKE_CURRENT_SOURCE_DIR}/docs/results/benchmark-summary.json"
        -Samples "${CMAKE_CURRENT_SOURCE_DIR}/docs/results/benchmark-samples.csv")
    set_tests_properties(benchmark_acceptance PROPERTIES TIMEOUT 15 LABELS "policy;benchmark")
    add_test(NAME benchmark_integrity COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/benchmark-integrity-tests.ps1"
        -Acceptance "${CMAKE_CURRENT_SOURCE_DIR}/tests/benchmark-acceptance.ps1"
        -Summary "${CMAKE_CURRENT_SOURCE_DIR}/docs/results/benchmark-summary.json"
        -Samples "${CMAKE_CURRENT_SOURCE_DIR}/docs/results/benchmark-samples.csv"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/benchmark integrity fixtures"
        -PowerShellExecutable "${POWERSHELL_EXECUTABLE}")
    set_tests_properties(benchmark_integrity PROPERTIES TIMEOUT 15 LABELS "policy;benchmark")
    # The benchmark summarizer is Python; run its regression tests when an
    # interpreter exists, and say so loudly when it does not.
    find_package(Python3 COMPONENTS Interpreter)
    if(Python3_Interpreter_FOUND)
        add_test(NAME benchmark_summary COMMAND Python3::Interpreter -I
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/test_summarize_benchmark.py")
        set_tests_properties(benchmark_summary PROPERTIES TIMEOUT 30 LABELS "policy;benchmark")
    else()
        message(WARNING "Python 3 was not found; the benchmark_summary test is not registered.")
    endif()
    add_test(NAME package_verifier COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -File
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/package-verifier-tests.ps1"
        -Verifier "${CMAKE_CURRENT_SOURCE_DIR}/tools/verify-release-package.ps1"
        -PowerShellExecutable "${POWERSHELL_EXECUTABLE}"
        -FixtureDirectory "${CMAKE_CURRENT_BINARY_DIR}/package verifier fixtures")
    set_tests_properties(package_verifier PROPERTIES TIMEOUT 60 LABELS "policy;package")
endif()
