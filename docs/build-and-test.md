# Development setup and build guide

This guide covers the prerequisites, configuration, build and first run of
Atlas. Test execution is covered in the [testing guide](testing-guide.md) and
measurement in [benchmarking](benchmarking.md). Commands are run from the
repository root in PowerShell 7 unless stated otherwise.

## Prerequisites

| Requirement | Details |
|---|---|
| Host | Windows x64 with **Windows Hypervisor Platform** (WHP) enabled and the hypervisor running. CMake refuses a non-Windows or 32-bit toolchain. |
| CPU and firmware | An x64 processor with hardware virtualization (Intel VT-x or AMD-V) and second-level address translation, with virtualization enabled in firmware, as the Windows hypervisor requires. The only tested CPU is an AMD Ryzen 5 5600H. Do not rely on the WMI SLAT flag; it reported false on that host while WHP worked. Use the probe below. |
| Compiler | MSVC with C++20 support, from Visual Studio or Visual Studio Build Tools with the **Desktop development with C++** workload. The full IDE is optional. |
| Windows SDK | A version that provides `WinHvPlatform.h` and the x64 `WinHvPlatform.lib`. |
| CMake | 3.20 or newer (the Visual Studio component is sufficient). |
| PowerShell 7 (`pwsh`) | Required to configure the test suite and to run the project scripts. Windows PowerShell 5.1 is not supported. |
| Python 3 | Optional; needed for the `benchmark_summary` test and for `tools/summarize-benchmark.py`. |

Hardware tests and guest execution need WHP. A build alone does not. Enabling
WHP is a Windows feature change (Settings, or the *Windows Hypervisor Platform*
optional feature) that usually requires a restart; make that change deliberately
and record it.

### Installing the toolchain

One way to install the Build Tools from an elevated or interactive terminal:

```powershell
winget install --id Microsoft.VisualStudio.2022.BuildTools --exact --source winget --accept-package-agreements --accept-source-agreements --override "--wait --passive --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
winget install --id Microsoft.PowerShell --exact --source winget
```

Use an **x64 Native Tools Command Prompt** or **Developer PowerShell** so that
`cl` and `cmake` are on `PATH`, and check `cmake --version`. A directory that
merely contains old SDK headers is not a usable installation.

