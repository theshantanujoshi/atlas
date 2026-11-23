# Atlas

[![Atlas Windows Release](https://github.com/theshantanujoshi/atlas/actions/workflows/windows-release.yml/badge.svg)](https://github.com/theshantanujoshi/atlas/actions/workflows/windows-release.yml)

Atlas is a virtual-machine monitor (VMM) prototype for Windows x64, written in
C++20 on the [Windows Hypervisor Platform](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform)
(WHP). Microsoft's hypervisor provides privileged virtualization; Atlas
implements the user-mode layer above it: VM lifecycle, guest memory policy,
guest setup and exit handling, a bounded console device, one supervised worker
process per VM, a private supervisor–worker protocol, structured diagnostics,
and repeatable measurement.

Atlas executes **real guest instructions on the processor** through WHP. It is not
a simulator.

> **Release status (as of 2026-11-23).** Atlas is an unreleased prototype and is
> **not deployed**. The seven-day restricted-release qualification ended in an
> evidence-based **NO-GO** decision, and that decision is unchanged. The formal
> 24-hour soak qualification was not completed (longest attempt reached
> 18 h 55 min 29 s before host power loss) and was owner-deferred on
> 2026-11-18. See [current release gates](docs/release-gate-current.md) and
> [project status](docs/project-status.md).

## Product direction

Atlas is being developed toward a GitHub App integration backed by its
constrained Windows WHP guest runtime. When GitHub requests a check suite, the
intended product runs a fixed, allowlisted Atlas workload (`atlas-ci-v1`) on an
approved Windows host and reports a commit-bound Check Run. The VMM is the
constrained execution engine behind that integration, not a general-purpose
hypervisor offering.

The check reports whether Atlas's fixed guest workload ran successfully. It
does **not** fetch, build, or test the repository's source code, execute GitHub
Actions, or run arbitrary repository content. The integration in
`integration/github/` is a development implementation with local mock suites and
a historical private pilot (2026-11-13); public deployment and production
qualification remain open. See the
[GitHub integration guide](docs/integrations/github.md) and
[Developer Program readiness](docs/integrations/github-program-and-actions.md#1-developer-program-readiness).

## Why it exists

Atlas explores a *hybrid* design: hardware-level virtualization supplied by an
existing privileged hypervisor, combined with host-side management, devices, and
supervision written as ordinary user-mode code. The original brief and scope are
in [problem_statement.md](problem_statement.md); design history is in
[ADR 0001 (WHP)](docs/adr/0001-whp.md) and
[ADR 0002 (worker processes)](docs/adr/0002-worker-processes.md).

## What it does

A supervisor process (`hybrid_vmm.exe`) accepts CLI commands, admits up to eight
VMs (128 MiB aggregate RAM), and runs each VM in its own worker process inside a
kill-on-close Windows Job Object. Each worker owns one WHP partition with one
vCPU and three mapped 4 KiB guest pages, runs a built-in guest program, and
returns a validated result. Every reply is checked; malformed or late replies,
guest faults, deadline overruns, or worker crashes fail closed rather than
reporting success.

```text
Operator or script (or local Atlas GitHub adapter)
      │  CLI commands (stdin or --script), JSON events on stdout
      ▼
hybrid_vmm.exe  — supervisor: CLI, VM registry, admission, diagnostics
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, 3 guest pages
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, 3 guest pages
      └─ …up to 8 VMs, each worker in its own kill-on-close Windows job
```

The supported lifecycle workflow is `create` → `configure` → `start` → `wait` →
`delete`; see the [CLI reference](docs/cli.md) for syntax, JSON fields, and exit
codes.

## What it does not do

Atlas is deliberately narrow. It is **not** a production hypervisor, a Hyper-V
replacement, an operating-system launcher, a general-purpose VM platform, a
container runtime, an arbitrary guest-execution service, or a GitHub Actions
runner.

| Not supported | Why it matters |
|---|---|
| Arbitrary guest images or code | Only 16 built-in 16-bit real-mode programs exist in `src/payload.cpp`; there is no guest loader |
| Operating-system boot | Guests start at a fixed real-mode entry point with no firmware or bootloader |
| Storage, networking, device passthrough | The only device is scalar byte output on port `0xE9` |
| Multiple vCPUs, snapshots, live migration, persistence | One vCPU per VM; state exists only for the supervisor's lifetime |
| Multi-tenant or remote management in the core CLI | The supervisor uses a local CLI with a trusted operator; the additive GitHub integration has a loopback receiver behind a planned TLS proxy |
| A security sandbox | Workers run with the operator's Windows token; jobs control lifetime, not privilege |

See [limitations](docs/limitations.md) and the
[security model](docs/security-model.md) for the authoritative boundary list.

## Key properties

| Property | Source of truth |
|---|---|
| Windows x64, C++20, MSVC, CMake | [`cmakelists.txt`](cmakelists.txt) |
| Hypervisor-backed execution on real silicon | WHP `WHvRunVirtualProcessor`; `whp_smoke` computes 42 in guest code |
| Process-per-VM supervision | Each VM gets one worker in one kill-on-close Windows job (`worker_launch`, `supervisor_death`) |
| Bounded guest execution | 1–60,000 ms deadline, 65,536-byte console cap, ≤100,000 handled exits |
| Controlled IPC | Anonymous pipes, binary protocol v3, ≤4,096 B requests, ≤256 KiB replies, 5 s exchange bound |
| Minimal guest address space | Three mapped 4 KiB pages (`0x1000` RX, `0x2000` RW, `0x3000` RW); all other GPAs unmapped |
| Explicit cleanup ordering | vCPU → unmaps → partition → RAM, retaining RAM if partition deletion fails |
| Structured diagnostics | Bounded JSON-lines records on stderr, never containing guest output |
| Reproducible Release builds | `/Brepro` Release links producing byte-identical executables on clean rebuilds |

## Quick start

**Prerequisites:** Windows x64 with Windows Hypervisor Platform enabled, MSVC
with C++20 and a Windows SDK providing `WinHvPlatform.h`, CMake 3.20+, and
PowerShell 7 (`pwsh`). Run in **Developer PowerShell** (or an x64 Native Tools
prompt); see the [build guide](docs/build-and-test.md) for setup and
troubleshooting.

```powershell
git clone https://github.com/theshantanujoshi/atlas.git
cd atlas

# 1. Verify WHP can create and delete an empty partition and vCPU
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition

# 2. Configure and build (Release)
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release

# 3. Run the supported smoke workload interactively
.\build\Release\hybrid_vmm.exe
```

Enter:

```text
create demo
configure demo
start demo
wait demo
delete demo
quit
```

The `wait` event prints the guest's actual computation (`rax: 42`,
`output_hex: "2a"`, `state: "stopped"`, `outcome: "halted"`,
`failure_stage: "none"`), and `hybrid_vmm.exe` exits `0`.

## Testing

```powershell
ctest --test-dir build -C Release --output-on-failure            # full suite (32 tests); needs WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # 15 host-only tests
```

[`cmakelists.txt`](cmakelists.txt) registers **32 tests** (**31** without Python
3): **15** carry the `policy` label (host-only) and **17** carry the `hardware`
label (real WHP execution, including `github_pipeline`). A build or `policy`
run alone does not prove guests execute. CI runs `policy` on a GitHub-hosted
`windows-2022` runner and the full suite on a self-hosted WHP runner. See the
[testing guide](docs/testing-guide.md).

Atlas also includes a 10-stage stress campaign (`tools/stress/`):

```powershell
pwsh -NoProfile -File tools/stress/run-stress-suite.ps1 -All -Quick
```

Quick mode exercises all ten stages in minutes; full Day 10 endurance mode
requires the frozen candidate and does not substitute for the unmet 24-hour soak
gate. See [the 10-day stress suite guide](docs/stress-testing-10-day-series.md).

## Project status

| Area | State (as of 2026-11-23) |
|---|---|
| Core VMM & supervision | Implemented and tested: VM lifecycle, GPA policy, scalar port `0xE9` console, worker Job Object containment, wire protocol v3, diagnostics, benchmark harness |
| Verified on hardware (Host A) | Complete **32/32** Release CTest suite (17 real-WHP `hardware` tests + 15 `policy` tests), including `github_unit` (135 cases) and `github_pipeline` (38 cases) |
| Release qualification | **NO-GO.** Day 7 decision stands; see [current release gates](docs/release-gate-current.md) and the [2026-11-18 campaign report](docs/results/final-report-2026-11-18.md) |
| Open remediations | **REM-1** (performance) and **REM-4** (rollback) passed on the 2026-11-12 candidate and remain open for the current tree; **REM-2** (Host B) is pending execution; **REM-3** (24-hour soak & host restart) is owner-deferred |
| Planned / out of scope | See [roadmap](docs/roadmap.md) and [limitations](docs/limitations.md) |

## Documentation

The full index organized by Diátaxis type is in [docs/readme.md](docs/readme.md).

| Area | Start with |
|---|---|
| Setup & verification | [Build guide](docs/build-and-test.md) · [Testing guide](docs/testing-guide.md) |
| Reference | [CLI reference](docs/cli.md) · [Diagnostic schema](docs/diagnostic-schema.md) · [Wire protocol](docs/wire-protocol.md) · [Guest execution](docs/guest-execution.md) |
| Architecture & security | [Architecture](architecture.md) · [Security model](docs/security-model.md) · [Limitations](docs/limitations.md) · [Security policy](security.md) |
| GitHub integration | [Architecture & trust model](docs/integrations/github.md) · [Security](docs/integrations/github-security.md) · [Validation & pilot](docs/integrations/github-validation.md) · [Deployment runbook](docs/integrations/github-deployment.md) |
| Operations & governance | [Recovery runbook](docs/recovery-runbook.md) · [Release contract](docs/release-contract.md) · [Current gates](docs/release-gate-current.md) · [2026-11-18 report](docs/results/final-report-2026-11-18.md) |

## Contributing and agent guidelines

See [contributing.md](contributing.md) for code standards, testing obligations,
and the pull-request checklist, and [`AGENTS.md`](AGENTS.md) for agent rules
and verified commands. Before opening a PR that edits Markdown, validate links
and publication hygiene:

```powershell
pwsh -NoProfile -File tools/check-doc-links.ps1
pwsh -NoProfile -File tools/Test-PublicationContent.ps1
```

## License

Atlas is released under the [MIT License](license) (`Copyright (c) 2026 Shantanu Joshi`),
subject to the non-production warranty and qualification exclusions documented in
[limitations](docs/limitations.md).

## Repository layout

| Path | Contents |
|---|---|
| `src/`, `include/hybrid/` | C++20 supervisor, worker, protocol, VM, WHP backend, payloads, benchmark |
| `integration/github/` | PowerShell 7 GitHub App webhook service, policy engine, journal, and Atlas adapter |
| `tests/` | C++ test executables, PowerShell scenario/integration suites, Python summarizer test, fixtures |
| `tools/` | WHP probe, recovery, soak, stress (`tools/stress/`), fuzz, packaging, doc-link, and publication checks |
| `docs/` | Maintained documentation ([index](docs/readme.md)), GitHub guides (`docs/integrations/`), immutable evidence (`docs/results/`), and archive (`docs/archive/`) |
| `tasks/` | Seven-day release plan (`plan.md`) and governed task ledger (`todo.md`) |
| `.agents/skills/` | Project-specific WHP/VMM engineering skills |
