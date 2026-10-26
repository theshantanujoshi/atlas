# Benchmark and native baseline — 2026-10-24

The Release x64 prototype completed **30 measured samples after three warmups per
configuration** on the target Windows machine. All 930 measured rows passed
checksum, output and schema validation. The complete [raw CSV](benchmark-samples.csv),
[environment metadata](benchmark-metadata.json) and
[computed summary](benchmark-summary.json) are retained. Reproduce the summary
with `D:/python.exe tools/summarize-benchmark.py docs/results/benchmark-samples.csv`.
[Failed preliminary overlap methods](benchmark-method-failures.md) are retained
separately and are not included in the completed sample set.

This report describes the recorded 2026-10-24 binary and dataset. A later
reliability change dispatches worker starts and overlap inspections concurrently
to remove serial-observer sensitivity; it does not retroactively change these
rows. Future candidate results must identify that harness revision and remain a
separate dataset.

## Workloads and clocks

- CPU: the same 100,000,000-step 32-bit recurrence
  `value = value * 1664525 + 1013904223 (mod 2^32)` runs in a freestanding x86
  guest and a noinline optimized MSVC Release native function. Four fixed seeds
  have known checksums; every guest result and its final data word were verified.
  A volatile sink consumes the native result. Every restarted partition is
  prepared before the CPU batch starts, and a sample is rejected unless all
  workers are observed running after all starts. The guest's two scalar console
  exits mark the host-observed work interval. Native time uses the same monotonic
  host clock. The guest interval also includes WHP reentry and the final exit;
  it is an end-to-end virtualization comparison, not isolated instruction cost.
- Startup: each sample creates new worker processes, configures a fresh WHP
  partition/vCPU, executes the smoke guest, shuts the workers down and releases
  process/job/pipe handles. Process/initial IPC, WHP setup, per-worker shutdown,
  group shutdown and full group wall time are distinct.
  Process creation is serialized by the supervisor in this prototype.
- Console: one guest writes 4,096 bytes to its supported byte port. Guest
  execution time includes the guest loop and 4,096 WHP exits/host responses.
  Throughput is output bytes divided by that execution interval. No disk or
  network implementation or measurement is implied.

`setup_ms`, `first_output_ms`, `useful_workload_ms`, `execution_ms` and
`teardown_ms` are worker-local monotonic measurements. `batch_wall_ms` is the
supervisor's start-through-wait interval for CPU/console and full
create-through-cleanup interval for startup. `worker_control_ms` is the last
supervisor IPC transaction in a result. Ready-state process private bytes and
working set are sampled through Windows APIs; `guest_commit_bytes` is the
declared reservation and is **not additive to process private bytes** as a
physical memory accounting measure. The native baseline excludes worker
creation, WHP setup, console exits and IPC; the separate columns expose them.

## Observed results

Values below are median / nearest-rank p95. CPU timings are per guest; group
wall time uses one observation per batch rather than counting each worker's
repeated copy. Ratios are per paired guest/native seed and sample.

| Concurrent VMs | Guest work ms | Native work ms | Guest/native ratio | CPU group wall ms | Ready workers private MiB |
|---:|---:|---:|---:|---:|---:|
| 1 | 110.09 / 152.39 | 54.36 / 60.12 | 2.01 / 2.79 | 121.15 / 159.99 | 2.02 |
| 2 | 106.65 / 115.77 | 52.95 / 55.72 | 2.02 / 2.18 | 119.22 / 126.42 | 4.07 |
| 4 | 105.44 / 126.69 | 51.99 / 54.97 | 2.03 / 2.35 | 115.54 / 156.01 | 8.18 |
| 8 | 118.61 / 171.36 | 53.89 / 65.23 | 2.19 / 3.08 | 134.31 / 209.73 | 16.36 |

Group wall time includes serialized supervisor start/inspect/wait polling and
does not equal the CPU kernel interval. All 30 CPU samples at each scale
retained `overlap_confirmed=1`; a stopped worker invalidates the run. One
group reserves 1 MiB guest RAM per VM. Supervisor private memory is recorded
separately in the raw CSV.

