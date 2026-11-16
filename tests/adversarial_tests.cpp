// Adversarial supervisor tests for the release-qualification campaign.
//
// Every scenario here tries to make Atlas report a guest success it did not
// earn, to hang, or to leak a resource. The supervisor must fail closed.
#include "hybrid/worker_vm.hpp"
#include "hybrid/backend.hpp"
#include "hybrid/payload.hpp"
#include "worker_transport.hpp"

#include <Psapi.h>
#include <TlHelp32.h>

#include <atomic>
#include <chrono>
#include <filesystem>
#include <iostream>
#include <random>
#include <string>
#include <thread>
#include <vector>

namespace {
void require(bool condition, const std::string& message) {
    if (!condition) { throw std::runtime_error(message); }
}

std::string narrow(const std::wstring& text) {
    if (text.empty()) { return {}; }
    const auto needed = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), nullptr, 0,
                                            nullptr, nullptr);
    std::string result(static_cast<std::size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), result.data(), needed,
                        nullptr, nullptr);
    return result;
}

std::filesystem::path sibling(const wchar_t* name) {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate the adversarial fixture");
    return std::filesystem::path(std::wstring(module.data(), length)).parent_path() / name;
}

void select_mode(const wchar_t* mode) {
    require(SetEnvironmentVariableW(L"ATLAS_ADVERSARIAL_MODE", mode) != FALSE, "Cannot select the adversarial mode");
}

