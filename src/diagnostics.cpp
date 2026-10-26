#include "hybrid/diagnostics.hpp"

#include <cstdio>
#include <iomanip>
#include <mutex>
#include <sstream>
#include <string>

namespace hybrid {
namespace {
std::string quoted(std::string_view input, std::size_t limit) {
    std::ostringstream stream;
    stream << '"';
    for (const unsigned char byte : input.substr(0, limit)) {
        if (byte == '"' || byte == '\\') { stream << '\\' << static_cast<char>(byte); }
        else if (byte < 0x20 || byte >= 0x7f) {
            stream << "\\u00" << std::hex << std::setw(2) << std::setfill('0') << static_cast<unsigned>(byte);
        } else { stream << static_cast<char>(byte); }
    }
    stream << '"';
    return stream.str();
}
} // namespace

void emit_diagnostic(std::string_view event, std::string_view vm,
                     std::string_view stage, std::string_view outcome,
                     std::string_view message) noexcept {
    try {
        static std::mutex mutex;
        const auto line = std::string{"{\"event\":"} + quoted(event, 32) +
            ",\"vm\":" + quoted(vm, 32) + ",\"stage\":" + quoted(stage, 32) +
            ",\"outcome\":" + quoted(outcome, 32) + ",\"message\":" + quoted(message, 512) + "}\n";
        std::lock_guard lock(mutex);
        std::fwrite(line.data(), 1, line.size(), stderr);
        std::fflush(stderr);
    } catch (...) {
        // Diagnostics must not change VM lifetime or hide the original failure.
    }
}
} // namespace hybrid