### Checking WHP

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1                  # capability query only
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition  # also create and delete an empty partition and vCPU
```

The probe prints JSON with the result of each WHP call and exits 0 only when
every requested check succeeded (exit 1 for failure or an unsupported host).
`-ProbePartition -WhatIf` skips partition creation and therefore reports failure.
The probe executes no guest; it shows that partition and vCPU setup work on this
host, not that guests run correctly. Do not rely on the WMI SLAT or firmware
virtualization flags: they can read `False` while WHP works, because the
hypervisor is already running.

## Configure and build

```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
```

- The generator above is the one used by CI and by the recorded release
  candidate. Other Visual Studio generators (for example
  `"Visual Studio 18 2026"`) also build the project, but produce different
  binaries from the recorded candidate toolchain.
- With `BUILD_TESTING` on (the default), configuration fails if PowerShell 7 or
  newer is not found. A Windows PowerShell 5.1 path cached by an older build
  directory is discarded and replaced by `pwsh` from `PATH`. To build without
  tests: `cmake -S . -B build -A x64 -DBUILD_TESTING=OFF`.
- If Python 3 is not found, configuration warns and the `benchmark_summary` test
  is not registered.
- The project compiles with `/W4 /permissive- /EHsc`; warnings are not treated
  as errors, but new code should build without warnings. Release links of
  `hybrid_vmm` and `hybrid_benchmark` use `/Brepro` so that clean rebuilds with
  the same toolchain can produce identical executables; the
  [T6 candidate record](results/day-4-t6-candidate.md) reports two such builds
  with identical hashes.

### Build configurations

The Visual Studio generators are multi-configuration, so the configuration is
chosen at build and test time (`--config` and `-C`). **Release** is the only
configuration that CI builds, that the documented commands use and that release
evidence records; `/Brepro` applies only to Release links. Debug and the other
standard configurations are available but are not tested by this project.

Outputs in `build/Release/`:

| File | Purpose |
|---|---|
| `hybrid_vmm.exe` | Supervisor CLI; also the worker executable (`--worker`, internal) |
| `hybrid_benchmark.exe` | Benchmark harness; launches `hybrid_vmm.exe` from the same directory |
| `policy_tests.exe`, `wire_tests.exe`, `wire_fuzz.exe`, `worker_launch_tests.exe`, `worker_tests.exe`, `worker_fixture.exe`, `adversarial_tests.exe`, `adversarial_fixture.exe`, `hardware_tests.exe` | Test executables and fixtures (built when `BUILD_TESTING` is on) |

## First run

```powershell
.\build\Release\hybrid_vmm.exe
```

Enter, one per line:

```text
create demo
configure demo
start demo
wait demo
delete demo
quit
```

The `wait` event for the default `smoke` guest reports `"state":"stopped"`,
`"rax":42` and `"output_hex":"2a"`. The [CLI reference](cli.md) documents every
command, field and exit code.

## Run the tests

```powershell
ctest --test-dir build -C Release --output-on-failure            # complete suite, needs WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # host-only checks
```

See the [testing guide](testing-guide.md) for the registry, labels, real-WHP
requirements and CI.

## Troubleshooting

| Problem | Resolution |
|---|---|
| `The approved prototype requires a Windows x64 toolchain` | Configure with `-A x64` from a 64-bit toolchain on Windows |
| `PowerShell 7 (pwsh) is required for the test suite` | Install PowerShell 7 and open a new terminal, or use `-DBUILD_TESTING=OFF` |
| `Cannot determine the PowerShell version` | The selected `pwsh` failed to run; check `pwsh -NoProfile -Command '$PSVersionTable'` |
| `WinHvPlatform.h` or `WinHvPlatform.lib` not found | Install a Windows SDK that includes the Hypervisor Platform headers and x64 library |
| `cl` or `cmake` not recognized | Use Developer PowerShell or the x64 Native Tools prompt |
| Hardware tests fail with `UNSUPPORTED: WHP hypervisor absent` | Enable Windows Hypervisor Platform, restart, and rerun the probe |
| `WHvCreatePartition` or `WHvSetupPartition` fails | Rerun `tools/probe-whp.ps1 -ProbePartition`; check virtualization in firmware and other software that owns the hypervisor |

## Reference-host setup record

The release candidate was built on reference host A (Windows 11 x64 build 26300,
AMD Ryzen 5 5600H) with Visual Studio Build Tools 2022 17.14, MSVC toolset
14.44.35207 (compiler 19.44.35229.0), CMake 3.31.6-msvc6 and Windows SDK
10.0.26100.0, installed with the `winget` command above. The exact toolchain is
recorded in [`results/toolchain.json`](results/toolchain.json) and the candidate's
identity in the [T6 candidate record](results/day-4-t6-candidate.md);
`tools/package-release.ps1` refuses to package with a different toolchain. The
raw partition probe from that host is
[`results/whp-preflight.json`](results/whp-preflight.json). These are dated
records for that host; they do not establish that any other host is supported.

The first functional run on 2026-10-24 is retained as
[functional results](results/functional-results.md) with its
[raw test log](results/functional-test-output.txt); it reflects the 12-test
suite of that date, not the current suite. GitHub documents hosted runners as
virtual machines without official
[nested virtualization support](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners),
which is why real-WHP CI uses a self-hosted runner.

## References

- [Command-line C++ builds](https://learn.microsoft.com/en-us/cpp/build/building-on-the-command-line)
- [Visual Studio Build Tools workloads](https://learn.microsoft.com/en-us/visualstudio/install/workload-component-id-vs-build-tools)
- WHP: [`WHvGetCapability`](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
  [partition property types](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvpartitionpropertydatatypes),
  [`WHvSetupPartition`](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvsetuppartition),
  [`WHvCreateVirtualProcessor`](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcreatevirtualprocessor)