// Counts live processes whose image name matches one of the given names.
std::size_t count_processes(const std::vector<std::wstring>& names) {
    const auto snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    require(snapshot != INVALID_HANDLE_VALUE, "Cannot snapshot the process list");
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    std::size_t count = 0;
    if (Process32FirstW(snapshot, &entry)) {
        do {
            for (const auto& name : names) {
                if (name == entry.szExeFile) { ++count; break; }
            }
        } while (Process32NextW(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return count;
}

struct Resources { DWORD handles; std::uint64_t private_bytes; };
Resources resources() {
    Resources result{};
    PROCESS_MEMORY_COUNTERS_EX memory{};
    require(GetProcessHandleCount(GetCurrentProcess(), &result.handles) != FALSE, "Cannot sample handles");
    require(GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory),
                                 sizeof(memory)) != FALSE, "Cannot sample private bytes");
    result.private_bytes = memory.PrivateUsage;
    return result;
}

// Drives the supervisor against a forging fixture and reports what the
// supervisor published. A forged reply must never become a halted success.
struct Verdict {
    bool threw = false;
    std::string diagnostic;
    hybrid::VmState state = hybrid::VmState::created;
    hybrid::Outcome outcome = hybrid::Outcome::failed;
    hybrid::FailureStage stage = hybrid::FailureStage::none;
    bool alive = false;
};

Verdict drive(const std::filesystem::path& fixture, const wchar_t* mode,
              const hybrid::VmConfig& config) {
    select_mode(mode);
    Verdict verdict;
    try {
        hybrid::WorkerVm worker(config, fixture);
        worker.configure(config);
        try { worker.start(); } catch (const std::exception&) {}
        const auto snapshot = worker.inspect();
        verdict.state = snapshot.state;
        verdict.outcome = snapshot.result.outcome;
        verdict.stage = snapshot.result.failure_stage;
        verdict.alive = worker.metrics().alive;
        worker.shutdown();
    } catch (const std::exception& error) {
        verdict.threw = true;
        verdict.diagnostic = error.what();
        verdict.state = hybrid::VmState::failed;
        verdict.outcome = hybrid::Outcome::failed;
        verdict.stage = hybrid::FailureStage::protocol;
    }
    SetEnvironmentVariableW(L"ATLAS_ADVERSARIAL_MODE", nullptr);
    return verdict;
}

void false_success_matrix() {
    const auto fixture = sibling(L"adversarial_fixture.exe");
    const hybrid::VmConfig config{"adv", "smoke", 1048576, 2000, 7};

    // Control: the fixture's honest halt must be accepted, otherwise every
    // rejection below would be vacuous.
    const auto honest = drive(fixture, L"valid-halt", config);
    require(!honest.threw && honest.state == hybrid::VmState::stopped &&
            honest.outcome == hybrid::Outcome::halted && honest.stage == hybrid::FailureStage::none,
            "The adversarial fixture could not produce an accepted valid halt");
    std::cout << "CONTROL valid forged halt accepted as expected\n";

    struct Case { const wchar_t* mode; const char* what; };
    for (const auto& test : {
             Case{L"forged-rax", "a wrong result register"},
             Case{L"forged-output", "wrong console output"},
             Case{L"forged-data", "a wrong guest data word"},
             Case{L"forged-exits", "a wrong exit count"},
             Case{L"forged-reason", "a wrong exit reason"},
             Case{L"forged-stage", "a failure stage on a success"},
             Case{L"forged-diagnostic", "a diagnostic on a success"},
             Case{L"forged-config-payload", "a mismatched payload"},
             Case{L"forged-config-seed", "a mismatched seed"},
             Case{L"forged-config-ram", "a mismatched RAM size"},
             Case{L"forged-config-deadline", "a mismatched deadline"},
             Case{L"forged-canceled", "a cancellation without a stop"},
             Case{L"forged-empty-failure", "a failure without a stage"},
             Case{L"forged-blank-failure", "a failure without a reason"},
             Case{L"forged-stopping", "a transient stopping state"},
             Case{L"forged-running-result", "a result before a terminal state"},
             Case{L"forged-oversized-output", "an oversized output"},
             Case{L"forged-trailing", "trailing frame data"}}) {
        const auto verdict = drive(fixture, test.mode, config);
        const bool accepted_as_success = verdict.state == hybrid::VmState::stopped &&
                                         verdict.outcome == hybrid::Outcome::halted;
        require(!accepted_as_success,
                std::string("The supervisor accepted a forged guest success carrying ") + test.what);
        require(verdict.state == hybrid::VmState::failed || verdict.threw,
                std::string("The supervisor published a non-failed state for ") + test.what);
        require(!verdict.alive, std::string("The forging worker stayed alive after ") + test.what);
        std::cout << "PASS rejected forged reply: " << test.what << " ("
                  << (verdict.threw ? verdict.diagnostic : std::string("state=failed")) << ")\n";
    }
}

void forged_guest_fault_fields() {
    const auto fixture = sibling(L"adversarial_fixture.exe");
    const hybrid::VmConfig config{"adv-fault", "smoke", 1048576, 2000, 7};
    // A reply that carries a guest memory fault and a nonsensical instruction
    // pointer must not be published as a clean successful guest run.
    for (const auto* mode : {L"forged-memory", L"forged-rip", L"forged-rip-in-code", L"forged-memory-gpa-only",
                             L"forged-memory-access-only", L"forged-rip-base", L"forged-rip-past"}) {
        const auto verdict = drive(fixture, mode, config);
        require(!(verdict.state == hybrid::VmState::stopped && verdict.outcome == hybrid::Outcome::halted),
                "The supervisor published an impossible guest result as a clean success: " + narrow(mode));
        std::cout << "PASS rejected forged guest-fault fields: " << narrow(mode) << "\n";
    }
    // A hypothetical HLT at the last byte of the code page is not the HLT of
    // the configured smoke payload, so it must not be accepted for smoke.
    const auto edge = drive(fixture, L"edge-rip-last-code-byte", config);
    require(!(edge.state == hybrid::VmState::stopped && edge.outcome == hybrid::Outcome::halted),
            "The supervisor accepted another payload's halt location for smoke");
    std::cout << "PASS rejected a halt outside the configured payload's code\n";
}

void real_worker_halt_fields() {
    // Establishes the ground truth a forged reply must match: what a real
    // production worker reports for a genuine guest halt.
    const auto directory = sibling(L"adversarial_fixture.exe").parent_path();
    const auto real_worker = directory / L"hybrid_vmm.exe";
    require(std::filesystem::exists(real_worker), "Cannot find the production worker for the ground-truth probe");
    for (const auto* payload : {"smoke", "memory", "benchmark", "console-burst"}) {
        const hybrid::VmConfig config{"real", payload, 1048576, 60000, 0x1234};
        auto child = hybrid::detail::launch_worker(real_worker);
        const auto request = hybrid::wire::encode_config(config);
        hybrid::detail::write_frame(child->input.get(), hybrid::wire::Command::initialize, request,
                                    hybrid::wire::request_limit);
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
        auto read = [&] {
            auto frame = hybrid::detail::read_frame_until(child->output.get(), child->process.get(), deadline,
                                                          hybrid::wire::reply_limit);
            require(frame.has_value(), "The production worker did not reply");
            return hybrid::wire::decode_reply(frame->body);
        };
        (void)read(); // initialize
        hybrid::detail::write_frame(child->input.get(), hybrid::wire::Command::configure, request,
                                    hybrid::wire::request_limit);
        (void)read(); // configure
        hybrid::detail::write_frame(child->input.get(), hybrid::wire::Command::start, {},
                                    hybrid::wire::request_limit);
        const auto started = read();
        require(started.snapshot.state == hybrid::VmState::running, "The production guest did not start");
        hybrid::wire::Reply finished;
        for (int attempt = 0; attempt < 5000; ++attempt) {
            hybrid::detail::write_frame(child->input.get(), hybrid::wire::Command::inspect, {},
                                        hybrid::wire::request_limit);
            finished = read();
            if (finished.snapshot.state == hybrid::VmState::stopped ||
                finished.snapshot.state == hybrid::VmState::failed) { break; }
        }
        require(finished.snapshot.state == hybrid::VmState::stopped &&
                finished.snapshot.result.outcome == hybrid::Outcome::halted,
                std::string("The production guest did not halt cleanly: ") + payload);
        const auto& result = finished.snapshot.result;
        require(result.rip == hybrid::guest_code_gpa + hybrid::make_payload(payload, config.seed).code.size(),
                std::string("The production worker reported an unexpected halt RIP: ") + payload);
        std::cout << "REAL payload=" << payload << " rip=0x" << std::hex << result.rip << std::dec
                  << " memory_gpa=0x" << std::hex << result.memory_gpa << std::dec
                  << " memory_access=" << result.memory_access
                  << " exit_reason=" << result.exit_reason
                  << " exits=" << result.exits << " output=" << result.output.size() << "\n";
        require(result.memory_gpa == 0 && result.memory_access == 0,
                std::string("A clean guest halt reported a guest memory fault: ") + payload);
        require(result.rip >= 0x1000 && result.rip < 0x2000,
                std::string("A clean guest halt reported an instruction pointer outside the code page: ") + payload);
        hybrid::detail::write_frame(child->input.get(), hybrid::wire::Command::shutdown, {},
                                    hybrid::wire::request_limit);
        child->terminate();
    }
    std::cout << "PASS real worker halt ground truth: no memory fault, halt rip inside the code page\n";
}

void protocol_garbage_never_hangs() {
    const auto directory = sibling(L"adversarial_fixture.exe").parent_path();
    const auto real_worker = directory / L"hybrid_vmm.exe";
    require(std::filesystem::exists(real_worker), "Cannot find the production worker for the garbage probe");
    std::mt19937_64 random(0x5EED1234ULL);
    for (int iteration = 0; iteration < 60; ++iteration) {
        auto child = hybrid::detail::launch_worker(real_worker);
        const std::size_t length = 1 + (random() % 512);
        std::vector<std::uint8_t> garbage(length);
        for (auto& byte : garbage) { byte = static_cast<std::uint8_t>(random()); }
        DWORD written = 0;
        WriteFile(child->input.get(), garbage.data(), static_cast<DWORD>(garbage.size()), &written, nullptr);
        child->input.reset();
        const auto waited = WaitForSingleObject(child->process.get(), 8000);
        require(waited == WAIT_OBJECT_0, "The production worker did not exit on malformed input");
        DWORD code = 0;
        require(GetExitCodeProcess(child->process.get(), &code) != FALSE && code != 0,
                "The production worker accepted malformed input");
    }
    std::cout << "PASS 60 malformed worker inputs each produced a bounded non-zero exit\n";
}

void concurrent_control_is_serialized() {
    const auto fixture = sibling(L"adversarial_fixture.exe");
    const hybrid::VmConfig config{"adv-race", "smoke", 1048576, 2000, 7};
    select_mode(L"valid-halt");
    std::atomic<int> successes{0};
    std::atomic<int> failures{0};
    for (int iteration = 0; iteration < 12; ++iteration) {
        hybrid::WorkerVm worker(config, fixture);
        worker.configure(config);
        std::vector<std::thread> racers;
        racers.emplace_back([&] { try { worker.start(); } catch (const std::exception&) { ++failures; } });
        racers.emplace_back([&] { try { (void)worker.inspect(); } catch (const std::exception&) { ++failures; } });
        racers.emplace_back([&] {
            try {
                const auto snapshot = worker.wait();
                if (snapshot.state == hybrid::VmState::stopped && snapshot.result.outcome == hybrid::Outcome::halted) {
                    ++successes;
                } else { ++failures; }
            } catch (const std::exception&) { ++failures; }
        });
        for (auto& racer : racers) { racer.join(); }
        worker.shutdown();
    }
    SetEnvironmentVariableW(L"ATLAS_ADVERSARIAL_MODE", nullptr);
    std::cout << "RESOURCE concurrent control successes=" << successes.load()
              << " failures=" << failures.load() << "\n";
    require(successes.load() > 0, "Concurrent control never observed the valid guest completion");
}

void resource_and_orphan_convergence() {
    const auto names = std::vector<std::wstring>{L"hybrid_vmm.exe", L"adversarial_fixture.exe", L"worker_fixture.exe"};
    const auto orphans_before = count_processes(names);
    const auto before = resources();
    for (int iteration = 0; iteration < 40; ++iteration) {
        const hybrid::VmConfig config{"adv-cycle", "smoke", 1048576, 2000, 7};
        select_mode(L"valid-halt");
        {
            hybrid::WorkerVm worker(config, sibling(L"adversarial_fixture.exe"));
            worker.configure(config);
            worker.start();
            (void)worker.wait();
            worker.shutdown();
        }
        SetEnvironmentVariableW(L"ATLAS_ADVERSARIAL_MODE", nullptr);
    }
    // Give the terminated children a moment to be reaped by the OS.
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    const auto orphans_after = count_processes(names);
    const auto after = resources();
    std::cout << "RESOURCE cycles=40 handles=" << before.handles << " -> " << after.handles
              << " private_bytes=" << before.private_bytes << " -> " << after.private_bytes
              << " atlas_processes=" << orphans_before << " -> " << orphans_after << "\n";
    require(orphans_after <= orphans_before + 1, "Adversarial worker cycles left orphan worker processes");
    require(after.handles <= before.handles + 4, "Adversarial worker cycles leaked supervisor handles");
    require(after.private_bytes <= before.private_bytes + 8 * 1024 * 1024,
            "Adversarial worker cycles grew supervisor private memory beyond tolerance");
}
} // namespace

int main(int argc, char** argv) {
    try {
        const std::string scenario = argc == 2 ? argv[1] : "all";
        if (scenario == "all" || scenario == "success") { false_success_matrix(); }
        if (scenario == "all" || scenario == "fault") { forged_guest_fault_fields(); }
        if (scenario == "all" || scenario == "realhalt") { real_worker_halt_fields(); }
        if (scenario == "all" || scenario == "garbage") { protocol_garbage_never_hangs(); }
        if (scenario == "all" || scenario == "race") { concurrent_control_is_serialized(); }
        if (scenario == "all" || scenario == "resources") { resource_and_orphan_convergence(); }
        std::cout << "PASS adversarial supervisor suite\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL adversarial: " << error.what() << "\n";
        return 1;
    }
}
