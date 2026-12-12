#include "hybrid/worker_vm.hpp"
#include "worker_transport.hpp"

#include <Psapi.h>

#include <chrono>
#include <iostream>
#include <thread>

namespace {
void require(bool condition, const char* message) { if (!condition) { throw std::runtime_error(message); } }
void real_workers() {
    const hybrid::VmConfig first_config{"first", "memory", 1048576, 2000, 0x11112222};
    const hybrid::VmConfig second_config{"second", "memory", 1048576, 2000, 0x33334444};
    hybrid::WorkerVm first(first_config), second(second_config);
    require(first.process_id() != second.process_id() && first.process_id() != GetCurrentProcessId(),
            "VMs do not have distinct owned worker processes");
    first.configure(first_config); second.configure(second_config);
    require(first.inspect().state == hybrid::VmState::ready && second.inspect().state == hybrid::VmState::ready,
            "Two WHP workers could not remain ready simultaneously");
    const auto metric = first.metrics();
    require(metric.alive && metric.private_bytes > 0 && metric.working_set > 0 && metric.handles > 0,
            "Worker resource metrics are unavailable");
    first.start(); second.start();
    const auto a = first.wait(), b = second.wait();
    require(a.state == hybrid::VmState::stopped && b.state == hybrid::VmState::stopped &&
            a.result.rax == 0x11112223 && a.result.data_word == 0x11112223 &&
            b.result.rax == 0x33334445 && b.result.data_word == 0x33334445,
            "Separate workers lost their real distinct guest data");
    first.start();
    require(first.wait().result.data_word == 0x11112223, "Worker restart did not reset guest backing data");
    first.shutdown(); first.shutdown();
    require(!first.metrics().alive, "Shutdown left a worker process alive");
    second.start();
    require(second.wait().state == hybrid::VmState::stopped, "Shutting down one worker broke another");
    second.shutdown();

    hybrid::VmConfig loop_config{"loop", "loop", 1048576, 2000};
    hybrid::WorkerVm loop(loop_config);
    loop.configure(loop_config); loop.start();
    hybrid::VmSnapshot waited;
    std::jthread waiter([&] { waited = loop.wait(); });
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
    loop.stop();
    waiter.join();
    require(waited.state == hybrid::VmState::stopped && waited.result.outcome == hybrid::Outcome::canceled,
            "A pending supervisor wait blocked host stop");
    loop.shutdown();

    hybrid::VmConfig deadline_config{"deadline", "loop", 1048576, 20};
    hybrid::WorkerVm deadline(deadline_config);
    deadline.configure(deadline_config); deadline.start();
    const auto expired = deadline.wait();
    require(expired.state == hybrid::VmState::failed && expired.result.outcome == hybrid::Outcome::failed &&
            expired.result.failure_stage == hybrid::FailureStage::run &&
            expired.result.diagnostic.find("Execution deadline exceeded") != std::string::npos,
            "Worker did not report the real guest deadline as a run failure");
    const auto expired_shutdown = deadline.shutdown();
    require(expired_shutdown.state == hybrid::VmState::failed &&
            expired_shutdown.result.diagnostic == expired.result.diagnostic && !deadline.metrics().alive,
            "Guest deadline failure or worker cleanup was lost during shutdown");
    const hybrid::VmConfig benchmark_config{"benchmark", "benchmark", 1048576, 2000, 0x12345678};
    hybrid::WorkerVm benchmark(benchmark_config);
    benchmark.configure(benchmark_config); benchmark.start();
    const auto measured = benchmark.wait();
    require(measured.state == hybrid::VmState::stopped && measured.result.rax == 0xab803b78 &&
            measured.result.data_word == 0xab803b78 && measured.result.output == "**" &&
            measured.result.useful_workload_ms > 0 &&
            measured.result.useful_workload_ms < measured.result.execution_ms,
            "Measured guest kernel did not preserve its checksum and two output markers");
    benchmark.shutdown();

    // A reconfigured VM idles in ready; the previous run's bound must not fail it.
    const hybrid::VmConfig idle_config{"idle", "smoke", 1048576, 50};
    hybrid::WorkerVm idle(idle_config);
    idle.configure(idle_config); idle.start();
    require(idle.wait().state == hybrid::VmState::stopped, "Idle-bound guest did not complete");
    idle.configure(idle_config);
    std::this_thread::sleep_for(std::chrono::milliseconds(5200));
    require(idle.inspect().state == hybrid::VmState::ready,
            "Reconfigured idle VM failed on its previous run's execution bound");
    idle.shutdown();
    std::cout << "PASS distinct real worker partitions/data, restart, concurrent wait/stop, deadline, metrics "
                 "and idle reconfiguration\n";
}

// A responsive worker that never completes its run isolates the supervisor's
// execution bound from the independent five-second control-exchange timeout.
// launch_worker invokes this test executable with --worker; no production hook
// or inherited test environment variable is needed.
int responsive_worker_fixture() {
    namespace wire = hybrid::wire;
    const auto input = GetStdHandle(STD_INPUT_HANDLE), output = GetStdHandle(STD_OUTPUT_HANDLE);
    wire::Reply reply;
    while (const auto request = hybrid::detail::read_frame(input, wire::request_limit)) {
        switch (request->command) {
        case wire::Command::initialize:
            reply.snapshot.config = wire::decode_config(request->body);
            reply.snapshot.state = hybrid::VmState::created;
            break;
        case wire::Command::configure:
            reply.snapshot.config = wire::decode_config(request->body);
            reply.snapshot.state = hybrid::VmState::ready;
            break;
        case wire::Command::start:
            reply.snapshot.state = hybrid::VmState::running;
            break;
        case wire::Command::inspect:
            break;
        case wire::Command::stop:
        case wire::Command::shutdown:
            if (reply.snapshot.state != hybrid::VmState::created) {
                reply.snapshot.state = hybrid::VmState::stopped;
                reply.snapshot.result.outcome = hybrid::Outcome::canceled;
            }
            break;
        default: return 2;
        }
        hybrid::detail::write_frame(output, request->command, wire::encode_reply(reply), wire::reply_limit);
        if (request->command == wire::Command::shutdown) { return 0; }
    }
    return 0;
}

void supervisor_execution_bound() {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate the responsive worker fixture");
    const auto fixture = std::filesystem::path(std::wstring(module.data(), length));
    // Exclude Windows' one-time process-launch bookkeeping from the handle
    // baseline, as in the launch-failure cleanup test below.
    {
        hybrid::WorkerVm warmup(hybrid::VmConfig{"bound-warmup"}, fixture);
        require(warmup.shutdown().state == hybrid::VmState::created && !warmup.metrics().alive,
                "Execution-bound warmup worker failed or survived shutdown");
    }
    DWORD before = 0, after = 0;
    require(GetProcessHandleCount(GetCurrentProcess(), &before) != FALSE, "Cannot sample handles before execution bound");
    {
        const hybrid::VmConfig config{"execution-bound", "loop", 1048576, 20};
        hybrid::WorkerVm worker(config, fixture);
        hybrid::detail::Handle process(OpenProcess(SYNCHRONIZE, FALSE, worker.process_id()));
        require(static_cast<bool>(process), "Cannot retain the execution-bound worker handle");
        worker.configure(config);
        worker.start();
        const auto start = std::chrono::steady_clock::now();
        const auto bound = std::chrono::milliseconds(config.deadline_ms) + std::chrono::seconds(5);
        std::size_t replies = 0;
        // Observe responsive execution after the guest deadline, but before the
        // supervisor bound. No failed run or stalled exchange may substitute.
        while (std::chrono::steady_clock::now() - start < std::chrono::milliseconds(200)) {
            require(worker.inspect().state == hybrid::VmState::running && worker.metrics().alive,
                    "Responsive fixture failed before the supervisor execution bound");
            ++replies;
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        require(replies > 1, "Execution-bound fixture did not provide repeated running replies");
        hybrid::VmSnapshot expired;
        do {
            expired = worker.inspect();
            if (expired.state == hybrid::VmState::failed) { break; }
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        } while (std::chrono::steady_clock::now() - start < bound + std::chrono::seconds(3));
        const auto elapsed = std::chrono::steady_clock::now() - start;
        // Allow scheduling/cleanup overhead without changing the production bound.
        require(elapsed >= bound - std::chrono::milliseconds(50) && elapsed < bound + std::chrono::seconds(3),
                "Supervisor execution-bound expiry was early or unbounded");
        require(expired.state == hybrid::VmState::failed && expired.result.outcome == hybrid::Outcome::failed &&
                expired.result.failure_stage == hybrid::FailureStage::worker &&
                expired.result.diagnostic == "Worker exceeded its supervisor execution bound" &&
                expired.result.rax == 0 && expired.result.rip == 0 && expired.result.output.empty() &&
                expired.result.exits == 0 && expired.result.exit_reason == 0,
                "Supervisor execution-bound expiry lost its failure stage or published guest results");
        require(!worker.metrics().alive && WaitForSingleObject(process.get(), 0) == WAIT_OBJECT_0,
                "Supervisor execution-bound expiry left its owned worker alive");
        bool restart_rejected = false;
        try { worker.start(); }
        catch (const std::logic_error& error) {
            restart_rejected = std::string_view(error.what()) == "Worker is no longer available";
        }
        const auto closed = worker.shutdown();
        const auto closed_again = worker.shutdown();
        require(restart_rejected && closed.state == hybrid::VmState::failed &&
                closed.result.outcome == hybrid::Outcome::failed &&
                closed.result.failure_stage == hybrid::FailureStage::worker &&
                closed.result.diagnostic == expired.result.diagnostic &&
                closed_again.result.diagnostic == expired.result.diagnostic && !worker.metrics().alive,
                "Expired worker could be reused or lost its failure during repeated shutdown");
        std::cout << "PASS responsive supervisor execution bound elapsed_ms="
                  << std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count()
                  << " pre-bound running replies=" << replies << '\n';
    }
    require(GetProcessHandleCount(GetCurrentProcess(), &after) != FALSE, "Cannot sample handles after execution bound");
    std::cout << "RESOURCE execution bound handles=" << before << " -> " << after << '\n';
    require(after <= before + 2, "Supervisor execution-bound expiry leaked owned handles");
}

void fault_tests() {
    namespace detail = hybrid::detail;
    namespace wire = hybrid::wire;
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate the worker fixture");
    const auto directory = std::filesystem::path(std::wstring(module.data(), length)).parent_path();
    const auto fixture = directory / L"worker_fixture.exe";

    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"hang") != FALSE,
            "Cannot select the deadline fixture behavior");
    {
        auto child = detail::launch_worker(fixture);
        const auto body = wire::encode_config(hybrid::VmConfig{"deadline-read"});
        detail::write_frame(child->input.get(), wire::Command::initialize, body, wire::request_limit);
        const auto start = std::chrono::steady_clock::now();
        bool timed_out = false;
        try {
            (void)detail::read_frame_until(child->output.get(), child->process.get(),
                                           start + std::chrono::milliseconds(50), wire::reply_limit);
        } catch (const std::runtime_error& error) {
            timed_out = std::string_view(error.what()).find("timed out") != std::string_view::npos;
        }
        require(timed_out, "A silent worker did not produce a bounded pipe-read timeout");
        require(std::chrono::steady_clock::now() - start < std::chrono::seconds(1),
                "Deadline-aware pipe read exceeded its bound");
    }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);

    // Partial bytes must not restart the deadline for either the frame header
    // or its body. A live process handle keeps the reader from taking EOF.
    {
        HANDLE read = nullptr, write = nullptr;
        require(CreatePipe(&read, &write, nullptr, 4096) != FALSE, "Cannot create trickle fixture pipe");
        detail::Handle reader(read), writer(write);
        std::jthread trickle([&] {
            const std::uint8_t byte = 0;
            for (int index = 0; index < 20; ++index) {
                DWORD written = 0;
                if (!WriteFile(writer.get(), &byte, 1, &written, nullptr)) { break; }
                std::this_thread::sleep_for(std::chrono::milliseconds(10));
            }
        });
        const auto start = std::chrono::steady_clock::now();
        bool timed_out = false;
        try {
            (void)detail::read_frame_until(reader.get(), GetCurrentProcess(),
                                           start + std::chrono::milliseconds(50), wire::reply_limit);
        } catch (const std::runtime_error& error) {
            timed_out = std::string_view(error.what()).find("timed out") != std::string_view::npos;
        }
        require(timed_out, "A trickling worker escaped the frame deadline");
        require(std::chrono::steady_clock::now() - start < std::chrono::seconds(1),
                "Trickling worker held the frame reader beyond its bound");
    }
    {
        HANDLE read = nullptr, write = nullptr;
        require(CreatePipe(&read, &write, nullptr, 4096) != FALSE, "Cannot create body-trickle pipe");
        detail::Handle reader(read), writer(write);
        const auto header = wire::encode_header(wire::Command::inspect, 100, wire::reply_limit);
        DWORD written = 0;
        require(WriteFile(writer.get(), header.data(), static_cast<DWORD>(header.size()), &written, nullptr) != FALSE &&
                written == header.size(), "Cannot write complete body-trickle header");
        std::jthread trickle([&] {
            const std::uint8_t byte = 0;
            for (int index = 0; index < 20; ++index) {
                DWORD count = 0;
                if (!WriteFile(writer.get(), &byte, 1, &count, nullptr)) { break; }
                std::this_thread::sleep_for(std::chrono::milliseconds(10));
            }
        });
        const auto start = std::chrono::steady_clock::now();
        bool timed_out = false;
        try {
            (void)detail::read_frame_until(reader.get(), GetCurrentProcess(),
                                           start + std::chrono::milliseconds(50), wire::reply_limit);
        } catch (const std::runtime_error& error) {
            timed_out = std::string_view(error.what()).find("timed out") != std::string_view::npos;
        }
        require(timed_out, "A trickling worker escaped the frame body deadline");
        require(std::chrono::steady_clock::now() - start < std::chrono::seconds(1),
                "Trickling worker held the frame body reader beyond its bound");
    }

    struct Fault { const wchar_t* mode; const char* message; };
    for (const auto& fault : {
             Fault{L"malformed", "magic/version"}, Fault{L"oversized", "exceeds"},
             Fault{L"truncated", "Truncated"}, Fault{L"wrong-command", "command mismatch"},
             Fault{L"wrong-identity", "identity mismatch"}, Fault{L"false-success", "state does not match"},
             Fault{L"rejected-success", "rejected command"}, Fault{L"long-rejection", "rejected command"},
             Fault{L"exit", ""}, Fault{L"hang", "timed out"}}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", fault.mode) != FALSE, "Cannot select fixture behavior");
        const auto start = std::chrono::steady_clock::now();
        bool rejected = false;
        std::string diagnostic;
        try { hybrid::WorkerVm worker(hybrid::VmConfig{"fault"}, fixture); }
        catch (const std::exception& error) { rejected = true; diagnostic = error.what(); }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
        require(rejected && diagnostic.find(fault.message) != std::string::npos, "Worker fault lost its required error context");
        const auto elapsed = std::chrono::steady_clock::now() - start;
        require(elapsed < std::chrono::seconds(8), "Worker fault exceeded its bounded cleanup time");
        if (std::wstring_view(fault.mode) == L"hang") { require(elapsed >= std::chrono::seconds(4), "Stalled control response did not exercise the deadline"); }
        if (std::wstring_view(fault.mode) == L"long-rejection") {
            std::cout << "PASS worker fault: bounded long rejection\n";
        } else { std::cout << "PASS worker fault: " << diagnostic << '\n'; }
    }

    // Malformed requests go to the actual production worker, not the fixture.
    const wire::Bytes valid_header{0x48,0x56,0x50,0x31,3,0,0,0,1,0,0,0,0,0,0,0};
    std::vector<wire::Bytes> bad_requests;
    auto bad_magic = valid_header; bad_magic[0] = 0; bad_requests.push_back(bad_magic);
    auto bad_version = valid_header; bad_version[4] = 1; bad_requests.push_back(bad_version);
    auto bad_command = valid_header; bad_command[8] = 7; bad_requests.push_back(bad_command);
    auto oversized = valid_header; oversized[12] = 1; oversized[13] = 0x10; bad_requests.push_back(oversized);
    bad_requests.push_back(wire::Bytes(valid_header.begin(), valid_header.begin() + 7));
    auto truncated_body = valid_header; truncated_body[12] = 10; truncated_body.push_back(0); bad_requests.push_back(truncated_body);
    for (const auto& bytes : bad_requests) {
        auto child = detail::launch_worker({});
        DWORD written = 0;
        require(WriteFile(child->input.get(), bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr) && written == bytes.size(),
                "Cannot send the malformed request fixture");
        child->input.reset();
        require(WaitForSingleObject(child->process.get(), 5000) == WAIT_OBJECT_0, "Malformed request left worker waiting forever");
        DWORD code = 0;
        require(GetExitCodeProcess(child->process.get(), &code) && code != 0, "Malformed request was accepted by production worker");
    }

    hybrid::WorkerVm rejected(hybrid::VmConfig{"rejected"});
    bool command_rejected = false;
    try { rejected.start(); }
    catch (const std::runtime_error& error) {
        command_rejected = std::string_view(error.what()).find("Worker rejected command") != std::string_view::npos;
    }
    require(command_rejected, "Rejected production command did not fail the supervisor operation");
    const auto rejected_snapshot = rejected.inspect();
    require(rejected_snapshot.state == hybrid::VmState::failed &&
            rejected_snapshot.result.outcome == hybrid::Outcome::failed && !rejected.metrics().alive,
            "Rejected production command left a successful snapshot or live worker");

    const hybrid::VmConfig ready_config{"rejected-config", "smoke", 65536};
    hybrid::WorkerVm rejected_config(ready_config);
    rejected_config.configure(ready_config);
    auto changed_config = ready_config;
    changed_config.ram_bytes = 1048576;
    bool configure_reason_preserved = false;
    try { rejected_config.configure(changed_config); }
    catch (const std::runtime_error& error) {
        configure_reason_preserved = std::string_view(error.what()).find("Worker rejected command: Configure requires") !=
                                     std::string_view::npos;
    }
    const auto rejected_config_snapshot = rejected_config.inspect();
    require(configure_reason_preserved && rejected_config_snapshot.state == hybrid::VmState::failed &&
            rejected_config_snapshot.result.outcome == hybrid::Outcome::failed && !rejected_config.metrics().alive,
            "Rejected reconfiguration lost its reason or left a live worker");

    // Windows can initialize process-launch bookkeeping on the first failed
    // CreateProcess call. Establish the baseline after that one-time cost.
    try { hybrid::WorkerVm warmup(hybrid::VmConfig{"missing"}, directory / L"does-not-exist-worker.exe"); }
    catch (const hybrid::ApiError&) {}
    DWORD before = 0, after = 0;
    require(GetProcessHandleCount(GetCurrentProcess(), &before) != FALSE, "Cannot sample handles before launch failures");
    for (int iteration = 0; iteration < 20; ++iteration) {
        bool launch_rejected = false;
        try { hybrid::WorkerVm missing(hybrid::VmConfig{"missing"}, directory / L"does-not-exist-worker.exe"); }
        catch (const hybrid::ApiError&) { launch_rejected = true; }
        require(launch_rejected, "Invalid executable path was accepted");
    }
    require(GetProcessHandleCount(GetCurrentProcess(), &after) != FALSE, "Cannot sample handles after launch failures");
    std::cout << "RESOURCE failed launches handles=" << before << " -> " << after << std::endl;
    require(after <= before + 2, "Partial process launch leaked pipe/job handles");

    const hybrid::VmConfig loop_config{"survivor", "loop", 1048576, 60000};
    hybrid::WorkerVm survivor(loop_config);
    survivor.configure(loop_config); survivor.start();
    const hybrid::VmConfig killed_config{"killed", "loop", 1048576, 60000};
    hybrid::WorkerVm killed(killed_config);
    killed.configure(killed_config);
    killed.start();
    require(killed.inspect().state == hybrid::VmState::running,
            "Worker selected for abrupt death was not executing its guest");
    detail::Handle killed_process(OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, FALSE, killed.process_id()));
    require(static_cast<bool>(killed_process), "Cannot open the test-owned child process");
    require(TerminateProcess(killed_process.get(), 77) != FALSE, "Cannot terminate test-owned worker");
    require(WaitForSingleObject(killed_process.get(), 5000) == WAIT_OBJECT_0, "Test-owned worker did not exit");
    const auto failed = killed.inspect();
    require(failed.state == hybrid::VmState::failed &&
            failed.result.failure_stage == hybrid::FailureStage::worker &&
            !failed.result.diagnostic.empty(),
            "Abrupt executing-worker death lost its failed snapshot");
    require(survivor.inspect().state == hybrid::VmState::running, "One worker's death broke another live VM");
    survivor.stop();
    require(survivor.inspect().result.outcome == hybrid::Outcome::canceled, "Surviving worker became unmanageable");
    killed.shutdown(); survivor.shutdown();

    // A worker that dies after a completed run must not publish the old guest
    // result as the new failure snapshot.
    const hybrid::VmConfig stale_config{"stale", "smoke", 1048576, 2000};
    hybrid::WorkerVm stale(stale_config);
    stale.configure(stale_config);
    stale.start();
    const auto completed = stale.wait();
    require(completed.state == hybrid::VmState::stopped && completed.result.rax == 42 &&
            completed.result.output == "*",
            "Stale-result fixture did not complete its first guest");
    detail::Handle stale_process(OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, FALSE, stale.process_id()));
    require(static_cast<bool>(stale_process), "Cannot open the completed worker");
    require(TerminateProcess(stale_process.get(), 78) != FALSE, "Cannot terminate the completed worker");
    require(WaitForSingleObject(stale_process.get(), 5000) == WAIT_OBJECT_0,
            "Completed worker did not exit");
    bool stale_failed = false;
    try { stale.configure(stale_config); } catch (const std::exception&) { stale_failed = true; }
    const auto stale_snapshot = stale.inspect();
    require(stale_failed && stale_snapshot.state == hybrid::VmState::failed &&
            stale_snapshot.result.failure_stage == hybrid::FailureStage::worker &&
            stale_snapshot.result.rax == 0 && stale_snapshot.result.output.empty() &&
            stale_snapshot.result.exits == 0 && stale_snapshot.result.data_word == 0 &&
            stale_snapshot.result.exit_reason == 0 && !stale_snapshot.result.diagnostic.empty(),
            "Worker death after a completed run retained stale guest result fields");
    stale.shutdown();

    auto private_bytes = [] {
        PROCESS_MEMORY_COUNTERS_EX memory{};
        require(GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory),
                                     sizeof(memory)) != FALSE, "Cannot sample supervisor private memory");
        return memory.PrivateUsage;
    };
    require(GetProcessHandleCount(GetCurrentProcess(), &before) != FALSE, "Cannot sample handles before repeated workers");
    const auto private_before = private_bytes();
    for (int iteration = 0; iteration < 20; ++iteration) {
        hybrid::WorkerVm worker(hybrid::VmConfig{"cycle"});
        worker.shutdown();
    }
    require(GetProcessHandleCount(GetCurrentProcess(), &after) != FALSE, "Cannot sample handles after repeated workers");
    const auto private_after = private_bytes();
    require(after <= before + 2, "Repeated worker creation/shutdown leaked handles");
    require(private_after <= private_before + 8 * 1024 * 1024,
            "Repeated worker creation/shutdown grew supervisor private memory beyond tolerance");
    std::cout << "RESOURCE worker cycles handles=" << before << " -> " << after
              << " private_bytes=" << private_before << " -> " << private_after << '\n';
    std::cout << "PASS actual malformed requests, partial launch cleanup, abrupt child death, surviving VM and repeated worker cleanup\n";
}

