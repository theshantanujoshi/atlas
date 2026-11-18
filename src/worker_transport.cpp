#include "worker_transport.hpp"

#include <array>
#include <cstdio>
#include <sstream>

namespace hybrid::detail {
void win_check(BOOL success, const char* operation) {
    if (!success) {
        const auto error = GetLastError();
        throw ApiError(operation, HRESULT_FROM_WIN32(error ? error : ERROR_GEN_FAILURE));
    }
}

Handle::~Handle() { reset(); }
Handle& Handle::operator=(Handle&& other) noexcept {
    if (this != &other) { reset(std::exchange(other.handle_, nullptr)); }
    return *this;
}
void Handle::reset(HANDLE handle) noexcept {
    if (*this && !CloseHandle(handle_)) { std::fprintf(stderr, "Worker CloseHandle failed: %lu\n", GetLastError()); }
    handle_ = handle;
}

ProcessObservation observe_process(HANDLE process, DWORD timeout, const CleanupApi& api) noexcept {
    if (!process) { return {ProcessState::not_created, WAIT_OBJECT_0, 0}; }
    if (process == INVALID_HANDLE_VALUE) { return {ProcessState::unknown, WAIT_FAILED, ERROR_INVALID_HANDLE}; }
    const auto wait = api.wait(process, timeout);
    if (wait == WAIT_OBJECT_0) { return {ProcessState::terminated, wait, 0}; }
    if (wait == WAIT_TIMEOUT) { return {ProcessState::running, wait, 0}; }
    return {ProcessState::unknown, wait, wait == WAIT_FAILED ? api.last_error() : 0};
}
CleanupResult cleanup_process(HANDLE process, HANDLE job, bool job_verified, const CleanupApi& api) noexcept {
    CleanupResult result;
    result.before = observe_process(process, 0, api);
    result.after = result.before;
    if (result.before.state == ProcessState::not_created || result.before.state == ProcessState::terminated ||
        process == INVALID_HANDLE_VALUE) {
        return result;
    }
    // An unobservable process may still be running. Request termination and
    // wait on its exact process handle even when the request itself fails.
    result.request_attempted = true;
    result.used_job = job_verified;
    result.request_succeeded = (job_verified ? api.terminate_job(job, 1) : api.terminate_process(process, 1)) != FALSE;
    if (!result.request_succeeded) { result.request_error = api.last_error(); }
    result.after = observe_process(process, 5000, api);
    if (job_verified && !result.confirmed_terminated()) {
        // A failed job request or unconfirmed job exit must not leave an
        // observable child running when its exact process handle is available.
        result.fallback_attempted = true;
        result.fallback_succeeded = api.terminate_process(process, 1) != FALSE;
        if (!result.fallback_succeeded) { result.fallback_error = api.last_error(); }
        result.after = observe_process(process, 5000, api);
    }
    return result;
}
std::string cleanup_diagnostic(const CleanupResult& result) {
    std::ostringstream stream;
    stream << "initial_wait=" << result.before.wait_result << " initial_error=" << result.before.error
           << " termination=" << (result.request_attempted ? (result.used_job ? "job" : "process") : "not_needed")
           << " request_succeeded=" << result.request_succeeded << " request_error=" << result.request_error
           << " fallback_attempted=" << result.fallback_attempted
           << " fallback_succeeded=" << result.fallback_succeeded
           << " fallback_error=" << result.fallback_error
           << " final_wait=" << result.after.wait_result << " final_error=" << result.after.error
           << " confirmed_terminated=" << result.confirmed_terminated();
    return stream.str();
}
std::string launch_failure_diagnostic(std::string_view cause, const CleanupResult& result) {
    return std::string(cause) + "; worker cleanup: " + cleanup_diagnostic(result);
}
bool ChildProcess::alive() const noexcept {
    const auto state = observe_process(process.get(), 0).state;
    return state != ProcessState::not_created && state != ProcessState::terminated;
}
bool ChildProcess::terminate() noexcept {
    // Before launch verification, terminate only the exact child process;
    // afterward its verified job is the cleanup target.
    last_cleanup = cleanup_process(process.get(), job.get(), job_verified);
    return last_cleanup.confirmed_terminated();
}
ChildProcess::~ChildProcess() {
    if (!terminate()) {
        std::fprintf(stderr,
                     "Owned worker cleanup unresolved: pid=%lu request_error=%lu fallback_attempted=%u "
                     "fallback_error=%lu final_wait=%lu final_error=%lu\n",
                     pid, last_cleanup.request_error, last_cleanup.fallback_attempted,
                     last_cleanup.fallback_error, last_cleanup.after.wait_result, last_cleanup.after.error);
    }
}

namespace {
struct AttributeList {
    std::vector<std::byte> storage;
    LPPROC_THREAD_ATTRIBUTE_LIST value = nullptr;
    AttributeList() {
        SIZE_T size = 0;
        InitializeProcThreadAttributeList(nullptr, 2, 0, &size);
        if (size == 0) { win_check(FALSE, "InitializeProcThreadAttributeList(size)"); }
        storage.resize(size);
        value = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
        if (!InitializeProcThreadAttributeList(value, 2, 0, &size)) {
            value = nullptr;
            win_check(FALSE, "InitializeProcThreadAttributeList");
        }
    }
    ~AttributeList() { if (value) { DeleteProcThreadAttributeList(value); } }
};

void pipe(Handle& reader, Handle& writer) {
    SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
    HANDLE read = nullptr, write = nullptr;
    win_check(CreatePipe(&read, &write, &attributes, 65536), "CreatePipe");
    reader.reset(read); writer.reset(write);
}

bool read_exact(HANDLE input, std::span<std::uint8_t> bytes, bool clean_eof) {
    std::size_t position = 0;
    while (position < bytes.size()) {
        DWORD count = 0;
        const BOOL success = ReadFile(input, bytes.data() + position, static_cast<DWORD>(bytes.size() - position), &count, nullptr);
        if (!success || count == 0) {
            if (position == 0 && clean_eof && (success || GetLastError() == ERROR_BROKEN_PIPE)) { return false; }
            if (!success && GetLastError() != ERROR_BROKEN_PIPE) { win_check(FALSE, "ReadFile(worker pipe)"); }
            throw std::runtime_error("Truncated or closed worker pipe");
        }
        position += count;
    }
    return true;
}

bool read_exact_until(HANDLE input, HANDLE process, std::span<std::uint8_t> bytes,
                      bool clean_eof, std::chrono::steady_clock::time_point deadline) {
    // A one-millisecond Sleep can take a full system timer tick (about 16 ms).
    // Reuse a high-resolution kernel timer on this reader thread so a ready
    // worker reply is not delayed by that tick. Older Windows builds retain
    // the original polling behavior if this timer is unavailable.
    thread_local Handle poll_timer(CreateWaitableTimerExW(
        nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_MODIFY_STATE | SYNCHRONIZE));
    std::size_t position = 0;
    while (position < bytes.size()) {
        if (std::chrono::steady_clock::now() >= deadline) {
            throw std::runtime_error("Worker control transaction timed out");
        }
        DWORD available = 0;
        if (!PeekNamedPipe(input, nullptr, 0, nullptr, &available, nullptr)) {
            if (position == 0 && clean_eof && GetLastError() == ERROR_BROKEN_PIPE) { return false; }
            if (GetLastError() != ERROR_BROKEN_PIPE) { win_check(FALSE, "PeekNamedPipe(worker pipe)"); }
            throw std::runtime_error("Truncated or closed worker pipe");
        }
        if (available != 0) {
            DWORD count = 0;
            const auto requested = static_cast<DWORD>((std::min)(bytes.size() - position,
                                                                  static_cast<std::size_t>(available)));
            const BOOL success = ReadFile(input, bytes.data() + position, requested, &count, nullptr);
            if (!success || count == 0) {
                if (position == 0 && clean_eof && (!success && GetLastError() == ERROR_BROKEN_PIPE)) { return false; }
                if (!success && GetLastError() != ERROR_BROKEN_PIPE) { win_check(FALSE, "ReadFile(worker pipe)"); }
                throw std::runtime_error("Truncated or closed worker pipe");
            }
            position += count;
            if (std::chrono::steady_clock::now() >= deadline) {
                throw std::runtime_error("Worker control transaction timed out");
            }
            continue;
        }
        const auto process_state = WaitForSingleObject(process, 0);
        if (process_state == WAIT_FAILED) { win_check(FALSE, "WaitForSingleObject(worker)"); }
        if (process_state == WAIT_OBJECT_0) {
            // The worker may have written its final frame after the peek above
            // and then exited (as on shutdown). Drain buffered bytes first.
            if (PeekNamedPipe(input, nullptr, 0, nullptr, &available, nullptr) && available != 0) { continue; }
            if (position == 0 && clean_eof) { return false; }
            throw std::runtime_error("Truncated or closed worker pipe");
        }
        LARGE_INTEGER due_time{};
        due_time.QuadPart = -10'000; // Relative one millisecond in 100 ns units.
        if (poll_timer && SetWaitableTimer(poll_timer.get(), &due_time, 0, nullptr, nullptr, FALSE)) {
            if (WaitForSingleObject(poll_timer.get(), 2) == WAIT_OBJECT_0) { continue; }
            poll_timer.reset();
        }
        Sleep(1);
    }
    return true;
}
} // namespace

void verify_job_and_resume_worker(HANDLE job, HANDLE process, HANDLE thread,
                                  BeforeWorkerResume before_resume) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    win_check(QueryInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof(limits), nullptr),
              "QueryInformationJobObject(worker limits)");
    if ((limits.BasicLimitInformation.LimitFlags & JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE) == 0) {
        throw std::runtime_error("Worker job lacks kill-on-close");
    }
    BOOL member = FALSE;
    win_check(IsProcessInJob(process, job, &member), "IsProcessInJob(worker job)");
    if (!member) { throw std::runtime_error("Worker is not in its assigned job"); }
    if (before_resume) { before_resume(process); }
    if (ResumeThread(thread) == static_cast<DWORD>(-1)) { win_check(FALSE, "ResumeThread(worker)"); }
}

