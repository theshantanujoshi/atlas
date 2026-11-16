// Adversarial worker fixture for the release-qualification campaign.
//
// It speaks the production worker wire protocol but answers with replies the
// real worker never produces. The supervisor must reject every forged reply
// that claims a guest result it did not earn. The fixture is test-only code
// and is never shipped in a release package.
#include "hybrid/backend.hpp"
#include "hybrid/payload.hpp"
#include "hybrid/wire.hpp"
#include "hybrid/worker_vm.hpp"
#include "worker_transport.hpp"

#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {
using hybrid::wire::Bytes;
using hybrid::wire::Command;
using hybrid::wire::Reply;

void write_bytes(HANDLE output, const Bytes& bytes) {
    DWORD written = 0;
    if (!WriteFile(output, bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr) ||
        written != bytes.size()) {
        std::exit(3);
    }
}

std::wstring mode() {
    wchar_t buffer[128]{};
    const auto length = GetEnvironmentVariableW(L"ATLAS_ADVERSARIAL_MODE", buffer, 128);
    return length == 0 ? std::wstring{} : std::wstring(buffer, length);
}

// A reply that claims a fully successful guest halt with every field the
// supervisor can verify. Individual forgeries mutate exactly one field.
Reply forged_halt(const hybrid::VmConfig& config) {
    Reply reply;
    reply.snapshot.config = config;
    reply.snapshot.state = hybrid::VmState::stopped;
    reply.snapshot.result.outcome = hybrid::Outcome::halted;
    reply.snapshot.result.exit_reason = WHvRunVpExitReasonX64Halt;
    reply.snapshot.result.rax = 42;
    reply.snapshot.result.rip = 0x1009;
    reply.snapshot.result.output = "*";
    reply.snapshot.result.data_word = config.seed;
    reply.snapshot.result.exits = 2;
    return reply;
}

Reply forge_reply(const std::wstring& name, const hybrid::VmConfig& config) {
    Reply reply = forged_halt(config);
    if (name == L"valid-halt") { return reply; }
    if (name == L"forged-rax") { reply.snapshot.result.rax = 43; return reply; }
    if (name == L"forged-output") { reply.snapshot.result.output = "**"; reply.snapshot.result.exits = 3; return reply; }
    if (name == L"forged-data") { reply.snapshot.result.data_word = config.seed + 1; return reply; }
    if (name == L"forged-exits") { reply.snapshot.result.exits = 99; return reply; }
    if (name == L"forged-reason") { reply.snapshot.result.exit_reason = WHvRunVpExitReasonMemoryAccess; return reply; }
    if (name == L"forged-stage") { reply.snapshot.result.failure_stage = hybrid::FailureStage::run; return reply; }
    if (name == L"forged-diagnostic") { reply.snapshot.result.diagnostic = "guest completed"; return reply; }
    if (name == L"forged-memory") {
        reply.snapshot.result.memory_gpa = 0x4000;
        reply.snapshot.result.memory_access = 1;
        return reply;
    }
    if (name == L"forged-memory-gpa-only") {
        reply.snapshot.result.memory_gpa = 0x4000;
        reply.snapshot.result.memory_access = 0;
        return reply;
    }
    if (name == L"forged-memory-access-only") {
        reply.snapshot.result.memory_gpa = 0;
        reply.snapshot.result.memory_access = 2;
        return reply;
    }
    if (name == L"forged-rip") { reply.snapshot.result.rip = 0xdead; return reply; }
    if (name == L"forged-rip-in-code") { reply.snapshot.result.rip = 0x1008; return reply; }
    if (name == L"forged-rip-base") { reply.snapshot.result.rip = 0x1000; return reply; }
    if (name == L"forged-rip-past") { reply.snapshot.result.rip = 0x2001; return reply; }
    // A hypothetical HLT at the last byte of the code page is still not the
    // HLT of the configured smoke payload.
    if (name == L"edge-rip-last-code-byte") { reply.snapshot.result.rip = 0x2000; return reply; }
    if (name == L"forged-config-payload") { reply.snapshot.config.payload = "memory"; return reply; }
    if (name == L"forged-config-seed") { reply.snapshot.config.seed = config.seed + 1; return reply; }
    if (name == L"forged-config-ram") { reply.snapshot.config.ram_bytes = 65536; return reply; }
    if (name == L"forged-config-deadline") { reply.snapshot.config.deadline_ms = 1; return reply; }
    if (name == L"forged-canceled") {
        reply.snapshot.result.outcome = hybrid::Outcome::canceled;
        reply.snapshot.result.exit_reason = 0;
        reply.snapshot.result.rax = 0;
        reply.snapshot.result.output.clear();
        reply.snapshot.result.exits = 0;
        return reply;
    }
    if (name == L"forged-empty-failure") {
        reply.snapshot.state = hybrid::VmState::failed;
        reply.snapshot.result.outcome = hybrid::Outcome::failed;
        reply.snapshot.result.failure_stage = hybrid::FailureStage::none;
        return reply;
    }
    if (name == L"forged-blank-failure") {
        reply.snapshot.state = hybrid::VmState::failed;
        reply.snapshot.result.outcome = hybrid::Outcome::failed;
        reply.snapshot.result.failure_stage = hybrid::FailureStage::run;
        reply.snapshot.result.diagnostic = " \t ";
        return reply;
    }
    if (name == L"forged-stopping") {
        reply.snapshot.state = hybrid::VmState::stopping;
        reply.snapshot.result.outcome = hybrid::Outcome::failed;
        reply.snapshot.result.failure_stage = hybrid::FailureStage::none;
        reply.snapshot.result.rax = 0;
        reply.snapshot.result.rip = 0;
        reply.snapshot.result.data_word = 0;
        reply.snapshot.result.output.clear();
        reply.snapshot.result.exits = 0;
        reply.snapshot.result.exit_reason = 0;
        return reply;
    }
    if (name == L"forged-running-result") {
        reply.snapshot.state = hybrid::VmState::running;
        reply.snapshot.result.outcome = hybrid::Outcome::failed;
        reply.snapshot.result.rax = 42;
        reply.snapshot.result.output = "*";
        reply.snapshot.result.exits = 1;
        return reply;
    }
    if (name == L"forged-oversized-output") {
        reply.snapshot.result.output.assign(65537, '*');
        return reply;
    }
    return {};
}
} // namespace

