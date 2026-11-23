# Atlas 10-day stress suite guide

> **Status as of 2026-11-23.** The automated 10-stage stress suite in
> [`tools/stress/`](../tools/stress/) is implemented and runnable. Quick mode
> (`-All -Quick`) exercises all ten stages in minutes, **but the formal 24-hour
> Day 10 soak qualification was not completed and was owner-deferred on
> 2026-11-18**. Full Day 10 mode requires `-UseFrozenCandidate` and does not run
> implicitly on workspace binaries. See
> [current release gates](release-gate-current.md) and the
> [2026-11-18 campaign report](results/final-report-2026-11-18.md).

This how-to guide describes the live PowerShell stress suite under
`tools/stress/`. It replaces an earlier blueprint and matches the exact
parameters, thresholds, and execution modes implemented in those scripts.

## Prerequisites and invocations

- Built Release executables in `build\Release\` (or specify `-BinaryDirectory`).
- Windows x64 with WHP enabled, PowerShell 7 (`pwsh`), and Python 3 (needed by
  non-`-Quick` Days 2, 6, and 10 for `tools/summarize-benchmark.py`).

```powershell
# Run all 10 stages in quick validation mode
pwsh -NoProfile -File tools/stress/run-stress-suite.ps1 -All -Quick

# Run selected stages in standard stress mode (Day 10 requires -UseFrozenCandidate)
pwsh -NoProfile -File tools/stress/run-stress-suite.ps1 -Day 1, 4, 6

# Run a single stage directly with custom evidence output
pwsh -NoProfile -File tools/stress/day01-whp-backend.ps1 -EvidenceDirectory build/stress-evidence/day-1
```

Master controller flags (`tools/stress/run-stress-suite.ps1`): `-Day <int[]>`,
`-All`, `-Quick`, `-BinaryDirectory <path>`, `-PythonExecutable <path>`,
`-EvidenceRoot <path>` (defaults to `build\stress-evidence`). All outputs go to
the build/evidence directory; `docs/results/` is never modified.

## Implemented stages (`day01`–`day10`)

| Day | Script | What it runs (`-Quick` vs Standard) | Checks / limits enforced |
|---|---|---|---|
| **1** | [`day01-whp-backend.ps1`](../tools/stress/day01-whp-backend.ps1) | `hardware_tests.exe` (`setup`, `smoke`, `io`, `lifecycle`, `isolation`); `5` vs `25` batches of 8 `smoke` VMs (`40` vs `200` VMs) | Zero errors, clean `rax: 42` / `output_hex: "2a"`, zero orphans, mean `<= 200 ms/VM` |
| **2** | [`day02-vcpu-loop.ps1`](../tools/stress/day02-vcpu-loop.ps1) | `20` vs `100` `console-burst` runs; `hybrid_benchmark.exe` (`5/1` vs `30/3`); `hardware_tests lifecycle` + `worker_tests terminal-replies` | Console p95 `<= 40.0 ms`; 1-VM CPU ratio median `<= 2.5`, p95 `<= 3.0` |
| **3** | [`day03-memory-gpa.ps1`](../tools/stress/day03-memory-gpa.ps1) | `2` vs `8` cycles across 6 RAM sizes (`64`–`16384` KiB); 8 ready workers memory sample; `hardware_tests isolation` + negative GPA CLI cases | Aggregate 8-worker private bytes `<= 24 MiB`; memory violations fail at stage `run` |
| **4** | [`day04-ipc-wire.ps1`](../tools/stress/day04-ipc-wire.ps1) | `wire_fuzz.exe` (`5000` vs `30000` arg); `3` vs `10` batches of 8 `console-burst` VMs; `wire_tests.exe` (`10` vs `50` loops) | Zero fuzz failures; clean 32,768-byte pipe batches; zero orphans |
| **5** | [`day05-worker-lifecycle.ps1`](../tools/stress/day05-worker-lifecycle.ps1) | `worker_launch_tests.exe` (`10` vs `30` loops); `tests/supervisor-death.ps1`; `5` vs `20` batches of 8 `smoke` VMs (`40` vs `160` VMs) | Job containment verified; workers terminate on supervisor death; zero orphans |
| **6** | [`day06-concurrency-capacity.ps1`](../tools/stress/day06-concurrency-capacity.ps1) | `hybrid_benchmark.exe` (`5/1` vs `30/3`); 8 concurrent `loop` VMs (`inspect` + `stop`); solo `benchmark` vs 7 noisy neighbors | 8-VM ratio median `<= 2.5` / p95 `<= 3.5`; 8-VM wall p95 `<= 250 ms`; noisy-neighbor slowdown `<= 3.5x` |
| **7** | [`day07-console-io.ps1`](../tools/stress/day07-console-io.ps1) | `24` vs `120` `console-burst` runs; 8 concurrent `console-burst` VMs; `tools/fuzz-guest-exits.ps1` (33 negative cases) | Exact `2a * 4096` console hex per VM; all 33 negative exit configurations fail cleanly |
| **8** | [`day08-fault-recovery.ps1`](../tools/stress/day08-fault-recovery.ps1) | `tools/recovery-smoke.ps1`; `tests/recovery-tabletop-tests.ps1`; `tests/recovery-drill.ps1`; `worker_tests.exe` (`faults`, `terminal-replies`, `recovery-timeout`) | Smoke healthy; tabletop recorder contract, forced-death drill, and fault matrices pass |
| **9** | [`day09-diagnostics-policy.ps1`](../tools/stress/day09-diagnostics-policy.ps1) | `3` vs `10` batches of 8 VMs checking stderr JSON lines; 18 adversarial CLI inputs + `quit`; `policy_tests.exe` (`10` vs `50` loops) | Every stderr line valid JSON `<= 512` bytes with required fields; exit code `1` and 18 `command_failure` events on adversarial CLI |
| **10** | [`day10-full-soak.ps1`](../tools/stress/day10-full-soak.ps1) | **Quick (without `-UseFrozenCandidate`):** 2 cycles across `{1,2,4,8}` VMs + deadline/cancel fault drills + `5/1` benchmark.<br>**Frozen candidate (`-UseFrozenCandidate`):** runs `tools/run-soak.ps1` (plus `tests/soak-acceptance.ps1` when not `-Quick`) and `30/3` benchmark | Quick mode prints *"24-hour acceptance remains untested"*; non-Quick mode refuses to run without `-UseFrozenCandidate` (or matching frozen candidate SHA-256) |

## Relationship to formal qualification

The 10-day stress suite is a repeatable engineering stress instrument. It is
**not** a substitute for the release contract's 24-hour continuous soak gate
(Gate 4), which requires the frozen candidate and a completed `tools/analyze-soak.ps1`
verdict over 1,440 continuous minutes plus a separate host-restart drill.
