#include "hybrid/payload.hpp"

#include <stdexcept>

namespace hybrid {
std::vector<std::string> payload_names() {
    return {"smoke", "loop", "io-input", "io-width", "io-port", "io-string", "io-rep", "io-quota", "wrong-result",
            "memory", "write-code", "execute-data", "unmapped-read", "unmapped-write", "benchmark", "console-burst"};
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
    if (name == "memory") {
        // mov eax,[0x2000]; add eax,1; mov [0x2000],eax; hlt (operand-size overrides).
        return {"memory", {0x66, 0xa1, 0, 0x20, 0x66, 0x83, 0xc0, 1, 0x66, 0xa3, 0, 0x20, 0xf4}, seed + 1, "", seed};
    }
    if (name == "benchmark") {
        // BITS 16 with 32-bit operand overrides. Two scalar console exits
        // bracket the integer loop; EAX is saved around the final marker.
        // mov al,'*';out 0xe9,al;mov eax,[0x2000];mov ecx,100000000
        // repeat: imul eax,eax,1664525;add eax,1013904223;dec ecx;jnz repeat
        // mov [0x2000],eax;push eax;mov al,'*';out 0xe9,al;pop eax;hlt
        std::uint32_t expected = seed;
        for (std::uint32_t index = 0; index < benchmark_iterations; ++index) {
            expected = expected * 1664525u + 1013904223u;
        }
        return {"benchmark", {0xb0,0x2a,0xe6,0xe9, 0x66,0xa1,0x00,0x20,
                              0x66,0xb9,0x00,0xe1,0xf5,0x05,
                              0x66,0x69,0xc0,0x0d,0x66,0x19,0x00,
                              0x66,0x05,0x5f,0xf3,0x6e,0x3c,
                              0x66,0x49,0x75,0xef,
                              0x66,0xa3,0x00,0x20,0x66,0x50,
                              0xb0,0x2a,0xe6,0xe9,0x66,0x58,0xf4},
                expected, "**", seed};
    }
    if (name == "console-burst") {
        // mov cx,4096; mov al,'*'; repeat: out 0xe9,al; dec cx; jnz repeat; hlt
        return {"console-burst", {0xb9,0x00,0x10,0xb0,0x2a,0xe6,0xe9,0x49,0x75,0xfb,0xf4},
                42, std::string(4096, '*'), seed};
    }
    if (name == "write-code") { return {"write-code", {0xc7, 0x06, 0, 0x10, 0xff, 0xff, 0xf4}, 0, "", seed}; }
    if (name == "execute-data") { return {"execute-data", {0xe9, 0xfd, 0x0f}, 0, "", 0xf4f4f4f4}; }
    if (name == "unmapped-read") { return {"unmapped-read", {0xa1, 0, 0x40, 0xf4}, 0, "", seed}; }
    if (name == "unmapped-write") { return {"unmapped-write", {0xc7, 0x06, 0, 0x40, 0xad, 0xde, 0xf4}, 0, "", seed}; }
    throw std::invalid_argument("Unknown built-in guest payload");
}
} // namespace hybrid
