---
name: hypervisor-benchmarking
description: >-
  Run, summarize, and evaluate repeatable CPU, memory, startup, console, and 8-VM capacity
  benchmarks against predeclared release contract performance gates.
---

# Hypervisor Benchmarking and Performance Profiling

Use this skill to execute standardized hypervisor performance benchmarks, validate measurement schemas, compute statistical distributions (median, p95), and evaluate performance against contract thresholds.

## Workloads and Measurement Metrics

Atlas uses a dedicated benchmark harness `hybrid_benchmark.exe` executing standardized workloads across 1, 2, 4, and 8 concurrent VMs:

1. **CPU Workload (`benchmark` payload):**
   - Computes deterministic iterative checksums over memory buffers.
   - Measures guest useful work vs. an equivalent native x86 instruction baseline.
   - Evaluates:
     - 1-VM CPU ratio (guest / native): Median ≤ 2.5, p95 ≤ 3.0.
     - 8-VM CPU ratio (guest / native): Median ≤ 2.5, p95 ≤ 3.5.
     - 8-VM CPU group-wall execution time: p95 ≤ 250.0 ms.
2. **Lifecycle and Startup Workload:**
   - Measures per-worker process creation, pipe connection, partition initialization, and teardown.
   - Evaluates:
     - 8-VM worker process startup time: p95 ≤ 60.0 ms.
     - 8-VM full lifecycle create-through-cleanup group wall time: p95 ≤ 500.0 ms.
3. **Console Burst Workload:**
   - Emits 4,096 bytes rapidly to port `0xE9`.
   - Evaluates:
     - 1-VM Console burst execution time: p95 ≤ 40.0 ms.
4. **Memory Footprint:**
   - Measures supervisor private bytes and aggregate worker private memory.
   - Evaluates:
     - Sum of 8 ready workers' private bytes: ≤ 24.0 MiB (25,165,824 bytes).

## Key Tools and Scripts
- `hybrid_benchmark.exe`: Native C++20 benchmark driver.
- [tools/summarize-benchmark.py](file:///D:/hypervisor/tools/summarize-benchmark.py): Parses CSV samples, computes medians and nearest-rank p95 metrics, produces structured `benchmark-summary.json`.
- [tests/benchmark-acceptance.ps1](file:///D:/hypervisor/tests/benchmark-acceptance.ps1): Enforces contract thresholds against generated summaries.
- [tests/benchmark-schema.ps1](file:///D:/hypervisor/tests/benchmark-schema.ps1): Validates CSV schema and data integrity.

## Execution and Analysis Procedures

1. **Execute Full Candidate Benchmark Run:**
   ```powershell
   .\build\Release\hybrid_benchmark.exe --samples 30 --warmups 3 --output benchmark-samples.csv
   ```
2. **Summarize Benchmark Measurements:**
   ```powershell
   python -B tools/summarize-benchmark.py benchmark-samples.csv --output benchmark-summary.json
   ```
3. **Verify Contract Acceptance Gates:**
   ```powershell
   pwsh -NoProfile -File tests/benchmark-acceptance.ps1 -Summary benchmark-summary.json -Samples benchmark-samples.csv
   ```
4. **Run Automated Benchmark Regression Tests:**
   ```powershell
   ctest --test-dir build -C Release -L benchmark --output-on-failure
   ```
