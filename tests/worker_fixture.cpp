#include "worker_transport.hpp"

#include <cstdlib>
#include <string>
namespace {
void write_bytes(HANDLE output, const hybrid::wire::Bytes& bytes) {
    DWORD written = 0;
    if (!WriteFile(output, bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr) || written != bytes.size()) {
        throw std::runtime_error("Fixture could not write its response");
    }
}
}

int main() {
    try {
        const auto request = hybrid::detail::read_frame(GetStdHandle(STD_INPUT_HANDLE), hybrid::wire::request_limit);
        if (!request || request->command != hybrid::wire::Command::initialize) { return 2; }
        const auto config = hybrid::wire::decode_config(request->body);
        wchar_t mode_buffer[64]{};
        if (!GetEnvironmentVariableW(L"HYBRID_TEST_WORKER_MODE", mode_buffer, 64)) { return 2; }
        const std::wstring mode(mode_buffer);
        const auto output = GetStdHandle(STD_OUTPUT_HANDLE);
        const bool terminal_fixture = mode == L"false-terminal-start" || mode == L"false-canceled-start" ||
                                      mode == L"false-canceled-inspect" || mode == L"false-canceled-upgrade-inspect" ||
                                      mode == L"false-stopping-start" || mode == L"false-stopping-inspect" ||
                                      mode == L"false-running-result-start" || mode == L"false-running-result-inspect" ||
                                      mode == L"false-failure-erased-stop" || mode == L"false-failure-erased-shutdown" ||
                                      mode == L"false-terminal-inspect" ||
                                      mode == L"false-terminal-config" || mode == L"false-terminal-stage" ||
                                      mode == L"false-prestart-inspect" || mode == L"valid-terminal-start" ||
                                      mode == L"valid-terminal-restart" ||
                                      mode == L"valid-terminal-inspect" ||
                                      mode == L"false-empty-failure" || mode == L"false-blank-failure" ||
                                      mode == L"regressed-created-inspect" || mode == L"regressed-ready-inspect" ||
                                      mode == L"accepted-unconfigured-run" || mode == L"accepted-duplicate-configure";
        if (terminal_fixture) {
            auto current = config;
            bool erased_failure = false;
            int completed_runs = 0;
            const auto send = [&](hybrid::wire::Command command, hybrid::VmState state, bool terminal) {
                hybrid::wire::Reply reply;
                reply.snapshot.config = current;
                reply.snapshot.state = state;
                if (state == hybrid::VmState::failed && mode == L"false-blank-failure") {
                    reply.snapshot.result.failure_stage = hybrid::FailureStage::run;
                    reply.snapshot.result.diagnostic = " \t ";
                }
                if (state == hybrid::VmState::failed && mode.starts_with(L"false-failure-erased-")) {
                    reply.snapshot.result.failure_stage = hybrid::FailureStage::run;
                    reply.snapshot.result.diagnostic = "Guest failed before cleanup";
                }
                if (terminal) {
                    auto& result = reply.snapshot.result;
                    result.outcome = mode == L"false-canceled-start" || mode == L"false-canceled-inspect" ||
                                     (mode == L"false-canceled-upgrade-inspect" && command == hybrid::wire::Command::stop)
                        ? hybrid::Outcome::canceled : hybrid::Outcome::halted;
                    result.exit_reason = WHvRunVpExitReasonX64Halt;
                    result.exits = 2;
                    result.rax = mode == L"false-terminal-start" || mode == L"false-terminal-inspect" ? 41 : 42;
                    result.output = "*";
                    result.data_word = current.seed;
                    // A real worker reports the instruction pointer after the
                    // halting instruction, inside the guest's only executable
                    // page. A fixture that claimed any other pointer would be
                    // describing a guest result the backend cannot produce.
                    result.rip = hybrid::guest_code_gpa +
                                 hybrid::make_payload(current.payload, current.seed).code.size();
                    if (mode == L"valid-terminal-restart") { result.execution_ms = completed_runs; }
                    if (mode == L"false-terminal-config") { reply.snapshot.config.payload = "memory"; }
                    if (mode == L"false-terminal-stage") { result.failure_stage = hybrid::FailureStage::run; }
                }
                if (state == hybrid::VmState::running &&
                    ((mode == L"false-running-result-start" && command == hybrid::wire::Command::start) ||
                     (mode == L"false-running-result-inspect" && command == hybrid::wire::Command::inspect))) {
                    reply.snapshot.result.rax = 42;
                    reply.snapshot.result.output = "*";
                    reply.snapshot.result.exits = 1;
                }
                hybrid::detail::write_frame(output, command, hybrid::wire::encode_reply(reply),
                                            hybrid::wire::reply_limit);
            };
            send(hybrid::wire::Command::initialize, hybrid::VmState::created, false);
            while (const auto next = hybrid::detail::read_frame(GetStdHandle(STD_INPUT_HANDLE),
                                                                 hybrid::wire::request_limit)) {
                switch (next->command) {
                case hybrid::wire::Command::configure:
                    current = hybrid::wire::decode_config(next->body);
                    send(next->command, hybrid::VmState::ready, false);
                    break;
                case hybrid::wire::Command::start:
                    if (mode == L"valid-terminal-restart") { ++completed_runs; }
                    send(next->command, mode == L"false-empty-failure" || mode == L"false-blank-failure" ||
                                            mode.starts_with(L"false-failure-erased-")
                                            ? hybrid::VmState::failed
                                        : mode == L"false-stopping-start" ? hybrid::VmState::stopping
                                        : mode == L"false-running-result-start" ? hybrid::VmState::running
                                        : mode.ends_with(L"-start") || mode == L"valid-terminal-restart"
                                            ? hybrid::VmState::stopped
                                                                     : hybrid::VmState::running,
                         (mode.ends_with(L"-start") || mode == L"valid-terminal-restart") &&
                         mode != L"false-stopping-start" &&
                         mode != L"false-running-result-start");
                    break;
                case hybrid::wire::Command::stop:
                    if (mode != L"false-failure-erased-stop" && mode != L"false-canceled-upgrade-inspect") { return 2; }
                    send(next->command, hybrid::VmState::stopped, true);
                    erased_failure = true;
                    break;
                case hybrid::wire::Command::inspect:
                    send(next->command, erased_failure ? hybrid::VmState::stopped
                                        : mode.starts_with(L"false-failure-erased-") ? hybrid::VmState::failed
                                        : mode == L"regressed-created-inspect" ? hybrid::VmState::created
                                        : mode == L"regressed-ready-inspect" ? hybrid::VmState::ready
                                        : mode == L"false-stopping-inspect" ? hybrid::VmState::stopping
                                        : mode == L"false-running-result-inspect" ? hybrid::VmState::running
                                        : hybrid::VmState::stopped,
                         erased_failure || (!mode.starts_with(L"false-failure-erased-") &&
                         mode != L"regressed-created-inspect" && mode != L"regressed-ready-inspect" &&
                         mode != L"false-stopping-inspect" && mode != L"false-running-result-inspect"));
                    break;
                case hybrid::wire::Command::shutdown:
                    send(next->command, hybrid::VmState::stopped, true);
                    if (mode == L"false-failure-erased-shutdown") { Sleep(100); }
                    return 0;
                default: return 2;
                }
            }
            return 0;
        }
        if (mode == L"exit") { return 77; }
        if (mode == L"hang") { Sleep(30000); return 0; }
        if (mode == L"malformed" || mode == L"oversized") {
            auto header = hybrid::wire::encode_header(hybrid::wire::Command::initialize, 0, hybrid::wire::reply_limit);
            if (mode == L"malformed") { header[0] = 0; }
            else { header[12] = 1; header[14] = 4; }
            write_bytes(output, header);
            return 0;
        }
        if (mode == L"truncated") {
            auto header = hybrid::wire::encode_header(hybrid::wire::Command::initialize, 8, hybrid::wire::reply_limit);
            header.push_back(0);
            header.push_back(0);
            write_bytes(output, header);
            return 0;
        }
        hybrid::wire::Reply reply;
        reply.snapshot.config = config;
        if (mode == L"wrong-identity") { reply.snapshot.config.name = "another"; }
        else if (mode == L"false-success") {
            reply.snapshot.state = hybrid::VmState::stopped;
            reply.snapshot.result.outcome = hybrid::Outcome::halted;
        } else if (mode == L"rejected-success") {
            reply.accepted = false;
            reply.error = "injected rejection";
            reply.snapshot.state = hybrid::VmState::stopped;
            reply.snapshot.result.outcome = hybrid::Outcome::halted;
        } else if (mode == L"long-rejection") {
            reply.accepted = false;
            reply.error.assign(4096, 'x');
            reply.snapshot.state = hybrid::VmState::stopped;
            reply.snapshot.result.outcome = hybrid::Outcome::halted;
        } else if (mode != L"wrong-command") { return 2; }
        const auto body = hybrid::wire::encode_reply(reply);
        const auto command = mode == L"wrong-command" ? hybrid::wire::Command::inspect : hybrid::wire::Command::initialize;
        hybrid::detail::write_frame(output, command, body, hybrid::wire::reply_limit);
        return 0;
    } catch (const std::exception&) { return 2; }
}
