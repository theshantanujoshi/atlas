# Atlas benchmark and full-test host specification

This page is for the person providing a Windows host for Atlas's complete
Release CTest suite, 1/2/4/8-VM benchmark, and sustained release checks. It is
a **host provisioning and qualification reference**, not approval of a new
device. The six-card recovery tabletop needs only a human operator and the
[runbook](docs/recovery-runbook.md); the operator's own device does not need
Atlas or WHP.

## Physical device

| Item | Required to qualify the host | Provisioning target for a full campaign |
|---|---|---|
| Processor | Windows x64-capable Intel or AMD CPU with hardware virtualization enabled in firmware and a working Windows hypervisor. Actual partition, vCPU, and guest execution must pass; CPU advertising alone is insufficient. | A modern CPU with at least four physical cores. Reference host A is an AMD Ryzen 5 5600H with 6 cores and 12 logical processors. Eight Atlas workers may run concurrently, but core count does not guarantee the benchmark thresholds. |
| Memory | Enough for Windows, Build Tools, the test processes, and up to eight workers. Atlas has **no measured minimum host-RAM gate**. Microsoft's Windows hypervisor guidance starts at 4 GB; Visual Studio recommends 16 GB for typical professional solutions. | 16 GB or more installed RAM. Record available RAM before tests and resource use during the 24-hour soak. The Atlas admission ceiling is 128 MiB of *guest commitment*, separate from host process memory. |
| Storage | Enough free space for the chosen Build Tools components, source and clean build directories, candidate archive, 24-hour data, and retained raw results. Monitor remaining space throughout the soak. | SSD with about 80 GB free before tool installation as a planning allowance, not an Atlas pass/fail threshold. Microsoft lists 2.3–60 GB for Build Tools depending on components; the extra space is for clean builds and evidence. |
| Power and cooling | The device must stay available for the complete 24-hour run without sleep or thermal shutdown. | Use AC power, stable cooling, and a recorded power profile; avoid unrelated heavy workloads during timed benchmarks. These controls improve comparability but do not replace measured pass/fail results. |
| Other hardware | No discrete GPU, special network card, or guest storage device is required by the built-in workloads. | Record whether the host is physical or nested. The reference record says this is unknown; do not infer eligibility from the machine type alone. |

Microsoft's [Hyper-V hardware guidance](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/host-hardware-requirements)
describes x64 virtualization extensions, second-level address translation,
firmware virtualization, and memory needs for the Windows hypervisor. Atlas
uses the **Windows Hypervisor Platform API**, not the Hyper-V management role.
The reference host runs Windows 11 Home Single Language and successfully
executes WHP guests; do not demand the Hyper-V Manager or a Pro edition as an
Atlas prerequisite. Its WMI SLAT flag reported false despite successful real
WHP execution, so use the live probe and hardware tests as the decisive
checks. Microsoft describes the capability query and partition APIs in its
[WHP API reference](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability).

## Installed software and configuration

| Component | Host requirement |
|---|---|
| Windows | Windows 11 **x64 build 26300** is the approved row-A reference. Record edition, full build, CPU, and host identity. A different Windows build or CPU is a proposed new matrix row, not an automatically approved substitute. See the [release contract](docs/release-contract.md). |
| Windows Hypervisor Platform | Install/enable the WHP Windows feature and boot with the Windows hypervisor active. `tools/probe-whp.ps1 -ProbePartition` must exit 0 and report `success: true`, successful partition/vCPU setup and cleanup. Then the real-WHP tests must execute actual guests with no hardware skip. |
| C++ build toolchain | Visual Studio Build Tools 2022, **Desktop development with C++**, MSVC x64 compiler/linker, CMake, and a Windows SDK containing `WinHvPlatform.h` and `WinHvPlatform.lib`. The full IDE is optional. See [build prerequisites](docs/build-and-test.md) and Microsoft's [Build Tools workload components](https://learn.microsoft.com/en-us/visualstudio/install/workload-component-id-vs-build-tools?view=vs-2022). |
| Exact candidate rebuild | For byte-for-byte comparison with the frozen T6 candidate, use Visual Studio installation `17.14.37806.7`, MSVC toolset `14.44.35207` / compiler `19.44.35229.0`, CMake `3.31.6-msvc6`, Windows SDK `10.0.26100.0`, Visual Studio 17 2022 x64 generator, and Release configuration. These are recorded in the [candidate manifest report](docs/results/day-4-t6-candidate.md). A different toolchain needs its own comparison evidence. |
| Scripts and summarization | PowerShell 7 (`pwsh`) for the project's scripts; Python 3 for `tools/summarize-benchmark.py` (standard library only); Git for a clean checkout and commit identity. Use a Developer PowerShell or x64 Native Tools environment so `cl`, CMake, and CTest resolve. |
| CI, if used | A Windows x64 self-hosted GitHub Actions runner with the `whp` label and network access to GitHub. The hosted Windows build job covers policy checks, but the real-WHP job must run on a capable self-hosted machine. See the [workflow](.github/workflows/windows-release.yml). |

The reference hardware and prototype toolchain are recorded in
[benchmark metadata](docs/results/benchmark-metadata.json). The project has
not established a universal Atlas host minimum for RAM, disk, CPU clock, or
core count; the provisioning targets above are conservative planning choices.
Microsoft's [Visual Studio 2022 requirements](https://learn.microsoft.com/en-us/visualstudio/releases/2022/system-requirements)
give the cited 16-GB recommendation and Build Tools disk range. Benchmark
acceptance still depends on actual measurements, not the specification label.

## Evidence that makes a host usable for release work

1. Record host model, CPU and logical processors, installed/available RAM,
   Windows edition/build, firmware virtualization, WHP state, physical/nested
   status if known, power profile, toolchain versions, commit, and artifact
   SHA-256. An unknown physical/nested status must remain unknown.
2. Run the [WHP partition probe](docs/build-and-test.md#existing-target-feasibility-probe)
   and the **complete Release CTest suite** on actual WHP. Record the full
   output, test count, failures, and skips; no hardware skip counts as pass.
3. Run the [benchmark workload](docs/results/benchmark-report.md#workloads-and-clocks)
   from the exact candidate with three warmups and 30 measured samples per
   configuration at 1, 2, 4, and 8 VMs. Save raw CSV, summary, environment,
   executable hash, and every failed or excluded sample. Compare with the
   predeclared [release thresholds](docs/release-contract.md#predeclared-measurable-gates).
4. For Day 6 reliability, keep the frozen artifact running for at least 24
   continuous hours with the required 1/2/4/8-VM and recovery cycles. Sample
   private bytes and handle counts at least once per minute and preserve raw
   logs. The [task plan](tasks/todo.md) defines the remaining gates.

Only row A is currently approved. A second device can satisfy Day 5 host B
only after its exact Windows/CPU/WHP configuration is nominated and approved,
then the full real-WHP lifecycle, isolation, negative-I/O, process-failure, and
CTest checks pass on the frozen candidate. One device cannot satisfy the
two-host release gate by running the suite twice.