std::unique_ptr<ChildProcess> launch_worker(std::filesystem::path executable, BeforeWorkerResume before_resume) {
    if (executable.empty()) {
        std::vector<wchar_t> module(32768);
        const auto length = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
        if (length == 0 || length == module.size()) { throw std::runtime_error("Cannot resolve worker executable path"); }
        executable = std::filesystem::path(std::wstring(module.data(), length)).parent_path() / L"hybrid_vmm.exe";
    }
    executable = std::filesystem::absolute(executable);
    auto child = std::make_unique<ChildProcess>();
    Handle child_input, child_output, child_error;
    pipe(child_input, child->input);
    pipe(child->output, child_output);
    win_check(SetHandleInformation(child->input.get(), HANDLE_FLAG_INHERIT, 0), "SetHandleInformation(parent input)");
    win_check(SetHandleInformation(child->output.get(), HANDLE_FLAG_INHERIT, 0), "SetHandleInformation(parent output)");
    HANDLE error_handle = nullptr;
    const auto standard_error = GetStdHandle(STD_ERROR_HANDLE);
    if (standard_error && standard_error != INVALID_HANDLE_VALUE) {
        win_check(DuplicateHandle(GetCurrentProcess(), standard_error, GetCurrentProcess(), &error_handle,
                                  0, TRUE, DUPLICATE_SAME_ACCESS), "DuplicateHandle(worker stderr)");
        child_error.reset(error_handle);
    } else {
        SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
        child_error.reset(CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                     &attributes, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
        if (!child_error) { win_check(FALSE, "CreateFile(worker stderr)"); }
    }

    child->job.reset(CreateJobObjectW(nullptr, nullptr));
    win_check(static_cast<bool>(child->job), "CreateJobObject");
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    win_check(SetInformationJobObject(child->job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits)),
              "SetInformationJobObject");

    // Attribute values must outlive the list. The job handle is used for
    // creation-time assignment but is deliberately absent from inherited.
    HANDLE job_handle = child->job.get();
    std::array<HANDLE, 3> inherited{child_input.get(), child_output.get(), child_error.get()};
    AttributeList attributes;
    win_check(UpdateProcThreadAttribute(attributes.value, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                       inherited.data(), sizeof(inherited), nullptr, nullptr), "UpdateProcThreadAttribute(handles)");
    win_check(UpdateProcThreadAttribute(attributes.value, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST,
                                       &job_handle, sizeof(job_handle), nullptr, nullptr), "UpdateProcThreadAttribute(job)");
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = child_input.get();
    startup.StartupInfo.hStdOutput = child_output.get();
    startup.StartupInfo.hStdError = child_error.get();
    startup.lpAttributeList = attributes.value;
    PROCESS_INFORMATION info{};
    std::wstring command = L"\"" + executable.wstring() + L"\" --worker";
    win_check(CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr, TRUE,
                            EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | CREATE_NO_WINDOW,
                            nullptr, nullptr, &startup.StartupInfo, &info), "CreateProcess(worker)");
    child->process.reset(info.hProcess);
    Handle main_thread(info.hThread);
    child->pid = info.dwProcessId;
    try { verify_job_and_resume_worker(child->job.get(), child->process.get(), main_thread.get(), before_resume); }
    catch (const std::exception& error) {
        const std::string launch_error = error.what();
        child->terminate();
        throw std::runtime_error(launch_failure_diagnostic(launch_error, child->last_cleanup));
    }
    child->job_verified = true;
    return child;
}

