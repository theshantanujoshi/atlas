#include "hybrid/vm.hpp"
#include "hybrid/diagnostics.hpp"

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <mutex>
#include <thread>
#include <utility>

namespace hybrid {
const char* state_name(VmState state) {
    switch (state) {
    case VmState::created: return "created";
    case VmState::ready: return "ready";
    case VmState::running: return "running";
    case VmState::stopping: return "stopping";
    case VmState::stopped: return "stopped";
    case VmState::failed: return "failed";
    }
    return "unknown";
}

struct Vm::Impl {
    mutable std::mutex snapshot_mutex;
    mutable std::condition_variable state_changed;
    std::mutex management_mutex;
    std::mutex resource_mutex;
    std::mutex timer_mutex;
    std::condition_variable timer_changed;
    VmSnapshot snapshot;
    std::unique_ptr<Backend> backend;
    WhpApi api;
    std::thread worker;
    std::thread watchdog;
    std::atomic<bool> stop_requested{false};
    std::atomic<bool> done{true};
    std::atomic<bool> host_stop_before_deadline{false};
    std::chrono::steady_clock::time_point execution_deadline = std::chrono::steady_clock::time_point::max();
    std::string control_error; // Protected by resource_mutex.

    explicit Impl(VmConfig config, WhpApi functions) : api(functions) { snapshot.config = std::move(config); }

    void cancel_once() {
        std::lock_guard lock(resource_mutex);
        if (!done.load() && backend) {
            try { backend->cancel(); }
            catch (const std::exception& error) {
                if (control_error.empty()) { control_error = error.what(); }
            }
        }
    }

    void join_previous() {
        if (worker.joinable()) { worker.join(); }
        if (watchdog.joinable()) { watchdog.join(); }
    }

    // The watchdog tests done/stop_requested under timer_mutex. Acquiring it
    // before notifying prevents a change from landing between that test and
    // its wait, which would leave the watchdog asleep until the deadline.
    void notify_timer() {
        { std::lock_guard lock(timer_mutex); }
        timer_changed.notify_all();
    }

    void stop_and_join() {
        stop_requested.store(true);
        notify_timer();
        if (worker.joinable()) {
            // Cancellation can arrive just before run entry. Repeat it until
            // the worker acknowledges completion instead of assuming one kick
            // is latched for a future WHvRunVirtualProcessor call.
            while (!done.load()) {
                cancel_once();
                std::unique_lock lock(timer_mutex);
                timer_changed.wait_for(lock, std::chrono::milliseconds(2), [&] { return done.load(); });
            }
        }
        join_previous();
    }

