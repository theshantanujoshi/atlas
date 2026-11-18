#include "hybrid/worker_vm.hpp"
#include "hybrid/diagnostics.hpp"
#include "worker_transport.hpp"

#include <Psapi.h>
#include <chrono>
#include <cstdio>
#include <mutex>
#include <optional>
#include <thread>

namespace hybrid {
namespace {
using Clock = std::chrono::steady_clock;
double milliseconds(Clock::duration duration) { return std::chrono::duration<double, std::milli>(duration).count(); }
bool terminal(VmState state) { return state == VmState::stopped || state == VmState::failed; }
bool empty_nonterminal_result(const RunResult& result) {
    return result.outcome == Outcome::failed && result.failure_stage == FailureStage::none &&
           result.exit_reason == 0 && result.rax == 0 && result.rip == 0 &&
           result.memory_gpa == 0 && result.memory_access == 0 && result.exits == 0 &&
           result.data_word == 0 && result.output.empty() && result.diagnostic.empty() &&
           result.setup_ms == 0 && result.first_output_ms == -1 &&
           result.useful_workload_ms == 0 && result.execution_ms == 0 &&
           result.teardown_ms == 0 && result.process_start_ms == 0 && result.control_ms == 0;
}
bool same_terminal_result(const RunResult& before, const RunResult& after) {
    // The supervisor supplies process_start_ms and control_ms after each reply.
    return before.outcome == after.outcome && before.failure_stage == after.failure_stage &&
           before.exit_reason == after.exit_reason && before.rax == after.rax &&
           before.rip == after.rip && before.memory_gpa == after.memory_gpa &&
           before.memory_access == after.memory_access && before.exits == after.exits &&
           before.data_word == after.data_word && before.output == after.output &&
           before.diagnostic == after.diagnostic && before.setup_ms == after.setup_ms &&
           before.first_output_ms == after.first_output_ms &&
           before.useful_workload_ms == after.useful_workload_ms &&
           before.execution_ms == after.execution_ms && before.teardown_ms == after.teardown_ms;
}
struct HaltExpectation {
    bool allowed = false;
    std::uint64_t rax = 0;
    std::uint32_t data_word = 0;
    std::string output;
    std::uint64_t rip = 0;
};
HaltExpectation halt_expectation(const VmConfig& config) {
    const auto payload = make_payload(config.payload, config.seed);
    const bool allowed = config.payload == "smoke" || config.payload == "memory" ||
                         config.payload == "benchmark" || config.payload == "console-burst";
    const bool writes_result = config.payload == "memory" || config.payload == "benchmark";
    return {allowed, payload.expected_rax, writes_result ? static_cast<std::uint32_t>(payload.expected_rax)
                                                          : payload.initial_data, payload.expected_output,
            guest_code_gpa + payload.code.size()};
}
FailureStage command_stage(wire::Command command) {
    switch (command) {
    case wire::Command::initialize: return FailureStage::initialize;
    case wire::Command::configure: return FailureStage::configure;
    case wire::Command::start: return FailureStage::start;
    case wire::Command::stop: return FailureStage::stop;
    case wire::Command::inspect: return FailureStage::worker;
    case wire::Command::shutdown: return FailureStage::shutdown;
    }
    return FailureStage::protocol;
}
// Every approved built-in payload has HLT as its final code byte, so a real
// halt reports the exact address after that byte. A halt also cannot carry a
// memory fault: the backend ends the run at the first memory-access exit.
bool valid_halt_result(const RunResult& result, std::uint64_t expected_rip) {
    return result.memory_gpa == 0 && result.memory_access == 0 &&
           result.rip == expected_rip;
}
bool valid_continuation(VmState before, VmState after, wire::Command command) {
    if (command == wire::Command::initialize) { return before == VmState::created && after == VmState::created; }
    if (command == wire::Command::configure) {
        return (before == VmState::created || before == VmState::stopped) && after == VmState::ready;
    }
    if (command == wire::Command::start) {
        return (before == VmState::ready || before == VmState::stopped) &&
               after != VmState::created && after != VmState::ready;
    }
    if (command == wire::Command::inspect) {
        switch (before) {
        case VmState::created: return after == VmState::created;
        case VmState::ready: return after == VmState::ready;
        case VmState::running:
        case VmState::stopping: return after != VmState::created && after != VmState::ready;
        case VmState::stopped: return after == VmState::stopped || after == VmState::failed;
        case VmState::failed: return after == VmState::failed;
        }
    }
    if (command == wire::Command::stop || command == wire::Command::shutdown) {
        return before == VmState::created ? after == VmState::created || after == VmState::failed
               : before == VmState::failed ? after == VmState::failed
                                          : after == VmState::stopped || after == VmState::failed;
    }
    return false;
}
} // namespace

struct WorkerVm::Impl {
    mutable std::mutex mutex;
    std::unique_ptr<detail::ChildProcess> child;
    VmSnapshot snapshot;
    bool broken = false;
    bool closed = false;
    double startup_ms = 0;
    Clock::time_point execution_bound = Clock::time_point::max();
    std::optional<HaltExpectation> expected_halt;
    bool started = false;
    bool stop_seen_since_start = false;

