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
