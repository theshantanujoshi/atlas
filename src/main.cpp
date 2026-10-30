#include "hybrid/vm.hpp"
#include "hybrid/worker_vm.hpp"
#include "hybrid/diagnostics.hpp"

#include <charconv>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <sstream>
#include <string_view>

namespace {
std::string json_string(std::string_view text) {
    std::ostringstream stream;
    stream << '"';
    for (const unsigned char character : text) {
        if (character == '"' || character == '\\') { stream << '\\' << static_cast<char>(character); }
        else if (character < 0x20 || character >= 0x7f) {
            stream << "\\u00" << std::hex << std::setw(2) << std::setfill('0') << static_cast<unsigned>(character);
        } else { stream << static_cast<char>(character); }
    }
    stream << '"';
    return stream.str();
}

const char* outcome_name(hybrid::Outcome outcome) {
    switch (outcome) {
    case hybrid::Outcome::halted: return "halted";
    case hybrid::Outcome::canceled: return "canceled";
    case hybrid::Outcome::failed: return "failed";
    }
    return "failed";
}

std::string snapshot_fields(const hybrid::VmSnapshot& snapshot) {
    const auto& result = snapshot.result;
    std::ostringstream hex;
    for (const unsigned char byte : result.output) { hex << std::hex << std::setw(2) << std::setfill('0') << static_cast<unsigned>(byte); }
    std::ostringstream stream;
    stream << "\"name\":" << json_string(snapshot.config.name)
           << ",\"state\":" << json_string(hybrid::state_name(snapshot.state))
           << ",\"outcome\":";
    if (snapshot.state == hybrid::VmState::stopped || snapshot.state == hybrid::VmState::failed) {
        stream << json_string(outcome_name(result.outcome));
    } else { stream << "null"; }
    stream << ",\"payload\":" << json_string(snapshot.config.payload)
           << ",\"ram_bytes\":" << snapshot.config.ram_bytes
           << ",\"deadline_ms\":" << snapshot.config.deadline_ms
           << ",\"worker_pid\":" << snapshot.worker_pid
           << ",\"exit_reason\":" << result.exit_reason << ",\"rax\":" << result.rax
           << ",\"failure_stage\":" << json_string(hybrid::failure_stage_name(result.failure_stage))
           << ",\"data_word\":" << result.data_word << ",\"memory_gpa\":" << result.memory_gpa
           << ",\"memory_access\":" << result.memory_access
           << ",\"output_hex\":" << json_string(hex.str())
           << ",\"diagnostic\":" << json_string(result.diagnostic)
           << ",\"setup_ms\":" << result.setup_ms << ",\"first_output_ms\":" << result.first_output_ms
           << ",\"useful_workload_ms\":" << result.useful_workload_ms
           << ",\"execution_ms\":" << result.execution_ms << ",\"teardown_ms\":" << result.teardown_ms
           << ",\"process_start_ms\":" << result.process_start_ms << ",\"control_ms\":" << result.control_ms;
    return stream.str();
}

void emit_snapshot(std::string_view event, const hybrid::VmSnapshot& snapshot) {
    std::cout << "{\"event\":" << json_string(event) << ',' << snapshot_fields(snapshot) << "}\n";
}
void emit_message(std::string_view event, std::string_view message) {
    std::cout << "{\"event\":" << json_string(event) << ",\"message\":" << json_string(message) << "}\n";
}

std::uint64_t decimal(std::string_view text) {
    std::uint64_t value = 0;
    const auto parsed = std::from_chars(text.data(), text.data() + text.size(), value, 10);
    if (text.empty() || parsed.ec != std::errc{} || parsed.ptr != text.data() + text.size()) {
        throw std::invalid_argument("Expected an unsigned decimal integer without a sign or suffix");
    }
    return value;
}

hybrid::VmConfig parse_config(const std::vector<std::string>& tokens, hybrid::VmConfig config) {
    if (tokens.size() < 2 || tokens.size() > 5) { throw std::invalid_argument("Expected NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]"); }
    config.name = tokens[1];
    if (tokens.size() >= 3) { config.payload = tokens[2]; }
    if (tokens.size() >= 4) {
        const auto kib = decimal(tokens[3]);
        if (kib > std::numeric_limits<std::uint64_t>::max() / 1024) { throw std::invalid_argument("RAM conversion overflows"); }
        config.ram_bytes = kib * 1024;
    }
    if (tokens.size() >= 5) {
        const auto milliseconds = decimal(tokens[4]);
        if (milliseconds > std::numeric_limits<std::uint32_t>::max()) { throw std::invalid_argument("Deadline overflows"); }
        config.deadline_ms = static_cast<std::uint32_t>(milliseconds);
    }
    hybrid::validate_config(config);
    return config;
}

// Drain an oversized line without retaining unbounded input in memory.
bool read_line(std::istream& input, std::string& line, bool& oversized) {
    line.clear();
    oversized = false;
    for (int character; (character = input.get()) != std::char_traits<char>::eof();) {
        if (character == '\n') { return true; }
        if (line.size() < 4096) { line.push_back(static_cast<char>(character)); }
        else { oversized = true; }
    }
    return !line.empty() || oversized;
}

int run_cli(std::istream& input) {
    hybrid::emit_diagnostic("health", "", "initialize", "ready", "Supervisor accepting commands");
    std::map<std::string, std::unique_ptr<hybrid::WorkerVm>> vms;
    bool failed = false;
    bool quit = false;
    bool first_line = true;
    const auto total_reserved = [&] {
        std::uint64_t total = 0;
        for (const auto& [name, vm] : vms) { (void)name; total += vm->inspect().config.ram_bytes; }
        return total;
    };
    const auto lookup = [&](const std::string& name) -> hybrid::WorkerVm& {
        const auto found = vms.find(name);
        if (found == vms.end()) { throw std::invalid_argument("Unknown VM name"); }
        return *found->second;
    };
    std::string line;
    bool oversized = false;
    while (!quit && read_line(input, line, oversized)) {
        std::vector<std::string> tokens;
        try {
            const bool at_file_start = first_line;
            first_line = false;
            if (oversized) { throw std::invalid_argument("Command exceeds 4096 bytes"); }
            if (at_file_start && line.starts_with("\xef\xbb\xbf")) { line.erase(0, 3); }
            std::istringstream words(line);
            for (std::string token; words >> token;) {
                if (tokens.empty() && token.starts_with('#')) { break; }
                tokens.push_back(std::move(token));
                if (tokens.size() > 5) { throw std::invalid_argument("Too many command arguments"); }
            }
            if (tokens.empty() || tokens[0].starts_with('#')) { continue; }
            const auto& command = tokens[0];
            if (command == "create") {
                auto config = parse_config(tokens, {});
                if (vms.contains(config.name)) { throw std::invalid_argument("VM name already exists"); }
                hybrid::validate_budget(vms.size(), total_reserved(), config.ram_bytes);
                const auto name = config.name;
                vms.emplace(name, std::make_unique<hybrid::WorkerVm>(std::move(config)));
                emit_snapshot(command, lookup(name).inspect());
            } else if (command == "configure") {
                if (tokens.size() < 2) { throw std::invalid_argument("Configure requires a VM name"); }
                auto& vm = lookup(tokens[1]);
                const auto before = vm.inspect();
                const auto config = parse_config(tokens, before.config);
                hybrid::validate_budget(vms.size() - 1, total_reserved() - before.config.ram_bytes, config.ram_bytes);
                vm.configure(config);
                emit_snapshot(command, vm.inspect());
            } else if (command == "start" || command == "stop" || command == "inspect" || command == "wait" || command == "delete") {
                if (tokens.size() != 2) { throw std::invalid_argument("Command requires exactly one VM name"); }
                auto& vm = lookup(tokens[1]);
                if (command == "start") { vm.start(); }
                if (command == "stop") { vm.stop(); }
                if (command == "delete") { vm.shutdown(); }
                const auto snapshot = command == "wait" ? vm.wait() : vm.inspect();
                emit_snapshot(command, snapshot);
                failed = failed || snapshot.state == hybrid::VmState::failed;
                if (command == "delete") { vms.erase(tokens[1]); }
            } else if (command == "list") {
                if (tokens.size() != 1) { throw std::invalid_argument("List takes no arguments"); }
                std::cout << "{\"event\":\"list\",\"vms\":[";
                bool separator = false;
                for (const auto& [name, vm] : vms) {
                    (void)name;
                    if (separator) { std::cout << ','; }
                    separator = true;
                    std::cout << '{' << snapshot_fields(vm->inspect()) << '}';
                }
                std::cout << "]}\n";
            } else if (command == "help") {
                if (tokens.size() != 1) { throw std::invalid_argument("Help takes no arguments"); }
                emit_message("help", "create/configure NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]; start/stop/inspect/wait/delete NAME; list; quit");
            } else if (command == "quit") {
                if (tokens.size() != 1) { throw std::invalid_argument("Quit takes no arguments"); }
                quit = true;
            } else { throw std::invalid_argument("Unknown command; use help"); }
        } catch (const std::exception& error) {
            failed = true;
            const std::string_view command = tokens.empty() ? (oversized ? "input" : "initialize")
                                                             : std::string_view(tokens[0]);
            const bool vm_command = command == "create" || command == "configure" || command == "start" ||
                                    command == "stop" || command == "inspect" || command == "wait" ||
                                    command == "delete";
            const std::string_view name = vm_command && tokens.size() > 1 ? std::string_view(tokens[1]) : std::string_view{};
            hybrid::emit_diagnostic("command_failure", name, command, "failed", error.what());
            emit_message("error", error.what());
        }
    }
    if (input.bad()) {
        failed = true;
        hybrid::emit_diagnostic("command_failure", "", "input", "failed", "Command input failed");
        emit_message("error", "Command input failed");
    }
    for (const auto& [name, vm] : vms) {
        (void)name;
        vm->shutdown();
        const auto snapshot = vm->inspect();
        emit_snapshot("shutdown", snapshot);
        failed = failed || snapshot.state == hybrid::VmState::failed;
    }
    emit_message(quit ? "quit" : "eof", "All execution workers stopped and joined");
    hybrid::emit_diagnostic("health", "", "shutdown", failed ? "degraded" : "stopped",
                            failed ? "Supervisor exited after a failure" : "Supervisor exited cleanly");
    return failed ? 1 : 0;
}
} // namespace

int main(int argc, char** argv) {
    try {
        if (argc == 2 && std::string_view(argv[1]) == "--worker") { return hybrid::worker_main(); }
        if (argc == 1) { return run_cli(std::cin); }
        if (argc == 2 && std::string_view(argv[1]) == "--help") {
            emit_message("help", "hybrid_vmm [--script PATH]; enter help for commands");
            return 0;
        }
        if (argc != 3 || std::string_view(argv[1]) != "--script") { throw std::invalid_argument("Usage: hybrid_vmm [--script PATH]"); }
        std::ifstream script(argv[2], std::ios::binary);
        if (!script) { throw std::runtime_error("Cannot open the command script"); }
        return run_cli(script);
    } catch (const std::exception& error) {
        hybrid::emit_diagnostic("health", "", "initialize", "failed", error.what());
        emit_message("fatal", error.what());
        return 2;
    }
}
