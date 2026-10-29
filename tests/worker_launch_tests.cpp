#include "worker_transport.hpp"

#include <array>
#include <cstdint>
#include <iostream>
#include <stdexcept>
#include <string_view>
#include <vector>

namespace {
void require(bool condition, const char* message) {
    if (!condition) { throw std::runtime_error(message); }
}

DWORD WINAPI finished_thread(void*) { return 0; }

struct SimulatedCleanup {
    std::array<DWORD, 3> waits{WAIT_OBJECT_0, WAIT_OBJECT_0, WAIT_OBJECT_0};
    std::array<DWORD, 3> wait_errors{};
    std::array<DWORD, 3> timeouts{};
    std::size_t wait_calls = 0;
    DWORD last_error = 0;
    DWORD request_error = 0;
    BOOL request_result = TRUE;
    int process_requests = 0;
    int job_requests = 0;
    HANDLE waited_process = nullptr;
} simulated;

DWORD WINAPI simulated_wait(HANDLE process, DWORD timeout) {
    simulated.waited_process = process;
    const auto index = simulated.wait_calls++;
    if (index >= simulated.waits.size()) { simulated.last_error = ERROR_INVALID_PARAMETER; return WAIT_FAILED; }
    simulated.timeouts[index] = timeout;
    simulated.last_error = simulated.wait_errors[index];
    return simulated.waits[index];
}
BOOL WINAPI simulated_terminate_process(HANDLE, UINT) {
    ++simulated.process_requests;
    simulated.last_error = simulated.request_error;
    return simulated.request_result;
}
BOOL WINAPI simulated_terminate_job(HANDLE, UINT) {
    ++simulated.job_requests;
    simulated.last_error = simulated.request_error;
    return simulated.request_result;
}
DWORD WINAPI simulated_last_error() { return simulated.last_error; }

void cleanup_state_tests() {
    const hybrid::detail::CleanupApi api{simulated_wait, simulated_terminate_process,
                                          simulated_terminate_job, simulated_last_error};
    const auto process = reinterpret_cast<HANDLE>(static_cast<std::uintptr_t>(0x1234));
    const auto job = reinterpret_cast<HANDLE>(static_cast<std::uintptr_t>(0x5678));
    using hybrid::detail::ProcessState;

    simulated = {};
    auto result = hybrid::detail::cleanup_process(process, job, false, api);
    require(result.confirmed_terminated() && result.before.state == ProcessState::terminated &&
            !result.request_attempted && simulated.wait_calls == 1,
            "Already-terminated process prompted a termination request");

    simulated = {};
    simulated.waits = {WAIT_TIMEOUT, WAIT_OBJECT_0};
    result = hybrid::detail::cleanup_process(process, job, false, api);
    require(result.confirmed_terminated() && result.request_attempted && result.request_succeeded &&
            simulated.process_requests == 1 && simulated.job_requests == 0 &&
            simulated.waited_process == process && simulated.timeouts[0] == 0 && simulated.timeouts[1] == 5000,
            "Process termination did not perform a bounded wait on the owned process");

    simulated = {};
    simulated.waits = {WAIT_FAILED, WAIT_FAILED};
    simulated.wait_errors = {ERROR_INVALID_HANDLE, ERROR_ACCESS_DENIED};
    result = hybrid::detail::cleanup_process(process, job, false, api);
    require(!result.confirmed_terminated() && result.before.state == ProcessState::unknown &&
            result.before.error == ERROR_INVALID_HANDLE && result.after.error == ERROR_ACCESS_DENIED &&
            simulated.process_requests == 1 && simulated.wait_calls == 2,
            "Failed process observations became successful cleanup");

    simulated = {};
    result = hybrid::detail::cleanup_process(INVALID_HANDLE_VALUE, job, false, api);
    require(!result.confirmed_terminated() && result.before.error == ERROR_INVALID_HANDLE &&
            !result.request_attempted && simulated.process_requests == 0 && simulated.wait_calls == 0,
            "Invalid process handle was mistaken for a terminated child or used as a termination target");

    simulated = {};
    simulated.waits = {WAIT_TIMEOUT, WAIT_OBJECT_0};
    simulated.request_result = FALSE;
    simulated.request_error = ERROR_ACCESS_DENIED;
    result = hybrid::detail::cleanup_process(process, job, false, api);
    const auto diagnostic = hybrid::detail::launch_failure_diagnostic("Worker is not in its assigned job", result);
    require(result.confirmed_terminated() && !result.request_succeeded &&
            result.request_error == ERROR_ACCESS_DENIED && simulated.wait_calls == 2 &&
            diagnostic.find("Worker is not in its assigned job") != std::string::npos &&
            diagnostic.find("request_error=5") != std::string::npos &&
            diagnostic.find("confirmed_terminated=1") != std::string::npos,
            "Failed termination request lost its error or later observed exit");

    simulated = {};
    simulated.waits = {WAIT_TIMEOUT, WAIT_TIMEOUT};
    simulated.request_result = FALSE;
    simulated.request_error = ERROR_ACCESS_DENIED;
    result = hybrid::detail::cleanup_process(process, job, true, api);
    require(result.confirmed_terminated() && simulated.job_requests == 1 &&
            simulated.process_requests == 1 && simulated.wait_calls == 3 &&
            result.fallback_attempted && !result.fallback_succeeded &&
            result.fallback_error == ERROR_ACCESS_DENIED &&
            hybrid::detail::cleanup_diagnostic(result).find("request_error=5") != std::string::npos,
            "Failed job termination did not fall back to the exact child process");

    simulated = {};
    simulated.waits = {WAIT_TIMEOUT, WAIT_TIMEOUT, WAIT_TIMEOUT};
    simulated.request_result = FALSE;
    simulated.request_error = ERROR_ACCESS_DENIED;
    result = hybrid::detail::cleanup_process(process, job, true, api);
    require(!result.confirmed_terminated() && result.after.state == ProcessState::running &&
            simulated.job_requests == 1 && simulated.process_requests == 1 && simulated.wait_calls == 3 &&
            hybrid::detail::cleanup_diagnostic(result).find("confirmed_terminated=0") != std::string::npos,
            "Unresolved job and process termination was reported as cleanup success");
}

void rejected_launch_stays_suspended(bool configure_limit) {
    hybrid::detail::Handle job(CreateJobObjectW(nullptr, nullptr));
    require(static_cast<bool>(job), "Cannot create verification job");
    if (configure_limit) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        require(SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits)) != FALSE,
                "Cannot configure verification job");
    }
    DWORD thread_id = 0;
    hybrid::detail::Handle thread(CreateThread(nullptr, 0, finished_thread, nullptr, CREATE_SUSPENDED, &thread_id));
    require(static_cast<bool>(thread), "Cannot create suspended verification thread");
    bool rejected = false;
    try {
        hybrid::detail::verify_job_and_resume_worker(job.get(), GetCurrentProcess(), thread.get());
    } catch (const std::runtime_error& error) {
        const std::string_view message(error.what());
        rejected = message.find(configure_limit ? "assigned job" : "kill-on-close") != std::string_view::npos;
    }
    const auto previous_count = ResumeThread(thread.get());
    require(previous_count != static_cast<DWORD>(-1), "Cannot release verification thread");
    require(WaitForSingleObject(thread.get(), 5000) == WAIT_OBJECT_0, "Verification thread did not finish");
    require(rejected && previous_count == 1, "Rejected job verification resumed a worker thread");
}

