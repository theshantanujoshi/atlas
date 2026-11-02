# Atlas

Atlas is a Windows x64 virtual-machine monitor (VMM) prototype written in C++20. It runs small, built-in x86 guests through the Windows Hypervisor Platform (WHP) API. Microsoft's hypervisor handles privileged CPU virtualization and guest physical mapping enforcement. Atlas implements guest setup, VM lifecycle, a local management CLI, worker supervision, bounded communication, console output, diagnostics, and measurement.

The prototype executes real guest instructions. It is not a simulator, an OS launcher, a general guest-image loader, or a production isolation product. The current restricted-release effort is governed by the [release contract](docs/release-contract.md); passing prototype tests does not authorize deployment.

## Project state

The prototype's functional and workload-specific benchmark objectives were demonstrated on the recorded reference host. The seven-day restricted release cycle concluded at Day 7 with an evidence-based **NO-GO** decision (see the [Day 7 decision record](docs/results/day-7-t11-release-decision.md) and [go/no-go checklist](docs/release-gate-checklist.md)). While security boundaries (T2, T3, T7) and candidate provenance (T6) passed, candidate performance gates (T10), 24-hour continuous soak and host restart (T9), and second-host qualification (T8) failed or remained incomplete. Consequently, staged rollout (T12) is blocked. Consult [tasks/todo.md](tasks/todo.md) for the complete task ledger, the [soak report](docs/results/day-6-t9-soak-report.md) for reliability findings, and the [benchmark report](docs/results/day-6-t10-host-a-benchmark-report.md) for performance results.

T6 produced a frozen candidate from commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`. Its clean CI run and local rebuild each passed 18/18 Release CTests on real WHP with no skips (the current active suite on `main` contains 24 tests). The [candidate record](docs/results/day-4-t6-candidate.md) identifies the artifact, checksums, exact toolchain, and evidence limits. That historical result does not assert that every future machine or checkout passes.

## System design

```text
Trusted local operator or script
             |
             v
hybrid_vmm.exe supervisor: CLI, VM registry, admission, diagnostics
             |
             +-- private pipe --> worker process --> one WHP partition/vCPU/guest
             +-- private pipe --> worker process --> one WHP partition/vCPU/guest
             +-- ... up to eight VM reservations
```

The supervisor launches the same executable in an internal worker mode for each VM. Each worker owns one `Vm`, WHP partition, vCPU, and private guest RAM. The supervisor owns the VM registry and worker jobs; closing an owned Windows job terminates its worker. Requests and replies use versioned, bounded anonymous-pipe frames. A five-second control transaction limit is separate from each guest's execution deadline. Malformed frames, child death, and timeouts produce explicit failures, not successful VM results.

The one-worker-per-VM design was adopted after a second live partition mapping failed when two WHP partitions shared a process on the target host. The [process amendment](docs/architecture-process-amendment.md) records the reproduction and decision. The implemented [architecture](ARCHITECTURE.md) traces the CLI, worker protocol, VM lifecycle, backend, guest memory, and trust boundaries.

VM states are `created`, `ready`, `running`, `stopping`, `stopped`, and `failed`. `create` reserves a name and worker; `configure` creates the WHP backend and maps the guest; `start` runs the guest; `wait` observes completion; `stop` cancels and joins execution; `delete` releases the reservation. A failed VM retains diagnostics and must be deleted and recreated. VM configurations and results do not survive supervisor exit.

### Guest execution

Guests are built-in, deterministic 16-bit x86 programs stored as bytes in `src/payload.cpp`; no external assembler or guest image is needed. Each VM has one vCPU. The backend maps three 4 KiB guest physical address (GPA) pages: code at `0x1000` (read/execute), data at `0x2000` (read/write), and stack at `0x3000` (read/write). Other addresses remain unmapped. The guest's only device is scalar byte output to port `0xE9`, with at most 65,536 output bytes per run.

The `smoke` guest computes `42`, emits `*` (hex `2a`), and halts. Positive built-in workloads also include `memory`, `benchmark`, and `console-burst`. `loop` and the invalid I/O, mapping, and result payloads are controlled fault fixtures. The [guest execution guide](docs/guest-execution.md) explains registers, payloads, exits, memory permissions, and expected results.

### Scope and trust limits

The intended operator is a trusted local Windows user. The supervisor and workers run under that user's account. Worker processes and jobs manage ownership and lifetime; they are not an operating-system security sandbox. Windows, WHP, and trusted host code remain dependencies. Atlas does not provide arbitrary guest-code loading, OS boot, storage, networking, device passthrough, remote management, persistence, snapshots, live migration, confidential computing, or a multi-user service. See [limitations](docs/limitations.md) and the [release contract](docs/release-contract.md) before interpreting isolation results or proposing deployment.

| Limit | Current value |
|---|---|
| VM topology | One worker, WHP partition, and vCPU per VM; at most eight reservations |
| Guest RAM | 64 KiB–16 MiB per VM, page-aligned; at most 128 MiB aggregate commitment |
| Guest deadline | 1–60,000 ms, distinct from the five-second control bound |
| Console | Port `0xE9` byte output only; 65,536-byte cap |
| Worker protocol | 4,096-byte request and 256 KiB reply bounds; no network listener |

## Requirements and local build

The CMake project requires a Windows x64 C++20 toolchain. Use Visual Studio Build Tools 2022 with the **Desktop development with C++** workload, MSVC, CMake, and a Windows SDK containing `WinHvPlatform.h` and `WinHvPlatform.lib`. The full Visual Studio IDE is optional. WHP must be enabled and functional for guest tests. Use an x64 Developer PowerShell or Native Tools environment so the compiler and CMake are on `PATH`; PowerShell 7 (`pwsh`) is used for project scripts. [Build and test prerequisites](docs/build-and-test.md) covers installation and host probing.

From the repository root:

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
```

