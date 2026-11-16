#include "hybrid/backend.hpp"
#include "hybrid/vm.hpp"
#include "hybrid/worker_vm.hpp"
#include <Psapi.h>

#include <chrono>
#include <exception>
#include <iostream>
#include <string>
#include <thread>

namespace {
void require(bool condition, const std::string& message) {
    if (!condition) { throw std::runtime_error(message); }
}

struct ResourceSample { DWORD handles; SIZE_T private_bytes; };
ResourceSample resources() {
    DWORD handles = 0;
    PROCESS_MEMORY_COUNTERS_EX memory{};
    require(GetProcessHandleCount(GetCurrentProcess(), &handles) != FALSE, "Cannot sample process handles");
    require(GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory), sizeof(memory)) != FALSE,
            "Cannot sample process memory");
    return {handles, memory.PrivateUsage};
}

int deleted_partitions = 0;
int deleted_processors = 0;
int unmapped_ranges = 0;
int map_calls = 0;
int fail_map_at = 0;
int create_calls = 0;

HRESULT WINAPI fail_second_create(WHV_PARTITION_HANDLE* partition) {
    if (++create_calls == 2) { return E_OUTOFMEMORY; }
    return WHvCreatePartition(partition);
}
HRESULT WINAPI positive_create(WHV_PARTITION_HANDLE* partition) {
    const auto result = WHvCreatePartition(partition);
    return result == S_OK ? S_FALSE : result;
}