    void execute() {
        RunResult result;
        bool run_returned = false;
        try {
            result = backend->run(stop_requested);
            run_returned = true;
            if (result.outcome == Outcome::failed && result.failure_stage == FailureStage::none) {
                result.failure_stage = FailureStage::run;
            }
        }
        catch (const std::exception& error) {
            result.failure_stage = FailureStage::run;
            result.diagnostic = error.what();
        }
        // Classify the deadline against when the final vCPU exit was observed,
        // not this thread's later scheduling. The watchdog only requests
        // cancellation; this classification is authoritative.
        const auto completed_at = run_returned ? backend->completion_time()
                                               : std::chrono::steady_clock::now();
        const bool deadline_expired = completed_at >= execution_deadline;
        const bool host_stopped = host_stop_before_deadline.load();
        const bool timed_out = deadline_expired &&
            (result.outcome == Outcome::halted || !host_stopped);
        {
            std::lock_guard lock(resource_mutex);
            // Cancellation and resource destruction never execute concurrently.
            done.store(true);
            const auto teardown_start = std::chrono::steady_clock::now();
            try {
                result.data_word = backend->read_u32(guest_data_gpa);
            } catch (const std::exception& error) {
                result.outcome = Outcome::failed;
                result.failure_stage = FailureStage::cleanup;
                result.diagnostic += " Data inspection: " + std::string(error.what());
            }
            try {
                for (const auto& error : backend->close()) {
                    result.outcome = Outcome::failed;
                    result.failure_stage = FailureStage::cleanup;
                    result.diagnostic += " Cleanup: " + error;
                }
            } catch (const std::exception& error) {
                result.outcome = Outcome::failed;
                result.failure_stage = FailureStage::cleanup;
                result.diagnostic += " Cleanup: " + std::string(error.what());
            }
            result.teardown_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - teardown_start).count();
            // A cancellation error is irrelevant once the guest completed on
            // its own; the halt is the guest's result, not a failed stop.
            if (!control_error.empty() && result.outcome != Outcome::halted) {
                result.outcome = Outcome::failed;
                result.failure_stage = FailureStage::stop;
                result.diagnostic += " Cancellation: " + control_error;
            }
            if (timed_out) {
                result.outcome = Outcome::failed;
                result.failure_stage = FailureStage::run;
                result.diagnostic = "Execution deadline exceeded" +
                    (result.diagnostic.empty() ? std::string{} : "; " + result.diagnostic);
            }
        }
        {
            std::lock_guard lock(snapshot_mutex);
            snapshot.result = std::move(result);
            snapshot.state = snapshot.result.outcome == Outcome::failed ? VmState::failed : VmState::stopped;
            if (snapshot.state == VmState::failed) {
                emit_diagnostic("vm_failure", snapshot.config.name,
                                failure_stage_name(snapshot.result.failure_stage), "failed",
                                snapshot.result.diagnostic);
            }
        }
        state_changed.notify_all();
        notify_timer();
    }

    void watch(std::chrono::steady_clock::time_point deadline) {
        std::unique_lock lock(timer_mutex);
        while (!done.load()) {
            if (!stop_requested.load() && !host_stop_before_deadline.load() &&
                std::chrono::steady_clock::now() >= deadline) {
                stop_requested.store(true);
            }
            if (stop_requested.load()) {
                lock.unlock();
                cancel_once();
                lock.lock();
                timer_changed.wait_for(lock, std::chrono::milliseconds(2), [&] { return done.load(); });
            } else {
                timer_changed.wait_until(lock, deadline, [&] { return done.load() || stop_requested.load(); });
            }
        }
    }
};

Vm::Vm(VmConfig config, WhpApi api) {
    validate_config(config);
    impl_ = std::make_unique<Impl>(std::move(config), api);
}

Vm::~Vm() {
    try { stop(); }
    catch (const std::exception& error) { std::fprintf(stderr, "VM teardown: %s\n", error.what()); }
}

void Vm::configure(const VmConfig& config) {
    std::lock_guard management(impl_->management_mutex);
    validate_config(config);
    {
        std::lock_guard lock(impl_->snapshot_mutex);
        if (config.name != impl_->snapshot.config.name) { throw std::invalid_argument("VM name cannot change during configuration"); }
        if (impl_->snapshot.state != VmState::created && impl_->snapshot.state != VmState::stopped) {
            throw std::logic_error("Configure requires a created or stopped VM");
        }
        impl_->snapshot.config = config;
    }
    impl_->join_previous();
    try {
        auto next_backend = std::make_unique<Backend>(config, impl_->api);
        next_backend->load(make_payload(config.payload, config.seed));
        impl_->backend = std::move(next_backend);
        std::lock_guard lock(impl_->snapshot_mutex);
        impl_->snapshot.result = {};
        impl_->snapshot.state = VmState::ready;
    } catch (const std::exception& error) {
        std::lock_guard lock(impl_->snapshot_mutex);
        impl_->snapshot.result = {};
        impl_->snapshot.result.outcome = Outcome::failed;
        impl_->snapshot.result.diagnostic = error.what();
        impl_->snapshot.result.failure_stage = FailureStage::configure;
        impl_->snapshot.state = VmState::failed;
        emit_diagnostic("vm_failure", config.name, "configure", "failed", error.what());
        throw;
    }
}

