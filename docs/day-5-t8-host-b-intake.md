# T8 proposed host B intake — Devaansh's laptop

**Status (2026-10-29): Nominated, not approved or tested.** Shantanu Joshi nominated Devaansh's laptop as the second host. This record does not assume its operating system, CPU, WHP state, or eligibility. Record actual observations below before asking the owner to approve the exact matrix row.

## Identity and prerequisites to collect

| Field | Observed value |
|---|---|
| Device model and non-sensitive host identifier | Pending |
| Windows edition, architecture, version and full build | Pending |
| CPU model, physical cores and logical processors | Pending |
| Installed and available RAM | Pending |
| Physical or nested execution, if known | Pending |
| Firmware virtualization and WHP feature state | Pending |
| Visual Studio/MSVC, CMake, Windows SDK and PowerShell versions | Pending |
| Frozen T6 candidate commit, archive and executable SHA-256 | Pending |
| Collector, date/time, power profile and other relevant host load | Pending |

From Devaansh's PowerShell on that laptop, collect the Windows and CPU fields with `Get-ComputerInfo | Select-Object WindowsProductName,WindowsVersion,OsBuildNumber,OsArchitecture`, `Get-CimInstance Win32_Processor | Select-Object Name,NumberOfCores,NumberOfLogicalProcessors`, and `Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`. These are instructions for the proposed host and have **not** been run there. Preserve the full outputs and note any unavailable field rather than guessing. The WMI SLAT flag alone is not a WHP pass/fail check.

## Qualification sequence

1. Record the exact Windows/CPU/WHP row above and obtain Shantanu's approval for that specific row under the [release contract](release-contract.md). Nomination of a laptop is not approval of an unknown configuration.
2. On that laptop, run `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` and preserve its JSON and exit code. It must establish partition/vCPU setup and cleanup; it does not execute a guest.
3. Identify and verify the exact frozen [T6 candidate](results/day-4-t6-candidate.md) by commit and SHA-256. Record any separate build used to run CTest; do not silently substitute a modified branch for the frozen candidate.
4. Run the complete Release CTest suite on actual WHP, retaining full output, test count, failures and skips. Record focused lifecycle, isolation, negative-I/O, worker/process-failure and supervisor-death results from that same candidate. No hardware skip or unexplained difference counts as a pass.
5. Write a T8 result report linking host metadata, candidate identity, probe, raw CTest output and deviations. Review and approve or reject host B explicitly. One host running twice does not satisfy the two-host gate.

No T8 test result is claimed by this intake document.