void terminal_reply_tests() {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate the terminal-reply fixture");
    const auto fixture = std::filesystem::path(std::wstring(module.data(), length)).parent_path() / L"worker_fixture.exe";
    const hybrid::VmConfig config{"terminal", "smoke"};

    for (const auto* mode : {L"false-terminal-start", L"false-canceled-start", L"false-canceled-inspect",
                             L"false-terminal-inspect", L"false-terminal-config", L"false-terminal-stage",
                             L"false-prestart-inspect"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE, "Cannot select false terminal reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            if (std::wstring_view(mode) != L"false-prestart-inspect") {
                try { worker.start(); } catch (const std::runtime_error&) {}
            }
            const auto snapshot = worker.inspect();
            const auto expected_reason = std::wstring_view(mode) == L"false-terminal-config"
                ? "configuration" : std::wstring_view(mode) == L"false-prestart-inspect"
                ? "state regression" : "terminal";
            require(snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.outcome == hybrid::Outcome::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    snapshot.result.diagnostic.find(expected_reason) != std::string::npos &&
                    !worker.metrics().alive,
                    "False terminal reply became a successful guest result or left its worker alive");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    for (const auto* mode : {L"false-empty-failure", L"false-blank-failure"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select incomplete failure reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            bool rejected = false;
            try { worker.start(); } catch (const std::runtime_error&) { rejected = true; }
            const auto snapshot = worker.inspect();
            require(rejected && snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.outcome == hybrid::Outcome::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    snapshot.result.diagnostic.find("terminal failure") != std::string::npos &&
                    !worker.metrics().alive,
                    "Worker failure without stage or reason was accepted");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    for (const auto* mode : {L"false-stopping-start", L"false-stopping-inspect"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select transient stopping reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            bool rejected = false;
            try {
                worker.start();
                if (std::wstring_view(mode) == L"false-stopping-inspect") { (void)worker.inspect(); }
            } catch (const std::runtime_error&) { rejected = true; }
            const auto snapshot = worker.inspect();
            require(rejected == (std::wstring_view(mode) == L"false-stopping-start") &&
                    snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    snapshot.result.diagnostic.find("stopping state") != std::string::npos &&
                    !worker.metrics().alive,
                    "Transient worker stopping reply was accepted as a control result");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    for (const auto* mode : {L"false-running-result-start", L"false-running-result-inspect"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select nonterminal result reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            bool rejected = false;
            try {
                worker.start();
                if (std::wstring_view(mode) == L"false-running-result-inspect") { (void)worker.inspect(); }
            } catch (const std::runtime_error&) { rejected = true; }
            const auto snapshot = worker.inspect();
            require(rejected == (std::wstring_view(mode) == L"false-running-result-start") &&
                    snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    snapshot.result.diagnostic.find("nonterminal worker result") != std::string::npos &&
                    !worker.metrics().alive,
                    "Worker published guest result before a terminal state");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    for (const auto* mode : {L"false-failure-erased-stop", L"false-failure-erased-shutdown"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select failure-erasing cleanup reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            worker.start();
            require(worker.inspect().state == hybrid::VmState::failed,
                    "Fixture did not establish a terminal guest failure");
            hybrid::VmSnapshot snapshot;
            if (std::wstring_view(mode) == L"false-failure-erased-stop") {
                worker.stop();
                snapshot = worker.inspect();
            } else { snapshot = worker.shutdown(); }
            require(snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::run &&
                    snapshot.result.diagnostic.find("Guest failed before cleanup") != std::string::npos &&
                    snapshot.result.diagnostic.find("state regression") != std::string::npos &&
                    !worker.metrics().alive,
                    "Cleanup reply erased the original terminal guest failure");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }

    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"false-canceled-upgrade-inspect") != FALSE,
            "Cannot select canceled-result upgrade reply");
    {
        hybrid::WorkerVm worker(config, fixture);
        worker.configure(config);
        worker.start();
        worker.stop();
        const auto snapshot = worker.inspect();
        require(snapshot.state == hybrid::VmState::failed &&
                snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                snapshot.result.diagnostic.find("terminal result changed") != std::string::npos &&
                !worker.metrics().alive,
                "Inspect upgraded an accepted cancellation into guest success");
    }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);

    for (const auto* mode : {L"valid-terminal-start", L"valid-terminal-inspect"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE, "Cannot select valid terminal reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            worker.start();
            const auto snapshot = worker.wait();
            require(snapshot.state == hybrid::VmState::stopped &&
                    snapshot.result.outcome == hybrid::Outcome::halted &&
                    snapshot.result.rax == 42 && snapshot.result.output == "*" &&
                    snapshot.result.data_word == 0,
                    "Valid immediate or inspected guest completion was rejected");
            worker.shutdown();
            require(!worker.metrics().alive, "Valid terminal fixture worker survived shutdown");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"valid-terminal-restart") != FALSE,
            "Cannot select immediate restart fixture");
    {
        hybrid::WorkerVm worker(config, fixture);
        worker.configure(config);
        worker.start();
        require(worker.wait().result.execution_ms == 1, "First immediate completion was rejected");
        worker.start();
        const auto restarted = worker.wait();
        require(restarted.state == hybrid::VmState::stopped &&
                restarted.result.outcome == hybrid::Outcome::halted &&
                restarted.result.execution_ms == 2,
                "A distinct immediate restart result was rejected");
        worker.shutdown();
    }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"regressed-created-inspect") != FALSE,
            "Cannot select prestart state regression reply");
    {
        hybrid::WorkerVm worker(config, fixture);
        worker.configure(config);
        const auto snapshot = worker.inspect();
        require(snapshot.state == hybrid::VmState::failed &&
                snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                snapshot.result.diagnostic.find("state regression") != std::string::npos &&
                !worker.metrics().alive,
                "Ready VM regressed to created without failing its worker");
    }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    for (const auto* mode : {L"regressed-created-inspect", L"regressed-ready-inspect"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select regressed worker state reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            worker.configure(config);
            worker.start();
            const auto snapshot = worker.wait();
            require(snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.outcome == hybrid::Outcome::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    snapshot.result.diagnostic.find("state regression") != std::string::npos &&
                    !worker.metrics().alive,
                    "Regressed post-start state was accepted or left its worker alive");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    for (const auto* mode : {L"accepted-unconfigured-run", L"accepted-duplicate-configure"}) {
        require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode) != FALSE,
                "Cannot select invalid accepted transition reply");
        {
            hybrid::WorkerVm worker(config, fixture);
            if (std::wstring_view(mode) == L"accepted-duplicate-configure") { worker.configure(config); }
            bool rejected = false;
            try {
                if (std::wstring_view(mode) == L"accepted-duplicate-configure") { worker.configure(config); }
                else { worker.start(); }
            } catch (const std::runtime_error&) { rejected = true; }
            const auto snapshot = worker.inspect();
            require(rejected && snapshot.state == hybrid::VmState::failed &&
                    snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                    !worker.metrics().alive,
                    "Worker accepted an invalid configure/start transition");
        }
        SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    }
    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"valid-terminal-start") != FALSE,
            "Cannot select false fault-fixture completion");
    {
        const hybrid::VmConfig fault_config{"terminal", "loop"};
        hybrid::WorkerVm worker(fault_config, fixture);
        worker.configure(fault_config);
        try { worker.start(); } catch (const std::runtime_error&) {}
        const auto snapshot = worker.inspect();
        require(snapshot.state == hybrid::VmState::failed &&
                snapshot.result.outcome == hybrid::Outcome::failed &&
                snapshot.result.failure_stage == hybrid::FailureStage::protocol &&
                !worker.metrics().alive,
                "Fault fixture claimed a successful guest result");
    }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    std::cout << "PASS false terminal start/inspect replies fail closed; valid terminal lifecycle survives\n";
}

void control_timeout_recovery() {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate the worker fixture for recovery");
    const auto fixture = std::filesystem::path(std::wstring(module.data(), length)).parent_path() / L"worker_fixture.exe";
    require(SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", L"hang") != FALSE,
            "Cannot select the unresponsive-worker fixture");
    const auto timeout_start = std::chrono::steady_clock::now();
    std::string failure;
    try { hybrid::WorkerVm unresponsive(hybrid::VmConfig{"timed-out"}, fixture); }
    catch (const std::exception& error) { failure = error.what(); }
    SetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", nullptr);
    require(failure.find("timed out") != std::string::npos,
            "Control timeout was not observed before recovery");
    const auto timeout_elapsed = std::chrono::steady_clock::now() - timeout_start;
    require(timeout_elapsed >= std::chrono::seconds(5) - std::chrono::milliseconds(50) &&
            timeout_elapsed < std::chrono::seconds(8),
            "Control-timeout recovery did not exercise the five-second exchange limit and bounded cleanup");

    const auto detected_utc = std::chrono::system_clock::now();
    const auto start = std::chrono::steady_clock::now();
    const hybrid::VmConfig config{"recovered", "smoke", 1048576, 2000};
    hybrid::WorkerVm recovered(config);
    recovered.configure(config);
    recovered.start();
    const auto snapshot = recovered.wait();
    require(snapshot.state == hybrid::VmState::stopped &&
            snapshot.result.outcome == hybrid::Outcome::halted &&
            snapshot.result.failure_stage == hybrid::FailureStage::none && snapshot.result.diagnostic.empty() &&
            snapshot.result.rax == 42 && snapshot.result.output == "*",
            "Supported smoke guest did not recover after control timeout");
    recovered.shutdown();
    require(!recovered.metrics().alive, "Recovered worker remained alive after shutdown");
    const auto elapsed = std::chrono::steady_clock::now() - start;
    require(elapsed < std::chrono::minutes(10), "Control-timeout recovery exceeded the contract limit");
    const auto verified_utc = std::chrono::system_clock::now();
    const auto unix_ms = [](std::chrono::system_clock::time_point time) {
        return std::chrono::duration_cast<std::chrono::milliseconds>(time.time_since_epoch()).count();
    };
    std::cout << "{\"scenario\":\"control-timeout-and-smoke-recovery\",\"detected_unix_ms\":"
              << unix_ms(detected_utc) << ",\"verified_unix_ms\":" << unix_ms(verified_utc)
              << ",\"control_timeout_ms\":"
              << std::chrono::duration_cast<std::chrono::milliseconds>(timeout_elapsed).count()
              << ",\"elapsed_ms\":"
              << std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count()
              << ",\"outcome\":\"passed\"}\n";
}
} // namespace

int main(int argc, char** argv) {
    try {
        if (argc == 2 && std::string_view(argv[1]) == "--worker") { return responsive_worker_fixture(); }
        if (argc == 1) { real_workers(); supervisor_execution_bound(); }
        else if (argc == 2 && std::string_view(argv[1]) == "execution-bound") { supervisor_execution_bound(); }
        else if (argc == 2 && std::string_view(argv[1]) == "faults") { fault_tests(); }
        else if (argc == 2 && std::string_view(argv[1]) == "recovery-timeout") { control_timeout_recovery(); }
        else if (argc == 2 && std::string_view(argv[1]) == "terminal-replies") { terminal_reply_tests(); }
        else { throw std::invalid_argument("Unknown worker test scenario"); }
        return 0;
    }
    catch (const std::exception& error) { std::cerr << "FAIL workers: " << error.what() << '\n'; return 1; }
}