HRESULT WINAPI counted_delete_partition(WHV_PARTITION_HANDLE partition) {
    ++deleted_partitions;
    return WHvDeletePartition(partition);
}
HRESULT WINAPI counted_delete_processor(WHV_PARTITION_HANDLE partition, UINT32 index) {
    ++deleted_processors;
    return WHvDeleteVirtualProcessor(partition, index);
}
HRESULT WINAPI counted_unmap(WHV_PARTITION_HANDLE partition, WHV_GUEST_PHYSICAL_ADDRESS gpa, UINT64 size) {
    ++unmapped_ranges;
    return WHvUnmapGpaRange(partition, gpa, size);
}
HRESULT WINAPI injected_map(WHV_PARTITION_HANDLE partition, void* source,
                           WHV_GUEST_PHYSICAL_ADDRESS gpa, UINT64 size, WHV_MAP_GPA_RANGE_FLAGS flags) {
    if (++map_calls == fail_map_at) { return E_OUTOFMEMORY; }
    return WHvMapGpaRange(partition, source, gpa, size, flags);
}
HRESULT WINAPI fail_setup(WHV_PARTITION_HANDLE) { return E_OUTOFMEMORY; }
// Delivers one guest exit while the host stop lands, the race Backend::run
// must resolve in favour of the guest's own result.
std::atomic<bool> racing_stop{false};
WHV_RUN_VP_EXIT_REASON racing_exit = WHvRunVpExitReasonMemoryAccess;
HRESULT WINAPI exit_while_host_stops(WHV_PARTITION_HANDLE, UINT32, void* context, UINT32) {
    racing_stop.store(true);
    auto& exit = *static_cast<WHV_RUN_VP_EXIT_CONTEXT*>(context);
    exit = {};
    exit.ExitReason = racing_exit;
    if (racing_exit == WHvRunVpExitReasonMemoryAccess) {
        exit.MemoryAccess.Gpa = 0x4000;
        exit.MemoryAccess.AccessInfo.AccessType = WHvMemoryAccessRead;
    } else if (racing_exit == WHvRunVpExitReasonX64Halt) {
        // The race fixture claims a completed memory payload, so its HLT
        // must carry the same RIP a real completed payload would report.
        exit.VpContext.Rip = hybrid::guest_code_gpa + hybrid::make_payload("memory", 0xffffffff).code.size();
    }
    return S_OK;
}
std::uint64_t forged_halt_rip = hybrid::guest_code_gpa;
HRESULT WINAPI forged_early_halt(WHV_PARTITION_HANDLE partition, UINT32 index, void* context, UINT32) {
    const WHV_REGISTER_NAME name = WHvX64RegisterRax;
    WHV_REGISTER_VALUE value{};
    value.Reg64 = 8;
    const auto set_result = WHvSetVirtualProcessorRegisters(partition, index, &name, 1, &value);
    if (set_result != S_OK) { return set_result; }
    auto& exit = *static_cast<WHV_RUN_VP_EXIT_CONTEXT*>(context);
    exit = {};
    exit.ExitReason = WHvRunVpExitReasonX64Halt;
    exit.VpContext.Rip = forged_halt_rip;
    return S_OK;
}
HRESULT WINAPI fail_create(WHV_PARTITION_HANDLE*) { return E_OUTOFMEMORY; }
HRESULT WINAPI fail_property(WHV_PARTITION_HANDLE, WHV_PARTITION_PROPERTY_CODE, const void*, UINT32) {
    return E_OUTOFMEMORY;
}
HRESULT WINAPI fail_processor(WHV_PARTITION_HANDLE, UINT32, UINT32) { return E_OUTOFMEMORY; }
std::atomic<int> injected_cancel_calls{0};
HRESULT WINAPI report_failed_cancel_after_real(WHV_PARTITION_HANDLE partition, UINT32 index, UINT32 flags) {
    ++injected_cancel_calls;
    (void)WHvCancelRunVirtualProcessor(partition, index, flags);
    return E_FAIL;
}
// Hold the first vCPU exit until the host stop attempts a failing cancel.
// This makes the "cancel failed, but the guest completed" race deterministic.
std::atomic<bool> delayed_run_entered{false};
std::atomic<bool> delayed_run_release{false};
HRESULT WINAPI delayed_run_processor(WHV_PARTITION_HANDLE partition, UINT32 index, void* context, UINT32 size) {
    delayed_run_entered.store(true);
    while (!delayed_run_release.load()) { std::this_thread::yield(); }
    return WHvRunVirtualProcessor(partition, index, context, size);
}
HRESULT WINAPI fail_cancel_and_release(WHV_PARTITION_HANDLE, UINT32, UINT32) {
    delayed_run_release.store(true);
    return E_FAIL;
}
void* WINAPI fail_allocate(void*, SIZE_T, DWORD, DWORD) {
    SetLastError(ERROR_NOT_ENOUGH_MEMORY);
    return nullptr;
}
HRESULT WINAPI fail_delete_processor(WHV_PARTITION_HANDLE, UINT32) { return E_FAIL; }
bool fail_unmap_once_pending = false;
bool fail_delete_partition_once_pending = false;
bool positive_delete_partition_once_pending = false;
bool fail_release_once_pending = false;
HRESULT WINAPI fail_unmap_once(WHV_PARTITION_HANDLE partition, WHV_GUEST_PHYSICAL_ADDRESS gpa, UINT64 size) {
    if (fail_unmap_once_pending) { fail_unmap_once_pending = false; return E_FAIL; }
    return WHvUnmapGpaRange(partition, gpa, size);
}
HRESULT WINAPI fail_delete_partition_once(WHV_PARTITION_HANDLE partition) {
    if (fail_delete_partition_once_pending) { fail_delete_partition_once_pending = false; return E_FAIL; }
    return WHvDeletePartition(partition);
}
HRESULT WINAPI positive_delete_partition_once(WHV_PARTITION_HANDLE partition) {
    if (positive_delete_partition_once_pending) {
        positive_delete_partition_once_pending = false;
        return S_FALSE;
    }
    return WHvDeletePartition(partition);
}
BOOL WINAPI fail_release_once(void* address, SIZE_T size, DWORD type) {
    if (fail_release_once_pending) {
        fail_release_once_pending = false;
        SetLastError(ERROR_ACCESS_DENIED);
        return FALSE;
    }
    return VirtualFree(address, size, type);
}

hybrid::WhpApi counted_api() {
    deleted_partitions = deleted_processors = unmapped_ranges = map_calls = 0;
    hybrid::WhpApi api;
    api.delete_partition = counted_delete_partition;
    api.delete_processor = counted_delete_processor;
    api.unmap_range = counted_unmap;
    return api;
}

