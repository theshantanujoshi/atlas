#include "hybrid/config.hpp"
#include "hybrid/payload.hpp"

#include <stdexcept>

namespace hybrid {
namespace {
constexpr std::uint64_t mib = 1024 * 1024;

bool ascii_alphanumeric(unsigned char character) {
    return (character >= 'a' && character <= 'z') ||
           (character >= 'A' && character <= 'Z') ||
           (character >= '0' && character <= '9');
}
} // namespace

void validate_config(const VmConfig& config) {
    if (config.name.empty() || config.name.size() > 32 ||
        !ascii_alphanumeric(static_cast<unsigned char>(config.name.front()))) {
        throw std::invalid_argument("VM name must start with an ASCII letter/digit and contain 1..32 characters");
    }
    for (const auto character : config.name) {
        if (!ascii_alphanumeric(static_cast<unsigned char>(character)) &&
            character != '_' && character != '.' && character != '-') {
            throw std::invalid_argument("VM name contains an unsupported character");
        }
    }
    bool known_payload = false;
    for (const auto& name : payload_names()) { known_payload = known_payload || config.payload == name; }
    if (!known_payload) {
        throw std::invalid_argument("Unknown built-in guest payload");
    }
    if (config.ram_bytes < 65536 || config.ram_bytes > 16 * mib ||
        config.ram_bytes % 4096 != 0) {
        throw std::invalid_argument("Guest RAM must be page-aligned and between 64 KiB and 16 MiB");
    }
    if (config.deadline_ms == 0 || config.deadline_ms > 60000) {
        throw std::invalid_argument("Execution deadline must be between 1 and 60000 milliseconds");
    }
}

void validate_budget(std::size_t count, std::uint64_t committed, std::uint64_t requested) {
    constexpr auto limit = 128 * mib;
    if (count >= 8 || requested == 0 || committed > limit || requested > limit - committed) {
        throw std::invalid_argument("VM admission exceeds the count or committed-memory budget");
    }
}

void validate_range(std::uint64_t gpa, std::uint64_t size, std::uint64_t capacity) {
    // Subtraction after the first comparison also rejects unsigned addition wrap.
    if (size == 0 || gpa > capacity || size > capacity - gpa) {
        throw std::invalid_argument("Guest memory range is empty, outside capacity, or overflows");
    }
}
} // namespace hybrid
