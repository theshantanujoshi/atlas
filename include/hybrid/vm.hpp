#pragma once

#include "hybrid/backend.hpp"

#include <memory>

namespace hybrid {
enum class VmState { created, ready, running, stopping, stopped, failed };
const char* state_name(VmState state);
struct VmSnapshot {
    VmConfig config;
    VmState state = VmState::created;
    RunResult result;
    std::uint32_t worker_pid = 0; // Supervisor-owned metadata, never a guest pointer/handle.
};

class Vm {
public:
    explicit Vm(VmConfig config, WhpApi api = {});
    ~Vm();
    Vm(const Vm&) = delete;
    Vm& operator=(const Vm&) = delete;

    void configure(const VmConfig& config);
    void start();
    void stop();
    VmSnapshot inspect() const;
    VmSnapshot wait() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace hybrid