void real_launch_has_owned_job() {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate launch test executable");
    auto child = hybrid::detail::launch_worker(std::wstring(module.data(), length));
    BOOL member = FALSE;
    const bool member_queried = IsProcessInJob(child->process.get(), child->job.get(), &member) != FALSE;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    const bool limits_queried = QueryInformationJobObject(child->job.get(), JobObjectExtendedLimitInformation,
                                                          &limits, sizeof(limits), nullptr) != FALSE;
    const auto job_value = reinterpret_cast<std::uintptr_t>(child->job.get());
    DWORD transferred = 0;
    const bool sent = WriteFile(child->input.get(), &job_value, sizeof(job_value), &transferred, nullptr) != FALSE &&
                      transferred == sizeof(job_value);
    char inherited_job = '?';
    bool replied = false;
    const auto response_deadline = GetTickCount64() + 3000;
    while (sent && GetTickCount64() < response_deadline) {
        DWORD available = 0;
        if (!PeekNamedPipe(child->output.get(), nullptr, 0, nullptr, &available, nullptr)) { break; }
        if (available != 0) {
            replied = ReadFile(child->output.get(), &inherited_job, 1, &transferred, nullptr) != FALSE && transferred == 1;
            break;
        }
        Sleep(1);
    }
    const auto exited = WaitForSingleObject(child->process.get(), 5000) == WAIT_OBJECT_0;
    DWORD exit_code = 0;
    const bool exit_queried = exited && GetExitCodeProcess(child->process.get(), &exit_code) != FALSE;
    const bool already_exited_cleanup = exited && child->terminate() && !child->last_cleanup.request_attempted;
    require(member_queried && member && limits_queried &&
            (limits.BasicLimitInformation.LimitFlags & JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE) != 0 &&
            sent && replied && inherited_job == 'N' && exited && exit_queried && exit_code == 0 &&
            already_exited_cleanup,
            "Real worker launch lacked verified membership, limit, handle isolation, or clean exit");
}

