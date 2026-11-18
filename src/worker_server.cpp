#include "hybrid/worker_vm.hpp"
#include "hybrid/diagnostics.hpp"
#include "worker_transport.hpp"

#include <cstdio>

int hybrid::worker_main() {
    const auto input = GetStdHandle(STD_INPUT_HANDLE), output = GetStdHandle(STD_OUTPUT_HANDLE);
    if (GetFileType(input) != FILE_TYPE_PIPE || GetFileType(output) != FILE_TYPE_PIPE) { return 2; }
    std::unique_ptr<Vm> vm;
    try {
        while (const auto frame = detail::read_frame(input, wire::request_limit)) {
            const auto command = frame->command;
            if (!vm && command != wire::Command::initialize) { throw std::invalid_argument("Worker is not initialized"); }
            const bool config_command = command == wire::Command::initialize || command == wire::Command::configure;
            VmConfig config;
            if (config_command) { config = wire::decode_config(frame->body); }
            else if (!frame->body.empty()) { throw std::invalid_argument("Unexpected worker command body"); }
            wire::Reply reply;
            try {
                switch (command) {
                case wire::Command::initialize:
                    if (vm) { throw std::logic_error("Worker already owns a VM"); }
                    vm = std::make_unique<Vm>(config);
                    break;
                case wire::Command::configure: vm->configure(config); break;
                case wire::Command::start: vm->start(); break;
                case wire::Command::stop: vm->stop(); break;
                case wire::Command::inspect: break;
                case wire::Command::shutdown: vm->stop(); break;
                }
            } catch (const std::exception& error) {
                if (!vm) { throw; }
                reply.accepted = false;
                reply.error = std::string(error.what()).substr(0, 4096);
            }
            reply.snapshot = vm->inspect();
            reply.snapshot.result.diagnostic.resize((std::min)(reply.snapshot.result.diagnostic.size(), std::size_t(4096)));
            const auto body = wire::encode_reply(reply);
            detail::write_frame(output, command, body, wire::reply_limit);
            // A failed WHP partition deletion can retain mapped guest RAM for
            // safety. Leave this worker after publishing the failure so that
            // process teardown releases the partition and retained RAM.
            if (reply.snapshot.state == VmState::failed &&
                reply.snapshot.result.failure_stage == FailureStage::cleanup) { return 1; }
            if (command == wire::Command::shutdown) { return reply.accepted ? 0 : 1; }
        }
        return 0;
    } catch (const std::exception& error) {
        emit_diagnostic("vm_failure", vm ? vm->inspect().config.name : "", "protocol", "failed", error.what());
        return 2;
    }
}
