#include "hybrid/worker_vm.hpp"
#include "hybrid/payload.hpp"

#include <Psapi.h>

#include <charconv>
#include <chrono>
#include <cstdint>
#include <exception>
#include <iomanip>
#include <iostream>
#include <latch>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <thread>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;
volatile std::uint32_t native_sink = 0;

double milliseconds(Clock::duration span) { return std::chrono::duration<double, std::milli>(span).count(); }

__declspec(noinline) std::uint32_t native_kernel(std::uint32_t seed) {
    for (std::uint32_t index = 0; index < hybrid::benchmark_iterations; ++index) {
        seed = seed * 1664525u + 1013904223u;
    }
    return seed;
}

unsigned count_arg(const char* text, unsigned minimum, unsigned maximum) {
    unsigned value = 0;
    const auto end = text + std::char_traits<char>::length(text);
    const auto parsed = std::from_chars(text, end, value);
    if (parsed.ec != std::errc{} || parsed.ptr != end || value < minimum || value > maximum) {
        throw std::invalid_argument("Expected an in-range unsigned decimal argument");
    }
    return value;
}

struct ParentMetrics { std::uint64_t private_bytes = 0; std::uint32_t handles = 0; };
ParentMetrics parent_metrics() {
    ParentMetrics metrics;
    DWORD handles = 0;
    PROCESS_MEMORY_COUNTERS_EX memory{};
    if (!GetProcessHandleCount(GetCurrentProcess(), &handles) ||
        !GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory), sizeof(memory))) {
        throw std::runtime_error("Cannot sample supervisor process resources");
    }
    metrics.private_bytes = memory.PrivateUsage;
    metrics.handles = handles;
    return metrics;
}

struct Unit {
    hybrid::VmConfig config;
    std::unique_ptr<hybrid::WorkerVm> worker;
    hybrid::WorkerMetrics ready_resources;
};

void start_group(std::vector<Unit>& units) {
    std::latch ready(static_cast<std::ptrdiff_t>(units.size()));
    std::latch release(1);
    std::vector<std::exception_ptr> failures(units.size());
    std::vector<std::jthread> starters;
    starters.reserve(units.size());
    try {
        for (std::size_t index = 0; index < units.size(); ++index) {
            starters.emplace_back([&, index] {
                ready.count_down();
                release.wait();
                try { units[index].worker->start(); }
                catch (...) { failures[index] = std::current_exception(); }
            });
        }
    } catch (...) {
        release.count_down();
        throw;
    }
    ready.wait();
    release.count_down();
    for (auto& starter : starters) { starter.join(); }
    for (const auto& failure : failures) {
        if (failure) { std::rethrow_exception(failure); }
    }
}

std::vector<hybrid::VmSnapshot> inspect_group(std::vector<Unit>& units) {
    std::latch ready(static_cast<std::ptrdiff_t>(units.size()));
    std::latch release(1);
    std::vector<hybrid::VmSnapshot> snapshots(units.size());
    std::vector<std::exception_ptr> failures(units.size());
    std::vector<std::jthread> inspectors;
    inspectors.reserve(units.size());
    try {
        for (std::size_t index = 0; index < units.size(); ++index) {
            inspectors.emplace_back([&, index] {
                ready.count_down();
                release.wait();
                try { snapshots[index] = units[index].worker->inspect(); }
                catch (...) { failures[index] = std::current_exception(); }
            });
        }
    } catch (...) {
        release.count_down();
        throw;
    }
    ready.wait();
    release.count_down();
    for (auto& inspector : inspectors) { inspector.join(); }
    for (const auto& failure : failures) {
        if (failure) { std::rethrow_exception(failure); }
    }
    return snapshots;
}

