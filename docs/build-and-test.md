# Build and test prerequisites

The implementation targets Windows x64 and C++20. The architecture is approved;
the C++ implementation and test targets are still pending. The commands below
describe prerequisites and the existing feasibility probe, not a completed build.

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

The owner authorized this installation. Agent execution could not launch the
winget app alias, and the session policy rejected an elevated retry. No
installation has been established. This command requests the recommended C++
workload components; verify the actual compiler, CMake and SDK after it finishes.

Use an **x64 Native Tools Command Prompt** or **Developer PowerShell** for the
installed version. Verify `cl` and `cmake --version` work there. Installation
discovery can use Visual Studio Installer's `vswhere.exe`; a directory containing
old headers alone does not establish a usable installation.

Current observed state: Visual Studio 2019 has some MSVC headers but no compiler
bin directory; `vswhere` reports no installed products, and the Windows SDK
Include directory is absent. Compiler/CMake commands are not found on PATH.
Sandbox downloads cannot connect to the attempted package endpoints. Installing
or repairing system tools therefore requires an action outside this agent's
workspace. No Windows features or boot settings are changed by the project.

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
`-ProbePartition -WhatIf` queries capability but does not create a partition.

This probe establishes target API feasibility only. It executes no guest and
does not establish guest memory isolation, correctness, performance, or a working
C++ backend. These remain mandatory later acceptance gates.

The latest [raw partition probe](results/whp-preflight.json) records S_OK for
partition/vCPU setup and cleanup on the current target. Both live probe runs
succeeded. PowerShell syntax parsing passed; PSScriptAnalyzer was unavailable.

## First C++ test increment

The CMake target and policy tests are prepared. Configuration functions are
declared but not implemented, pending the first compiled failing test run.
After tool installation, use:

```powershell
cmake -S . -B build -A x64
cmake --build build --config Release
ctest --test-dir build -C Release -R policy --output-on-failure
```

The current scaffold is expected to fail linking because validation definitions
are absent. No compiled test has run yet: the attempted configure command failed
because `cmake` could not be found. Implement policy only after confirming that
failure on the usable toolchain, then rerun the tests to establish GREEN.

API references: [capabilities](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
[property codes and types](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvpartitionpropertydatatypes),
[partition setup](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvsetuppartition),
[vCPU creation](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcreatevirtualprocessor).
