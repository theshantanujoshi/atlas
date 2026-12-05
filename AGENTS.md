# AGENTS.md

Guidance for coding agents working in the Atlas repository.

## Project overview

Atlas is a Windows x64 C++20 virtual-machine monitor (VMM) prototype on the
Windows Hypervisor Platform (WHP), with an additive PowerShell 7 GitHub App +
Checks integration in `integration/github/`. Atlas is **not** released or
deployed; the restricted-release decision remains **NO-GO**
([project status](docs/project-status.md)).

- `include/hybrid/`, `src/`: `hybrid_policy` (`config.cpp`, `payload.cpp`, no WHP calls), `hybrid_backend` (`backend.cpp`, `vm.cpp`, `diagnostics.cpp`), `hybrid_control` (`wire.cpp`, `worker_vm.cpp`, `worker_server.cpp`, `worker_transport.cpp`), `hybrid_vmm` (`main.cpp`), `hybrid_benchmark` (`benchmark.cpp`).
- `integration/github/`: loopback webhook listener, GitHub App/Checks client, fixed workload policy (`config/workloads.json`), durable journal, and local named-pipe Atlas adapter.
- `tests/`, `tools/`: C++, PowerShell, and Python tests (`cmakelists.txt`), WHP probe, soak/stress/fuzz harnesses, release packager/verifier, doc link checker, and publication scanner.
- `.agents/skills/`: eight Atlas-specific WHP/VMM engineering skills (`hypervisor-workflow-orchestrator`, `vcpu-lifecycle`, `guest-memory-management`, `device-and-io-virtualization`, `host-hypervisor-bridge`, `hypervisor-security-review`, `hypervisor-benchmarking`, `virtualization-research`).
- `docs/`: maintained design, how-to, reference, integration, and release governance docs ([index](docs/readme.md)); `docs/results/` is immutable dated evidence; `docs/archive/` holds superseded briefs and historical plans.
- `tasks/`: `tasks/plan.md` (seven-day plan) and `tasks/todo.md` (governed task ledger; do not use `tasks/plan.md` as a progress log).

## Verified build, test, and doc commands

Run build and CTest commands from a Windows x64 Developer PowerShell (or x64 Native Tools prompt) with `pwsh` 7+ on `PATH`:

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure            # 32 tests (31 without Python); requires WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # 15 host-only tests (hosted CI subset)
ctest --test-dir build -C Release -L hardware --output-on-failure # 17 real-WHP tests
ctest --test-dir build -C Release -R '^<name>$' -V               # single test with full output
pwsh -NoProfile -File tools/check-doc-links.ps1                  # relative links and anchors (CTest: doc_links)
pwsh -NoProfile -File tools/Test-PublicationContent.ps1          # publication hygiene (CTest: publication_content)
```

CI in [`.github/workflows/windows-release.yml`](.github/workflows/windows-release.yml) runs `-L policy` on `windows-2022` and the full Release suite plus candidate packaging on a self-hosted `whp` runner (skipped for fork PRs).

## Authoritative rules and gotchas

- **Source of truth:** Treat the codebase, `architecture.md`, `problem_statement.md`, `docs/release-contract.md`, `tasks/plan.md`, and `tasks/todo.md` as authoritative. Ask the project owner before changing release scope, acceptance criteria, architectural boundaries, or task status in `tasks/todo.md`.
- **Fail closed, never fake passes:** Treat malformed guest input, worker replies, timeouts, handle inheritance, job ownership, and cleanup as security- and reliability-critical boundaries. Never convert failures or skips into passes, never weaken tests to make a run pass, and never write guest output into stderr diagnostics.
- **Evidence discipline:** A build or `-L policy` pass does not prove WHP guest execution. Never edit, reformat, rename, or delete dated records under `docs/results/`. Release packaging (`tools/package-release.ps1`) requires a clean checkout and exact toolchain parity with `docs/results/toolchain.json`.
- **Keep changes minimal:** Respect library boundaries (`hybrid_policy` must not call WHP), prefer C++20 stdlib and Win32/WHP APIs over external dependencies, and release every owned handle/partition/allocation explicitly.
- **Publication and owner authority:** Never commit secrets, personal contacts, or unaccepted hostnames (`publication_content` enforces `tools/publication-accepted-findings.txt`). Do not commit, push, deploy, register apps, or mutate external GitHub/host state without explicit owner approval.
- **Test environment gotchas:** Keep `HYBRID_TEST_WORKER_MODE` and `HYBRID_TEST_PROBE_CAPABILITY` unset outside their tests; run `hardware` and `github_pipeline` tests on a quiet host so timing checks do not flake.