void setup_tests() {
    require(hybrid::probe_capabilities().hypervisor_present, "UNSUPPORTED: WHP hypervisor absent");
    for (int iteration = 0; iteration < 10; ++iteration) {
        auto api = counted_api();
        hybrid::Backend backend(hybrid::VmConfig{"setup"}, api);
        require(backend.committed_bytes() == 1048576, "RAM commitment differs from configured budget");
        require(backend.read_u32(0x2000) == 0, "New guest RAM was not zero initialized");
        backend.write_u32(0x2000, 0x12345678);
        require(backend.read_u32(0x2000) == 0x12345678, "Guest initialization/inspection data mismatch");
        require(backend.close().empty(), "Real backend cleanup failed");
        require(backend.close().empty(), "Repeated cleanup must be harmless");
        require(deleted_partitions == 1 && deleted_processors == 1 && unmapped_ranges == 3,
                "Owned resources were not released exactly once");
    }

    // Failing setup must delete the real partition and preserve the API error.
    auto api = counted_api();
    api.setup_partition = fail_setup;
    try {
        hybrid::Backend backend(hybrid::VmConfig{"fault"}, api);
        throw std::runtime_error("Injected setup failure was ignored");
    } catch (const hybrid::ApiError& error) {
        require(error.operation == "WHvSetupPartition" && error.result == E_OUTOFMEMORY,
                "The original setup failure was lost");
    }
    require(deleted_partitions == 1 && deleted_processors == 0, "Partial setup leaked its real partition");

    const auto expect_acquisition_failure = [](hybrid::WhpApi functions, const char* operation, int partitions) {
        try {
            hybrid::Backend backend(hybrid::VmConfig{"fault"}, functions);
            throw std::runtime_error("Injected acquisition failure was ignored");
        } catch (const hybrid::ApiError& error) {
            require(error.operation == operation && FAILED(error.result), "Acquisition failure lost its context");
        }
        require(deleted_partitions == partitions && deleted_processors == 0,
                "Acquisition failure leaked an earlier resource");
    };
    api = counted_api(); api.create_partition = fail_create;
    expect_acquisition_failure(api, "WHvCreatePartition", 0);
    api = counted_api(); api.create_partition = positive_create;
    try {
        hybrid::Backend backend(hybrid::VmConfig{"positive-create"}, api);
        throw std::runtime_error("Non-S_OK partition creation was accepted");
    } catch (const hybrid::ApiError& error) {
        require(error.operation == "WHvCreatePartition" && error.result == S_FALSE,
                "Positive partition creation result lost its exact status");
    }
    require(deleted_partitions == 1, "Non-S_OK partition creation leaked the real partition");
    api = counted_api(); api.allocate = fail_allocate;
    expect_acquisition_failure(api, "VirtualAlloc", 1);
    api = counted_api(); api.set_property = fail_property;
    expect_acquisition_failure(api, "WHvSetPartitionProperty(ProcessorCount)", 1);
    api = counted_api(); api.create_processor = fail_processor;
    expect_acquisition_failure(api, "WHvCreateVirtualProcessor", 1);

    // Each successful mapping before an injected mapping failure must unwind.
    for (fail_map_at = 1; fail_map_at <= 3; ++fail_map_at) {
        api = counted_api();
        api.map_range = injected_map;
        try {
            hybrid::Backend backend(hybrid::VmConfig{"fault"}, api);
            throw std::runtime_error("Injected map failure was ignored");
        } catch (const hybrid::ApiError& error) {
            require(error.operation == "WHvMapGpaRange" && error.result == E_OUTOFMEMORY,
                    "The original mapping failure was lost");
        }
        require(deleted_partitions == 1 && deleted_processors == 1 && unmapped_ranges == fail_map_at - 1,
                "Mapping failure did not release all earlier resources");
    }
    api = counted_api();
    api.delete_processor = fail_delete_processor;
    hybrid::Backend cleanup_failure(hybrid::VmConfig{"cleanup"}, api);
    const auto errors = cleanup_failure.close();
    require(errors.size() == 1 && errors.front().find("WHvDeleteVirtualProcessor") != std::string::npos,
            "Cleanup failure was silently hidden");
    require(cleanup_failure.committed_bytes() == 0 && cleanup_failure.close().empty(),
            "Partition deletion did not safely finish cleanup after a vCPU deletion error");

    api = counted_api();
    fail_unmap_once_pending = true;
    api.unmap_range = fail_unmap_once;
    hybrid::Backend unmap_failure(hybrid::VmConfig{"unmap-cleanup"}, api);
    const auto unmap_errors = unmap_failure.close();
    require(unmap_errors.size() == 1 && unmap_errors.front().find("WHvUnmapGpaRange") != std::string::npos &&
            unmap_failure.committed_bytes() == 0 && unmap_failure.close().empty(),
            "An unmap failure was hidden or prevented safe partition cleanup");

    api = counted_api();
    fail_delete_partition_once_pending = true;
    api.delete_partition = fail_delete_partition_once;
    hybrid::Backend partition_failure(hybrid::VmConfig{"partition-cleanup"}, api);
    const auto partition_errors = partition_failure.close();
    require(partition_errors.size() == 1 && partition_errors.front().find("WHvDeletePartition") != std::string::npos &&
            partition_failure.committed_bytes() == 1048576,
            "Partition deletion failure did not retain backing RAM for retry");
    require(partition_failure.close().empty() && partition_failure.committed_bytes() == 0,
            "Partition deletion retry did not release retained backing RAM");

    api = counted_api();
    positive_delete_partition_once_pending = true;
    api.delete_partition = positive_delete_partition_once;
    hybrid::Backend positive_delete(hybrid::VmConfig{"positive-delete"}, api);
    const auto positive_delete_errors = positive_delete.close();
    require(positive_delete_errors.size() == 1 &&
            positive_delete_errors.front().find("WHvDeletePartition") != std::string::npos &&
            positive_delete.committed_bytes() == 1048576,
            "Non-S_OK partition deletion lost ownership of live backing RAM");
    require(positive_delete.close().empty() && positive_delete.committed_bytes() == 0,
            "Non-S_OK partition deletion did not recover on retry");

    api = counted_api();
    fail_release_once_pending = true;
    api.release = fail_release_once;
    hybrid::Backend release_failure(hybrid::VmConfig{"release-cleanup"}, api);
    const auto release_errors = release_failure.close();
    require(release_errors.size() == 1 && release_errors.front().find("VirtualFree") != std::string::npos &&
            release_failure.committed_bytes() == 1048576,
            "Backing release failure was hidden or lost retry ownership");
    require(release_failure.close().empty() && release_failure.committed_bytes() == 0,
            "Backing release retry did not complete cleanup");
    std::cout << "PASS real setup/cleanup x10, every acquisition failure, and visible cleanup errors\n";
}