void failed_creation_is_not_admitted() {
    bool rejected = false;
    try {
        (void)hybrid::detail::launch_worker(L"nonexistent-atlas-worker-launch-fixture.exe");
    } catch (const hybrid::ApiError& error) {
        rejected = error.operation == "CreateProcess(worker)";
    }
    require(rejected, "Failed process creation was admitted as a worker");
}

hybrid::detail::Handle injected_child_process;
void fail_after_process_creation(HANDLE process) {
    HANDLE duplicate = nullptr;
    require(DuplicateHandle(GetCurrentProcess(), process, GetCurrentProcess(), &duplicate,
                            0, FALSE, DUPLICATE_SAME_ACCESS) != FALSE,
            "Cannot retain injected child process handle");
    injected_child_process.reset(duplicate);
    require(WaitForSingleObject(process, 0) == WAIT_TIMEOUT,
            "Post-creation fixture child was not suspended");
    throw std::runtime_error("Injected post-creation verification failure");
}

void failed_verification_terminates_real_child() {
    std::vector<wchar_t> module(32768);
    const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    require(length > 0 && length < module.size(), "Cannot locate launch test executable");
    bool rejected_with_cleanup = false;
    try {
        (void)hybrid::detail::launch_worker(std::wstring(module.data(), length), fail_after_process_creation);
    } catch (const std::runtime_error& error) {
        const std::string_view message(error.what());
        rejected_with_cleanup = message.find("Injected post-creation verification failure") != std::string_view::npos &&
                                message.find("confirmed_terminated=1") != std::string_view::npos;
    }
    require(rejected_with_cleanup && static_cast<bool>(injected_child_process) &&
            WaitForSingleObject(injected_child_process.get(), 0) == WAIT_OBJECT_0,
            "Post-creation failure admitted or left the exact child alive");
}
} // namespace

int main(int argc, char** argv) {
    if (argc == 2 && std::string_view(argv[1]) == "--worker") {
        const auto input = GetStdHandle(STD_INPUT_HANDLE);
        const auto deadline = GetTickCount64() + 3000;
        DWORD available = 0;
        while (GetTickCount64() < deadline) {
            if (!PeekNamedPipe(input, nullptr, 0, nullptr, &available, nullptr)) { return 2; }
            if (available >= sizeof(std::uintptr_t)) { break; }
            Sleep(1);
        }
        if (available < sizeof(std::uintptr_t)) { return 2; }
        std::uintptr_t job_value = 0;
        DWORD transferred = 0;
        if (!ReadFile(input, &job_value, sizeof(job_value), &transferred, nullptr) || transferred != sizeof(job_value)) {
            return 2;
        }
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        const bool inherited = QueryInformationJobObject(reinterpret_cast<HANDLE>(job_value),
                                                          JobObjectExtendedLimitInformation,
                                                          &limits, sizeof(limits), nullptr) != FALSE;
        const char answer = inherited ? 'Y' : 'N';
        if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), &answer, 1, &transferred, nullptr) || transferred != 1) {
            return 2;
        }
        return 0;
    }
    try {
        cleanup_state_tests();
        rejected_launch_stays_suspended(false);
        rejected_launch_stays_suspended(true);
        real_launch_has_owned_job();
        failed_creation_is_not_admitted();
        failed_verification_terminates_real_child();
        std::cout << "PASS creation-time worker job assignment and pre-resume verification\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL " << error.what() << '\n';
        return 1;
    }
}
