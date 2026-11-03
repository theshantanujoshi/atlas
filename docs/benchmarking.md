# Benchmarking methodology

**Status:** Implemented measurement harness. This page describes how Atlas
measures performance and how results are judged. It contains no results; dated
results are in the reports listed under [Recorded results](#recorded-results).

Sources: [`src/benchmark.cpp`](../src/benchmark.cpp) (harness),
[`src/backend.cpp`](../src/backend.cpp) and [`src/worker_vm.cpp`](../src/worker_vm.cpp)
(timing points), [`tools/summarize-benchmark.py`](../tools/summarize-benchmark.py)
(statistics), [`tests/benchmark-acceptance.ps1`](../tests/benchmark-acceptance.ps1)
(thresholds) and the [release contract](release-contract.md) (release gates).

## Running the harness

`hybrid_benchmark.exe` takes either no arguments (30 measured samples after 3
warmups) or exactly `--samples N --warmups M` (`N` 1–1000, `M` 0–100). It writes
CSV to standard output and a one-line completion message to standard error, and
exits 0 on success or 1 on any failure. It launches `hybrid_vmm.exe` from its own
directory as the worker executable and needs a WHP-capable host.

```powershell
./build/Release/hybrid_benchmark.exe --samples 30 --warmups 3 > build/benchmark-samples.csv
python tools/summarize-benchmark.py build/benchmark-samples.csv > build/benchmark-summary.json
```

The summarizer takes the CSV path as its only argument (default
`docs/results/benchmark-samples.csv`) and prints JSON. Write new runs under
`build/` or another scratch directory; do not overwrite the retained files in
[`docs/results/`](results/).

## Workloads

All guests are built-in 16-bit real-mode programs (see
[guest execution](guest-execution.md)), each VM uses 1 MiB of guest RAM and a
5,000 ms deadline, and seeds are `0x12345678 + worker index`.

| Workload | VM counts | Guest | What is measured |
|---|---|---|---|
| `cpu` | 1, 2, 4, 8 | `benchmark`: 100,000,000 steps of `eax = eax * 1664525 + 1013904223`, bracketed by two console marker bytes | Guest time between the markers against the same recurrence run natively on the host; all guests in a batch must be observed running at the same time |
| `startup` | 1, 2, 4, 8 | `smoke` | Fresh worker processes per sample: launch, `initialize`, `configure`, run, wait and shutdown |
| `console` | 1 | `console-burst`: 4,096 single-byte writes to port `0xE9` | Execution time and throughput of the supported console path |

For `cpu` and `console`, the workers persist across samples and are
reconfigured before each batch; for `startup`, every sample creates and shuts
down new workers. Warmup iterations run the same code but are not written to the
CSV. Every sample validates the guest result (RAX, console output, final data
word and, for `cpu`, equality with the native checksum); a wrong result stops the
run with exit code 1.

## Metrics

Each CSV row is one worker in one sample. The 27 columns are:

| Column | Meaning |
|---|---|
| `workload`, `vm_count`, `sample_index`, `worker_index`, `seed`, `iterations` | Row identity; `iterations` is 100,000,000 for `cpu` and 4,096 for `console` |
| `guest_checksum`, `native_checksum` | Guest RAX and native recurrence result (equal for `cpu`) |
| `guest_setup_ms` | Partition, vCPU, memory allocation and mapping setup inside the worker |
| `guest_first_output_ms` | From the start of guest execution to the first console byte |
| `guest_useful_ms` | Between the first and second console byte (the `cpu` work interval) |
| `guest_execution_ms` | Whole guest run loop |
| `guest_teardown_ms` | Final data read and WHP/memory cleanup after the run |
| `worker_process_start_ms` | Worker process launch plus the `initialize` exchange |
| `worker_control_ms` | Duration of the last control exchange observed for the row |
| `guest_commit_bytes` | Guest RAM committed for the VM |
| `worker_private_bytes`, `worker_working_set_bytes`, `worker_handles` | Worker process resources sampled in the `ready` state |
| `supervisor_private_bytes`, `supervisor_handles` | Private bytes and handle count of `hybrid_benchmark.exe` itself (it is the supervisor here), sampled after every worker in the batch is `ready` and before any starts: once per VM count for `cpu` and `console` (the value repeats on every row of that group), and once per sample for `startup` |
| `native_ms` | Native recurrence time on the host (`cpu` only) |
| `console_bytes` | Guest output length |
| `batch_wall_ms` | Wall time of the whole batch: start through all waits (`cpu`, `console`), or first launch through final shutdown (`startup`) |
| `overlap_confirmed` | `1` when every `cpu` guest in the batch was observed running simultaneously |
| `worker_shutdown_ms`, `batch_shutdown_ms` | Shutdown time per worker and for the batch (`startup` only) |

A complete run has 31 rows per sample (15 `cpu`, 15 `startup`, 1 `console`).

## Statistics

`summarize-benchmark.py` validates the schema and every row, groups rows by
workload and VM count, and reports the median and the nearest-rank 95th
percentile (`sorted[ceil(0.95 n) - 1]`) for each metric, plus derived values:
the guest-to-native ratio `guest_useful_ms / native_ms` (`cpu`), aggregate worker
private bytes per sample, and console bytes per second. It records the SHA-256 of
the CSV bytes so that a summary is tied to one exact file. It rejects incomplete
groups, duplicate rows, a non-finite or negative timing, and fewer than 30
complete samples per configuration.

## Thresholds

The thresholds below are those enforced by `benchmark-acceptance.ps1` against the
retained prototype evidence and stated as release gates in the
[release contract](release-contract.md). The contract is authoritative for any
release decision; it also requires the measurements on each approved host.

| Metric | Threshold |
|---|---|
| One-VM guest/native ratio | median ≤ 2.5, p95 ≤ 3.0 |
| Eight-VM guest/native ratio | median ≤ 2.5, p95 ≤ 3.5 |
| Eight-VM CPU batch wall time | p95 ≤ 250 ms |
| Eight-VM full lifecycle (`startup` batch wall time) | p95 ≤ 500 ms |
| Eight-VM worker process start | p95 ≤ 60 ms |
| Console execution (4,096 bytes) | p95 ≤ 40 ms |
| Eight ready workers, aggregate private bytes | ≤ 24 MiB |

`benchmark-acceptance.ps1` also recomputes each statistic from the raw CSV rather
than trusting the summary, and checks the CSV hash, 930 rows, seeds, overlap and
complete eight-VM startup evidence. `benchmark_integrity` confirms that forged or
inconsistent inputs are rejected.

## Test environment

Benchmark numbers are only comparable between runs on the same host, Windows
build, toolchain and executable. Record these with every run (the T10 record
captures all of them; the 2026-10-24 prototype metadata has no host-condition
fields):

- host, OS caption, version and build, CPU model, cores and logical processors;
- whether the host is physical or nested (record `unknown` unless established);
- build configuration, compiler, CMake and Windows SDK versions;
- SHA-256 of `hybrid_benchmark.exe` and `hybrid_vmm.exe`;
- the exact command, samples and warmups;
- host conditions: power source and plan, CPU load, other running work.

| Record | Host and build as recorded |
|---|---|
| [2026-10-24 prototype](results/benchmark-metadata.json) | AMD Ryzen 5 5600H (6 cores, 12 logical processors), Windows 11 Home Single Language build 26300, Release x64, MSVC 19.44.35229.0, CMake 3.31.6-msvc6, SDK 10.0.26100.0, physical or nested unknown, `--samples 30 --warmups 3` |
| [2026-10-31 T10, host A](results/day-6-t10-host-a-2026-10-31/metadata-before.json) | Same CPU, Windows build 26300 (UBR 9711), frozen candidate `4cd75c8` built with Visual Studio 17.14, MSVC 14.44.35207 and SDK 10.0.26100.0; CPU load 28 % at collection; interactive desktop in use, no applications stopped and no power settings changed; [power plan](results/day-6-t10-host-a-2026-10-31/power-plan.txt) retained |

## Recorded results

| Record | Scope |
|---|---|
| [Prototype benchmark report](results/benchmark-report.md), with the [CSV](results/benchmark-samples.csv), [summary](results/benchmark-summary.json) and [metadata](results/benchmark-metadata.json) | 2026-10-24 prototype run on the reference host; the input to the `benchmark_acceptance` test |
| [T10 reference-host report](results/day-6-t10-host-a-benchmark-report.md) and [evidence](results/day-6-t10-host-a-2026-10-31/) | 2026-10-31 run of the frozen T6 candidate on host A; the report records which release gates passed and failed |
| [Benchmark method failures](results/benchmark-method-failures.md) | Two development runs of earlier harness revisions that failed the CPU overlap check, and the method changes that followed |

Each record applies to its stated commit, executable and host only.

## Interpreting results

- **Guest/native ratio.** `guest_useful_ms / native_ms` for the same 100,000,000
  steps. A ratio near 1 means the guest ran at close to native speed; WHP exit
  and re-entry for the two markers adds a small fixed cost.
- **Nearest-rank p95.** Over 30 values (one-VM ratio, batch wall times, console
  execution) p95 is the 29th smallest, the second-largest value: a single
  outlier is ignored, but two slow samples can decide a gate. The eight-VM ratio
  and eight-VM worker-start gates take p95 over all 240 per-worker rows (the
  228th smallest), so a gate failure there needs many slow workers. Compare
  medians for the typical case and p95 for tail behaviour.
- **Batch wall times** (`cpu` eight-VM, `startup`) depend on scheduling across
  all workers. A gate failure there with a passing ratio points at host
  contention or process start cost rather than slower guest code.
- **Overlap.** The harness stops with `CPU guests did not overlap` when the
  `cpu` guests in a batch are not all seen running at once, and the summarizer
  and acceptance script reject any `cpu` row without `overlap_confirmed = 1`. A
  completed run therefore always measured concurrent guests.
- **A failed gate is a result, not a defect to tune away.** Record it with the
  host conditions; the [release contract](release-contract.md) decides what it
  means for a release.

## Limitations

- Results describe built-in guests on specific hosts. They do not predict the
  performance of other guest code, operating systems, storage or networking,
  none of which Atlas supports.
- `startup` includes process creation and a WHP partition per worker, so it
  depends on host load and security software.
- Timing uses `std::chrono::steady_clock` around host-side calls; guest time
  includes WHP exit and re-entry costs for the console markers.
- Laptop power state, thermal throttling and background load can move p95
  values. Record them with any new run.