void Vm::start() {
    std::lock_guard management(impl_->management_mutex);
    VmConfig config;
    VmState state;
    {
        std::lock_guard lock(impl_->snapshot_mutex);
        config = impl_->snapshot.config;
        state = impl_->snapshot.state;
        if (state != VmState::ready && state != VmState::stopped) {
            throw std::logic_error("Start requires a ready or stopped VM");
        }
    }
    impl_->join_previous();
    try {
        if (state == VmState::stopped) {
            impl_->backend = std::make_unique<Backend>(config, impl_->api);
            impl_->backend->load(make_payload(config.payload, config.seed));
        }
        impl_->control_error.clear();
        impl_->stop_requested.store(false);
        impl_->host_stop_before_deadline.store(false);
        impl_->done.store(false);
        {
            std::lock_guard lock(impl_->snapshot_mutex);
            impl_->snapshot.result = {};
            impl_->snapshot.state = VmState::running;
        }
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(config.deadline_ms);
        impl_->execution_deadline = deadline;
        impl_->worker = std::thread([this] { impl_->execute(); });
        impl_->watchdog = std::thread([this, deadline] { impl_->watch(deadline); });
    } catch (const std::exception& error) {
        impl_->stop_and_join();
        if (impl_->backend) {
            for (const auto& cleanup : impl_->backend->close()) { std::fprintf(stderr, "VM cleanup: %s\n", cleanup.c_str()); }
        }
        // No execution remains after the failed launch. Publish that fact and
        // wake a concurrent wait() instead of leaving it blocked forever.
        impl_->done.store(true);
        {
            std::lock_guard lock(impl_->snapshot_mutex);
            impl_->snapshot.result = {};
            impl_->snapshot.result.outcome = Outcome::failed;
            impl_->snapshot.result.diagnostic = error.what();
            impl_->snapshot.result.failure_stage = FailureStage::start;
            impl_->snapshot.state = VmState::failed;
        }
        impl_->state_changed.notify_all();
        emit_diagnostic("vm_failure", config.name, "start", "failed", error.what());
        throw;
    }
}

void Vm::stop() {
    std::lock_guard management(impl_->management_mutex);
    {
        std::lock_guard lock(impl_->snapshot_mutex);
        if ((impl_->snapshot.state == VmState::running || impl_->snapshot.state == VmState::stopping) &&
            std::chrono::steady_clock::now() < impl_->execution_deadline) {
            impl_->host_stop_before_deadline.store(true);
        }
        if (impl_->snapshot.state == VmState::running) { impl_->snapshot.state = VmState::stopping; }
    }
    impl_->stop_and_join();
    if (impl_->backend) {
        const auto errors = impl_->backend->close();
        std::lock_guard lock(impl_->snapshot_mutex);
        for (const auto& error : errors) {
            impl_->snapshot.result.outcome = Outcome::failed;
            impl_->snapshot.result.failure_stage = FailureStage::cleanup;
            impl_->snapshot.result.diagnostic += " Cleanup: " + error;
            impl_->snapshot.state = VmState::failed;
        }
        if (!errors.empty()) {
            emit_diagnostic("vm_failure", impl_->snapshot.config.name, "cleanup", "failed",
                            impl_->snapshot.result.diagnostic);
        }
        if (impl_->snapshot.state == VmState::ready) {
            impl_->snapshot.result.outcome = Outcome::canceled;
            impl_->snapshot.result.diagnostic = "Stopped before execution";
            impl_->snapshot.state = VmState::stopped;
        }
    }
}

VmSnapshot Vm::inspect() const {
    std::lock_guard lock(impl_->snapshot_mutex);
    return impl_->snapshot;
}

VmSnapshot Vm::wait() const {
    std::unique_lock lock(impl_->snapshot_mutex);
    if (impl_->snapshot.state == VmState::created || impl_->snapshot.state == VmState::ready) {
        throw std::logic_error("Wait requires a started VM");
    }
    impl_->state_changed.wait(lock, [&] {
        return impl_->snapshot.state == VmState::stopped || impl_->snapshot.state == VmState::failed;
    });
    return impl_->snapshot;
}
} // namespace hybrid