| Fresh VMs | Process + initial IPC ms per VM | WHP setup ms per VM | Process shutdown ms per VM | Full group wall ms | Ready workers private MiB |
|---:|---:|---:|---:|---:|---:|
| 1 | 26.79 / 35.70 | 10.32 / 27.60 | 2.18 / 6.53 | 50.92 / 91.80 | 2.03 |
| 2 | 27.16 / 31.65 | 8.97 / 12.05 | 1.97 / 2.96 | 93.29 / 97.49 | 4.07 |
| 4 | 29.15 / 34.96 | 10.64 / 13.25 | 1.86 / 3.22 | 178.05 / 202.69 | 8.13 |
| 8 | 26.30 / 50.67 | 9.58 / 16.08 | 1.66 / 5.84 | 347.77 / 422.32 | 16.28 |

At eight fresh workers, host process creation and WHP initialization show a
clear scale cost. The group timing reflects sequential launches and shutdowns,
not a parallel-launch limit of Windows or WHP. Median group shutdown time
increased from 2.18 ms at one worker to 13.42 ms at eight. Process times in the warm CPU CSV
are the same initial creation value repeated for each run; the independent
startup rows above are the startup distribution.

The supported console produced 4,096 bytes per run. First output latency was
0.090 / 0.137 ms; total execution was 19.07 / 24.23 ms. Median observed
throughput was **214,762 bytes/s**. This
is a deliberately small, synchronous port device and does not describe
storage/network throughput or host I/O bandwidth. The `guest_useful_ms`
column for this burst marks only the first-to-second byte interval; it is
not used as its total work time.

## Environment and interpretation

Windows 11 build 26300, AMD Ryzen 5 5600H (6 cores/12 logical), MSVC
19.44.35229 Release x64, SDK 10.0.26100.0 and CMake 3.31.6-msvc6 were used.
WHP capability and actual guest execution succeeded. The WMI SLAT flag
reported false despite that execution; physical versus nested environment
could not be established, so neither is assumed. The [metadata file](benchmark-metadata.json)
contains executable SHA-256 hashes and the exact command. It did not record a
source commit, so those hashes identify the measured binaries but do not prove a
rebuild from a particular revision. The CI artifact manifest closes that gap for
future candidates; this historical dataset remains prototype evidence only.

The guest is a 16-bit real-mode shell using 32-bit integer instructions. The
native function is optimized C++, so instruction counts and memory-access
patterns are not identical. Both implement the same recurrence, iteration
count and seeds and produce equal checksums. Timings are sensitive to
frequency scaling, scheduler placement and host load; these are
one-machine observations, not platform-wide guarantees. There were no failed
benchmark samples in this run. Any future run with failed or missing samples
must be reported separately rather than silently excluded.

## Reviewed performance criteria

No target was specified before measurement. The owner approved the following
criteria on 2026-10-24 after reviewing the baseline. They apply to **this
prototype and these workloads on the recorded machine**:

1. CPU guest/native paired median ratio at one VM at most 2.5, p95 at most 3.0;
   at eight overlapping guests, median at most 2.5 and p95 at most 3.5.
2. Eight fresh workers' full group lifecycle p95 at most 500 ms, with each
   worker's process/initial IPC p95 at most 60 ms.
3. Ready aggregate worker private memory at eight VMs at most 24 MiB while
   honoring the separate 8 MiB guest reservation budget.
4. Supported 4,096-byte console burst p95 execution at most 40 ms.

Every reviewed limit passes against the saved summary: one-VM CPU ratio
2.01/2.79 (median/p95), eight-VM ratio 2.19/3.08, eight-worker full lifecycle
p95 422.32 ms, per-worker startup p95 50.67 ms, ready aggregate worker private
memory 16.28 MiB median (16.32 MiB maximum) and console execution p95
24.22 ms. The measured overhead is acceptable **within this approved prototype
scope**. Future measurements on
another host and more varied workloads are needed before generalizing.
