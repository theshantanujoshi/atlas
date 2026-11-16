#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <Windows.h>
#include <WinHvPlatform.h>

#include "hybrid/config.hpp"
#include "hybrid/payload.hpp"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace hybrid {

// Guest physical layout shared by the backend and the supervisor. The code
// page is the guest's only executable page, the data page carries the
// payload's data word, and the stack page backs RSP.
inline constexpr std::uint64_t guest_page_size = 4096;
inline constexpr std::uint64_t guest_code_gpa = 0x1000;
inline constexpr std::uint64_t guest_data_gpa = 0x2000;
inline constexpr std::uint64_t guest_stack_gpa = 0x3000;

class ApiError : public std::runtime_error {
public:
    ApiError(std::string operation, HRESULT result);
    const std::string operation;
    const HRESULT result;
};

struct Capabilities {
    bool hypervisor_present = false;
};
Capabilities probe_capabilities();

enum class Outcome { halted, canceled, failed };
enum class FailureStage { none, initialize, configure, start, run, stop, worker, protocol, shutdown, cleanup };
const char* failure_stage_name(FailureStage stage);
struct RunResult {
    Outcome outcome = Outcome::failed;
    FailureStage failure_stage = FailureStage::none;
    std::uint32_t exit_reason = 0;
    std::uint64_t rax = 0;
    std::uint64_t rip = 0;
    std::uint64_t memory_gpa = 0;
    std::uint32_t memory_access = 0;
    std::uint64_t exits = 0;
    std::uint32_t data_word = 0;
    std::string output;
    std::string diagnostic;
    double setup_ms = 0;
    double first_output_ms = -1;
    double useful_workload_ms = 0;
    double execution_ms = 0;
    double teardown_ms = 0;
    double process_start_ms = 0;
    double control_ms = 0;
};

// Injectable API boundary enables failure-path tests of our owned resources.
// Defaults call the real OS; integration tests always retain a real partition.
struct WhpApi {
    decltype(&WHvCreatePartition) create_partition = WHvCreatePartition;
    decltype(&WHvSetPartitionProperty) set_property = WHvSetPartitionProperty;
    decltype(&WHvSetupPartition) setup_partition = WHvSetupPartition;
    decltype(&WHvCreateVirtualProcessor) create_processor = WHvCreateVirtualProcessor;
    decltype(&WHvMapGpaRange) map_range = WHvMapGpaRange;
    decltype(&WHvUnmapGpaRange) unmap_range = WHvUnmapGpaRange;
    decltype(&WHvDeleteVirtualProcessor) delete_processor = WHvDeleteVirtualProcessor;
    decltype(&WHvDeletePartition) delete_partition = WHvDeletePartition;
    decltype(&WHvCancelRunVirtualProcessor) cancel_processor = WHvCancelRunVirtualProcessor;
    decltype(&WHvRunVirtualProcessor) run_processor = WHvRunVirtualProcessor;
    decltype(&VirtualAlloc) allocate = VirtualAlloc;
    decltype(&VirtualFree) release = VirtualFree;
};

class Backend {
public:
    explicit Backend(const VmConfig& config, WhpApi api = {});
    ~Backend();
    Backend(const Backend&) = delete;
    Backend& operator=(const Backend&) = delete;

    // Host-side access for payload initialization and management inspection.
    // Only the declared data page is writable through this interface.
    std::uint32_t read_u32(std::uint64_t gpa) const;
    void write_u32(std::uint64_t gpa, std::uint32_t value);
    std::uint64_t committed_bytes() const;
    // Must be called after execution has stopped. Idempotent; returns every error.
    std::vector<std::string> close();
    void load(const Payload& payload);
    RunResult run(const std::atomic<bool>& stop_requested);
    // Time of the final observed vCPU exit from the most recent run. Lets the
    // owner classify a deadline against execution completion instead of its
    // own later scheduling.
    std::chrono::steady_clock::time_point completion_time() const;
    void cancel();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace hybrid
