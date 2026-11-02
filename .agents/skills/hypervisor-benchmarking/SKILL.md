---
name: hypervisor-benchmarking
description: >-
  Run, summarize, and evaluate repeatable CPU, memory, startup, console, and 8-VM capacity
  benchmarks against predeclared release contract performance gates.
---

# Hypervisor Benchmarking and Performance Profiling

Use this skill to execute standardized hypervisor performance benchmarks, validate measurement schemas, compute statistical distributions (median, p95), and evaluate performance against contract thresholds. The full method is documented in [docs/benchmarking.md](../../../docs/benchmarking.md).

## Workloads and Measurement Metrics

Atlas uses a dedicated benchmark harness, `hybrid_benchmark.exe`, which launches `hybrid_vmm.exe` workers and runs standardized workloads across 1, 2, 4, and 8 concurrent VMs:

1. **CPU Workload (`benchmark` payload):**
   - Runs 100,000,000 steps of the 32-bit recurrence `eax = eax * 1664525 + 1013904223`, seeded from GPA `0x2000` and bracketed by two console marker bytes.
   - Measures guest time between the markers against the same recurrence run natively on the host, and requires all guests in a batch to run at the same time.
   - Evaluates:
     - 1-VM CPU ratio (guest / native): median ≤ 2.5, p95 ≤ 3.0.
     - 8-VM CPU ratio (guest / native): median ≤ 2.5, p95 ≤ 3.5.
     - 8-VM CPU batch wall time: p95 ≤ 250.0 ms.
2. **Lifecycle and Startup Workload (`smoke` payload, fresh workers per sample):**
   - Measures worker process launch and `initialize`, partition setup, run, and shutdown.
   - Evaluates:
     - 8-VM worker process start: p95 ≤ 60.0 ms.
     - 8-VM full create-through-cleanup batch wall time: p95 ≤ 500.0 ms.
3. **Console Burst Workload (`console-burst` payload):**
   - Emits 4,096 bytes to port `0xE9`.
   - Evaluates:
     - 1-VM console execution time: p95 ≤ 40.0 ms.
4. **Memory Footprint:**
   - Samples supervisor and ready-worker private bytes.
   - Evaluates:
     - Sum of 8 ready workers' private bytes: ≤ 24.0 MiB (25,165,824 bytes).

## Key Tools and Scripts
- `hybrid_benchmark.exe`: Native C++20 benchmark driver. Accepts no arguments (30 samples, 3 warmups) or exactly `--samples N --warmups M`, and writes CSV to standard output.
- [tools/summarize-benchmark.py](../../../tools/summarize-benchmark.py): Takes the CSV path as its only argument, computes medians and nearest-rank p95 values, and prints the summary JSON to standard output.
- [tests/benchmark-acceptance.ps1](../../../tests/benchmark-acceptance.ps1): Enforces the thresholds against a summary and its raw CSV (expects 30 samples and 930 rows).
- [tests/benchmark-schema.ps1](../../../tests/benchmark-schema.ps1): Runs a one-sample benchmark and validates the CSV schema and checksums.

## Execution and Analysis Procedures

1. **Execute a Full Benchmark Run (write to build/, never over docs/results/):**
   ```powershell
   .\build\Release\hybrid_benchmark.exe --samples 30 --warmups 3 > build\benchmark-samples.csv
   ```
2. **Summarize Benchmark Measurements:**
   ```powershell
   python tools/summarize-benchmark.py build\benchmark-samples.csv > build\benchmark-summary.json
   ```
3. **Verify Contract Acceptance Gates:**
   ```powershell
   pwsh -NoProfile -File tests/benchmark-acceptance.ps1 -Summary build\benchmark-summary.json -Samples build\benchmark-samples.csv
   ```
4. **Run Automated Benchmark Regression Tests:**
   ```powershell
   ctest --test-dir build -C Release -L benchmark --output-on-failure
   ```
