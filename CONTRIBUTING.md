# Contributing to Atlas

Thank you for contributing to the Atlas Windows x64 virtual-machine monitor prototype.

Atlas is governed by strict engineering standards, reproducible build discipline, and the Codex Operating Protocol.

---

## 1. Operating Protocol & Bounded Authority

All contributors (human and agentic) must follow the rules defined in [`OPERATING_PROTOCOL.md`](OPERATING_PROTOCOL.md):

- **Authority is Bounded:** Do not independently alter release scope, acceptance criteria, or architectural boundaries.
- **One Task at a Time:** Work on exactly one explicitly scoped task.
- **Task Tracking:** Use [`tasks/todo.md`](tasks/todo.md) as the authoritative task ledger.
- **Inspect Before Changing:** Verify current Git status, inspect relevant headers and tests before editing.
- **Minimal Changes:** Favor standard library and native Win32/WHP APIs over new dependencies (follow the `ponytail` principle).
- **No Hidden Skips:** A test passing on one host does not prove support on another. Never convert a failure or skip into a pass.

---

## 2. Prerequisites & Development Environment

- **Host Operating System:** Windows 11 x64 (build 26300 or newer recommended) with Windows Hypervisor Platform (WHP) enabled.
- **Compiler:** Visual Studio 2022 (MSVC toolset v143 or newer) with C++20 support (`/std:c++20 /permissive- /W4`).
- **Build System:** CMake 3.20 or newer.
- **Shell & Tools:** PowerShell 7 (`pwsh`) is required for running the test suite. Python 3 (`py -3`) is used for benchmark summarization.
- **Windows SDK:** Windows 10/11 SDK containing `WinHvPlatform.h` and `WinHvPlatform.lib`.

---

## 3. Local Build & Test Workflow

From an x64 Developer PowerShell:

```powershell
# 1. Verify WHP availability
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition

# 2. Configure CMake project
cmake -S . -B build -G "Visual Studio 17 2022" -A x64

# 3. Build Release configuration
cmake --build build --config Release

# 4. Run the full CTest suite (24 tests)
ctest --test-dir build -C Release --output-on-failure

# 5. Run only real-WHP hardware tests
ctest --test-dir build -C Release -L hardware --output-on-failure
```

---

## 4. Coding Standards

- **Standard:** ISO C++20.
- **Warnings:** Compile cleanly with `/W4` under MSVC. Warnings should be treated as errors.
- **Architecture Boundaries:**
  - `hybrid_policy`: Pure policy, configuration validation, deterministic payload definitions. Zero WHP API calls.
  - `hybrid_backend`: WHP interaction, partition lifecycle, vCPU registers, page mapping, guest execution, diagnostics.
  - `hybrid_control`: Anonymous pipes, wire protocol framing, worker process supervision, Windows Job Object lifetime.
  - `hybrid_vmm`: CLI frontend and supervisor admission control.
- **Memory Safety:** Use RAII for all Win32 handles (`HANDLE`), memory buffers (`VirtualAlloc`/`VirtualFree`), and WHP partition handles (`WHV_PARTITION_HANDLE`).
- **Error Handling:** Propagate errors explicitly using structured diagnostics on stderr (`docs/diagnostic-schema.md`). Do not leak guest data into host diagnostics.

---

## 5. Protected Release Evidence

Files under [`docs/results/`](docs/results/) contain formal cryptographic evidence, historical qualification records, and frozen candidate artifacts:

- **DO NOT** edit, reformat, or delete any file in `docs/results/`.
- **DO NOT** modify the frozen release candidate (`4cd75c8ff49c55802f1ccff00a6bd7e62de20493`).
- All new benchmark runs must output to `build/` or a separate scratch directory, not overwriting `docs/results/`.

---

## 6. Pull Request Checklist

Before submitting a pull request:

1. [ ] Ensure the full Release CTest suite passes 100% on a real WHP host.
2. [ ] Ensure all relative Markdown links in documentation are valid.
3. [ ] Verify that no untracked binaries or scratch directories are committed.
4. [ ] Verify that `.gitignore` correctly excludes build artifacts.
5. [ ] Update [`tasks/todo.md`](tasks/todo.md) with relevant task notes.
