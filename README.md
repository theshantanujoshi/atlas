# Hybrid WHP VMM prototype

A Windows x64 C++20 virtual-machine monitor using Windows Hypervisor Platform.
The project owns lifecycle management, guest memory policy and bounded console
I/O; Microsoft's existing hypervisor supplies privileged virtualization.

Real freestanding x86 guests now run through WHP. The current Release suite
passes six CTest entries covering configuration policy, backend cleanup, guest
arithmetic/console exits, invalid I/O, cancellation/lifecycle and the local CLI.
Isolation/scalability experiments, benchmarks and full release acceptance remain
in progress. This is not a production hypervisor or a general-purpose OS launcher.

## Build and run

Use Windows x64 with WHP available and Visual Studio C++ Build Tools, CMake and
a Windows SDK. Open Developer PowerShell in this directory:

```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
./build/Release/hybrid_vmm.exe
```

Try `create demo`, `configure demo`, `start demo`, `wait demo`, `inspect demo`,
then `quit`. The guest computes 42, emits `*` and halts. See the
[CLI guide](docs/cli.md) for scripts, limits, output and exit codes.

## Project references

- [Problem statement](PROBLEM_STATEMENT.md) and [skill usage](SKILL_USAGE.md).
- [Approved architecture](docs/architecture-design.md), [decision record](docs/adr/0001-whp.md)
  and [glossary](docs/glossary.md).
- [Build/setup instructions](docs/build-and-test.md) and [guest execution](docs/guest-execution.md).
- [Functional evidence](docs/results/functional-results.md),
  [requirements ledger](docs/project-status.md) and [implementation progress](docs/implementation-progress.md).

Hardware tests must actually execute; an unsupported target is not a passing
hardware result. A successful build or policy suite alone does not establish
guest isolation. See the approved design for security assumptions and scope.
