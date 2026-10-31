#include "hybrid/wire.hpp"

#include <algorithm>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <random>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using hybrid::wire::Bytes;
enum class Kind { header, config, reply };
struct Seed { const char* name; Kind kind; Bytes bytes; };

std::string hex(const Bytes& bytes) {
    std::ostringstream out;
    for (const auto byte : bytes) { out << std::hex << std::setfill('0') << std::setw(2) << unsigned(byte); }
    return out.str();
}

Bytes mutate(const Bytes& seed, std::mt19937_64& random, std::uint32_t iteration) {
    auto bytes = seed;
    const auto offset = [&] (std::size_t count) { return static_cast<std::size_t>(random() % count); };
    switch (iteration % 8) {
    case 0: // Every prefix, including empty and complete, is reproducible from the case number.
        bytes.resize(iteration / 8 % (seed.size() + 1)); break;
    case 1:
        if (!bytes.empty()) { bytes[offset(bytes.size())] ^= std::uint8_t(1u << offset(8)); }
        break;
    case 2:
        if (!bytes.empty()) { bytes[offset(bytes.size())] = static_cast<std::uint8_t>(random()); }
        break;
    case 3:
        if (!bytes.empty()) { bytes.erase(bytes.begin() + offset(bytes.size())); }
        break;
    case 4:
        if (bytes.size() < hybrid::wire::reply_limit + 1) {
            bytes.insert(bytes.begin() + offset(bytes.size() + 1), static_cast<std::uint8_t>(random()));
        }
        break;
    case 5:
        for (unsigned index = 0; index < 4 && !bytes.empty(); ++index) {
            bytes[offset(bytes.size())] = index % 2 ? 0xff : 0;
        }
        break;
    case 6:
        bytes.insert(bytes.end(), {0, 0xff, 0, 0xff}); break;
    default:
        if (!bytes.empty()) {
            const auto start = offset(bytes.size());
            const auto count = std::min<std::size_t>(8, bytes.size() - start);
            for (std::size_t index = 0; index < count; ++index) { bytes[start + index] = static_cast<std::uint8_t>(random()); }
        }
        break;
    }
    return bytes;
}

bool accepts(Kind kind, const Bytes& bytes) {
    try {
        Bytes canonical;
        switch (kind) {
        case Kind::header: {
            const auto decoded = hybrid::wire::decode_header(bytes, hybrid::wire::request_limit);
            canonical = hybrid::wire::encode_header(decoded.command, decoded.body_size, hybrid::wire::request_limit);
            break;
        }
        case Kind::config:
            canonical = hybrid::wire::encode_config(hybrid::wire::decode_config(bytes));
            break;
        case Kind::reply:
            canonical = hybrid::wire::encode_reply(hybrid::wire::decode_reply(bytes));
            break;
        }
        if (canonical != bytes) { throw std::runtime_error("Accepted noncanonical input"); }
        return true;
    } catch (const std::invalid_argument&) {
        return false;
    }
}

std::vector<Seed> seeds() {
    hybrid::VmConfig config{"fuzz", "smoke", 1048576, 2000, 0x12345678};
    hybrid::wire::Reply stopped;
    stopped.snapshot.config = config;
    stopped.snapshot.state = hybrid::VmState::stopped;
    stopped.snapshot.result.outcome = hybrid::Outcome::halted;
    stopped.snapshot.result.rax = 42;
    stopped.snapshot.result.output = "*";
    hybrid::wire::Reply failed = stopped;
    failed.snapshot.state = hybrid::VmState::failed;
    failed.snapshot.result.outcome = hybrid::Outcome::failed;
    failed.snapshot.result.failure_stage = hybrid::FailureStage::worker;
    failed.accepted = false;
    failed.error = "worker failed";
    return {
        {"inspect-header", Kind::header, hybrid::wire::encode_header(hybrid::wire::Command::inspect, 0, hybrid::wire::request_limit)},
        {"configure-header", Kind::header, hybrid::wire::encode_header(hybrid::wire::Command::configure, 128, hybrid::wire::request_limit)},
        {"smoke-config", Kind::config, hybrid::wire::encode_config(config)},
        {"stopped-reply", Kind::reply, hybrid::wire::encode_reply(stopped)},
        {"failed-reply", Kind::reply, hybrid::wire::encode_reply(failed)}
    };
}

