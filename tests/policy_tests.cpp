#include "hybrid/config.hpp"
#include "hybrid/payload.hpp"

#include <cstdint>
#include <functional>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>

namespace {
int passed = 0;
int failed = 0;

void test(const std::string& name, const std::function<void()>& body) {
    try {
        body();
        ++passed;
        std::cout << "PASS " << name << '\n';
    } catch (const std::exception& error) {
        ++failed;
        std::cerr << "FAIL " << name << ": " << error.what() << '\n';
    }
}

void rejects(const std::function<void()>& operation) {
    try {
        operation();
    } catch (const std::invalid_argument&) {
        return;
    }
    throw std::runtime_error("invalid input was accepted");
}
} // namespace

int main() {
    using hybrid::VmConfig;
    using hybrid::validate_budget;
    using hybrid::validate_config;
    using hybrid::validate_range;
    constexpr std::uint64_t mib = 1024 * 1024;

    // A missing validation branch must admit the corresponding invalid input
    // and fail its test. Assertions execute in Release; they do not use assert().
    test("accepts documented default VM", [] { validate_config(VmConfig{"vm1"}); });
    test("accepts permitted name punctuation", [] { validate_config(VmConfig{"vm-01_a.b"}); });
    test("accepts 32-character name", [] { validate_config(VmConfig{std::string(32, 'a')}); });
    test("rejects empty name", [] { rejects([] { validate_config(VmConfig{""}); }); });
    test("rejects 33-character name", [] { rejects([] { validate_config(VmConfig{std::string(33, 'a')}); }); });
    test("rejects space in name", [] { rejects([] { validate_config(VmConfig{"vm 1"}); }); });
    test("rejects path separator", [] { rejects([] { validate_config(VmConfig{"vm/1"}); }); });
    test("rejects non-ASCII name", [] { rejects([] { validate_config(VmConfig{"vm\xC3\xA9"}); }); });
    test("rejects punctuation at start", [] { rejects([] { validate_config(VmConfig{".vm"}); }); });
    test("rejects unknown payload", [] { rejects([] { validate_config(VmConfig{"vm1", "unknown"}); }); });
    test("rejects empty payload", [] { rejects([] { validate_config(VmConfig{"vm1", ""}); }); });
    test("accepts loop payload", [] { validate_config(VmConfig{"vm1", "loop"}); });
    test("benchmark payload has known 100000000-step checksums", [] {
        for (const auto [seed, expected] : {std::pair{0u, 0x428c0500u}, std::pair{1u, 0xcf434901u},
                                            std::pair{0x12345678u, 0xab803b78u}, std::pair{0xffffffffu, 0xb5d4c0ffu}}) {
            const auto payload = hybrid::make_payload("benchmark", seed);
            if (payload.expected_rax != expected || payload.initial_data != seed || payload.expected_output != "**") {
                throw std::runtime_error("Benchmark kernel or expected output differs from known vector");
            }
        }
        validate_config(VmConfig{"bench", "benchmark"});
    });
    test("accepts minimum RAM", [] { validate_config(VmConfig{"vm1", "smoke", 65536}); });
    test("accepts maximum RAM", [=] { validate_config(VmConfig{"vm1", "smoke", 16 * mib}); });
    test("rejects zero RAM", [] { rejects([] { validate_config(VmConfig{"vm1", "smoke", 0}); }); });
    test("rejects RAM below guest layout", [] { rejects([] { validate_config(VmConfig{"vm1", "smoke", 4096}); }); });
    test("rejects unaligned RAM", [=] { rejects([=] { validate_config(VmConfig{"vm1", "smoke", mib + 1}); }); });
    test("rejects oversized RAM", [=] { rejects([=] { validate_config(VmConfig{"vm1", "smoke", 16 * mib + 4096}); }); });
    test("accepts shortest deadline", [=] { validate_config(VmConfig{"vm1", "smoke", mib, 1}); });
    test("accepts longest deadline", [=] { validate_config(VmConfig{"vm1", "smoke", mib, 60000}); });
    test("rejects zero deadline", [=] { rejects([=] { validate_config(VmConfig{"vm1", "smoke", mib, 0}); }); });
    test("rejects excessive deadline", [=] { rejects([=] { validate_config(VmConfig{"vm1", "smoke", mib, 60001}); }); });

    test("admits first VM", [=] { validate_budget(0, 0, mib); });
    test("admits eighth VM at total limit", [=] { validate_budget(7, 112 * mib, 16 * mib); });
    test("rejects ninth VM", [=] { rejects([=] { validate_budget(8, 8 * mib, mib); }); });
    test("rejects byte beyond total limit", [=] { rejects([=] { validate_budget(1, 128 * mib, 1); }); });
    test("rejects overflow in budget sum", [] { rejects([] {
        validate_budget(1, std::numeric_limits<std::uint64_t>::max(), 1);
    }); });
    test("rejects empty requested allocation", [] { rejects([] { validate_budget(0, 0, 0); }); });

    test("accepts range ending at capacity", [] { validate_range(4095, 1, 4096); });
    test("accepts full range", [] { validate_range(0, 4096, 4096); });
    test("rejects empty range", [] { rejects([] { validate_range(0, 0, 4096); }); });
    test("rejects range starting at capacity", [] { rejects([] { validate_range(4096, 1, 4096); }); });
    test("rejects range crossing capacity", [] { rejects([] { validate_range(4095, 2, 4096); }); });
    test("rejects unsigned range overflow", [] { rejects([] {
        validate_range(std::numeric_limits<std::uint64_t>::max() - 1, 4,
                       std::numeric_limits<std::uint64_t>::max());
    }); });

    std::cout << passed << " passed; " << failed << " failed\n";
    return failed == 0 ? 0 : 1;
}
