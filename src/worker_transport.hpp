#pragma once
#include "hybrid/wire.hpp"

#include <chrono>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <utility>

namespace hybrid::detail {
enum class ProcessState { not_created, terminated, running, unknown };
struct ProcessObservation {
    ProcessState state = ProcessState::unknown;
    DWORD wait_result = WAIT_FAILED;
    DWORD error = 0;
};
struct CleanupResult {
    ProcessObservation before, after;
    bool request_attempted = false;
    bool request_succeeded = false;
    DWORD request_error = 0;
    bool used_job = false;
    bool fallback_attempted = false;
    bool fallback_succeeded = false;
    DWORD fallback_error = 0;
    bool confirmed_terminated() const {
        return after.state == ProcessState::terminated || after.state == ProcessState::not_created;
    }
};
// Narrow API seam for deterministic cleanup tests; production uses Win32 defaults.
struct CleanupApi {
    DWORD (WINAPI* wait)(HANDLE, DWORD) = ::WaitForSingleObject;
    BOOL (WINAPI* terminate_process)(HANDLE, UINT) = ::TerminateProcess;
    BOOL (WINAPI* terminate_job)(HANDLE, UINT) = ::TerminateJobObject;
    DWORD (WINAPI* last_error)() = ::GetLastError;
};
ProcessObservation observe_process(HANDLE process, DWORD timeout, const CleanupApi& api = {}) noexcept;
CleanupResult cleanup_process(HANDLE process, HANDLE job, bool job_verified, const CleanupApi& api = {}) noexcept;
std::string cleanup_diagnostic(const CleanupResult& result);
std::string launch_failure_diagnostic(std::string_view cause, const CleanupResult& result);

class Handle {
public:
    Handle() = default;
    explicit Handle(HANDLE handle) : handle_(handle) {}
    ~Handle();
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
    Handle(Handle&& other) noexcept : handle_(std::exchange(other.handle_, nullptr)) {}
    Handle& operator=(Handle&& other) noexcept;
    HANDLE get() const { return handle_; }
    void reset(HANDLE handle = nullptr) noexcept;
    explicit operator bool() const { return handle_ && handle_ != INVALID_HANDLE_VALUE; }
private:
    HANDLE handle_ = nullptr;
};

struct ChildProcess {
    Handle process, job, input, output;
    DWORD pid = 0;
    bool job_verified = false;
    CleanupResult last_cleanup;
    ~ChildProcess();
    bool alive() const noexcept;
    bool terminate() noexcept;
};

using BeforeWorkerResume = void (*)(HANDLE process);
void verify_job_and_resume_worker(HANDLE job, HANDLE process, HANDLE thread,
                                  BeforeWorkerResume before_resume = nullptr);
std::unique_ptr<ChildProcess> launch_worker(
    std::filesystem::path executable, BeforeWorkerResume before_resume = nullptr);
void win_check(BOOL success, const char* operation);
struct Frame { wire::Command command; wire::Bytes body; };
void write_frame(HANDLE output, wire::Command command, std::span<const std::uint8_t> body, std::uint32_t limit);
std::optional<Frame> read_frame(HANDLE input, std::uint32_t limit);
std::optional<Frame> read_frame_until(HANDLE input, HANDLE process,
                                      std::chrono::steady_clock::time_point deadline,
                                      std::uint32_t limit);
} // namespace hybrid::detail