void reject_known_invalid(const std::vector<Seed>& corpus) {
    auto header = corpus[0].bytes;
    header[0] = 0; // Wrong magic.
    if (accepts(Kind::header, header)) { throw std::runtime_error("Accepted bad header magic"); }
    header = corpus[0].bytes; header[4] = 0; // Wrong version.
    if (accepts(Kind::header, header)) { throw std::runtime_error("Accepted bad header version"); }
    header = corpus[0].bytes; header[8] = 0; // Command zero is not defined.
    if (accepts(Kind::header, header)) { throw std::runtime_error("Accepted bad header command"); }
    header = corpus[0].bytes; header[12] = 0x01; header[13] = 0x10; // 4097-byte request.
    if (accepts(Kind::header, header)) { throw std::runtime_error("Accepted oversize request"); }

    auto config = corpus[2].bytes;
    // Drop the name bytes too, so only the zero-length name (not a misread
    // payload length) can make this otherwise well-formed config invalid.
    config.erase(config.begin() + 4, config.begin() + 4 + config[0]);
    config[0] = 0; // Zero-length name violates the management contract.
    if (accepts(Kind::config, config)) { throw std::runtime_error("Accepted empty VM name"); }
    config = corpus[2].bytes;
    const auto ram_offset = 4 + std::size_t(config[0]) + 4 + std::size_t(config[8]);
    for (std::size_t index = 0; index < 8; ++index) { config[ram_offset + index] = 0; }
    if (accepts(Kind::config, config)) { throw std::runtime_error("Accepted zero guest RAM"); }
    auto reply = corpus[3].bytes;
    reply[0] = 2; // Reply status is a strict Boolean.
    if (accepts(Kind::reply, reply)) { throw std::runtime_error("Accepted invalid reply status"); }
    reply = corpus[3].bytes;
    reply[4 + corpus[2].bytes.size()] = 0xff; // Out-of-range VM state.
    if (accepts(Kind::reply, reply)) { throw std::runtime_error("Accepted invalid VM state"); }
}
} // namespace

int main(int argc, char** argv) {
    try {
        const std::uint32_t cases_per_seed = argc == 2 ? static_cast<std::uint32_t>(std::stoul(argv[1])) : 10000;
        if (argc > 2 || cases_per_seed == 0 || cases_per_seed > 100000) { throw std::invalid_argument("Expected 1..100000 cases per seed"); }
        constexpr std::uint64_t campaign_seed = 0xA71A5F022029ULL;
        std::uint64_t accepted = 0, rejected = 0;
        const auto corpus = seeds();
        reject_known_invalid(corpus);
        for (std::size_t seed_index = 0; seed_index < corpus.size(); ++seed_index) {
            const auto& seed = corpus[seed_index];
            if (!accepts(seed.kind, seed.bytes)) { throw std::runtime_error(std::string("Valid seed rejected: ") + seed.name); }
            std::mt19937_64 random(campaign_seed + seed_index);
            std::cout << "SEED name=" << seed.name << " hex=" << hex(seed.bytes) << '\n';
            for (std::uint32_t index = 0; index < cases_per_seed; ++index) {
                const auto input = mutate(seed.bytes, random, index);
                try {
                    accepts(seed.kind, input) ? ++accepted : ++rejected;
                } catch (const std::exception& error) {
                    std::cerr << "FINDING seed=" << seed.name << " case=" << index << " input=" << hex(input)
                              << " error=" << error.what() << '\n';
                    return 1;
                }
            }
        }
        std::cout << "PASS wire-fuzz campaign_seed=" << campaign_seed << " cases_per_seed=" << cases_per_seed
                  << " total=" << accepted + rejected << " accepted=" << accepted << " rejected=" << rejected << '\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "FAIL wire-fuzz " << error.what() << '\n';
        return 1;
    }
}