void smoke_test() {
    // The backend's public result must reject an impossible HLT even if a
    // host-side exit provider supplies the expected register and output.
    hybrid::WhpApi forged_api;
    forged_api.run_processor = forged_early_halt;
    const auto memory_payload = hybrid::make_payload("memory", 7);
    for (const auto rip : {hybrid::guest_code_gpa,
                           hybrid::guest_code_gpa + memory_payload.code.size() - 1,
                           hybrid::guest_code_gpa + memory_payload.code.size() + 1}) {
        forged_halt_rip = rip;
        hybrid::Backend forged(hybrid::VmConfig{"forged-halt", "memory"}, forged_api);
        forged.load(memory_payload);
        const std::atomic<bool> no_stop{false};
        const auto forged_result = forged.run(no_stop);
        require(forged_result.outcome == hybrid::Outcome::failed &&
                forged_result.exit_reason == WHvRunVpExitReasonX64Halt && forged_result.rax == 8 &&
                forged_result.diagnostic == "Guest halted at an unexpected RIP",
                "Backend accepted a halt outside the configured payload's terminal RIP");
        require(forged.close().empty(), "Forged-halt test leaked guest resources");
    }

    const auto run_start = std::chrono::steady_clock::now();
    hybrid::Backend backend(hybrid::VmConfig{"smoke"});
    backend.load(hybrid::make_payload("smoke"));
    const std::atomic<bool> stop_requested{false};
    const auto result = backend.run(stop_requested);
    const auto completed_at = backend.completion_time();
    require(completed_at >= run_start && completed_at <= std::chrono::steady_clock::now(),
            "Backend did not record a bounded guest completion time");
    require(result.outcome == hybrid::Outcome::halted,
            "Smoke guest did not complete: " + result.diagnostic);
    require(result.exit_reason == WHvRunVpExitReasonX64Halt && result.rax == 42 && result.output == "*",
            "Guest arithmetic/output/halt did not match independent expected values");
    require(result.exits == 2, "Expected one console exit and one halt exit");
    require(backend.close().empty(), "Guest cleanup failed");
    std::cout << "PASS actual guest computes 40+2, emits '*', then halts\n";
}