void sample_group(std::string_view workload, unsigned count, unsigned warmups, unsigned samples) {
    std::vector<Unit> units;
    units.reserve(count);
    for (unsigned index = 0; index < count; ++index) {
        hybrid::VmConfig config{"bench" + std::to_string(index), std::string(workload == "cpu" ? "benchmark" : "console-burst"),
                                1048576, 5000, static_cast<std::uint32_t>(0x12345678u + index)};
        auto worker = std::make_unique<hybrid::WorkerVm>(config);
        worker->configure(config);
        units.push_back({config, std::move(worker), {}});
    }
    for (auto& unit : units) {
        unit.ready_resources = unit.worker->metrics();
        if (!unit.ready_resources.alive || !unit.ready_resources.private_bytes) {
            throw std::runtime_error("Worker has no measurable ready-state resources");
        }
    }
    const auto parent = parent_metrics();
    for (unsigned iteration = 0; iteration < warmups + samples; ++iteration) {
        // Prepare every restarted WHP partition before starting the batch.
        // Recreating it inside each serial start request can let early short
        // guests finish before later VMs are even runnable.
        if (iteration > 0) {
            for (auto& unit : units) { unit.worker->configure(unit.config); }
        }
        std::vector<double> native_times(count, 0);
        std::vector<std::uint32_t> native_checksums(count, 0);
        if (workload == "cpu") {
            for (unsigned index = 0; index < count; ++index) {
                const auto start = Clock::now();
                native_checksums[index] = native_kernel(units[index].config.seed);
                native_times[index] = milliseconds(Clock::now() - start);
                native_sink = native_checksums[index];
            }
        }
        const auto batch_start = Clock::now();
        start_group(units);
        if (workload == "cpu") {
            const auto overlap_snapshots = inspect_group(units);
            for (unsigned index = 0; index < count; ++index) {
                const auto& overlap = overlap_snapshots[index];
                if (overlap.state != hybrid::VmState::running) {
                    throw std::runtime_error("CPU guests did not overlap at count " + std::to_string(count) +
                                             ", worker " + std::to_string(index) +
                                             ", state " + hybrid::state_name(overlap.state) +
                                             ", starts_ms " + std::to_string(milliseconds(Clock::now() - batch_start)) +
                                             ", guest_execution_ms " + std::to_string(overlap.result.execution_ms));
                }
            }
        }
        std::vector<hybrid::VmSnapshot> results;
        results.reserve(count);
        for (auto& unit : units) { results.push_back(unit.worker->wait()); }
        const auto batch_ms = milliseconds(Clock::now() - batch_start);
        for (unsigned index = 0; index < count; ++index) {
            const auto& result = results[index].result;
            const auto expected = hybrid::make_payload(units[index].config.payload, units[index].config.seed);
            if (results[index].state != hybrid::VmState::stopped || result.outcome != hybrid::Outcome::halted ||
                result.rax != expected.expected_rax || result.data_word !=
                (workload == "cpu" ? expected.expected_rax : units[index].config.seed) ||
                result.output != expected.expected_output ||
                (workload == "cpu" && native_checksums[index] != result.rax)) {
                throw std::runtime_error("Benchmark guest/native result mismatch or failed guest");
            }
            if (iteration < warmups) { continue; }
            const auto& ready = units[index].ready_resources;
            std::cout << workload << ',' << count << ',' << iteration - warmups << ',' << index << ','
                      << units[index].config.seed << ','
                      << (workload == "cpu" ? hybrid::benchmark_iterations : 4096) << ','
                      << result.rax << ',' << native_checksums[index] << ','
                      << result.setup_ms << ',' << result.first_output_ms << ',' << result.useful_workload_ms << ','
                      << result.execution_ms << ',' << result.teardown_ms << ',' << result.process_start_ms << ','
                      << result.control_ms << ',' << units[index].config.ram_bytes << ','
                      << ready.private_bytes << ',' << ready.working_set << ',' << ready.handles << ','
                      << parent.private_bytes << ',' << parent.handles << ',' << native_times[index] << ','
                      << result.output.size() << ',' << batch_ms << ',' << (workload == "cpu" ? 1 : 0) << ",0,0\n";
        }
    }
    for (auto& unit : units) { unit.worker->shutdown(); }
}