The probe reports WHP capability plus partition/vCPU creation and cleanup. It does **not** execute a guest. Real-WHP CTests do. A build, a policy-only test, or a skipped hardware test is not proof of guest execution. The approved reference row is Windows 11 x64 build 26300 on AMD Ryzen 5 5600H with actual WHP execution. Other Windows/CPU combinations need their own qualification for release use. The current reference toolchain versions and frozen candidate identity are in the [candidate record](docs/results/day-4-t6-candidate.md).

These commands are documented from the CMake configuration, scripts, and recorded candidate run. They were not rerun for this README revision; run them on the target host and retain the output when claiming a new result.

### Run the CLI

After building, launch the interactive supervisor:

```powershell
.\build\Release\hybrid_vmm.exe
```

At its prompt, enter:

```text
create demo
configure demo
start demo
wait demo
inspect demo
delete demo
quit
```

The `wait` result for the default `smoke` payload should show `state: stopped`, `rax: 42`, and `output_hex: 2a`. The executable also accepts `--script PATH` for a command file. Standard output contains JSON events; standard error carries bounded host diagnostics. Preserve both streams when investigating a failure. Once a command or VM fails, the process retains a nonzero status even if a later smoke VM succeeds. [The CLI reference](docs/cli.md) documents syntax, defaults, states, JSON fields, validation, and exit codes.

### Tests and measurements

`CMakeLists.txt` defines policy and wire tests, actual WHP setup/smoke/I/O/lifecycle/isolation tests, CLI and diagnostics tests, process and recovery tests, and benchmark-evidence checks. `ctest --test-dir build -C Release --output-on-failure` runs the complete configured suite (24 tests on `main`); `ctest --test-dir build -C Release -L hardware --output-on-failure` selects real-WHP-labeled tests. Use `-V` for detailed passing-test output when preserving drill evidence. The [functional results](docs/results/functional-results.md) and [acceptance audit](docs/results/acceptance-audit.md) explain which observed runs support the prototype objectives and their limits.

`hybrid_benchmark.exe` measures startup, guest/native CPU work, resource use, output, and VM-count behavior. The [benchmark report](docs/results/benchmark-report.md) explains workload definitions, clock boundaries, raw samples, and historical results. Those prototype results are not the pending frozen-candidate, two-host release measurements. The [release contract](docs/release-contract.md) fixes the release thresholds and evidence requirements.

## Recovery and release process

The [recovery runbook](docs/recovery-runbook.md) covers unsupported WHP, failed guests, unresponsive workers, supervisor death, host restart, and rollback. Historical operator clearance guidelines are archived in [T5-operator-clearance-guide.md](docs/archive/T5-operator-clearance-guide.md). A tabletop answer is a proposed route; actual WHP drills, host restarts, and rollbacks require separate recorded execution evidence.

GitHub Actions uses a hosted Windows job for build and policy checks and a labeled Windows x64 self-hosted runner for the real-WHP job. The [workflow](.github/workflows/windows-release.yml) packages a traceable candidate and retains CI evidence. A PR, passing hosted job, or frozen archive does not itself pass the release gates. The [release contract](docs/release-contract.md), [risk register](docs/release-risk-register.md), and [gate checklist](docs/release-gate-checklist.md) define the restricted-release decision.

## Repository guide

| Path | What to find there |
|---|---|
| `src/main.cpp`, `src/config.cpp` | CLI supervisor, command handling, validation and admission |
| `src/worker_vm.cpp`, `src/worker_transport.cpp`, `src/wire.cpp`, `src/worker_server.cpp` | Worker lifetime, pipes, protocol and dispatch |
| `src/vm.cpp`, `src/backend.cpp`, `src/payload.cpp` | VM state, WHP operations, built-in guest bytes and exit handling |
| `src/benchmark.cpp`, `src/diagnostics.cpp` | Measurement and structured host diagnostics |
| `include/hybrid/` | Public interfaces for these components |
| `tests/` | Policy, hardware, CLI, process, recovery and benchmark checks |
| `tools/` | WHP probe, recovery recorder/smoke check, benchmark summary and release packaging utilities |
| `docs/` and `docs/results/` | Design, operations, release rules, dated observations and evidence reviews |
| `tasks/todo.md` | Current task decisions and progress history |

Start with the [problem statement](PROBLEM_STATEMENT.md) for the original objectives, [architecture](ARCHITECTURE.md) for implementation flow, [CLI reference](docs/cli.md) for use, [build guide](docs/build-and-test.md) for setup, and [task tracker](tasks/todo.md) for current work. Dated result files are evidence for their stated commit and host, not evergreen claims about the current workspace.