void io_tests() {
    const std::atomic<bool> stop_requested{false};
    for (const auto* name : {"io-input", "io-width", "io-port", "io-string", "io-rep"}) {
        hybrid::Backend backend(hybrid::VmConfig{"negative", name});
        backend.load(hybrid::make_payload(name));
        const auto result = backend.run(stop_requested);
        require(result.outcome == hybrid::Outcome::failed &&
                result.exit_reason == WHvRunVpExitReasonX64IoPortAccess && result.output.empty(),
                std::string("Unsupported I/O was accepted: ") + name);
        require(result.diagnostic == "Unsupported guest port I/O", "Invalid I/O lost its diagnosis");
        require(backend.close().empty(), "Invalid-I/O guest leaked resources");
    }
    hybrid::Backend quota(hybrid::VmConfig{"quota", "io-quota"});
    quota.load(hybrid::make_payload("io-quota"));
    const auto quota_result = quota.run(stop_requested);
    require(quota_result.outcome == hybrid::Outcome::failed && quota_result.output.size() == 65536 &&
            quota_result.diagnostic == "Guest output or exit quota exceeded", "Output quota was not enforced exactly");
    require(quota.close().empty(), "Quota failure leaked resources");

    hybrid::Backend wrong(hybrid::VmConfig{"wrong", "wrong-result"});
    wrong.load(hybrid::make_payload("wrong-result"));
    const auto wrong_result = wrong.run(stop_requested);
    require(wrong_result.outcome == hybrid::Outcome::failed && wrong_result.exit_reason == WHvRunVpExitReasonX64Halt,
            "An incorrect guest result was accepted because it halted");
    require(wrong.close().empty(), "Incorrect-result guest leaked resources");

    // A fault or halt delivered as a host stop lands keeps the guest's own
    // result; only the cancellation exit becomes a host stop.
    for (const auto exit_reason : {WHvRunVpExitReasonMemoryAccess, WHvRunVpExitReasonX64Halt,
                                   WHvRunVpExitReasonCanceled}) {
        racing_exit = exit_reason;
        racing_stop.store(false);
        hybrid::WhpApi api;
        api.run_processor = exit_while_host_stops;
        hybrid::Backend raced(hybrid::VmConfig{"race", "memory"}, api);
        raced.load(hybrid::make_payload("memory", 0xffffffff)); // Expects RAX 0, the loaded value.
        const auto result = raced.run(racing_stop);
        if (exit_reason == WHvRunVpExitReasonMemoryAccess) {
            require(result.outcome == hybrid::Outcome::failed && result.memory_gpa == 0x4000 &&
                    result.diagnostic == "Guest memory access outside permitted GPA mappings",
                    "A host stop hid a racing guest memory fault: " + result.diagnostic);
        } else if (exit_reason == WHvRunVpExitReasonX64Halt) {
            require(result.outcome == hybrid::Outcome::halted && result.diagnostic.empty(),
                    "A host stop relabelled a completed guest halt: " + result.diagnostic);
        } else {
            require(result.outcome == hybrid::Outcome::canceled && result.diagnostic == "Host stop requested",
                    "A cancellation exit was not reported as a host stop: " + result.diagnostic);
        }
        require(raced.close().empty(), "Racing-stop guest leaked resources");
    }
    std::cout << "PASS invalid I/O, exact 64 KiB output cap, incorrect halt result and stop/exit races\n";
}

