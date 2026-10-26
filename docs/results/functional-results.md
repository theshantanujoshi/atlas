# Functional and isolation results — 2026-10-24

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
| policy | 35 configuration, budget, range and known benchmark checksum cases; Release assertions remain active | Pass |
| wire | Literal versioned field fixtures, bounded lengths, malformed frames, all truncated reply prefixes, invalid enum/time fields | Pass |
| workers | Two distinct real worker partitions/data, restart, concurrent wait/stop, deadline, known benchmark guest result | Pass |
| worker_faults | Malformed/truncated/oversized reply, wrong identity/command, early exit, five-second stall, invalid launch, malformed requests to real worker, abrupt child death, survivor, repeated cleanup | Pass |
| whp_setup | Ten real setup/map/inspect/delete cycles; acquisition failure injection at each stage; cleanup errors visible | Pass |
| whp_smoke | Actual guest arithmetic 40+2, byte output `*`, RAX=42, halt; one I/O and one halt exit | Pass |
| whp_io | Input, word output, wrong port, string and REP rejection; exact 64 KiB cap; incorrect-result HLT rejected | Pass |
| whp_lifecycle | Restart, infinite guest cancellation, 20 ms deadline, 50 immediate-stop races, repeated stop and running destruction; handle/private-memory samples | Pass |
| cli | Actual scripted lifecycle, numeric/name validation, quotas, deadline, restart, EOF/quit, comments, two-ready workers and snapshots | Pass |
| whp_isolation | Code-write, data-execute, unmapped-read/write exits; distinct guest data, live victim during attacker fault, host sentinel, 1/2/4/8 workers and eight overlapping loops | Pass |
| supervisor_death | Kill only test-owned supervisor, verify its two live workers exit through jobs | Pass |
| benchmark_schema | Real guest/native checksum parity, CSV fields, 1/2/4/8 overlapped CPU, fresh-process startup and supported console | Pass |

The recorded 2026-10-24 complete Release run passed **12/12** entries. The
[current build guide](../build-and-test.md) records the later 13-entry suite;
this dated report and its raw log are intentionally not rewritten as evidence
for source changes made after that run. The
[raw CTest output](functional-test-output.txt) records actual execution. The
[benchmark report](benchmark-report.md) separately records 30 samples per
configuration, native comparisons and measurement limits. The owner approved
the workload-specific performance criteria after baseline review; all pass on
the recorded machine. No production-security conclusion is drawn.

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

The initial lifecycle resource observation had 70 handles before/after and private
bytes 1,032,192 before and 1,019,904 after. Later raw output records subsequent
samples separately. Tests permit +8 handles
and +8 MiB after warmup to account for runtime allocation behavior. This is a
bounded growth check, not a proof against all leaks. Deadline enforcement is
host-scheduled; a process-level CTest timeout detects a broken cancellation/join.

The historical same-process mapping failure is preserved with the
[two-ready-VM script](../../tests/fixtures/two-ready-vms.txt) and
[raw failure JSON](multiple-partitions-reproduction.jsonl). It returned
`0xc0370008` (`ERROR_VID_PARTITION_ALREADY_EXISTS`). After the approved
[process amendment](../architecture-process-amendment.md), that script passes
with two live workers. The old failure is not the current test result.
