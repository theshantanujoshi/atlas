# T8 proposed host B intake — Devaansh's laptop

> **Status note (added 2026-11-12).** The release owner approved row B on
> 2026-11-12 ("Second host is Devaansh's laptop"), so the row is now in the
> approved host matrix as an **approved but unqualified** row
> ([contract revision 0.2](release-contract.md)). The qualification instrument is
> prepared and validated on host A
> ([kit validation evidence](results/host-b-kit-validation-2026-11-12/)), and the
> procedure is in [the host B qualification guide](host-b-qualification.md).
> **The qualification run on host B has not happened**, so no host B test result
> is claimed and the two-host gate is still open. The observations below are
> unchanged: they are what the row was approved against.
>
> **Status note (added 2026-11-03).** T8 was checked by owner decision on 2026-10-30. Host B was not approved and no test suite was run on it; approving and testing host B is remediation REM-2 in the [Day 7 decision](results/day-7-t11-release-decision.md). For step 4 below: CTest runs targets built from source, so a host B run would test a rebuild of the candidate commit (recorded as a separate build); `tools/fuzz-guest-exits.ps1` and `tests/recovery-drill.ps1` can be run directly against the frozen `hybrid_vmm.exe`.

**Status (2026-10-30): Intake collected; awaiting owner approval of the exact row. Not approved or tested.** Shantanu Joshi nominated Devaansh's laptop as the second host on 2026-10-29. The observations below were collected on that laptop on 2026-10-30. They describe the proposed row only; no T8 test result is claimed, and the frozen-candidate CTest run has not started.

## Observed identity and prerequisites

Raw outputs are in [`results/day-5-t8-host-b-intake/`](results/day-5-t8-host-b-intake/) with SHA-256 values in its `sha256sums.txt`.

| Field | Observed value |
|---|---|
| Device model and non-sensitive host identifier | Lenovo Yoga Slim 7 14IMH9, machine type 83CV, UEFI BIOS `NPCN40WW` (release date reported as `05-06-2026`). Host identifier for Atlas records: **host B (Devaansh's laptop)**. |
| Windows edition, architecture, version and full build | Microsoft Windows 11 Pro, x64, version 26H2, OS build **26300.9818** (`windows-build.txt`; the legacy registry `ProductName` still reads "Windows 10 Pro"). Row A is also build 26300. |
| CPU model, physical cores and logical processors | Intel Core Ultra 9 185H (Intel64 Family 6 Model 170 Stepping 4), 16 cores, 22 logical processors. Row A is an AMD Ryzen 5 5600H, so this is a different CPU vendor and microarchitecture. |
| Installed and available RAM | 32 GiB installed (`CsPhyicallyInstalledMemory` 33,554,432 KiB); 33,752,997,888 bytes visible to Windows; 15.8 GB free at sampling. |
| Physical or nested execution, if known | Physical OEM laptop running Windows as the root partition under the Windows hypervisor. Nesting inside another VM is not indicated; this is inferred from the OEM hardware identity and was not separately proven. |
| Firmware virtualization and WHP feature state | `Win32_OptionalFeature`: Windows Hypervisor Platform **Enabled** (`InstallState` 1), Virtual Machine Platform Enabled, Windows Sandbox Enabled, Hyper-V Disabled (2). Hypervisor present. Device Guard/VBS services: none configured or running. WMI `VirtualizationFirmwareEnabled`/SLAT read False, as WMI reports when a hypervisor is already running; per the contract this flag is not used. The elevated `Get-WindowsOptionalFeature` was not run because the session was not elevated; `Win32_OptionalFeature` is the equivalent. The WHP partition probe passed every operation (exit 0, 2026-10-30 08:30 UTC). It ran under Windows PowerShell 5.1 and must be rerun under `pwsh` for the T8 record. |
| Visual Studio/MSVC, CMake, Windows SDK and PowerShell versions | Visual Studio Community 2026 18.10.12224.181; MSVC toolset 14.51.36231 (cl 19.51.36260.0); CMake 4.4.3 on `PATH` (VS-bundled 4.3.1-msvc1); Windows SDK 10.0.26100.0; Windows PowerShell 5.1.26100.9818. **PowerShell 7 is not installed yet** and is required before CTest. This differs from the candidate toolchain (VS 17.14 / MSVC 14.44 / CMake 3.31.6-msvc6), so a CTest build here is a separately rebuilt binary and must be recorded as such. |
| Frozen T6 candidate commit, archive and executable SHA-256 | Commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`. Downloaded from run 40582976310 to `build/ci-candidate-4cd75c8/`. ZIP SHA-256 `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e` matches the sidecar and the [candidate record](results/day-4-t6-candidate.md). Extracted `hybrid_vmm.exe` hashes to `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861` and `hybrid_benchmark.exe` to `8d6c1a15a753e20e887856925b803bd027455129f0b1c899449bb2ae4f61e8ca`, both matching. The full `verify-release-package.ps1` check needs PowerShell 7 and is pending. |
| Collector, date/time, power profile and other relevant host load | Devaansh Pathak, on this laptop under his account; the commands were executed by his local Claude Code session. Collected 2026-10-30, 08:25–08:40 UTC. Balanced power plan, **on battery** (98%) at sampling; 16.3% average CPU over 5 s; 381 processes. Run the CTest suite on mains power and record it. |

`get-computerinfo.redacted.txt` and `win32-processor.redacted.txt` replace device serials, product/OS IDs, registered owner/user, domain/workgroup, host name, network adapters, OEM strings and processor unique IDs with `<redacted>`. Device and CPU model, firmware, OS, memory and virtualization fields are unchanged. The collector retains the unredacted originals, and their SHA-256 values are listed in `sha256sums.txt`. All other files are unedited command output.

## Qualification sequence

1. Record the exact Windows/CPU/WHP row above and obtain Shantanu's approval for that specific row under the [release contract](release-contract.md). Nomination of a laptop is not approval of an unknown configuration.
2. On that laptop, run `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` and preserve its JSON and exit code. It must establish partition/vCPU setup and cleanup; it does not execute a guest.
3. Identify and verify the exact frozen [T6 candidate](results/day-4-t6-candidate.md) by commit and SHA-256. Record any separate build used to run CTest; do not silently substitute a modified branch for the frozen candidate.
4. Run the complete Release CTest suite on actual WHP, retaining full output, test count, failures and skips. Record focused lifecycle, isolation, negative-I/O, worker/process-failure and supervisor-death results from that same candidate. No hardware skip or unexplained difference counts as a pass.
5. Write a T8 result report linking host metadata, candidate identity, probe, raw CTest output and deviations. Review and approve or reject host B explicitly. One host running twice does not satisfy the two-host gate.

No T8 test result is claimed by this intake document.
