#pragma once

#include "hybrid/vm.hpp"

#include <filesystem>

namespace hybrid {
struct WorkerMetrics {
    std::uint32_t pid = 0;
    std::uint32_t handles = 0;
    std::uint64_t private_bytes = 0;
    std::uint64_t working_set = 0;
    bool alive = false;
};

class WorkerVm {
public:
    explicit WorkerVm(VmConfig config, std::filesystem::path executable = {});
    ~WorkerVm();
    WorkerVm(const WorkerVm&) = delete;
    WorkerVm& operator=(const WorkerVm&) = delete;
    void configure(const VmConfig& config);
    void start();
    void stop();
    VmSnapshot inspect() const;
    VmSnapshot wait() const;
    VmSnapshot shutdown();
    std::uint32_t process_id() const;
    WorkerMetrics metrics() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

int worker_main();
} // namespace hybrid
