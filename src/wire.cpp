#include "hybrid/wire.hpp"

#include <bit>
#include <cmath>
#include <utility>

namespace hybrid::wire {
namespace {
constexpr std::uint32_t magic = 0x31505648;
constexpr std::uint32_t version = 3;

void valid_command(Command command) {
    const auto value = static_cast<std::uint32_t>(command);
    if (value < 1 || value > 6) { throw std::invalid_argument("Invalid worker command"); }
}
void valid_time(double value, bool missing = false) {
    if (!std::isfinite(value) || (value < 0 && !(missing && value == -1))) {
        throw std::invalid_argument("Invalid worker timing");
    }
}

struct Writer {
    Bytes bytes;
    void integer(std::uint64_t value, unsigned count) {
        for (unsigned index = 0; index < count; ++index) { bytes.push_back(static_cast<std::uint8_t>(value >> (8 * index))); }
    }
    void u32(std::uint32_t value) { integer(value, 4); }
    void u64(std::uint64_t value) { integer(value, 8); }
    void text(const std::string& value, std::size_t limit) {
        if (value.size() > limit) { throw std::invalid_argument("Worker string exceeds its bound"); }
        u32(static_cast<std::uint32_t>(value.size()));
        bytes.insert(bytes.end(), value.begin(), value.end());
    }
    void time(double value, bool missing = false) {
        valid_time(value, missing);
        u64(std::bit_cast<std::uint64_t>(value));
    }
};

struct Reader {
    std::span<const std::uint8_t> bytes;
    std::size_t position = 0;
    std::uint64_t integer(unsigned count) {
        if (count > bytes.size() - position) { throw std::invalid_argument("Truncated worker frame"); }
        std::uint64_t value = 0;
        for (unsigned index = 0; index < count; ++index) { value |= std::uint64_t(bytes[position++]) << (8 * index); }
        return value;
    }
    std::uint32_t u32() { return static_cast<std::uint32_t>(integer(4)); }
    std::uint64_t u64() { return integer(8); }
    std::string text(std::size_t limit) {
        const auto count = u32();
        if (count > limit || count > bytes.size() - position) { throw std::invalid_argument("Invalid worker string length"); }
        std::string value(reinterpret_cast<const char*>(bytes.data() + position), count);
        position += count;
        return value;
    }
    double time(bool missing = false) {
        const auto value = std::bit_cast<double>(u64());
        valid_time(value, missing);
        return value;
    }
    void end() const { if (position != bytes.size()) { throw std::invalid_argument("Trailing worker frame data"); } }
};

void put_config(Writer& writer, const VmConfig& config) {
    validate_config(config);
    writer.text(config.name, 32);
    writer.text(config.payload, 64);
    writer.u64(config.ram_bytes);
    writer.u32(config.deadline_ms);
    writer.u32(config.seed);
}

VmConfig get_config(Reader& reader) {
    VmConfig config;
    config.name = reader.text(32);
    config.payload = reader.text(64);
    config.ram_bytes = reader.u64();
    config.deadline_ms = reader.u32();
    config.seed = reader.u32();
    validate_config(config);
    return config;
}

void valid_enums(const VmSnapshot& snapshot) {
    if (static_cast<std::uint32_t>(snapshot.state) > 5 ||
        static_cast<std::uint32_t>(snapshot.result.outcome) > 2 ||
        static_cast<std::uint32_t>(snapshot.result.failure_stage) > 9 || snapshot.result.memory_access > 2) {
        throw std::invalid_argument("Invalid worker result enum");
    }
    const auto state = snapshot.state;
    const auto outcome = snapshot.result.outcome;
    if ((state == VmState::stopped && outcome == Outcome::failed) ||
        (state == VmState::failed && outcome != Outcome::failed) ||
        (state != VmState::stopped && state != VmState::failed && outcome != Outcome::failed)) {
        throw std::invalid_argument("Inconsistent worker result state");
    }
}
} // namespace

Bytes encode_header(Command command, std::uint32_t body_size, std::uint32_t limit) {
    valid_command(command);
    if (body_size > limit) { throw std::invalid_argument("Worker frame exceeds its bound"); }
    Writer writer;
    writer.u32(magic); writer.u32(version); writer.u32(static_cast<std::uint32_t>(command)); writer.u32(body_size);
    return std::move(writer.bytes);
}

FrameHeader decode_header(std::span<const std::uint8_t> bytes, std::uint32_t limit) {
    if (bytes.size() != header_size) { throw std::invalid_argument("Invalid worker header length"); }
    Reader reader{bytes};
    if (reader.u32() != magic || reader.u32() != version) { throw std::invalid_argument("Worker protocol magic/version mismatch"); }
    const auto command = static_cast<Command>(reader.u32());
    valid_command(command);
    const auto size = reader.u32();
    if (size > limit) { throw std::invalid_argument("Worker frame exceeds its bound"); }
    return {command, size};
}

Bytes encode_config(const VmConfig& config) { Writer writer; put_config(writer, config); return std::move(writer.bytes); }
VmConfig decode_config(std::span<const std::uint8_t> bytes) {
    if (bytes.size() > request_limit) { throw std::invalid_argument("Worker request too large"); }
    Reader reader{bytes}; const auto config = get_config(reader); reader.end(); return config;
}

Bytes encode_reply(const Reply& reply) {
    valid_enums(reply.snapshot);
    if (reply.accepted != reply.error.empty()) { throw std::invalid_argument("Inconsistent worker reply status"); }
    Writer writer;
    writer.u32(reply.accepted ? 1 : 0);
    put_config(writer, reply.snapshot.config);
    writer.u32(static_cast<std::uint32_t>(reply.snapshot.state));
    const auto& result = reply.snapshot.result;
    writer.u32(static_cast<std::uint32_t>(result.outcome));
    writer.u32(static_cast<std::uint32_t>(result.failure_stage));
    writer.u32(result.exit_reason);
    writer.u64(result.rax); writer.u64(result.rip); writer.u64(result.memory_gpa);
    writer.u32(result.memory_access); writer.u64(result.exits); writer.u32(result.data_word);
    writer.time(result.setup_ms); writer.time(result.first_output_ms, true); writer.time(result.useful_workload_ms);
    writer.time(result.execution_ms);
    writer.time(result.teardown_ms); writer.time(result.process_start_ms); writer.time(result.control_ms);
    writer.text(result.output, 65536); writer.text(result.diagnostic, 4096); writer.text(reply.error, 4096);
    if (writer.bytes.size() > reply_limit) { throw std::invalid_argument("Worker reply too large"); }
    return std::move(writer.bytes);
}

Reply decode_reply(std::span<const std::uint8_t> bytes) {
    if (bytes.size() > reply_limit) { throw std::invalid_argument("Worker reply too large"); }
    Reader reader{bytes};
    Reply reply;
    const auto status = reader.u32();
    if (status > 1) { throw std::invalid_argument("Invalid worker reply status"); }
    reply.accepted = status == 1;
    reply.snapshot.config = get_config(reader);
    reply.snapshot.state = static_cast<VmState>(reader.u32());
    auto& result = reply.snapshot.result;
    result.outcome = static_cast<Outcome>(reader.u32());
    result.failure_stage = static_cast<FailureStage>(reader.u32());
    result.exit_reason = reader.u32();
    result.rax = reader.u64(); result.rip = reader.u64(); result.memory_gpa = reader.u64();
    result.memory_access = reader.u32(); result.exits = reader.u64(); result.data_word = reader.u32();
    result.setup_ms = reader.time(); result.first_output_ms = reader.time(true); result.useful_workload_ms = reader.time();
    result.execution_ms = reader.time();
    result.teardown_ms = reader.time(); result.process_start_ms = reader.time(); result.control_ms = reader.time();
    result.output = reader.text(65536); result.diagnostic = reader.text(4096); reply.error = reader.text(4096);
    reader.end(); valid_enums(reply.snapshot);
    if (reply.accepted != reply.error.empty()) { throw std::invalid_argument("Inconsistent worker reply status"); }
    return reply;
}
} // namespace hybrid::wire
