# Build and test prerequisites

The implementation targets Windows x64 and C++20. The architecture is approved.
The configuration policy library and its 34 Release test cases build and pass;
the guest-execution backend and remaining acceptance tests are in progress.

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
`-ProbePartition -WhatIf` queries capability but does not create a partition.

This probe establishes target API feasibility only. It executes no guest and
does not establish guest memory isolation, correctness, performance, or a working
C++ backend. These remain mandatory later acceptance gates.

The latest [raw partition probe](results/whp-preflight.json) records S_OK for
partition/vCPU setup and cleanup on the current target. Both live probe runs
succeeded. PowerShell syntax parsing passed; PSScriptAnalyzer was unavailable.

## First C++ test increment

From Developer PowerShell for the installed Build Tools, use:

```powershell
cmake -S . -B build -A x64
cmake --build build --config Release
ctest --test-dir build -C Release -R policy --output-on-failure
```

The first build failed on the three missing validation functions. After
implementation, the Release build and current CTest suite pass: 34 policy cases,
0 failures. These are host policy checks and do not establish guest execution.

API references: [capabilities](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
[property codes and types](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvpartitionpropertydatatypes),
[partition setup](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvsetuppartition),
[vCPU creation](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcreatevirtualprocessor).
