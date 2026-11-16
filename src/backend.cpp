#include "hybrid/backend.hpp"
#include "hybrid/diagnostics.hpp"

#include <array>
#include <chrono>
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
    if (result != S_OK) { throw ApiError(operation, result); }
}

constexpr std::array<std::uint64_t, 3> mapping_gpas{guest_code_gpa, guest_data_gpa, guest_stack_gpa};
} // namespace

ApiError::ApiError(std::string operation_value, HRESULT result_value)
    : std::runtime_error(api_message(operation_value, result_value)),
      operation(std::move(operation_value)), result(result_value) {}

const char* failure_stage_name(FailureStage stage) {
    switch (stage) {
    case FailureStage::none: return "none";
    case FailureStage::initialize: return "initialize";
    case FailureStage::configure: return "configure";
    case FailureStage::start: return "start";
    case FailureStage::run: return "run";
    case FailureStage::stop: return "stop";
    case FailureStage::worker: return "worker";
    case FailureStage::protocol: return "protocol";
    case FailureStage::shutdown: return "shutdown";
    case FailureStage::cleanup: return "cleanup";
    }
    return "unknown";
}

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
    std::string name;
    WHV_PARTITION_HANDLE partition = nullptr;
    bool processor_created = false;
    std::byte* memory = nullptr;
    std::uint64_t capacity = 0;
    std::array<bool, 3> mapped{};
    std::atomic<bool> running{false};
    bool loaded = false;
    Payload payload;
    double setup_ms = 0;
    std::chrono::steady_clock::time_point completed_at{};

    explicit Impl(WhpApi functions, std::string vm_name) : api(functions), name(std::move(vm_name)) {}
    ~Impl() {
        try {
            for (const auto& error : close()) {
                emit_diagnostic("vm_failure", name, "cleanup", "failed", error);
            }
        } catch (...) {
            emit_diagnostic("vm_failure", name, "cleanup", "failed", "Backend cleanup could not report all failures");
        }
    }

    std::vector<std::string> close() {
        if (running.load()) { return {"Cannot close a running vCPU; stop and join its execution worker first"}; }
        std::vector<std::string> errors;
        const auto record = [&](HRESULT result, const char* operation) {
            if (result != S_OK) { errors.push_back(api_message(operation, result)); return false; }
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

Backend::Backend(const VmConfig& config, WhpApi api) : impl_(std::make_unique<Impl>(api, config.name)) {
    const auto setup_start = std::chrono::steady_clock::now();
    try {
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
    impl_->setup_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - setup_start).count();
    } catch (const std::exception& error) {
        emit_diagnostic("vm_failure", config.name, "configure", "failed", error.what());
        throw;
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
    if (gpa < guest_data_gpa || gpa > guest_stack_gpa - sizeof(value)) {
        throw std::invalid_argument("Host initialization write must fit the guest data page");
    }
    std::memcpy(impl_->memory + gpa, &value, sizeof(value));
}

std::uint64_t Backend::committed_bytes() const { return impl_->memory ? impl_->capacity : 0; }
std::vector<std::string> Backend::close() {
    auto errors = impl_->close();
    for (const auto& error : errors) {
        emit_diagnostic("vm_failure", impl_->name, "cleanup", "failed", error);
    }
    return errors;
}

std::chrono::steady_clock::time_point Backend::completion_time() const { return impl_->completed_at; }

void Backend::load(const Payload& payload) {
    impl_->require_open();
    if (impl_->running.load()) { throw std::logic_error("Cannot load a running guest"); }
    if (payload.code.empty() || payload.code.size() > 4096 || payload.expected_output.size() > 65536) {
        throw std::invalid_argument("Payload code/output exceeds the supported layout");
    }
    std::memset(impl_->memory, 0, static_cast<std::size_t>(impl_->capacity));
    std::memcpy(impl_->memory + guest_code_gpa, payload.code.data(), payload.code.size());
    std::memcpy(impl_->memory + guest_data_gpa, &payload.initial_data, sizeof(payload.initial_data));

    std::vector<WHV_REGISTER_NAME> names;
    std::vector<WHV_REGISTER_VALUE> values;
    const auto add64 = [&](WHV_REGISTER_NAME name, std::uint64_t value) {
        names.push_back(name);
        WHV_REGISTER_VALUE entry{};
        entry.Reg64 = value;
        values.push_back(entry);
    };
    for (int index = 0; index <= 15; ++index) { add64(static_cast<WHV_REGISTER_NAME>(index), 0); }
    values[4].Reg64 = 0x3ffe; // RSP, within the separately mapped stack page.
    add64(WHvX64RegisterRip, 0x1000);
    add64(WHvX64RegisterRflags, 2); // Fixed bit, interrupts disabled.
    add64(WHvX64RegisterCr0, 0x10); // ET, with PE/PG/CD/NW clear.
    add64(WHvX64RegisterCr2, 0);
    add64(WHvX64RegisterCr3, 0);
    add64(WHvX64RegisterCr4, 0);
    add64(WHvX64RegisterCr8, 0);
    add64(WHvX64RegisterEfer, 0);
    const std::array<WHV_REGISTER_NAME, 8> segments{
        WHvX64RegisterCs, WHvX64RegisterDs, WHvX64RegisterEs, WHvX64RegisterSs,
        WHvX64RegisterFs, WHvX64RegisterGs, WHvX64RegisterLdtr, WHvX64RegisterTr};
    for (std::size_t index = 0; index < segments.size(); ++index) {
        names.push_back(segments[index]);
        WHV_REGISTER_VALUE value{};
        value.Segment.Base = 0;
        value.Segment.Limit = 0xffff;
        value.Segment.Selector = 0;
        value.Segment.Attributes = index == 0 ? 0x9b : index == 6 ? 0x82 : index == 7 ? 0x8b : 0x93;
        values.push_back(value);
    }
    for (const auto name : {WHvX64RegisterIdtr, WHvX64RegisterGdtr}) {
        names.push_back(name);
        WHV_REGISTER_VALUE value{};
        value.Table.Limit = name == WHvX64RegisterIdtr ? 0x3ff : 0xffff;
        values.push_back(value);
    }
    check(WHvSetVirtualProcessorRegisters(impl_->partition, 0, names.data(), static_cast<UINT32>(names.size()), values.data()),
          "WHvSetVirtualProcessorRegisters(initial state)");
    impl_->payload = payload;
    impl_->loaded = true;
}

RunResult Backend::run(const std::atomic<bool>& stop_requested) {
    impl_->require_open();
    if (!impl_->loaded) { throw std::logic_error("Load a fresh payload before execution"); }
    if (impl_->running.exchange(true)) { throw std::logic_error("Guest is already running"); }
    struct RunningGuard {
        std::atomic<bool>& running;
        ~RunningGuard() { running.store(false); }
    } guard{impl_->running};
    impl_->loaded = false;
    RunResult result;
    result.setup_ms = impl_->setup_ms;
    const auto start = std::chrono::steady_clock::now();
    impl_->completed_at = start;
    const auto elapsed = [&] { return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count(); };
    while (!stop_requested.load()) {
        WHV_RUN_VP_EXIT_CONTEXT context{};
        check(impl_->api.run_processor(impl_->partition, 0, &context, sizeof(context)), "WHvRunVirtualProcessor");
        // Record the observation time before processing the exit so a later
        // scheduling delay cannot make a completed guest look late.
        impl_->completed_at = std::chrono::steady_clock::now();
        ++result.exits;
        result.exit_reason = context.ExitReason;
        result.rip = context.VpContext.Rip;
        // Classify by exit reason first. A halt, I/O or memory exit is the
        // guest's own result even if a host stop arrived meanwhile.
        if (context.ExitReason == WHvRunVpExitReasonCanceled) {
            result.outcome = Outcome::canceled;
            result.diagnostic = "Guest execution interrupted by host";
            break;
        }
        if (context.ExitReason == WHvRunVpExitReasonX64IoPortAccess) {
            const auto& io = context.IoPortAccess;
            if (!io.AccessInfo.IsWrite || io.AccessInfo.AccessSize != 1 ||
                io.AccessInfo.StringOp || io.AccessInfo.RepPrefix || io.PortNumber != 0xe9) {
                result.diagnostic = "Unsupported guest port I/O";
                break;
            }
            if (result.output.size() >= 65536 || result.exits > 100000) {
                result.diagnostic = "Guest output or exit quota exceeded";
                break;
            }
            if (context.VpContext.InstructionLength == 0 || context.VpContext.ExecutionState.Cr0Pe) {
                result.diagnostic = "Unsupported I/O instruction state";
                break;
            }
            if (result.first_output_ms < 0) { result.first_output_ms = elapsed(); }
            else if (result.output.size() == 1) { result.useful_workload_ms = elapsed() - result.first_output_ms; }
            result.output.push_back(static_cast<char>(io.Rax & 0xff));
            const WHV_REGISTER_NAME name = WHvX64RegisterRip;
            WHV_REGISTER_VALUE value{};
            value.Reg64 = (context.VpContext.Rip + context.VpContext.InstructionLength) & 0xffff;
            check(WHvSetVirtualProcessorRegisters(impl_->partition, 0, &name, 1, &value), "WHvSetVirtualProcessorRegisters(resume RIP)");
            continue;
        }
        if (context.ExitReason == WHvRunVpExitReasonX64Halt) {
            const WHV_REGISTER_NAME name = WHvX64RegisterRax;
            WHV_REGISTER_VALUE value{};
            check(WHvGetVirtualProcessorRegisters(impl_->partition, 0, &name, 1, &value), "WHvGetVirtualProcessorRegisters(result)");
            result.rax = value.Reg64;
            if (result.rax != impl_->payload.expected_rax || result.output != impl_->payload.expected_output) {
                result.diagnostic = "Guest halted with an unexpected result or output";
            } else if (result.rip != guest_code_gpa + impl_->payload.code.size()) {
                result.diagnostic = "Guest halted at an unexpected RIP";
            } else {
                result.outcome = Outcome::halted;
            }
            break;
        }
        if (context.ExitReason == WHvRunVpExitReasonMemoryAccess) {
            result.memory_gpa = context.MemoryAccess.Gpa;
            result.memory_access = context.MemoryAccess.AccessInfo.AccessType;
            result.diagnostic = "Guest memory access outside permitted GPA mappings";
            break;
        }
        if (stop_requested.load()) {
            // Any other exit during a host stop is attributed to the stop.
            result.outcome = Outcome::canceled;
            result.diagnostic = "Guest execution interrupted by host";
            break;
        }
        result.diagnostic = "Unsupported guest exit: " + std::to_string(context.ExitReason);
        break;
    }
    // Only a run the guest did not end itself becomes a host stop; a halt or
    // a rejected guest exit that raced with the stop keeps its own result.
    const bool guest_ended = result.outcome == Outcome::halted ||
                             (result.outcome == Outcome::failed && !result.diagnostic.empty());
    if (!guest_ended) {
        // The loop ended because the host stop was observed, not because the
        // guest produced a terminal exit. Completion is when that stop landed.
        impl_->completed_at = std::chrono::steady_clock::now();
    }
    if (stop_requested.load() && !guest_ended) {
        result.outcome = Outcome::canceled;
        result.diagnostic = "Host stop requested";
    }
    result.execution_ms = elapsed();
    return result;
}

void Backend::cancel() {
    impl_->require_open();
    check(impl_->api.cancel_processor(impl_->partition, 0, 0), "WHvCancelRunVirtualProcessor");
}
} // namespace hybrid
