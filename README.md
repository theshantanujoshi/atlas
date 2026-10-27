# Hybrid WHP VMM prototype - Atlas

A Windows x64 C++20 virtual-machine monitor using Windows Hypervisor Platform.
The project owns lifecycle management, guest memory policy and bounded console
I/O; Microsoft's existing hypervisor supplies privileged virtualization.

Real freestanding x86 guests run through WHP. Each VM has an owned worker
process because the target WHP setup rejected a second live partition mapping
in one process. The local supervisor uses bounded private pipes and owns worker
jobs. The full Release suite currently passes 13/13 entries, including real
1/2/4/8-VM isolation, malformed protocol and supervisor-death cases. A
30-sample CPU/native, cold-start and console benchmark is recorded. The owner
reviewed its workload-specific performance criteria; every limit passes on the
recorded target. The [acceptance audit](docs/results/acceptance-audit.md) maps
the implementation and direct evidence to the project requirements.
This is not a production hypervisor or a general-purpose OS launcher.

## Build and run

Use Windows x64 with WHP available and Visual Studio C++ Build Tools, CMake and
a Windows SDK. Open Developer PowerShell in this directory:

```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
./build/Release/hybrid_vmm.exe
./build/Release/hybrid_benchmark.exe --samples 30 --warmups 3
```

Try `create demo`, `configure demo`, `start demo`, `wait demo`, `inspect demo`,
then `quit`. The guest computes 42, emits `*` and halts. See the
[CLI guide](docs/cli.md) for scripts, limits, output and exit codes.

## Project references

- [Problem statement](PROBLEM_STATEMENT.md) and [skill usage](SKILL_USAGE.md).
- [Approved architecture](docs/architecture-design.md), [process amendment](docs/architecture-process-amendment.md), [decision records](docs/adr/0001-whp.md)
  and [glossary](docs/glossary.md).
- [Build/setup instructions](docs/build-and-test.md) and [guest execution](docs/guest-execution.md).
- [Benchmark and full-test host specifications](BENCH_SPECS.md).
- [Operator recovery runbook](docs/recovery-runbook.md).
- [Functional evidence](docs/results/functional-results.md),
  [benchmark report](docs/results/benchmark-report.md),
  [requirements ledger](docs/project-status.md) and [implementation progress](docs/implementation-progress.md).

Hardware tests must actually execute; an unsupported target is not a passing
hardware result. A successful build or policy suite alone does not establish
guest isolation. See the approved design for security assumptions and scope.
