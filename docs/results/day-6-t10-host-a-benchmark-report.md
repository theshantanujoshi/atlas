# T10 reference host A benchmark — 2026-10-31

**Result: measurements complete; performance acceptance failed. T10 remains open.**
The frozen T6 executable completed all workloads successfully and produced 930
validated rows. The eight-VM CPU group-wall and full-lifecycle p95 gates failed.
No sample was excluded, no threshold changed, and no second attempt replaced this
dataset. This is reference-host evidence only, not host B qualification or release
approval.

## Artifact and host

- Candidate source: `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, downloaded T6 CI
  archive, not a rebuild from the current branch. The [candidate record](day-4-t6-candidate.md)
  identifies its original CI provenance and compiler versions.
- ZIP SHA-256: `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`.
  [Package verification](day-6-t10-host-a-2026-10-31/package-verification.stdout.txt)
  checked the expected commit and all 13 packaged files; exit 0.
- `hybrid_vmm.exe`: `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`.
  `hybrid_benchmark.exe`: `8d6c1a15a753e20e887856925b803bd027455129f0b1c899449bb2ae4f61e8ca`.
  Both hashes were checked before and after execution and remained unchanged.
- Host A: `LAPTOP-2O63UI8T`, AMD Ryzen 5 5600H, 6 cores / 12 logical processors;
  Windows 11 Home Single Language x64, 26H2, build **26300.9711**. Physical versus
  nested execution remains unknown. The [WHP probe](day-6-t10-host-a-2026-10-31/whp-probe.json)
  passed partition/vCPU creation and cleanup; the benchmark then executed actual guests.
- Candidate toolchain: VS 17.14.37806.7, MSVC toolset 14.44.35207 / compiler
  19.44.35229.0, CMake 3.31.6-msvc6, SDK 10.0.26100.0, Release x64.
  Analysis used PowerShell 7.6.0-preview.4 and Python 3.12.10, with scripts from
  `ab05df3d5b1276abc2305f3a7c3ba2228ad9d7af`. Script hashes and the candidate
  toolchain are retained in [metadata](day-6-t10-host-a-2026-10-31/metadata-before.json).

## Collection and validation

Codex collected the run on the owner's authorized local reference host. Execution
started **2026-10-31 08:28:07.744 UTC** and ended **08:31:22.305 UTC**, about
194.56 seconds. The command was the hash-verified frozen executable with
`--samples 30 --warmups 3`. It exited 0 without reaching the 600-second timeout;
[stderr](day-6-t10-host-a-2026-10-31/benchmark.stderr.txt) confirms completion.

The [CSV](day-6-t10-host-a-2026-10-31/benchmark-samples.csv) has SHA-256
`1839b789d3de9889eefcf9129a62ab688f01335e77634a170de30249fadc058e`.
There are 30 complete measured samples after three warmups for each CPU/startup
configuration at 1/2/4/8 VMs and the one-VM console workload: **930 rows** total.
All 450 CPU worker rows have matching guest/native checksums and confirmed
overlap. Every console row reports the expected 4,096 bytes. There were no
reported guest failures or missing samples.

Checks performed, in order:

1. `tools/verify-release-package.ps1` with the archive, checksum sidecar, and
   expected frozen commit: passed.
2. `tools/probe-whp.ps1 -ProbePartition`: passed, exit 0.
3. Frozen `hybrid_benchmark.exe --samples 30 --warmups 3`: passed, exit 0.
4. `D:\python.exe -B tools/summarize-benchmark.py <new-csv>`: passed, exit 0;
   [summary JSON](day-6-t10-host-a-2026-10-31/benchmark-summary.json) retained.
5. `D:\python.exe -B tests/test_summarize_benchmark.py`: **2/2 passed**.
6. `pwsh -NoProfile -File tests/benchmark-acceptance.ps1 -Summary <new-summary>
   -Samples <new-csv>`: **failed, exit 1** at the first performance violation:
   eight-VM CPU group-wall p95. The complete [error](day-6-t10-host-a-2026-10-31/acceptance.stderr.txt)
   is retained. This script stops at its first failed assertion.
7. A separate read-only [Node.js cross-check](day-6-t10-host-a-2026-10-31/cross-check.mjs)
   from raw CSV recomputed all nine numerical
   gates using median, nearest-rank p95, and maximum summed ready-worker private
   bytes. All eight compared summary statistics matched; the raw maximum memory
   calculation passed. Its [gate results](day-6-t10-host-a-2026-10-31/raw-gate-cross-check.json)
   expose the second failed gate that step 6 did not reach. This cross-check is
   not an independent reviewer sign-off.
8. `node --test <bundle>/cross-check.test.mjs`: **5/5 passed** on Node.js
   v24.19.0. Tests cover the known passing prototype dataset, the two new gate
   failures, a missing target, and missing/forged summary statistics. A failing
   missing-statistic regression exposed and corrected a validation omission in
   this new analysis helper before its final results were regenerated.

No application code changed, so no new build or full CTest run was needed for
this evidence-only task. The benchmark and its targeted analysis checks above
were executed freshly; the candidate manifest's 18-test CTest result is historical.

## Gates against the unchanged release contract

| Measurement | Observed | Limit | Result |
|---|---:|---:|---|
| One-VM guest/native useful-work ratio median | 1.896 | 2.5 | Pass |
| One-VM guest/native useful-work ratio p95 | 2.078 | 3.0 | Pass |
| Eight-VM guest/native useful-work ratio median | 2.267 | 2.5 | Pass |
| Eight-VM guest/native useful-work ratio p95 | 2.630 | 3.5 | Pass |
| Eight-VM CPU group-wall p95 | **296.2145 ms** | 250 ms | **Fail** |
| Eight-VM full create-through-cleanup group-wall p95 | **809.3318 ms** | 500 ms | **Fail** |
| Eight-VM per-worker process/initial IPC p95 | 46.7019 ms | 60 ms | Pass |
| Console execution p95 | 34.8576 ms | 40 ms | Pass |
| Maximum sum of eight ready workers' private bytes | 15,454,208 bytes | 25,165,824 bytes (24 MiB) | Pass |

Guest commitment at eight VMs is **8,388,608 bytes (8 MiB)**, separate from worker
private bytes. Native baseline medians were **60.24375 ms** in the one-VM group
and **59.91785 ms** in the eight-VM group; its optimized native instruction
sequence differs from the guest. Full median/p95 measurements for all four
scales, console throughput, and supervisor resource measurements are in the summary.

## Debugging findings and limits

The gate failures are repeatable calculations from the preserved complete CSV,
not parser errors or the prior CI PowerShell/MSBuild crashes. Eight-VM CPU
group-wall median was 262.30965 ms; 20 of the 30 batches exceeded 250 ms, although
the contract gate is the aggregate p95, not an individual-sample failure rule.
Eight-VM guest execution median/p95 were 136.39195 / 163.8211 ms. These metrics
cover different clocks/populations and must not be subtracted to claim a precise
overhead cause. There is no confirmed candidate-code defect from this run.

Host conditions limit diagnosis:

- The interactive desktop remained in use on the Balanced power plan. Battery
  status 2 and rising charge (58% to 64%) indicate charging/mains operation at
  the snapshots. No settings changed and no unrelated application was stopped.
- The metadata snapshot at 08:25:50 UTC, about two minutes before execution,
  reported 28% CPU load, 453 processes, about **796 MiB free physical memory**,
  and about **1.05 GiB free virtual memory**. The end snapshot reported 29% CPU
  load and about 1.42 GiB free physical memory. No CI worker was active at the
  initial snapshot.
- CPU load, thermal/throttling state, paging, and competing work were not
  sampled continuously. Background contention is a hypothesis, not an
  established explanation or grounds to discard the failed gates.

Next, preserve this result and collect a separately named, controlled low-load
reproduction on the same frozen bytes, recording the changed host conditions.
If the two gates still fail, instrument the lifecycle and batch clocks in a
separate diagnostic build, reproduce the bottleneck, and regression-test any
confirmed correction. A changed candidate requires a new identity and affected
qualification evidence; diagnostic-build results cannot replace this T6 result.
Host B measurements and independent final review also remain outstanding.

## Reproduction and evidence integrity

Follow the [collection plan](../day-6-t10-reference-host-plan.md), using a **new**
output directory for each execution. Resolve the executable paths to the verified
T6 `bin` directory, launch with that working directory, capture stdout and stderr
separately, and preserve any nonzero exit and partial CSV. Do not overwrite this
bundle or the historical prototype dataset. After successful measurement:

```powershell
# Replace these with the paths in a newly captured bundle.
& D:\python.exe -B tools/summarize-benchmark.py $newCsv > $newSummary
if ($LASTEXITCODE -ne 0) { throw 'Summary validation failed' }
& pwsh -NoProfile -File tests/benchmark-acceptance.ps1 -Summary $newSummary -Samples $newCsv
# Preserve this command's exit code and both streams, including failed gates.
# Cross-check prints JSON; all_passed records the performance verdict.
node docs/results/day-6-t10-host-a-2026-10-31/cross-check.mjs $newBundle
```

The evidence directory has a scoped `.gitattributes` with `* -text` to preserve
captured bytes. [SHA256SUMS.txt](day-6-t10-host-a-2026-10-31/SHA256SUMS.txt)
covers its other files, including empty stderr captures; it excludes itself.
The report and task note are interpretations, separate from the captured evidence.
