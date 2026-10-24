#include "hybrid/backend.hpp"

#include <array>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <iomanip>
#include <sstream>
#include <utility>

#if !defined(_M_X64) && !defined(__x86_64__)
#error The WHP prototype requires x64.
#endif

namespace hybrid {
namespace {
std::string api_message(const std::string& operation, HRESULT result) {
    std::ostringstream stream;
    stream << operation << " failed: 0x" << std::hex << std::setw(8) << std::setfill('0')
           << static_cast<std::uint32_t>(result);
    return stream.str();
}

void check(HRESULT result, const char* operation) {
    if (FAILED(result)) { throw ApiError(operation, result); }
}

constexpr std::array<std::uint64_t, 3> mapping_gpas{0x1000, 0x2000, 0x3000};
} // namespace

ApiError::ApiError(std::string operation_value, HRESULT result_value)
    : std::runtime_error(api_message(operation_value, result_value)),
      operation(std::move(operation_value)), result(result_value) {}

Capabilities probe_capabilities() {
    WHV_CAPABILITY capability{};
    UINT32 written = 0;
    check(WHvGetCapability(WHvCapabilityCodeHypervisorPresent, &capability, sizeof(capability), &written),
          "WHvGetCapability(HypervisorPresent)");
    if (written < sizeof(BOOL)) { throw std::runtime_error("WHP returned a short hypervisor capability"); }
    return {capability.HypervisorPresent != FALSE};
}

struct Backend::Impl {
    WhpApi api;
    WHV_PARTITION_HANDLE partition = nullptr;
    bool processor_created = false;
    std::byte* memory = nullptr;
    std::uint64_t capacity = 0;
    std::array<bool, 3> mapped{};

    explicit Impl(WhpApi functions) : api(functions) {}
    ~Impl() {
        try {
            for (const auto& error : close()) { std::fprintf(stderr, "Backend cleanup: %s\n", error.c_str()); }
        } catch (...) {
            std::fputs("Backend cleanup could not report all failures\n", stderr);
        }
    }

    std::vector<std::string> close() {
        std::vector<std::string> errors;
        const auto record = [&](HRESULT result, const char* operation) {
            if (FAILED(result)) { errors.push_back(api_message(operation, result)); return false; }
            return true;
        };
        if (processor_created && record(api.delete_processor(partition, 0), "WHvDeleteVirtualProcessor")) {
            processor_created = false;
        }
        for (std::size_t index = mapped.size(); index-- > 0;) {
            if (mapped[index] && record(api.unmap_range(partition, mapping_gpas[index], 4096), "WHvUnmapGpaRange")) {
                mapped[index] = false;
            }
        }
        if (partition && record(api.delete_partition(partition), "WHvDeletePartition")) {
            partition = nullptr;
            processor_created = false;
            mapped.fill(false);
        }
        // Retain backing RAM if partition deletion failed: never free memory that
        // a surviving partition might still reference. A later close may retry.
        if (memory && !partition) {
            if (api.release(memory, 0, MEM_RELEASE)) { memory = nullptr; }
            else { errors.push_back(api_message("VirtualFree", HRESULT_FROM_WIN32(GetLastError()))); }
        }
        return errors;
    }

    void require_open() const {
        if (!partition || !memory || !processor_created) { throw std::logic_error("Backend is closed"); }
    }
};

Backend::Backend(const VmConfig& config, WhpApi api) : impl_(std::make_unique<Impl>(api)) {
    validate_config(config);
    if (!probe_capabilities().hypervisor_present) { throw std::runtime_error("UNSUPPORTED: WHP hypervisor absent"); }
    check(api.create_partition(&impl_->partition), "WHvCreatePartition");
    impl_->capacity = config.ram_bytes;
    impl_->memory = static_cast<std::byte*>(api.allocate(nullptr, static_cast<SIZE_T>(config.ram_bytes),
                                                       MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE));
    if (!impl_->memory) {
        const DWORD error = GetLastError();
        throw ApiError("VirtualAlloc", HRESULT_FROM_WIN32(error ? error : ERROR_NOT_ENOUGH_MEMORY));
    }
    const UINT32 count = 1;
    check(api.set_property(impl_->partition, WHvPartitionPropertyCodeProcessorCount, &count, sizeof(count)),
          "WHvSetPartitionProperty(ProcessorCount)");
    check(api.setup_partition(impl_->partition), "WHvSetupPartition");
    check(api.create_processor(impl_->partition, 0, 0), "WHvCreateVirtualProcessor");
    impl_->processor_created = true;

    for (std::size_t index = 0; index < mapping_gpas.size(); ++index) {
        const auto gpa = mapping_gpas[index];
        validate_range(gpa, 4096, config.ram_bytes);
        const auto flags = index == 0 ? WHvMapGpaRangeFlagRead | WHvMapGpaRangeFlagExecute
                                      : WHvMapGpaRangeFlagRead | WHvMapGpaRangeFlagWrite;
        check(api.map_range(impl_->partition, impl_->memory + gpa, gpa, 4096, flags), "WHvMapGpaRange");
        impl_->mapped[index] = true;
    }
}

Backend::~Backend() = default;

std::uint32_t Backend::read_u32(std::uint64_t gpa) const {
    impl_->require_open();
    validate_range(gpa, sizeof(std::uint32_t), impl_->capacity);
    std::uint32_t value;
    std::memcpy(&value, impl_->memory + gpa, sizeof(value));
    return value;
}

void Backend::write_u32(std::uint64_t gpa, std::uint32_t value) {
    impl_->require_open();
    validate_range(gpa, sizeof(value), impl_->capacity);
    if (gpa < 0x2000 || gpa > 0x3000 - sizeof(value)) {
        throw std::invalid_argument("Host initialization write must fit the guest data page");
    }
    std::memcpy(impl_->memory + gpa, &value, sizeof(value));
}

std::uint64_t Backend::committed_bytes() const { return impl_->memory ? impl_->capacity : 0; }
std::vector<std::string> Backend::close() { return impl_->close(); }
} // namespace hybrid
