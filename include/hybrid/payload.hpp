#pragma once

#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace hybrid {
inline constexpr std::uint32_t benchmark_iterations = 100000000;
struct Payload {
    std::string name;
    std::vector<std::uint8_t> code;
    std::uint32_t expected_rax = 0;
    std::string expected_output;
    std::uint32_t initial_data = 0;
};
Payload make_payload(std::string_view name, std::uint32_t seed = 0);
std::vector<std::string> payload_names();
} // namespace hybrid
