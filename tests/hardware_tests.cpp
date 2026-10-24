#include "hybrid/backend.hpp"

#include <iostream>
#include <string>

namespace {
void require(bool condition, const std::string& message) {
    if (!condition) { throw std::runtime_error(message); }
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
} // namespace

int main() {
    try {
        setup_tests();
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL hardware: " << error.what() << '\n';
        return 1;
    }
}