    void fail(const std::string& diagnostic, FailureStage stage = FailureStage::protocol) {
        broken = true;
        const bool preserve_original = snapshot.state == VmState::failed &&
                                       snapshot.result.failure_stage != FailureStage::none &&
                                       !snapshot.result.diagnostic.empty();
        const std::string message = preserve_original
            ? snapshot.result.diagnostic.substr(0, 3000) + "; later worker failure: " + diagnostic.substr(0, 900)
            : diagnostic;
        snapshot.state = VmState::failed;
        // A new worker failure must not publish the previous run's guest
        // fields as if they described this failure.
        if (!preserve_original) { snapshot.result = {}; }
        snapshot.result.outcome = Outcome::failed;
        if (!preserve_original) { snapshot.result.failure_stage = stage; }
        snapshot.result.diagnostic = message.substr(0, 4000);
        if (!child->terminate()) {
            snapshot.result.diagnostic += "; worker termination unresolved: " +
                detail::cleanup_diagnostic(child->last_cleanup);
            snapshot.result.diagnostic.resize(4000);
        }
        emit_diagnostic("vm_failure", snapshot.config.name, failure_stage_name(stage),
                        "failed", snapshot.result.diagnostic);
    }

    // Caller owns mutex. Requests fit within the pipe capacity; replies are
    // drained incrementally so a silent worker cannot trap a joinable I/O thread.
    void exchange(wire::Command command, const wire::Bytes& body = {}) {
        if (closed || broken) { throw std::logic_error("Worker is no longer available"); }
        const auto start = Clock::now();
        wire::Reply reply;
        auto stage = FailureStage::protocol;
        try {
            detail::write_frame(child->input.get(), command, body, wire::request_limit);
            auto response = detail::read_frame_until(child->output.get(), child->process.get(),
                                                     start + std::chrono::seconds(5), wire::reply_limit);
            if (!response) { throw std::runtime_error("Worker closed its response pipe"); }
            const auto frame = std::move(*response);
            if (frame.command != command) { throw std::runtime_error("Worker response command mismatch"); }
            reply = wire::decode_reply(frame.body);
            if (reply.snapshot.config.name != snapshot.config.name) { throw std::runtime_error("Worker response VM identity mismatch"); }
            if (!reply.accepted) {
                stage = command_stage(command);
                throw std::runtime_error("Worker rejected command: " + reply.error);
            }
            const auto expected_config = command == wire::Command::configure ? wire::decode_config(body) : snapshot.config;
            const auto& received_config = reply.snapshot.config;
            if (received_config.payload != expected_config.payload || received_config.ram_bytes != expected_config.ram_bytes ||
                received_config.deadline_ms != expected_config.deadline_ms || received_config.seed != expected_config.seed) {
                throw std::runtime_error("Worker response VM configuration mismatch");
            }
            const auto state = reply.snapshot.state;
            if ((command == wire::Command::initialize && state != VmState::created) ||
                (command == wire::Command::configure && state != VmState::ready) ||
                (command == wire::Command::start && state != VmState::running && state != VmState::stopping &&
                 state != VmState::stopped && state != VmState::failed) ||
                ((command == wire::Command::stop || command == wire::Command::shutdown) &&
                 state != VmState::created && state != VmState::stopped && state != VmState::failed)) {
                throw std::runtime_error("Worker response state does not match command");
            }
            if (!valid_continuation(snapshot.state, state, command)) {
                throw std::runtime_error("Worker response state regression");
            }
            if (command != wire::Command::start &&
                snapshot.state == VmState::stopped && state == VmState::stopped &&
                !same_terminal_result(snapshot.result, reply.snapshot.result)) {
                throw std::runtime_error("Worker terminal result changed after completion");
            }
            if (state == VmState::stopping) {
                throw std::runtime_error("Worker reported transient stopping state in a control reply");
            }
            if (!terminal(state) && !empty_nonterminal_result(reply.snapshot.result)) {
                throw std::runtime_error("Worker reported nonterminal worker result fields");
            }
            if (state == VmState::failed &&
                (reply.snapshot.result.failure_stage == FailureStage::none ||
                 reply.snapshot.result.diagnostic.find_first_not_of(" \t\r\n") == std::string::npos)) {
                throw std::runtime_error("Worker terminal failure lacks a stage or diagnostic");
            }
            if (state == VmState::stopped && reply.snapshot.result.outcome == Outcome::canceled &&
                (command == wire::Command::start ||
                 (command == wire::Command::inspect && !stop_seen_since_start))) {
                throw std::runtime_error("Worker reported terminal cancellation without a stop command");
            }
            if (state == VmState::stopped && reply.snapshot.result.outcome == Outcome::halted) {
                const auto& result = reply.snapshot.result;
                if ((command != wire::Command::start && !started) || !expected_halt || !expected_halt->allowed ||
                    result.failure_stage != FailureStage::none || !result.diagnostic.empty() ||
                    result.exit_reason != WHvRunVpExitReasonX64Halt || result.rax != expected_halt->rax ||
                    result.output != expected_halt->output || result.data_word != expected_halt->data_word ||
                    result.exits != expected_halt->output.size() + 1 ||
                    !valid_halt_result(result, expected_halt->rip)) {
                    throw std::runtime_error("Worker terminal guest result mismatch");
                }
            }
        } catch (const std::exception& error) {
            fail(error.what(), child->alive() ? stage : FailureStage::worker);
            throw;
        }
        if (command == wire::Command::configure || command == wire::Command::start) {
            stop_seen_since_start = false;
        } else if (command == wire::Command::stop) {
            stop_seen_since_start = true;
        }
        const bool newly_failed = snapshot.state != VmState::failed && reply.snapshot.state == VmState::failed;
        snapshot = std::move(reply.snapshot);
        snapshot.worker_pid = child->pid;
        snapshot.result.process_start_ms = startup_ms;
        snapshot.result.control_ms = milliseconds(Clock::now() - start);
        if (newly_failed) {
            emit_diagnostic("vm_failure", snapshot.config.name,
                            failure_stage_name(snapshot.result.failure_stage), "failed",
                            snapshot.result.diagnostic);
        }
    }
};

WorkerVm::WorkerVm(VmConfig config, std::filesystem::path executable) : impl_(std::make_unique<Impl>()) {
    validate_config(config);
    impl_->snapshot.config = config;
    const auto start = Clock::now();
    try { impl_->child = detail::launch_worker(std::move(executable)); }
    catch (const std::exception& error) {
        emit_diagnostic("vm_failure", config.name, "initialize", "failed", error.what());
        throw;
    }
    impl_->exchange(wire::Command::initialize, wire::encode_config(config));
    impl_->startup_ms = milliseconds(Clock::now() - start);
    impl_->snapshot.result.process_start_ms = impl_->startup_ms;
}

WorkerVm::~WorkerVm() {
    try { shutdown(); }
    catch (const std::exception& error) { std::fprintf(stderr, "Worker shutdown: %s\n", error.what()); }
}

void WorkerVm::configure(const VmConfig& config) {
    validate_config(config);
    auto expectation = halt_expectation(config);
    std::lock_guard lock(impl_->mutex);
    if (config.name != impl_->snapshot.config.name) { throw std::invalid_argument("VM name cannot change"); }
    impl_->exchange(wire::Command::configure, wire::encode_config(config));
    impl_->expected_halt = std::move(expectation);
    impl_->started = false;
    // A ready VM is not executing; the previous run's bound must not fail it.
    impl_->execution_bound = Clock::time_point::max();
}

void WorkerVm::start() {
    std::lock_guard lock(impl_->mutex);
    impl_->exchange(wire::Command::start);
    impl_->started = true;
    impl_->execution_bound = Clock::now() + std::chrono::milliseconds(impl_->snapshot.config.deadline_ms) + std::chrono::seconds(5);
}

void WorkerVm::stop() {
    std::lock_guard lock(impl_->mutex);
    if (impl_->closed || impl_->broken) { return; }
    try { impl_->exchange(wire::Command::stop); }
    catch (const std::exception&) { if (!impl_->broken) { throw; } }
}

VmSnapshot WorkerVm::inspect() const {
    std::lock_guard lock(impl_->mutex);
    if (!impl_->closed && !impl_->broken) {
        if (!impl_->child->alive()) { impl_->fail("Worker process exited unexpectedly", FailureStage::worker); }
        else {
            try { impl_->exchange(wire::Command::inspect); }
            catch (const std::exception&) { if (!impl_->broken) { throw; } }
        }
        if (!terminal(impl_->snapshot.state) && Clock::now() > impl_->execution_bound) {
            impl_->fail("Worker exceeded its supervisor execution bound", FailureStage::worker);
        }
    }
    return impl_->snapshot;
}

VmSnapshot WorkerVm::wait() const {
    for (;;) {
        const auto snapshot = inspect();
        if (snapshot.state == VmState::created || snapshot.state == VmState::ready) {
            throw std::logic_error("Wait requires a started VM");
        }
        if (terminal(snapshot.state)) { return snapshot; }
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
}

VmSnapshot WorkerVm::shutdown() {
    std::lock_guard lock(impl_->mutex);
    if (!impl_->closed && !impl_->broken) {
        try {
            impl_->exchange(wire::Command::shutdown);
            if (WaitForSingleObject(impl_->child->process.get(), 5000) != WAIT_OBJECT_0) {
                impl_->fail("Worker did not exit after shutdown", FailureStage::shutdown);
            } else {
                DWORD code = 0;
                detail::win_check(GetExitCodeProcess(impl_->child->process.get(), &code), "GetExitCodeProcess");
                if (code != 0) { impl_->fail("Worker exited unsuccessfully during shutdown", FailureStage::shutdown); }
            }
        } catch (const std::exception& error) {
            if (!impl_->broken) { impl_->fail(error.what(), FailureStage::shutdown); }
        }
    }
    impl_->closed = true;
    return impl_->snapshot;
}

std::uint32_t WorkerVm::process_id() const { std::lock_guard lock(impl_->mutex); return impl_->child->pid; }

WorkerMetrics WorkerVm::metrics() const {
    std::lock_guard lock(impl_->mutex);
    WorkerMetrics result;
    result.pid = impl_->child->pid;
    result.alive = impl_->child->alive();
    if (result.alive) {
        DWORD handles = 0;
        PROCESS_MEMORY_COUNTERS_EX memory{};
        detail::win_check(GetProcessHandleCount(impl_->child->process.get(), &handles), "GetProcessHandleCount(worker)");
        detail::win_check(GetProcessMemoryInfo(impl_->child->process.get(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory),
                                              sizeof(memory)), "GetProcessMemoryInfo(worker)");
        result.handles = handles;
        result.private_bytes = memory.PrivateUsage;
        result.working_set = memory.WorkingSetSize;
    }
    return result;
}
} // namespace hybrid
