# Atlas

[![Atlas Windows Release](https://github.com/theshantanujoshi/atlas/actions/workflows/windows-release.yml/badge.svg)](https://github.com/theshantanujoshi/atlas/actions/workflows/windows-release.yml)

Atlas is a virtual-machine monitor (VMM) prototype for Windows x64, written in
C++20 on the [Windows Hypervisor Platform](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform)
(WHP). Microsoft's hypervisor provides the privileged virtualization; Atlas
implements the layer above it: VM lifecycle, guest memory policy, guest setup and
exit handling, a bounded console device, one supervised worker process per VM, a
private supervisor–worker protocol, structured diagnostics and measurement.

Atlas executes **real guest instructions on the processor** through WHP. It is not
a simulator.

> **Release status.** Atlas is a prototype and is **not released or deployed**. The
> seven-day restricted-release qualification ended in an evidence-based **NO-GO**
> decision, and that decision is unchanged. The formal 24-hour soak qualification
> was not completed, so that gate is not independently demonstrated. See
> [current release gates](docs/release-gate-current.md) for the present
> engineering assessment. The GitHub App product direction and its current
> development status are described below; neither the private pilot nor local
> tests qualify a public or production deployment.

## Product direction

Atlas is being developed toward a GitHub App integration backed by a constrained
Windows WHP guest runtime. When GitHub requests a check suite, the intended
product runs a fixed, allowlisted Atlas workload on an approved Windows host and
reports a commit-bound Check Run. This is Atlas's product direction; the VMM is
the execution engine behind that integration, not a separate production
hypervisor offering.

The check reports whether Atlas's fixed guest workload ran successfully. It
does **not** build or test the repository's source code, execute GitHub Actions,
or run arbitrary repository content. The integration exists as a development
implementation with local mock coverage and a limited private pilot. Public
deployment and production qualification remain open; see the
[GitHub integration status](docs/integrations/github.md) and
[release gates](docs/release-gate-current.md).

## Why it exists

Atlas explores a *hybrid* design: hardware-level virtualization supplied by an
existing privileged hypervisor, combined with host-side management, devices and
supervision written as ordinary user-mode code. The engineering problem, the
original brief and how Atlas scoped it are in the
[problem statement](problem_statement.md); the design history is in
[ADR 0001 (WHP)](docs/adr/0001-whp.md) and
[ADR 0002 (worker processes)](docs/adr/0002-worker-processes.md).

The interesting part is not the hypervisor — Windows already has one — but the
layer above it: what a small, auditable, user-mode virtualization stack actually
has to get right. Guest memory policy, exit dispatch, cancellation, process
lifetime, cleanup ordering, and the discipline of never turning a failure into
a success. Atlas is written to make those properties explicit and testable.

## What it does

A supervisor process accepts CLI commands, admits up to eight VMs, and runs each
VM in its own worker process. Each worker owns one WHP partition with one vCPU
and three mapped 4 KiB guest pages, executes a built-in guest program, and
returns a validated result. Every reply is checked; a malformed or late reply, a
guest fault, a deadline overrun or a worker death marks the VM `failed` rather
than reporting success.

```text
Operator or script
      │  CLI commands (stdin or --script), JSON events on stdout
      ▼
hybrid_vmm.exe  — supervisor: CLI, VM registry, admission, diagnostics
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, 3 guest pages
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, 3 guest pages
      └─ …up to 8 VMs, each worker in its own kill-on-close Windows job
```

The supported workflow is: `create` → `configure` → `start` → `wait` → `delete`.
The full command reference, including every output field and exit code, is in the
[CLI reference](docs/cli.md).

The [GitHub App and Checks integration](docs/integrations/github.md) is the
intended product path: it runs a fixed Atlas guest when GitHub requests a check
suite. Local tests use a mock GitHub API; a limited private App pilot also
exercised webhooks and Checks. Its result is a host workload signal, not a test
of the commit's source code. Public deployment remains unqualified. See the
[Developer Program readiness assessment](docs/integrations/github-developer-program-readiness.md).

## What it does not do

Atlas is deliberately narrow. It is **not** a production hypervisor, a
Hyper-V replacement, an operating-system launcher, a general-purpose VM platform,
a container runtime, an arbitrary guest-execution platform, or a way to run
GitHub Actions or other external workloads inside guests.

| Not supported | Why it matters |
|---|---|
| Arbitrary guest images or code | Only 16 built-in 16-bit real-mode programs can run; there is no guest loader |
| Operating-system boot | Guests start at a fixed entry point with no firmware or bootloader |
| Storage, networking, device passthrough | The only device is scalar byte output on port `0xE9` |
| Multiple vCPUs, snapshots, live migration, persistence | One vCPU per VM; state exists only for the supervisor's lifetime |
| Remote or multi-user management in the base supervisor | The supervisor has a local CLI with a single trusted operator; Atlas's intended GitHub App integration is a separate development component with its own bounded webhook listener and trust model |
| A security sandbox | Workers run with the operator's full Windows token; jobs control lifetime, not privilege |

The authoritative list, with the reasoning behind each limit, is in
[limitations](docs/limitations.md); the trust boundaries and what they do *not*
protect are in the [security model](docs/security-model.md).

## Key properties

| Property | Where it comes from |
|---|---|
| Windows x64, C++20, MSVC, CMake | [`cmakelists.txt`](cmakelists.txt) |
| Hypervisor-backed execution on real silicon | WHP `WHvRunVirtualProcessor`; `whp_smoke` computes 42 in the guest |
| Process-per-VM supervision | Each VM gets its own worker in its own Windows job (`worker_launch`, `supervisor_death`) |
| Bounded guest execution | 1–60,000 ms deadline, 65,536-byte console cap, ≤100,000 handled exits |
| Controlled IPC | Anonymous pipes, versioned binary frames, ≤4,096-byte requests, ≤256 KiB replies, 5 s per exchange |
| Minimal guest address space | Three mapped 4 KiB pages; every other GPA is unmapped and traps |
| Explicit cleanup ordering | vCPU → unmaps → partition → RAM, with RAM retained if partition deletion fails |
| Structured diagnostics | Bounded JSON-lines records on stderr, never containing guest output |
| Reproducible builds | `/Brepro` Release links; clean rebuilds produce byte-identical executables |

## Quick start

**Prerequisites:** Windows x64 with the Windows Hypervisor Platform enabled,
MSVC with C++20, a Windows SDK providing `WinHvPlatform.h`, CMake 3.20+, and
PowerShell 7 (`pwsh`). Run the commands below in **Developer PowerShell** (or an
x64 Native Tools prompt) so that `cmake` and `ctest` are on `PATH`. Full
prerequisites and troubleshooting: [build guide](docs/build-and-test.md).

```powershell
git clone https://github.com/theshantanujoshi/atlas.git
cd atlas

# 1. Check that WHP can create and delete a partition and vCPU on this host
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition

# 2. Configure and build (Release)
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release

# 3. Run the supported workload
.\build\Release\hybrid_vmm.exe
```

At the prompt:

```text
create demo
configure demo
start demo
wait demo
delete demo
quit
```

The `wait` event reports the guest's real result:

```json
{"event":"wait","name":"demo","state":"stopped","outcome":"halted","rax":42,"output_hex":"2a", ...}
```

`rax: 42` is the guest's own arithmetic (`40 + 2`), `output_hex: "2a"` is the
single byte it wrote to the console, and `failure_stage: "none"` means the
supervisor validated the result against the payload's expectation. The process
exits 0.

## Architecture

The full design — components, ownership, the VM lifecycle state machine, IPC,
the WHP backend, guest exit handling, cancellation, cleanup, failure propagation
and thread synchronization — is in [architecture.md](architecture.md), with the
implementation facts in [guest execution](docs/guest-execution.md) and the
[wire protocol](docs/wire-protocol.md).

## Testing

```powershell
ctest --test-dir build -C Release --output-on-failure            # full suite; needs WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # host-only checks
```

The suite registers **32 tests** (31 without Python), of which **17 require WHP**
and run real guest code. A build or a policy-only run is *not* evidence that
guests executed. CI runs the policy tests on a GitHub-hosted runner and the full
suite on a self-hosted WHP runner, because hosted runners have no nested
virtualization. Layer definitions, the full test registry, labels, CI jobs and
evidence retention are in the [testing guide](docs/testing-guide.md).

Beyond CTest, the repository ships a 10-stage stress campaign:

```powershell
pwsh -NoProfile -File tools/stress/run-stress-suite.ps1 -All -Quick
```

All ten stages pass on the current tree. The campaign's Day 10 is an endurance
soak; in quick mode it runs a partial soak and says so, and a full 24-hour run
requires the frozen candidate and has not been performed. The campaign's design
is in [the 10-day stress series](docs/stress-testing-10-day-series.md).

## Project status

| Area | State |
|---|---|
| Implemented and tested | VM lifecycle, guest memory policy, bounded console I/O, worker supervision and job containment, supervisor–worker protocol and reply validation, structured diagnostics, benchmark harness |
| Verified on hardware | 17 real-WHP CTests on the reference host (the full 31-test suite passes), plus an accelerated stress run of 295 iterations (600 complete VM lifecycles, 320 start/stop cycles, 60 fault-injection runs, 10 forced supervisor deaths) with zero failures and zero orphans |
| Qualified for release | **Nothing.** The release decision is NO-GO |
| Experimental | The `loop`, `io-*`, `wrong-result`, `write-code`, `execute-data` and `unmapped-*` payloads are fault and cancellation fixtures, not business workloads |
| Planned | Future work is listed in the [roadmap](docs/roadmap.md); none of it is implemented |

The qualification tasks, their recorded evidence and the gaps behind each one
are in the [task ledger](tasks/todo.md) and the
[project status](docs/project-status.md) page. The decision record is
[day-7-t11-release-decision.md](docs/results/day-7-t11-release-decision.md); the
open remediations are REM-1 (performance), REM-2 (second host), REM-3 (24-hour
soak and host restart) and REM-4 (rollback rehearsal).

**On the soak.** The formal 24-hour soak qualification was not completed.
Therefore that gate is not independently demonstrated by a 24-hour run. The
accelerated stress above is additional confidence from short, complete,
repeated lifecycles and is explicitly *not* a substitute; the independent soak
analyzer used during the audit returned `overall_passed: false` for the same
reason.

## Documentation

| Start with | For |
|---|---|
| [Architecture](architecture.md) | Components, processes, IPC, VM lifecycle, WHP backend, failure handling |
| [Documentation index](docs/readme.md) | Every document, by audience and status |
| [CLI reference](docs/cli.md) · [diagnostic schema](docs/diagnostic-schema.md) | Using Atlas and reading its output |
| [Build guide](docs/build-and-test.md) · [testing guide](docs/testing-guide.md) | Building, testing and CI |
| [Security model](docs/security-model.md) · [limitations](docs/limitations.md) | Trust boundaries, protections and residual risks |
| [Recovery runbook](docs/recovery-runbook.md) | Operator recovery procedures |
| [Release contract](docs/release-contract.md) · [gate checklist](docs/release-gate-checklist.md) | Release scope, host matrix and gates |
| [Final audit, 2026-11-12](docs/results/final-release-audit-2026-11-12.md) | Current-tree audit: findings, fixes, stress evidence, item-by-item qualification |

## Contributing

Contributions are welcome; see [contributing.md](contributing.md) for the
environment, code standards, testing obligations, evidence rules and the pull
request checklist. Agent-assisted work follows
[operating_protocol.md](operating_protocol.md) and
[skill_usage.md](skill_usage.md). Before opening a pull request, run the link
check so that cross-references resolve:

```powershell
pwsh -NoProfile -File tools/check-doc-links.ps1
```

## License

Atlas is released under the [MIT License](license).

```text
MIT License — Copyright (c) 2026 Shantanu Joshi
```

The license covers this repository's source, tests, documentation and tooling.
The release contract's exclusions still apply: Atlas is not certified for
production isolation, and the licensed code is provided without warranty. See
[limitations](docs/limitations.md) for what the software does and does not
guarantee.

## Repository layout

| Path | Contents |
|---|---|
| `src/`, `include/hybrid/` | Supervisor, worker, protocol, VM, WHP backend, payloads, benchmark |
| `tests/` | C++ test executables, PowerShell scenario tests, a Python test, fixtures |
| `tools/` | WHP probe, recovery, soak, stress, fuzz, benchmark summary, release packaging and documentation checks |
| `docs/` | Design, reference, operations and governance documents |
| `docs/results/` | Dated qualification evidence; never edited |
| `tasks/` | Project plan and task ledger |
| `.agents/skills/` | Project-specific skills for agent-assisted work |