void lifecycle_tests() {
    const auto rejects_state = [](const auto& operation) {
        try { operation(); }
        catch (const std::logic_error&) { return; }
        throw std::runtime_error("Invalid lifecycle transition was accepted");
    };
    hybrid::Vm vm(hybrid::VmConfig{"lifecycle"});
    require(vm.inspect().state == hybrid::VmState::created, "VM did not start in created state");
    rejects_state([&] { vm.start(); });
    rejects_state([&] { vm.wait(); });
    vm.configure(hybrid::VmConfig{"lifecycle"});
    require(vm.inspect().state == hybrid::VmState::ready, "Configure did not initialize a ready VM");
    rejects_state([&] { vm.configure(hybrid::VmConfig{"lifecycle"}); });
    vm.start();
    auto snapshot = vm.wait();
    require(snapshot.state == hybrid::VmState::stopped && snapshot.result.rax == 42, "Managed smoke guest failed");
    vm.start();
    snapshot = vm.wait();
    require(snapshot.state == hybrid::VmState::stopped && snapshot.result.output == "*", "Fresh-backend restart failed");
    vm.stop(); vm.stop();
    vm.configure(hybrid::VmConfig{"lifecycle", "loop"});
    vm.start();
    rejects_state([&] { vm.start(); });
    rejects_state([&] { vm.configure(hybrid::VmConfig{"lifecycle"}); });
    const auto stop_start = std::chrono::steady_clock::now();
    vm.stop();

    require(std::chrono::steady_clock::now() - stop_start < std::chrono::seconds(2), "Infinite guest did not stop promptly");
    snapshot = vm.inspect();
    require(snapshot.state == hybrid::VmState::stopped && snapshot.result.outcome == hybrid::Outcome::canceled,
            "Host stop did not preserve a canceled terminal result");
    vm.stop();

    hybrid::WhpApi cancel_api;
    cancel_api.cancel_processor = report_failed_cancel_after_real;
    hybrid::Vm cancel_error(hybrid::VmConfig{"cancel-error", "loop", 1048576, 60000}, cancel_api);
    cancel_error.configure(hybrid::VmConfig{"cancel-error", "loop", 1048576, 60000});
    cancel_error.start();
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
    cancel_error.stop();
    const auto canceled_with_error = cancel_error.inspect();
    require(injected_cancel_calls.load() > 0 && canceled_with_error.state == hybrid::VmState::failed &&
            canceled_with_error.result.outcome == hybrid::Outcome::failed &&
            canceled_with_error.result.failure_stage == hybrid::FailureStage::stop &&
            canceled_with_error.result.diagnostic.find("WHvCancelRunVirtualProcessor") != std::string::npos,
            "Failed cancellation was reported as a clean stop");

    // A failed second acquisition must not preserve the previous halted result.
    for (const bool fail_during_configure : {false, true}) {
        create_calls = 0;
        hybrid::WhpApi api;
        api.create_partition = fail_second_create;
        hybrid::Vm retry(hybrid::VmConfig{"retry"}, api);
        retry.configure(hybrid::VmConfig{"retry"});
        retry.start();
        require(retry.wait().result.outcome == hybrid::Outcome::halted,
                "Initial guest run did not establish the prior success fixture");
        try {
            if (fail_during_configure) { retry.configure(hybrid::VmConfig{"retry"}); }
            else { retry.start(); }
            throw std::runtime_error("Injected second acquisition failure was ignored");
        } catch (const hybrid::ApiError& error) {
            require(error.operation == "WHvCreatePartition", "Second acquisition lost its error context");
        }
        const auto failed_retry = retry.inspect();
        require(failed_retry.state == hybrid::VmState::failed &&
                failed_retry.result.outcome == hybrid::Outcome::failed &&
                failed_retry.result.diagnostic.find("WHvCreatePartition") != std::string::npos,
                "Failed repeat acquisition retained a successful guest result");
        require(failed_retry.result.rax == 0 && failed_retry.result.output.empty() &&
                failed_retry.result.exits == 0 && failed_retry.result.data_word == 0 &&
                failed_retry.result.exit_reason == 0 && failed_retry.result.rip == 0 &&
                failed_retry.result.first_output_ms == -1 && failed_retry.result.setup_ms == 0,
                "Failed repeat acquisition retained stale guest result fields");
    }

    // A failed cancellation must not erase a guest that completed on its own.
    // The memory payload reaches its halt in a single vCPU exit, so the guest
    // finishes inside the exit that was already in flight when the host stop
    // requested a cancellation.
    delayed_run_entered.store(false);
    delayed_run_release.store(false);
    hybrid::WhpApi delayed_cancel_api;
    delayed_cancel_api.run_processor = delayed_run_processor;
    delayed_cancel_api.cancel_processor = fail_cancel_and_release;
    const hybrid::VmConfig completed_config{"completed", "memory", 1048576, 60000, 0x11112222};
    hybrid::Vm completed_guest(completed_config, delayed_cancel_api);
    completed_guest.configure(completed_config);
    completed_guest.start();
    const auto enter_start = std::chrono::steady_clock::now();
    while (!delayed_run_entered.load()) {
        require(std::chrono::steady_clock::now() - enter_start < std::chrono::seconds(5),
                "Completed guest did not enter execution");
        std::this_thread::yield();
    }
    completed_guest.stop();
    const auto completed_snapshot = completed_guest.inspect();
    require(completed_snapshot.state == hybrid::VmState::stopped &&
            completed_snapshot.result.outcome == hybrid::Outcome::halted &&
            completed_snapshot.result.rax == 0x11112223 &&
            completed_snapshot.result.data_word == 0x11112223 &&
            completed_snapshot.result.diagnostic.empty(),
            "A cancellation API failure erased a completed guest result");

    hybrid::Vm deadline(hybrid::VmConfig{"deadline", "loop", 1048576, 20});
    deadline.configure(hybrid::VmConfig{"deadline", "loop", 1048576, 20});
    deadline.start();
    snapshot = deadline.wait();
    require(snapshot.state == hybrid::VmState::failed &&
            snapshot.result.diagnostic.starts_with("Execution deadline exceeded") &&
            snapshot.result.diagnostic.find("Host stop requested") != std::string::npos,
            "Watchdog deadline did not fail the nonterminating guest");
    rejects_state([&] { deadline.start(); });

    // A guest can finish just after its deadline before the watchdog is
    // scheduled. Such a completion must not be reported as a clean halt.
    for (int iteration = 0; iteration < 20; ++iteration) {
        const hybrid::VmConfig timing_config{"timing", "console-burst", 1048576, 17};
        hybrid::Vm timing(timing_config);
        timing.configure(timing_config);
        timing.start();
        const auto completed = timing.wait();
        if (completed.result.execution_ms > timing_config.deadline_ms) {
            require(completed.state == hybrid::VmState::failed &&
                    completed.result.outcome == hybrid::Outcome::failed &&
                    completed.result.failure_stage == hybrid::FailureStage::run &&
                    completed.result.diagnostic.starts_with("Execution deadline exceeded"),
                    "Guest exceeded its execution deadline without a timeout failure");
        }
    }

    const auto before = resources();
    for (int iteration = 0; iteration < 50; ++iteration) {
        hybrid::Vm race(hybrid::VmConfig{"race"});
        race.configure(hybrid::VmConfig{"race"});
        race.start();
        race.stop();
        race.stop();
        snapshot = race.inspect();
        require(snapshot.state == hybrid::VmState::stopped, "Stop/halt or run-entry race failed");
    }
    {
        hybrid::Vm teardown(hybrid::VmConfig{"teardown", "loop"});
        teardown.configure(hybrid::VmConfig{"teardown", "loop"});
        teardown.start(); // Destructor must stop and join this real infinite guest.
    }
    const auto after = resources();
    std::cout << "RESOURCE before handles=" << before.handles << " private_bytes=" << before.private_bytes << '\n';
    std::cout << "RESOURCE after handles=" << after.handles << " private_bytes=" << after.private_bytes << '\n';
    require(after.handles <= before.handles + 8, "Repeated lifecycle cycles grew process handles beyond tolerance");
    require(after.private_bytes <= before.private_bytes + 8 * 1024 * 1024,
            "Repeated lifecycle cycles grew private memory beyond the 8 MiB warmup tolerance");
    std::cout << "PASS lifecycle/restart, real loop cancellation/deadline, 50 stop races and running destruction\n";
}

