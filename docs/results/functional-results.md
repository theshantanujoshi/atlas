# Functional results — implementation in progress

Target observed on 2026-10-24: Windows build 26300, x64 process, AMD Ryzen 5
5600H, six cores/twelve logical processors, HP Victus 15-fb0xxx. WHP reports a
hypervisor present. Physical versus nested execution has not been independently
established. WMI reports firmware virtualization enabled but SLAT false; that
WMI flag is not used as a readiness gate because real WHP setup/execution works.

Toolchain: Visual Studio Build Tools 2022 17.14.42, MSVC 19.44.35229, CMake
3.31.6-msvc6, Windows SDK 10.0.26100.0. Release x64 configuration.

## Current executed checks

| CTest entry | Executed behavior | Latest outcome |
|---|---|---|
| policy | 34 configuration, budget and range cases; Release assertions remain active | Pass |
| whp_setup | Ten real setup/map/inspect/delete cycles; acquisition failure injection at each stage; cleanup errors visible | Pass |
| whp_smoke | Actual guest arithmetic 40+2, byte output `*`, RAX=42, halt; one I/O and one halt exit | Pass |
| whp_io | Input, word output, wrong port, string and REP rejection; exact 64 KiB cap; incorrect-result HLT rejected | Pass |

The full current CTest run passes 4/4 entries. The
[raw CTest output](functional-test-output.txt) records the actual execution.
These results do not yet satisfy the full project requirements. Lifecycle,
isolation, concurrent VMs, sustained resource use, baseline/performance and
release acceptance remain pending. No production-security conclusion is drawn.

## Reproduction

From Developer PowerShell in the repository:

```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
ctest --test-dir build -C Release --output-on-failure
```

Hardware entries are required and have process-level timeouts. An unavailable
hypervisor fails these tests; it cannot count as a passing hardware acceptance.
Injected failures test host cleanup behavior and are not guest-isolation results.