void sample_cold_start(unsigned count, unsigned warmups, unsigned samples) {
    for (unsigned iteration = 0; iteration < warmups + samples; ++iteration) {
        const auto batch_start = Clock::now();
        std::vector<Unit> units;
        units.reserve(count);
        for (unsigned index = 0; index < count; ++index) {
            hybrid::VmConfig config{"cold" + std::to_string(index), "smoke", 1048576, 5000,
                                    static_cast<std::uint32_t>(0x12345678u + index)};
            auto worker = std::make_unique<hybrid::WorkerVm>(config);
            worker->configure(config);
            const auto ready = worker->metrics();
            if (!ready.alive || !ready.private_bytes) { throw std::runtime_error("Cold worker resources unavailable"); }
            units.push_back({config, std::move(worker), ready});
        }
        const auto parent = parent_metrics();
        for (auto& unit : units) { unit.worker->start(); }
        std::vector<hybrid::VmSnapshot> results;
        results.reserve(count);
        for (auto& unit : units) { results.push_back(unit.worker->wait()); }
        const auto shutdown_start = Clock::now();
        std::vector<double> shutdown_times(count);
        for (unsigned index = 0; index < count; ++index) {
            const auto start = Clock::now();
            const auto closed = units[index].worker->shutdown();
            if (closed.state == hybrid::VmState::failed) {
                throw std::runtime_error("Fresh-process worker shutdown failed: " + closed.result.diagnostic);
            }
            units[index].worker.reset(); // Include pipe, process and job handle release.
            shutdown_times[index] = milliseconds(Clock::now() - start);
        }
        const auto shutdown_batch_ms = milliseconds(Clock::now() - shutdown_start);
        const auto batch_ms = milliseconds(Clock::now() - batch_start);
        for (unsigned index = 0; index < count; ++index) {
            const auto& result = results[index].result;
            if (results[index].state != hybrid::VmState::stopped || result.outcome != hybrid::Outcome::halted ||
                result.rax != 42 || result.output != "*" || result.data_word != units[index].config.seed) {
                throw std::runtime_error("Fresh-process startup guest failed");
            }
            if (iteration < warmups) { continue; }
            const auto& ready = units[index].ready_resources;
            std::cout << "startup," << count << ',' << iteration - warmups << ',' << index << ','
                      << units[index].config.seed << ",0," << result.rax << ",0,"
                      << result.setup_ms << ',' << result.first_output_ms << ',' << result.useful_workload_ms << ','
                      << result.execution_ms << ',' << result.teardown_ms << ',' << result.process_start_ms << ','
                      << result.control_ms << ',' << units[index].config.ram_bytes << ','
                      << ready.private_bytes << ',' << ready.working_set << ',' << ready.handles << ','
                      << parent.private_bytes << ',' << parent.handles << ",0," << result.output.size() << ','
                      << batch_ms << ",0," << shutdown_times[index] << ',' << shutdown_batch_ms << '\n';
        }
    }
}
} // namespace

int main(int argc, char** argv) {
    try {
        unsigned samples = 30, warmups = 3;
        if (argc != 1 && argc != 5) { throw std::invalid_argument("Usage: hybrid_benchmark [--samples 1..1000 --warmups 0..100]"); }
        if (argc == 5) {
            if (std::string_view(argv[1]) != "--samples" || std::string_view(argv[3]) != "--warmups") {
                throw std::invalid_argument("Expected --samples N --warmups N");
            }
            samples = count_arg(argv[2], 1, 1000);
            warmups = count_arg(argv[4], 0, 100);
        }
        std::cout << std::setprecision(9);
        std::cout << "workload,vm_count,sample_index,worker_index,seed,iterations,guest_checksum,native_checksum,"
                     "guest_setup_ms,guest_first_output_ms,guest_useful_ms,guest_execution_ms,guest_teardown_ms,"
                     "worker_process_start_ms,worker_control_ms,guest_commit_bytes,worker_private_bytes,"
                     "worker_working_set_bytes,worker_handles,supervisor_private_bytes,supervisor_handles,"
                     "native_ms,console_bytes,batch_wall_ms,overlap_confirmed,worker_shutdown_ms,batch_shutdown_ms\n";
        for (unsigned count : {1u, 2u, 4u, 8u}) { sample_group("cpu", count, warmups, samples); }
        for (unsigned count : {1u, 2u, 4u, 8u}) { sample_cold_start(count, warmups, samples); }
        sample_group("console", 1, warmups, samples);
        std::cerr << "Benchmark completed: " << samples << " samples and " << warmups
                  << " warmups per configuration; native sink=" << native_sink << '\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "Benchmark failed: " << error.what() << '\n';
        return 1;
    }
}
