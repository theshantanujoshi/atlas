# REM-1 closure — release performance gates on a new candidate (2026-11-12)

**Status:** the performance remediation is **closed with fresh evidence**. Every
predeclared performance gate passes on the current candidate, where two of them
failed on the frozen T6 candidate. The thresholds were not changed: they are the
signed values from [the release contract](../release-contract.md).

## The candidate under test

| Item | Value |
|---|---|
| Candidate commit | `eb4e72a3088ccae4182fca12183134848bf9032f` |
| Candidate archive | `atlas-eb4e72a3088c-windows-x64.zip` |
| Archive SHA-256 | `74aae445c78b616b05da2328e3046dcc901e8c212894dcd116de77fec2a06556` |
| `bin/hybrid_vmm.exe` SHA-256 | `f7294c43b7ce04a77adeedc1532616b985b56bb87fae61a2c3be91618F1160F9` (case-insensitive) |
| Candidate record | [rem-candidate-2026-11-12.md](rem-candidate-2026-11-12.md) |
| Payload set | 14 files, licence included; verified by `tools/verify-release-package.ps1` |
| Release CTest in the candidate build | 24 tests, 0 failures, 0 errors, 0 skipped |
| Host | reference host A, Windows 11 x64 build 26300, AMD Ryzen 5 5600H |
| Method | 30 samples after 3 warmups per configuration, from the candidate's own `bin/` |
| Evidence bundle | [`rem1-benchmark-2026-11-12/`](rem1-benchmark-2026-11-12/) |

The measurement ran from the extracted candidate, not from a build directory, so
the numbers describe the artifact that would be shipped. The gate evaluation
used the same read-only evaluator as the recorded T10 run
(`cross-check.mjs`), so the method is unchanged.

## Gate results

Every threshold is the signed contract value. Nothing was relaxed.

| Gate | Limit | Measured | Result |
|---|---:|---:|---|
| 1-VM CPU guest/native ratio, median | ≤ 2.5 | 1.882 | **PASS** |
| 1-VM CPU guest/native ratio, p95 | ≤ 3.0 | 2.019 | **PASS** |
| 8-VM CPU guest/native ratio, median | ≤ 2.5 | 2.156 | **PASS** |
| 8-VM CPU guest/native ratio, p95 | ≤ 3.5 | 2.813 | **PASS** |
| Eight-VM CPU group wall, p95 | ≤ 250 ms | **193.900 ms** | **PASS** |
| Eight-VM full lifecycle, p95 | ≤ 500 ms | **490.825 ms** | **PASS** |
| Eight-VM worker process start, p95 | ≤ 60 ms | 40.891 ms | **PASS** |
| Console execution, p95 | ≤ 40 ms | 20.529 ms | **PASS** |
| Eight ready workers, maximum private bytes | ≤ 24 MiB | 14.7 MiB | **PASS** |

`all_passed: true`; 930 validated rows; 30 samples in every configuration; all
450 eight-VM CPU rows confirmed overlapping; **zero** eight-VM batches above the
250 ms limit.

## What changed against the frozen candidate

The two gates that failed on the frozen T6 candidate now pass, and the
thresholds did not move:

| Gate | Frozen candidate (2026-10-31) | This candidate | Contract limit |
|---|---:|---:|---:|
| Eight-VM CPU group wall p95 | 296.21 ms — **failed** | 193.90 ms | 250 ms |
| Eight-VM full lifecycle p95 | 809.33 ms — **failed** | 490.83 ms | 500 ms |

The source changes between the two candidates are reply-validation and cleanup
fixes, the deadline and stop-race fixes, the CLI outcome field, and the worker
transport polling optimisation (`73da7ff`) that replaced a timer-tick poll with
a high-resolution waitable timer. The polling change is the plausible cause of
the lifecycle improvement: the supervisor's control latency is now about a
millisecond rather than a timer tick.

## Limits of this evidence

- Measured on reference host A only. Host B is still unqualified (REM-2), so this
  is a single-host result.
- The measurement ran on the same machine that later carried the 24-hour soak.
  The run was taken while the host was otherwise idle, and the environment is
  recorded in `benchmark-start.json`; the contract's performance gates are
  thresholds on this host's own measurements.
- This closes the **performance** remediation only. It does not qualify a second
  host, complete the 24-hour soak, or rehearse a rollback, and it does not
  change the release decision.

## Evidence index

| File | Contents |
|---|---|
| `benchmark-samples.csv` | 930 raw measurement rows |
| `benchmark-summary.json` | Median and p95 summary per configuration |
| `raw-gate-cross-check.json` | The independent gate evaluation and its diagnostics |
| `benchmark-start.json` | Command, samples, warmups, executable hashes, host environment |
| `benchmark-result.json` | Exit code, elapsed time, environment after the run |
| `benchmark-stdout.txt`, `benchmark-stderr.txt` | Raw harness output |
| `sha256sums.txt` | SHA-256 of every file in this bundle |
