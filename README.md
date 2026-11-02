# Atlas

Atlas is a virtual-machine monitor (VMM) prototype for Windows x64, written in
C++20 on the [Windows Hypervisor Platform](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform)
(WHP). Microsoft's hypervisor performs the privileged virtualization; Atlas
implements the layer above it: VM lifecycle, guest memory policy, guest setup and
exit handling, a bounded console device, one supervised worker process per VM, a
private supervisor–worker protocol, diagnostics and measurement.

Atlas executes real guest instructions on the processor through WHP. It is not a
simulator, and it is not a general-purpose hypervisor, an operating-system
launcher, a cloud provisioning system or a production isolation boundary. Guests
are 16 built-in 16-bit x86 programs; there is no way to load other guest code.

## Why it exists

Atlas explores a *hybrid* design: hardware-level virtualization supplied by an
existing hypervisor, combined with host-side management, devices and
supervision written as ordinary user-mode code. The original brief is in the
[problem statement](PROBLEM_STATEMENT.md).

## How it works

```text
Operator or script
      │  CLI commands (stdin or --script)
      ▼
hybrid_vmm.exe  — supervisor: CLI, VM registry, admission, diagnostics
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, guest RAM
      ├─ anonymous pipes ─► hybrid_vmm.exe --worker ─► WHP partition, 1 vCPU, guest RAM
      └─ …up to 8 VMs, each worker in its own kill-on-close Windows job
```

The supervisor launches one worker process per VM and exchanges bounded,
versioned binary frames with it. Each worker owns one WHP partition with one
vCPU and three mapped 4 KiB pages (code, data, stack). The only guest device is
single-byte output to port `0xE9`. Every reply from a worker is validated; a
malformed or late reply, a guest fault, a deadline overrun or a worker exit marks
the VM `failed` rather than reporting success. See the
[architecture](ARCHITECTURE.md) for the full design.

## Capabilities and limits

| Area | Implemented |
|---|---|
| VMs | Up to 8 per supervisor, one worker process, WHP partition and vCPU each |
| Lifecycle | `create`, `configure`, `start`, `wait`, `stop`, `inspect`, `list`, `delete` |
| Guest memory | 64 KiB–16 MiB per VM, page-aligned, 128 MiB across all reservations; three mapped pages, all other GPAs unmapped |
| Guests | 16 built-in real-mode payloads: 4 positive workloads (`smoke`, `memory`, `benchmark`, `console-burst`) and fault and cancellation fixtures |
| Console | Port `0xE9`, single-byte output, 65,536 bytes per run |
| Execution limits | 1–60,000 ms guest deadline; 5 s per supervisor–worker exchange |
| Interfaces | Local CLI with JSON output on stdout and JSON diagnostics on stderr |

**Not supported:** arbitrary guest images, operating-system boot, storage,
networking, device passthrough, multiple vCPUs, persistence, snapshots, live
migration, remote management, multi-user operation, and running GitHub Actions
or other external workloads inside guests. The supervisor and workers run as the
operator's Windows account; worker jobs control lifetime but are not a sandbox.
See [limitations](docs/limitations.md) and the [security model](docs/security-model.md).

## Requirements

- Windows x64 with Windows Hypervisor Platform enabled
- MSVC with C++20 and a Windows SDK that includes `WinHvPlatform.h` and
  `WinHvPlatform.lib`
- CMake 3.20 or newer
- PowerShell 7 (`pwsh`), required to configure and run the test suite
- Python 3 (optional, for the benchmark summary and its test)

The only approved and tested host is Windows 11 x64 build 26300 on an AMD Ryzen 5
5600H (row A of the [release contract](docs/release-contract.md)). It is not
qualified for release: the release decision is NO-GO and the T10 run on it failed
two benchmark gates. Other machines may work but are untested.

## Build and run

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition   # check WHP
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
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

The `wait` event shows `"state":"stopped"`, `"outcome":"halted"`, `"rax":42` and
`"output_hex":"2a"`: the guest computed 40 + 2, wrote `*` to the console and
halted. `hybrid_vmm.exe --script FILE` reads the same commands from a file. The
[build guide](docs/build-and-test.md) covers prerequisites and troubleshooting;
the [CLI reference](docs/cli.md) covers every command, field and exit code.

## Testing

```powershell
ctest --test-dir build -C Release --output-on-failure            # full suite; needs WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # no WHP required
```

The suite registers 24 tests (23 if Python is not found). The 13 `hardware` tests
need WHP, and all of them except `whp_setup` run real guests; a build or a
policy-only run is not evidence that guests executed. CI runs the policy tests on a GitHub-hosted runner and the full
suite on a self-hosted WHP runner. See the [testing guide](docs/testing-guide.md).

## Project status

Atlas is a prototype. A seven-day restricted-release qualification (tasks T1–T12)
produced a frozen release candidate (commit `4cd75c8`) and ended in an
evidence-based **NO-GO** decision; Atlas is not released or deployed. All twelve
tasks are checked in the [task ledger](tasks/todo.md): T1–T4, T6, T7 and T11 by
retained evidence, and T5, T8, T9, T10 and T12 by explicit owner decision,
although their acceptance criteria were not fully met. The [project status](docs/project-status.md)
page gives the evidence and gaps for each task, and the
[decision record](docs/results/day-7-t11-release-decision.md) lists the open
remediations. Planned work, including a proposed GitHub integration, is in the
[roadmap](docs/roadmap.md); none of it is implemented.

## Documentation

| Start with | For |
|---|---|
| [Architecture](ARCHITECTURE.md) | Components, processes, IPC, VM lifecycle, WHP backend, failure handling |
| [Documentation index](docs/README.md) | Every document, by audience and status |
| [CLI reference](docs/cli.md) and [diagnostic schema](docs/diagnostic-schema.md) | Using Atlas and reading its output |
| [Build guide](docs/build-and-test.md) and [testing guide](docs/testing-guide.md) | Building, testing and CI |
| [Contributing](CONTRIBUTING.md) | Workflow, standards and evidence rules |
| [Security model](docs/security-model.md) and [limitations](docs/limitations.md) | Trust boundaries, protections and residual risks |
| [Recovery runbook](docs/recovery-runbook.md) | Operator recovery procedures |
| [Release contract](docs/release-contract.md) | Release scope, host matrix and gates |

## Repository layout

| Path | Contents |
|---|---|
| `src/`, `include/hybrid/` | Supervisor, worker, protocol, VM, WHP backend, payloads, benchmark |
| `tests/` | C++ test executables, PowerShell scenario tests, a Python test, fixtures |
| `tools/` | WHP probe, recovery, soak, fuzz, benchmark summary and release packaging scripts |
| `docs/` | Design, reference, operations and governance documents |
| `docs/results/` | Dated qualification evidence; never edited |
| `tasks/` | Project plan and task ledger |
| `.agents/skills/` | Project-specific skills for agent-assisted work |