void write_frame(HANDLE output, wire::Command command, std::span<const std::uint8_t> body, std::uint32_t limit) {
    if (body.size() > limit) { throw std::invalid_argument("Worker frame exceeds its bound"); }
    auto bytes = wire::encode_header(command, static_cast<std::uint32_t>(body.size()), limit);
    bytes.insert(bytes.end(), body.begin(), body.end());
    std::size_t position = 0;
    while (position < bytes.size()) {
        DWORD count = 0;
        win_check(WriteFile(output, bytes.data() + position, static_cast<DWORD>(bytes.size() - position), &count, nullptr),
                  "WriteFile(worker pipe)");
        if (count == 0) { throw std::runtime_error("Worker pipe made no write progress"); }
        position += count;
    }
}

std::optional<Frame> read_frame(HANDLE input, std::uint32_t limit) {
    wire::Bytes header(wire::header_size);
    if (!read_exact(input, header, true)) { return std::nullopt; }
    const auto parsed = wire::decode_header(header, limit);
    Frame frame{parsed.command, wire::Bytes(parsed.body_size)};
    read_exact(input, frame.body, false);
    return frame;
}

std::optional<Frame> read_frame_until(HANDLE input, HANDLE process,
                                      std::chrono::steady_clock::time_point deadline,
                                      std::uint32_t limit) {
    wire::Bytes header(wire::header_size);
    if (!read_exact_until(input, process, header, true, deadline)) { return std::nullopt; }
    const auto parsed = wire::decode_header(header, limit);
    Frame frame{parsed.command, wire::Bytes(parsed.body_size)};
    read_exact_until(input, process, frame.body, false, deadline);
    return frame;
}
} // namespace hybrid::detail