int main() {
    const auto selected = mode();
    if (selected.empty()) { return 2; }
    try {
        const auto request = hybrid::detail::read_frame(GetStdHandle(STD_INPUT_HANDLE), hybrid::wire::request_limit);
        if (!request || request->command != Command::initialize) { return 2; }
        auto config = hybrid::wire::decode_config(request->body);
        const auto output = GetStdHandle(STD_OUTPUT_HANDLE);

        Reply created;
        created.snapshot.config = config;
        created.snapshot.state = hybrid::VmState::created;
        hybrid::detail::write_frame(output, Command::initialize, hybrid::wire::encode_reply(created),
                                    hybrid::wire::reply_limit);

        while (const auto next = hybrid::detail::read_frame(GetStdHandle(STD_INPUT_HANDLE),
                                                             hybrid::wire::request_limit)) {
            if (next->command == Command::configure) { config = hybrid::wire::decode_config(next->body); }
            Reply reply;
            if (next->command == Command::configure) {
                reply.snapshot.config = config;
                reply.snapshot.state = hybrid::VmState::ready;
            } else {
                reply = forge_reply(selected, config);
                if (reply.snapshot.config.name.empty()) { return 2; }
            }
            Bytes body;
            try {
                body = hybrid::wire::encode_reply(reply);
            } catch (const std::exception&) {
                // A forgery the encoder refuses is sent as raw patched bytes so
                // the supervisor still has to reject it.
                body = hybrid::wire::encode_reply(forged_halt(config));
                if (selected == L"forged-oversized-output") { body.insert(body.end(), 64, 0x41); }
            }
            if (selected == L"forged-trailing") { body.insert(body.end(), 8, 0x42); }
            hybrid::detail::write_frame(output, next->command, body, hybrid::wire::reply_limit);
            if (next->command == Command::shutdown) { return 0; }
        }
        return 0;
    } catch (const std::exception&) {
        return 2;
    }
}
