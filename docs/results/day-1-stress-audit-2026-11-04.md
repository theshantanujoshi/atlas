# Day 1 stress audit — 2026-11-04

Status: **PASS on the current, uncommitted worktree** after a transport polling
fix. The original failure and its evidence are retained below. This result does
not change the existing restricted-release NO-GO decision: the release candidate
was frozen at another commit, and its gates require fresh evidence on the exact
artifact.

## Host and build

- Current commit: `86558771a9c524a9fc6c8d5c42ea00503e3c6009`.
- Windows build 26300, x64; AMD Ryzen 5 5600H, 6 cores and 12 logical processors.
- `tools/probe-whp.ps1 -ProbePartition` passed partition, vCPU create/delete,
  and WHP presence checks. The `hardware_tests.exe` runs below executed real
  guests.
- The Release build completed with the Visual Studio 2022 Build Tools CMake.
  `ctest --test-dir build -C Release --output-on-failure` passed 24/24 tests
  in 86.23 seconds before the fix and 24/24 in 77.58 seconds afterward,
  including 13 hardware-labelled tests.
- `tools/fuzz-guest-exits.ps1` passed all 33 negative guest-exit cases across
  three RAM sizes. Each case reported the expected failure exit, with no timeout
  or observed orphan. Raw cases are in `build/guest-exit-fuzz-day1-audit/`;
  the same 33 cases passed after the transport fix in
  `build/guest-exit-fuzz-day1-highres/`.
- A fresh 30-sample/3-warmup benchmark produced 930 rows in
  `build/day1-audit-benchmark.csv` (SHA-256 recorded in
  `build/day1-audit-benchmark-summary.json`). The acceptance script failed at
  eight-VM CPU group wall p95: 307.133 ms versus the 250 ms limit. The summary
  also shows eight-VM startup batch wall p95 1029.3932 ms versus its 500 ms
  limit. One-VM console execution p95 was 29.0723 ms (40 ms limit), one-VM
  CPU ratio median/p95 were 1.881/2.006, and eight-VM worker private bytes p95
  were 15,446,016 (25,165,824-byte limit). The acceptance script stops on its
  first failure, so these additional comparisons are from the summary and
  release contract, not a full acceptance-script PASS.
- The post-fix 30-sample/3-warmup benchmark produced 930 rows in
  `build/day1-highres-benchmark.csv`; its summary is
  `build/day1-highres-benchmark-summary.json`. The acceptance script passed all
  CPU, startup, memory, capacity, console, overlap and integrity checks. Key
  post-fix p95s: eight-VM CPU group wall 228.61 ms (limit 250), eight-VM
  startup batch wall 452.63 ms (limit 500), process start 33.77 ms (limit 60),
  console execution 28.55 ms (limit 40). Eight-VM CPU ratio median/p95 were
  2.11/2.43 and ready-worker private bytes p95 were 15,450,112.
- Post-fix Release executable SHA-256 values: `hybrid_vmm.exe`
  `4B7F8395953D70F151CE98D0D1D1A6B8A8B7670CB4609C93A010590DD32C9932`;
  `hybrid_benchmark.exe`
  `A84F696E1B169C1812AF72F50022FC43235B2BDD2906AB4F2F5680A754247BA1`.

## Day 1 runs

| Workload | Result | Mean wall time per VM | Evidence |
| --- | --- | ---: | --- |
| Original sequential command order, 200 cycles | Passed old runner | 173.38 ms | `build/stress-evidence/day-1/` |
| Sequential order with smoke-result and limit assertions, 200 cycles | Passed | 172.86 ms | `build/stress-evidence/day-1-verified/` |
| Corrected eight-live-worker command order, 200 cycles | Failed latency limit | 306.73 ms | `build/stress-evidence/day-1-concurrent/` |
| Corrected order with orphan check before limit failure, 200 cycles | Failed latency limit; orphan check passed | 332.88 ms | `build/stress-evidence/day-1-final/` |
| Same eight-live-worker order after high-resolution polling fix, 200 cycles | Passed; orphan check passed | 86.18 ms | `build/stress-evidence/day-1-highres/` |
| Same workload through the master stress runner, 200 cycles | Passed; orphan check passed | 92.78 ms | `build/stress-evidence/master-day1-audit/day-1/` |

The corrected run creates eight workers, configures all eight, starts all eight,
waits for all eight, then deletes all eight in each of 25 batches. The earlier
script deleted each VM before creating the next, so its passing timing did not
exercise eight live partitions. The Day 1 document's limit is 200 ms mean per
VM; the corrected runs exceed it by 106.73 and 132.88 ms respectively.

All five injected/real hardware scenarios (`setup`, `smoke`, `io`, `lifecycle`,
`isolation`) passed in each full run. The first corrected run's raw JSONL
contains 200 each of create, configure, start, wait, and delete, 25 quits, and
zero error events. All 200 wait results are stopped/halted with `rax=42`,
`output_hex=2a`, and `failure_stage=none`. Its supervisor diagnostics contain
only normal startup/shutdown health records in the inspected batch. The final
run reported no remaining `hybrid_vmm.exe` processes after cleanup.

## Debugging and audit findings

1. The Day 1 runner previously accepted any stopped wait, even a wrong or failed
   result, and printed the mean without enforcing the documented 200 ms limit.
   It now checks each smoke wait and delete and enforces the limit.
2. The original churn command order never kept eight VMs live. The corrected
   order is the workload required to assess eight-partition pressure. It exposed
   the latency failure and verified the subsequent fix.
3. The increased mean has not been reduced to a single cause. Comparing the
   first sequential and concurrent traces, average reported worker process
   start rose from 35.91 to 39.88 ms, guest setup from 3.28 to 9.28 ms, and
   teardown from 1.38 to 2.96 ms. Those fields do not account for the whole
   wall-time increase. The fresh benchmark confirms a broader eight-VM wall
   time problem, while individual worker start p95 remains 47.4498 ms under
   its 60 ms limit. `read_exact_until` in `src/worker_transport.cpp` polls the
   worker pipe with `Sleep(1)`, and control transactions average about 12–15 ms
   in these traces. Timer granularity may contribute, but the traces do not
   isolate that wait from worker execution. Instrument per-command wall time,
   poll count, and worker shutdown in the next profiling pass before changing
   production code or the limits. This was the pre-fix hypothesis.
4. A 100-iteration host probe measured `Sleep(1)` at 1559 ms total. Calling
   `timeBeginPeriod(1)` did not reduce it (1575 ms before and 1553 ms after),
   but a high-resolution waitable timer took 148 ms for 100 one-millisecond
   waits. `read_exact_until` now uses a thread-local high-resolution timer and
   retains `Sleep(1)` when the timer is unavailable or fails. In the post-fix
   benchmark, worker control p95 fell to about 1.7 ms, and the Day 1 and full
   benchmark gates passed. This supports timer-quantized pipe polling as the
   dominant cause of the measured wall-time regression on this host.

The setup fixture injects representative failures and checks cleanup call
counts and retry ownership. It is not an exhaustive test of every WHP HRESULT
or a direct kernel-resource leak measurement. The no-orphan check observes
processes after the completed run; it does not prove there were no transient
orphans or kernel leaks. The wider code and remaining nine-day stress audit
remain open. The timer fallback has not been exercised on an older Windows
build; the only approved host is the tested Windows 11 reference host.
