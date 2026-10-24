#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

namespace hybrid {

struct VmConfig {
    std::string name;
    std::string payload = "smoke";
    std::uint64_t ram_bytes = 1024 * 1024;
    std::uint32_t deadline_ms = 2000;
    std::uint32_t seed = 0;
};

// These functions throw std::invalid_argument for invalid input.
// Names: 1..32 ASCII letters/digits/_/./-, starting with a letter or digit.
// RAM: page-aligned, 64 KiB..16 MiB. Deadline: 1..60000 milliseconds.
void validate_config(const VmConfig& config);

// Check admission of one additional VM: at most 8 live VMs, 128 MiB in total.
void validate_budget(std::size_t count, std::uint64_t committed, std::uint64_t requested);

// A nonempty [gpa, gpa+size) must fit capacity without unsigned overflow.
void validate_range(std::uint64_t gpa, std::uint64_t size, std::uint64_t capacity);

} // namespace hybrid
