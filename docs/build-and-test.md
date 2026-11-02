# Build and test prerequisites

The implementation targets Windows x64 and C++20. The architecture is approved.
The full C++ prototype and its real-WHP Release test suite build and run on the
recorded target. The reviewed benchmark criteria and final acceptance audit
are recorded under `docs/results/`.

## Native toolchain

Install or repair **Visual Studio Build Tools** using Visual Studio Installer.
Select the **Desktop development with C++** workload, including:

- MSVC x64/x86 compiler and linker;
- C++ CMake tools for Windows;
- a Windows 10 or Windows 11 SDK with `WinHvPlatform.h` and `WinHvPlatform.lib`.

The full Visual Studio IDE is optional. Microsoft documents the
[C++ command-line tools](https://learn.microsoft.com/en-us/cpp/build/building-on-the-command-line)
and [Build Tools workload components](https://learn.microsoft.com/en-us/visualstudio/install/workload-component-id-vs-build-tools).

CLI installation from the owner's PowerShell terminal (accept the Windows
administrator prompt if shown):

```powershell
winget install --id Microsoft.VisualStudio.2022.BuildTools --exact --source winget --accept-package-agreements --accept-source-agreements --override "--wait --passive --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

The owner authorized this installation and subsequently enabled full access.
Winget completed successfully. Verified tools: Visual Studio Build Tools 2022
17.14.42, MSVC 19.44.35229 (toolset 14.44.35207), CMake 3.31.6-msvc6 and Windows
SDK 10.0.26100.0, including the WHP header and x64 import library.

Use an **x64 Native Tools Command Prompt** or **Developer PowerShell** for the
installed version. Verify `cl` and `cmake --version` work there. Installation
discovery can use Visual Studio Installer's `vswhere.exe`; a directory containing
old headers alone does not establish a usable installation.

The previous incomplete Visual Studio 2019 installation is not used. The 2022
installation is usable, even if compiler/CMake commands are absent from a
regular terminal's PATH. No virtualization features or boot settings were changed.

## Existing target feasibility probe

From the project root in PowerShell 7:

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
```

The first command queries hypervisor presence. The second explicitly creates an
empty partition, sets one processor, sets up the partition, creates a vCPU, then
deletes both. Output is JSON containing each API result and cleanup outcomes.
Exit 0 means the requested checks succeeded; exit 1 means failure or unsupported.
`-ProbePartition -WhatIf` queries capability but does not create a partition;
it reports `partition_probe: not-run`, `success: false`, and exits 1 because
the requested probe did not occur.

This probe establishes target API feasibility only. It executes no guest and
does not itself establish memory isolation, correctness or performance. The C++
hardware tests and benchmark supply those scoped observations separately.

The latest [raw partition probe](results/whp-preflight.json) records S_OK for
partition/vCPU setup and cleanup on the current target. Both live probe runs
succeeded. PowerShell syntax parsing passed; PSScriptAnalyzer was unavailable.

## Full C++ build and tests

From Developer PowerShell for the installed Build Tools, use:

```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
./build/Release/hybrid_benchmark.exe --samples 30 --warmups 3 > build/benchmark-samples.csv
py -3 tools/summarize-benchmark.py build/benchmark-samples.csv > build/benchmark-summary.json
```

CTest runs the script-based checks with PowerShell 7 or newer. Configuration
rejects older versions, including a Windows PowerShell 5.1 path cached by an
earlier build; that cached path is replaced by `pwsh` from `PATH`. If no suitable
PowerShell is available, pass `-DBUILD_TESTING=OFF` to build without tests.

The first policy build failed on the three missing validation functions. The
2026-10-30 local debugging audit ran the then-current Release suite on the
reference WHP host and passed 23/23, including policy, wire fuzzing, real WHP
execution and isolation, worker/process failure, CLI, recovery, benchmark,
probe-contract, and package-verifier checks. The current suite contains 24 tests on `main`. Run `ctest` against the source and
build under review; a historical count does not validate a changed suite. The
dated 2026-10-24
[functional results](results/functional-results.md) and
[raw test log](results/functional-test-output.txt) remain the unmodified 12-test
historical run; they must not be read as evidence for later source changes. The
[benchmark report](results/benchmark-report.md), raw CSV and metadata distinguish
actual target execution from host-only policy/fault injection checks. The
benchmark command requires the same WHP capability as the hardware tests.
The current benchmark dispatches independent worker `start` requests and the
immediate overlap inspections concurrently. This preserves the fixed workload,
native comparison, warmups, samples, and requirement that every CPU worker be
observed running, while preventing serialized control polling from consuming the
short workload before later workers are observed. The retained 2026-10-24 CSV
was produced by its recorded binary; a release candidate must be remeasured and
must not silently combine rows from the two harness revisions.

GitHub Actions builds and runs host-only policy/wire/evidence checks on a hosted
Windows runner. GitHub documents hosted runners as virtual machines and says
[nested virtualization is not officially supported](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners),
so real WHP tests require a Windows x64 self-hosted runner carrying the custom
`whp` label. GitHub's [self-hosted label routing](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/use-in-a-workflow)
supports that selection. The hardware job probes partition/vCPU creation first
and fails distinctly when WHP is unsupported or preflight itself fails;
unsupported is never reported as a passed hardware suite.

API references: [capabilities](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
[property codes and types](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvpartitionpropertydatatypes),
[partition setup](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvsetuppartition),
[vCPU creation](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcreatevirtualprocessor).
