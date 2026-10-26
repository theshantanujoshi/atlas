#pragma once
#include "hybrid/wire.hpp"

#include <chrono>
#include <filesystem>
#include <optional>
#include <utility>

namespace hybrid::detail {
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
    bool assigned = false;
    ~ChildProcess();
    bool alive() const noexcept;
    bool terminate() noexcept;
};

std::unique_ptr<ChildProcess> launch_worker(std::filesystem::path executable);
void win_check(BOOL success, const char* operation);
struct Frame { wire::Command command; wire::Bytes body; };
void write_frame(HANDLE output, wire::Command command, std::span<const std::uint8_t> body, std::uint32_t limit);
std::optional<Frame> read_frame(HANDLE input, std::uint32_t limit);
std::optional<Frame> read_frame_until(HANDLE input, HANDLE process,
                                      std::chrono::steady_clock::time_point deadline,
                                      std::uint32_t limit);
} // namespace hybrid::detail
