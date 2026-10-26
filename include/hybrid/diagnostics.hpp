#pragma once

#include <string_view>

namespace hybrid {
// Host-only, bounded JSON-lines diagnostics on stderr. Never pass guest output.
void emit_diagnostic(std::string_view event, std::string_view vm,
                     std::string_view stage, std::string_view outcome,
                     std::string_view message) noexcept;
}
