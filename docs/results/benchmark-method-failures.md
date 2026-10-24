# Benchmark method failures retained during development

Command in both cases: `build/Release/hybrid_benchmark.exe --samples 30 --warmups 3`
with Release x64 on the target Windows machine. Both executions exited 1 and
their partial CSV output was discarded rather than counted as a completed
30-sample dataset.

| Method revision | Observed stderr | Consequence |
|---|---|---|
| 10 million CPU steps with serial `start()` calls rebuilding stopped WHP backends | `Benchmark failed: CPU guests did not overlap at count 8, worker 3, state stopped` | Do not describe eight-worker rows as concurrent CPU execution |
| 100 million CPU steps, still rebuilding backends during serial `start()` | `Benchmark failed: CPU guests did not overlap at count 4, worker 0, state stopped` | Prepare all restarted backends before starting the batch |

The final method uses 100 million steps, configures all stopped VMs before the
batch and rejects a sample unless all guests are observed running after the
last start. Its complete raw CSV and result summary are separate artifacts.
These method failures are not hardware unsupported outcomes or passing
measurements.
