#include "hybrid/worker_vm.hpp"
#include "worker_transport.hpp"

#include <Psapi.h>
#include <chrono>
#include <cstdio>
#include <future>
#include <mutex>
#include <thread>

namespace hybrid {
namespace {
using Clock = std::chrono::steady_clock;
double milliseconds(Clock::duration duration) { return std::chrono::duration<double, std::milli>(duration).count(); }
bool terminal(VmState state) { return state == VmState::stopped || state == VmState::failed; }
} // namespace

struct WorkerVm::Impl {
    mutable std::mutex mutex;
    std::unique_ptr<detail::ChildProcess> child;
    VmSnapshot snapshot;
    bool broken = false;
    bool closed = false;
    double startup_ms = 0;
    Clock::time_point execution_bound = Clock::time_point::max();

    void fail(const std::string& diagnostic) {
        broken = true;
        snapshot.state = VmState::failed;
        snapshot.result.outcome = Outcome::failed;
        snapshot.result.diagnostic = diagnostic.substr(0, 4000);
        if (!child->terminate()) { snapshot.result.diagnostic += "; worker termination failed"; }
    }

    // Caller owns mutex. A separate I/O thread lets the supervisor cancel a
    // synchronous pipe operation and terminate its owned job on deadline.
    void exchange(wire::Command command, const wire::Bytes& body = {}) {
        if (closed || broken) { throw std::logic_error("Worker is no longer available"); }
        const auto start = Clock::now();
        wire::Reply reply;
        try {
            std::packaged_task<detail::Frame()> operation([&] {
                detail::write_frame(child->input.get(), command, body, wire::request_limit);
                auto response = detail::read_frame(child->output.get(), wire::reply_limit);
                if (!response) { throw std::runtime_error("Worker closed its response pipe"); }
                return std::move(*response);
            });
            auto future = operation.get_future();
            std::jthread io(std::move(operation));
            if (future.wait_until(start + std::chrono::seconds(5)) != std::future_status::ready) {
                CancelSynchronousIo(io.native_handle());
                const bool terminated = child->terminate();
                io.join();
                throw std::runtime_error(terminated ? "Worker control transaction timed out" : "Worker control timeout; termination failed");
            }
            io.join();
            const auto frame = future.get();
            if (frame.command != command) { throw std::runtime_error("Worker response command mismatch"); }
            reply = wire::decode_reply(frame.body);
            if (reply.snapshot.config.name != snapshot.config.name) { throw std::runtime_error("Worker response VM identity mismatch"); }
        } catch (const std::exception& error) {
            fail(error.what());
            throw;
        }
        snapshot = std::move(reply.snapshot);
        snapshot.worker_pid = child->pid;
        snapshot.result.process_start_ms = startup_ms;
        snapshot.result.control_ms = milliseconds(Clock::now() - start);
        if (!reply.accepted) { throw std::logic_error(reply.error); }
    }
};

WorkerVm::WorkerVm(VmConfig config, std::filesystem::path executable) : impl_(std::make_unique<Impl>()) {
    validate_config(config);
    impl_->snapshot.config = config;
    const auto start = Clock::now();
    impl_->child = detail::launch_worker(std::move(executable));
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
    std::lock_guard lock(impl_->mutex);
    if (config.name != impl_->snapshot.config.name) { throw std::invalid_argument("VM name cannot change"); }
    impl_->exchange(wire::Command::configure, wire::encode_config(config));
}

void WorkerVm::start() {
    std::lock_guard lock(impl_->mutex);
    impl_->exchange(wire::Command::start);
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
        if (!impl_->child->alive()) { impl_->fail("Worker process exited unexpectedly"); }
        else {
            try { impl_->exchange(wire::Command::inspect); }
            catch (const std::exception&) { if (!impl_->broken) { throw; } }
        }
        if (!terminal(impl_->snapshot.state) && Clock::now() > impl_->execution_bound) {
            impl_->fail("Worker exceeded its supervisor execution bound");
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
                impl_->fail("Worker did not exit after shutdown");
            } else {
                DWORD code = 0;
                detail::win_check(GetExitCodeProcess(impl_->child->process.get(), &code), "GetExitCodeProcess");
                if (code != 0) { impl_->fail("Worker exited unsuccessfully during shutdown"); }
            }
        } catch (const std::exception& error) {
            if (!impl_->broken) { impl_->fail(error.what()); }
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
