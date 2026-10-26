#include "hybrid/wire.hpp"

#include <iostream>
#include <limits>

namespace {
void require(bool condition, const char* message) { if (!condition) { throw std::runtime_error(message); } }
template<class Operation> void rejects(Operation operation) {
    try { operation(); } catch (const std::invalid_argument&) { return; }
    throw std::runtime_error("Malformed wire input was accepted");
}
} // namespace

int main() {
    try {
        namespace wire = hybrid::wire;
        const wire::Bytes header{0x48,0x56,0x50,0x31, 3,0,0,0, 5,0,0,0, 0,0,0,0};
        require(wire::encode_header(wire::Command::inspect, 0, wire::request_limit) == header, "Header differs from literal v3 fixture");
        const auto decoded_header = wire::decode_header(header, wire::request_limit);
        require(decoded_header.command == wire::Command::inspect && decoded_header.body_size == 0, "Header fixture decoded incorrectly");
        for (const std::size_t offset : {0u, 4u, 8u}) {
            auto corrupt = header; corrupt[offset] = 0xff;
            rejects([&] { wire::decode_header(corrupt, wire::request_limit); });
        }
        rejects([&] { wire::decode_header(std::span(header).first(15), wire::request_limit); });
        rejects([&] { wire::encode_header(wire::Command::start, 4097, wire::request_limit); });
        rejects([&] { wire::encode_header(wire::Command::start, 262145, wire::reply_limit); });

        const wire::Bytes config_fixture{2,0,0,0,'v','m', 5,0,0,0,'s','m','o','k','e',
            0,0,0x10,0,0,0,0,0, 0xd0,7,0,0, 0x78,0x56,0x34,0x12};
        const hybrid::VmConfig config{"vm", "smoke", 1048576, 2000, 0x12345678};
        require(wire::encode_config(config) == config_fixture, "Config differs from literal field-wise fixture");
        const auto decoded_config = wire::decode_config(config_fixture);
        require(decoded_config.name == "vm" && decoded_config.payload == "smoke" &&
                decoded_config.ram_bytes == 1048576 && decoded_config.deadline_ms == 2000 &&
                decoded_config.seed == 0x12345678, "Config fixture decoded incorrectly");
        auto bad_length = config_fixture; bad_length[0] = 0xff;
        rejects([&] { wire::decode_config(bad_length); });

        wire::Reply reply;
        reply.snapshot.config = config;
        reply.snapshot.state = hybrid::VmState::stopped;
        reply.snapshot.result.outcome = hybrid::Outcome::halted;
        reply.snapshot.result.failure_stage = hybrid::FailureStage::run;
        reply.snapshot.result.rax = 42;
        reply.snapshot.result.rip = 0x1008;
        reply.snapshot.result.data_word = 0x12345678;
        reply.snapshot.result.output = "*";
        reply.snapshot.result.setup_ms = 1.25;
        reply.snapshot.result.first_output_ms = 0.5;
        reply.snapshot.result.useful_workload_ms = 1.75;
        reply.snapshot.result.execution_ms = 2.5;
        reply.snapshot.result.teardown_ms = 3.25;
        reply.snapshot.result.process_start_ms = 4.5;
        reply.snapshot.result.control_ms = 5.75;
        const auto encoded = wire::encode_reply(reply);
        const auto decoded = wire::decode_reply(encoded);
        require(decoded.accepted && decoded.snapshot.state == hybrid::VmState::stopped &&
                decoded.snapshot.result.failure_stage == hybrid::FailureStage::run &&
                decoded.snapshot.result.rax == 42 && decoded.snapshot.result.data_word == 0x12345678 &&
                decoded.snapshot.result.output == "*" && decoded.snapshot.result.setup_ms == 1.25 &&
                decoded.snapshot.result.useful_workload_ms == 1.75 &&
                decoded.snapshot.result.control_ms == 5.75, "Reply lost a result field");
        for (std::size_t size = 0; size < encoded.size(); ++size) {
            rejects([&] { wire::decode_reply(std::span(encoded).first(size)); });
        }
        auto trailing = encoded; trailing.push_back(0);
        rejects([&] { wire::decode_reply(trailing); });
        auto invalid_state = encoded; invalid_state[35] = 0xff;
        rejects([&] { wire::decode_reply(invalid_state); });
        auto invalid_outcome = encoded; invalid_outcome[39] = 0xff;
        rejects([&] { wire::decode_reply(invalid_outcome); });
        auto invalid_stage = encoded; invalid_stage[43] = 0xff;
        rejects([&] { wire::decode_reply(invalid_stage); });
        auto inconsistent_state = encoded; inconsistent_state[35] = static_cast<std::uint8_t>(hybrid::VmState::failed);
        rejects([&] { wire::decode_reply(inconsistent_state); });
        auto inconsistent_outcome = encoded; inconsistent_outcome[39] = static_cast<std::uint8_t>(hybrid::Outcome::failed);
        rejects([&] { wire::decode_reply(inconsistent_outcome); });
        auto invalid_time = encoded;
        for (std::size_t index = 91; index < 99; ++index) { invalid_time[index] = 0; }
        invalid_time[97] = 0xf8; invalid_time[98] = 0x7f; // IEEE quiet NaN at setup_ms.
        rejects([&] { wire::decode_reply(invalid_time); });
        reply.snapshot.result.output.assign(65537, '*');
        rejects([&] { wire::encode_reply(reply); });
        reply.snapshot.result.output = "";
        reply.snapshot.result.diagnostic.assign(4097, 'x');
        rejects([&] { wire::encode_reply(reply); });
        std::cout << "PASS literal wire fixtures, bounded lengths, enums, every truncated prefix, trailing data and nonfinite timings\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL wire: " << error.what() << '\n';
        return 1;
    }
}
