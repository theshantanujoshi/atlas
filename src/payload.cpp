#include "hybrid/payload.hpp"

#include <stdexcept>

namespace hybrid {
std::vector<std::string> payload_names() {
    return {"smoke", "loop", "io-input", "io-width", "io-port", "io-string", "io-rep", "io-quota", "wrong-result"};
}

Payload make_payload(std::string_view name, std::uint32_t seed) {
    if (name == "smoke") {
        // BITS 16: mov ax,40; add ax,2; out 0xe9,al; hlt
        return {"smoke", {0xb8, 0x28, 0x00, 0x05, 0x02, 0x00, 0xe6, 0xe9, 0xf4}, 42, "*", seed};
    }
    if (name == "loop") {
        // BITS 16: jmp $ (host cancellation is required).
        return {"loop", {0xeb, 0xfe}, 0, "", seed};
    }
    if (name == "io-input") { return {"io-input", {0xb8, 0x2a, 0, 0xe4, 0xe9, 0xf4}, 42, "*", seed}; }
    if (name == "io-width") { return {"io-width", {0xb8, 0x2a, 0, 0xe7, 0xe9, 0xf4}, 42, "*", seed}; }
    if (name == "io-port") { return {"io-port", {0xb8, 0x2a, 0, 0xe6, 0x80, 0xf4}, 42, "*", seed}; }
    if (name == "io-string" || name == "io-rep") {
        // mov ax,42; mov dx,0xe9; mov si,0x2000; mov cx,1; [rep] outsb; hlt
        std::vector<std::uint8_t> code{0xb8, 0x2a, 0, 0xba, 0xe9, 0, 0xbe, 0, 0x20, 0xb9, 1, 0};
        if (name == "io-rep") { code.push_back(0xf3); }
        code.push_back(0x6e);
        code.push_back(0xf4);
        return {std::string(name), std::move(code), 42, "*", 42};
    }
    if (name == "io-quota") {
        // mov al,42; repeat: out 0xe9,al; jmp repeat
        return {"io-quota", {0xb0, 0x2a, 0xe6, 0xe9, 0xeb, 0xfc}, 42, "", seed};
    }
    if (name == "wrong-result") { return {"wrong-result", {0xf4}, 42, "", seed}; }
    throw std::invalid_argument("Unknown built-in guest payload");
}
} // namespace hybrid
