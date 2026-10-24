#pragma once

#include "hybrid/vm.hpp"

#include <cstdint>
#include <span>
#include <vector>

namespace hybrid::wire {
using Bytes = std::vector<std::uint8_t>;
constexpr std::uint32_t request_limit = 4096;
constexpr std::uint32_t reply_limit = 256 * 1024;
constexpr std::uint32_t header_size = 16;
enum class Command : std::uint32_t { initialize = 1, configure, start, stop, inspect, shutdown };
struct FrameHeader { Command command; std::uint32_t body_size; };
struct Reply { bool accepted = true; VmSnapshot snapshot; std::string error; };

Bytes encode_header(Command command, std::uint32_t body_size, std::uint32_t limit);
FrameHeader decode_header(std::span<const std::uint8_t> bytes, std::uint32_t limit);
Bytes encode_config(const VmConfig& config);
VmConfig decode_config(std::span<const std::uint8_t> bytes);
Bytes encode_reply(const Reply& reply);
Reply decode_reply(std::span<const std::uint8_t> bytes);
} // namespace hybrid::wire
