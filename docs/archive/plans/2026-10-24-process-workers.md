# WHP worker processes implementation plan

> **Status note (archived 2026-11-23):** Historical implementation plan from 2026-10-24. Current architecture and code are described in [architecture.md](../../../architecture.md).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Resolve the reproduced WHP process constraint without reducing concurrent VM scope.
**Architecture:** The CLI owns WorkerVm proxies; each owns a private pipe pair,
job and worker process. The existing local Vm/backend stays in that worker.
**Tech Stack:** C++20, Windows process/job/pipe APIs, existing WHP backend and CTest.
**Spec:** [Approved process amendment](../../architecture-process-amendment.md).

## Global constraints

- One mapped partition per worker process, at most eight workers/reservations.
- Existing guest RAM, I/O, VM-state and deadline constraints remain in force.
- Requests <=4096 bytes, responses <=256 KiB, diagnostics <=4096 bytes.
- Five-second control transaction bound; no raw C++ object layouts or handles on wire.
- Worker job uses kill-on-close, assigned before resume; only required pipe/error handles inherited.
- Guest deadlines, child failure and protocol errors cannot produce successful guest results.

## Review focus

- Partial/truncated/oversized frames must fail before unbounded allocation (Task 1).
- Failure between child creation and job assignment must leave no live child (Task 2).
- Child exit or timeout must preserve a failed snapshot while other VMs remain usable (Tasks 2/4).
- A pending wait must not block stop; supervisor death must not orphan workers (Tasks 2/4).
- Metrics must include process/IPC overhead separately from guest commitment (Task 4 and original benchmark task).

## Task 1: Bounded field-wise wire format

Files: `include/hybrid/wire.hpp`, `src/wire.cpp`, `tests/wire_tests.cpp`.
Interfaces: `wire::Command`, `wire::FrameHeader`, `wire::Reply`,
`encode_config/decode_config`, `encode_reply/decode_reply`, `encode_header/decode_header`.

- [x] Write literal config/header fixtures, snapshot field checks, malformed length/version/enum/NaN/trailing-data tests.
- [x] Observe missing codec failure; implement explicit little-endian fields, bounded strings and strict end-of-frame checks.
- [x] Add guest seed to VmConfig and final data word/teardown timing to RunResult; preserve existing defaults/aggregate call sites.
- [x] Build and pass `wire` plus existing policy/local hardware cases.

## Task 2: Owned process proxy and worker server

Files: `include/hybrid/worker_vm.hpp`, `src/worker_vm.cpp`, `src/worker_server.cpp`,
`src/worker_transport.hpp`, `src/worker_transport.cpp`, `tests/worker_tests.cpp`.
Interfaces: `WorkerVm(VmConfig, filesystem::path executable={})`,
`configure/start/stop/inspect/wait/shutdown`, `process_id()`, `metrics()`, `worker_main()`.
Default executable resolves sibling hybrid_vmm.exe from the current module's absolute path.

- [x] Write two-ready-worker/real-memory-result tests and observe the missing proxy failure.
- [x] Implement RAII handles, suspended CreateProcess, restricted inherited handles,
  job assignment/resume, exact framed I/O, timeout and child-exit checks.
- [x] Implement single-local-Vm worker control and bounded replies; no stdout text mixed into protocol.
- [x] Keep inspection available during execution; supervisor wait polls inspection and leaves stop available.
- [x] Verify real two-worker execution, restart, deadline and explicit shutdown; no leaked owned processes/handles.

## Task 3: CLI integration and isolation regression

Files: `src/main.cpp`, `tests/hardware_tests.cpp`, `tests/cli-tests.ps1`,
`tests/fixtures/two-ready-vms.txt`, `cmakelists.txt`.

- [x] Register the existing two-ready-VM fixture as an expected-success regression (it currently fails).
- [x] Route CLI registry through WorkerVm and dispatch internal --worker before CLI parsing.
- [x] Preserve all prior CLI behaviors and add process/data/memory-fault inspection fields.
- [x] Keep direct single-partition permission tests; move cross-VM/concurrency scenarios through separate workers.
- [x] Pass full CTest, including simultaneous 1/2/4/8 worker results with distinct seeds at identical GPAs.

## Task 4: Process/protocol failure and resource evidence

Files: `tests/worker_fixture.cpp`, `tests/worker_tests.cpp`, process-death harness
under `tests/`, updated architecture/results/CLI documentation.

- [x] Test invalid launch path, malformed/truncated/oversized reply, early worker exit,
  stalled control response, abrupt child death and continued operation of another worker.
- [x] Test malformed requests against the actual worker, including closed/truncated input.
- [x] Kill only a test-owned supervisor process and prove its owned worker exits through the job.
- [x] Sample handles/private memory over repeated spawn/shutdown; validate supervisor and aggregate worker metrics.
- [x] Record exact commands/raw results; update original Task 6 status and continue benchmark/release tasks.

## Execution and self-review

Continue native sequential execution already authorized. These four slices feed
the original isolation/measurement plan rather than replacing it. Codec fields
travel through one shared header; control owns process/pipe/job lifetime; local
Vm keeps WHP execution ownership. No dependency cycle: policy -> backend -> worker
control -> CLI/tests. Worker faults stay visible as failed results.
