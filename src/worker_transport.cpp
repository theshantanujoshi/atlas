#include "worker_transport.hpp"

#include <array>
#include <cstdio>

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

bool ChildProcess::alive() const noexcept {
    return process && WaitForSingleObject(process.get(), 0) == WAIT_TIMEOUT;
}
bool ChildProcess::terminate() noexcept {
    if (!alive()) { return true; }
    // The process handle comes only from our successful CreateProcess call.
    // Before job assignment, the child remains suspended and is still owned.
    if (assigned) { TerminateJobObject(job.get(), 1); }
    else { TerminateProcess(process.get(), 1); }
    return WaitForSingleObject(process.get(), 5000) == WAIT_OBJECT_0;
}
ChildProcess::~ChildProcess() {
    if (!terminate()) { std::fputs("Owned worker did not terminate within the cleanup deadline\n", stderr); }
}

namespace {
struct AttributeList {
    std::vector<std::byte> storage;
    LPPROC_THREAD_ATTRIBUTE_LIST value = nullptr;
    AttributeList() {
        SIZE_T size = 0;
        InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
        if (size == 0) { win_check(FALSE, "InitializeProcThreadAttributeList(size)"); }
        storage.resize(size);
        value = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
        if (!InitializeProcThreadAttributeList(value, 1, 0, &size)) {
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
    std::size_t position = 0;
    while (position < bytes.size()) {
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
            continue;
        }
        const auto process_state = WaitForSingleObject(process, 0);
        if (process_state == WAIT_FAILED) { win_check(FALSE, "WaitForSingleObject(worker)"); }
        if (process_state == WAIT_OBJECT_0) {
            if (position == 0 && clean_eof) { return false; }
            throw std::runtime_error("Truncated or closed worker pipe");
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            throw std::runtime_error("Worker control transaction timed out");
        }
        Sleep(1);
    }
    return true;
}
} // namespace

std::unique_ptr<ChildProcess> launch_worker(std::filesystem::path executable) {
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

    AttributeList attributes;
    std::array<HANDLE, 3> inherited{child_input.get(), child_output.get(), child_error.get()};
    win_check(UpdateProcThreadAttribute(attributes.value, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                       inherited.data(), sizeof(inherited), nullptr, nullptr), "UpdateProcThreadAttribute(handles)");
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
    win_check(AssignProcessToJobObject(child->job.get(), child->process.get()), "AssignProcessToJobObject");
    child->assigned = true;
    if (ResumeThread(main_thread.get()) == static_cast<DWORD>(-1)) { win_check(FALSE, "ResumeThread(worker)"); }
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
