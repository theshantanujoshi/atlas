#include "hybrid/backend.hpp"
#include "hybrid/vm.hpp"
#include <Psapi.h>

#include <chrono>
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
HRESULT WINAPI fail_create(WHV_PARTITION_HANDLE*) { return E_OUTOFMEMORY; }
HRESULT WINAPI fail_property(WHV_PARTITION_HANDLE, WHV_PARTITION_PROPERTY_CODE, const void*, UINT32) {
    return E_OUTOFMEMORY;
}
HRESULT WINAPI fail_processor(WHV_PARTITION_HANDLE, UINT32, UINT32) { return E_OUTOFMEMORY; }
void* WINAPI fail_allocate(void*, SIZE_T, DWORD, DWORD) {
    SetLastError(ERROR_NOT_ENOUGH_MEMORY);
    return nullptr;
}
HRESULT WINAPI fail_delete_processor(WHV_PARTITION_HANDLE, UINT32) { return E_FAIL; }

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
    std::cout << "PASS real setup/cleanup x10, every acquisition failure, and visible cleanup errors\n";
}

void smoke_test() {
    hybrid::Backend backend(hybrid::VmConfig{"smoke"});
    backend.load(hybrid::make_payload("smoke"));
    const std::atomic<bool> stop_requested{false};
    const auto result = backend.run(stop_requested);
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
    std::cout << "PASS invalid I/O, exact 64 KiB output cap, and incorrect halt result\n";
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

    hybrid::Vm deadline(hybrid::VmConfig{"deadline", "loop", 1048576, 20});
    deadline.configure(hybrid::VmConfig{"deadline", "loop", 1048576, 20});
    deadline.start();
    snapshot = deadline.wait();
    require(snapshot.state == hybrid::VmState::failed && snapshot.result.diagnostic == "Execution deadline exceeded",
            "Watchdog deadline did not fail the nonterminating guest");
    rejects_state([&] { deadline.start(); });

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
} // namespace

int main(int argc, char** argv) {
    try {
        const std::string scenario = argc == 2 ? argv[1] : "setup";
        if (scenario == "setup") { setup_tests(); }
        else if (scenario == "smoke") { smoke_test(); }
        else if (scenario == "io") { io_tests(); }
        else if (scenario == "lifecycle") { lifecycle_tests(); }
        else { throw std::invalid_argument("Unknown hardware test scenario"); }
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL hardware: " << error.what() << '\n';
        return 1;
    }
}