void isolation_tests() {
    const std::atomic<bool> stop_requested{false};
    struct FaultCase { const char* name; std::uint64_t gpa; std::uint32_t access; };
    for (const auto& fault : {
             FaultCase{"write-code", 0x1000, 1}, FaultCase{"execute-data", 0x2000, 2},
             FaultCase{"unmapped-read", 0x4000, 0}, FaultCase{"unmapped-write", 0x4000, 1}}) {
        hybrid::Backend backend(hybrid::VmConfig{"permission", fault.name});
        backend.load(hybrid::make_payload(fault.name));
        const auto code_before = backend.read_u32(0x1000);
        const auto data_before = backend.read_u32(0x2000);
        const auto result = backend.run(stop_requested);
        require(result.outcome == hybrid::Outcome::failed && result.exit_reason == WHvRunVpExitReasonMemoryAccess &&
                result.memory_gpa == fault.gpa && result.memory_access == fault.access,
                std::string("Expected memory permission exit not observed: ") + fault.name);
        require(backend.read_u32(0x1000) == code_before && backend.read_u32(0x2000) == data_before,
                "Rejected memory operation changed protected guest bytes");
        require(backend.close().empty(), "Permission fault leaked resources");
        std::cout << "PASS permission " << fault.name << " gpa=" << result.memory_gpa << " access=" << result.memory_access << '\n';
    }
    {
        volatile std::uint32_t host_sentinel = 0xc0dec0de;
        const hybrid::VmConfig victim_config{"victim", "loop", 1048576, 60000, 0xcafebabe};
        const hybrid::VmConfig attacker_config{"attacker", "unmapped-write"};
        hybrid::WorkerVm victim(victim_config), attacker(attacker_config);
        victim.configure(victim_config); attacker.configure(attacker_config);
        victim.start();
        require(victim.inspect().state == hybrid::VmState::running, "Victim was not live before the attack");
        attacker.start();
        const auto attacker_result = attacker.wait().result;
        require(attacker_result.exit_reason == WHvRunVpExitReasonMemoryAccess && attacker_result.memory_gpa == 0x4000,
                "Attacker escaped its permitted GPA range");
        require(victim.inspect().state == hybrid::VmState::running,
                "Victim partition was no longer live during the attack");
        victim.stop();
        const auto victim_result = victim.inspect().result;
        require(victim_result.outcome == hybrid::Outcome::canceled && victim_result.data_word == 0xcafebabe,
                "Cross-partition attack changed the live victim's data");
        require(host_sentinel == 0xc0dec0de, "Host sentinel changed during the negative guest scenario");
        victim.shutdown(); attacker.shutdown();
        require(!victim.metrics().alive && !attacker.metrics().alive, "Cross-partition cleanup left a worker alive");
    }
    for (const std::size_t count : {1u, 2u, 4u, 8u}) {
        std::vector<std::unique_ptr<hybrid::WorkerVm>> guests;
        std::vector<hybrid::RunResult> results(count);
        std::vector<std::exception_ptr> errors(count);
        std::uint64_t committed = 0, worker_private = 0, worker_handles = 0;
        for (std::size_t index = 0; index < count; ++index) {
            const hybrid::VmConfig config{"scale" + std::to_string(index), "memory", 1048576, 2000,
                                          static_cast<std::uint32_t>(0x1000 + index)};
            guests.push_back(std::make_unique<hybrid::WorkerVm>(config));
            guests.back()->configure(config);
            committed += config.ram_bytes;
            const auto worker_metrics = guests.back()->metrics();
            require(worker_metrics.alive && worker_metrics.private_bytes > 0 && worker_metrics.handles > 0,
                    "Ready worker process resources are unavailable");
            worker_private += worker_metrics.private_bytes;
            worker_handles += worker_metrics.handles;
        }
        std::vector<std::jthread> workers;
        for (std::size_t index = 0; index < count; ++index) {
            workers.emplace_back([&, index] {
                try { guests[index]->start(); results[index] = guests[index]->wait().result; }
                catch (...) { errors[index] = std::current_exception(); }
            });
        }
        workers.clear(); // Join every actual execution before reading its captured memory result.
        const auto sample = resources();
        for (std::size_t index = 0; index < count; ++index) {
            if (errors[index]) { std::rethrow_exception(errors[index]); }
            require(results[index].outcome == hybrid::Outcome::halted &&
                    results[index].rax == 0x1001 + index && results[index].data_word == 0x1001 + index,
                    "Concurrent guests at identical GPAs did not preserve distinct data");
            guests[index]->shutdown();
            require(!guests[index]->metrics().alive, "Concurrent VM cleanup left a live worker");
        }
        std::cout << "SCALE count=" << count << " guest_commit=" << committed << " handles=" << sample.handles
                  << " supervisor_private_bytes=" << sample.private_bytes << " ready_worker_private_bytes=" << worker_private
                  << " ready_worker_handles=" << worker_handles << '\n';
    }
    {
        std::vector<std::unique_ptr<hybrid::WorkerVm>> live;
        for (std::size_t index = 0; index < 8; ++index) {
            const hybrid::VmConfig config{"live" + std::to_string(index), "loop", 1048576, 60000,
                                          static_cast<std::uint32_t>(0x2000 + index)};
            live.push_back(std::make_unique<hybrid::WorkerVm>(config));
            live.back()->configure(config);
        }
        for (auto& guest : live) { guest->start(); }
        for (std::size_t index = 0; index < live.size(); ++index) {
            const auto snapshot = live[index]->inspect();
            require(snapshot.state == hybrid::VmState::running && live[index]->metrics().alive,
                    "Eight guest execution loops were not live at the same time");
        }
        for (std::size_t index = 0; index < live.size(); ++index) {
            live[index]->stop();
            const auto snapshot = live[index]->inspect();
            require(snapshot.state == hybrid::VmState::stopped &&
                    snapshot.result.outcome == hybrid::Outcome::canceled &&
                    snapshot.result.data_word == 0x2000 + index,
                    "Overlapping guest loops lost isolated data during stop");
            live[index]->shutdown();
            require(!live[index]->metrics().alive, "Overlapping guest worker survived shutdown");
        }
    }
    hybrid::Backend wrap(hybrid::VmConfig{"wrap", "memory"});
    wrap.load(hybrid::make_payload("memory", 0xffffffff));
    const auto wrapped = wrap.run(stop_requested);
    require(wrapped.outcome == hybrid::Outcome::halted && wrapped.rax == 0 && wrap.read_u32(0x2000) == 0,
            "Guest 32-bit arithmetic did not wrap independently of host arithmetic");
    require(wrap.close().empty(), "Wraparound guest cleanup failed");
    std::cout << "PASS own RAM, cross-partition negative scenario, host sentinel, 1/2/4/8 distinct guests and eight overlapping loops\n";
}
} // namespace

int main(int argc, char** argv) {
    try {
        const std::string scenario = argc == 2 ? argv[1] : "setup";
        if (scenario == "setup") { setup_tests(); }
        else if (scenario == "smoke") { smoke_test(); }
        else if (scenario == "io") { io_tests(); }
        else if (scenario == "lifecycle") { lifecycle_tests(); }
        else if (scenario == "isolation") { isolation_tests(); }
        else { throw std::invalid_argument("Unknown hardware test scenario"); }
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL hardware: " << error.what() << '\n';
        return 1;
    }
}
