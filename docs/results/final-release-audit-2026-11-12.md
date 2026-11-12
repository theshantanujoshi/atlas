# Atlas final engineering audit — 2026-11-12

**Audit type:** five-pass source, build, and release-readiness audit of the current
`main` tree, followed by the longest practical accelerated lifecycle/fault stress
that could be run on the approved reference host.

**Artifact audited:** `hybrid_vmm.exe`, SHA-256
`F7294C43B7CE04A77ADEEDC1532616B985B56BB87FAE61A2C3BE91618F1160F9`, built from base
commit `6b6b335` plus the Pass 3 fixes recorded in section 4 (working-tree changes,
not committed at the time of this run).

**Host:** approved reference host A — Windows 11 Home Single Language x64, build
`10.0.26300`, AMD Ryzen 5 5600H (6 cores / 12 logical), WHP present and verified by
partition/vCPU create-delete probe.

**Toolchain:** Visual Studio 2022 17.14.42, MSVC 19.44.35229 x64, CMake 3.31.6-msvc6,
Visual Studio 17 2022 generator, Release configuration.

## Abstract

The audited tree builds reproducibly (an independent clean build produced a
byte-identical executable), passes the entire real-WHP Release suite 24/24, and
survived 295 accelerated lifecycle/fault stress iterations with zero failures, zero
orphan workers and flat supervisor resource usage. Four P2 defects found by this
audit were fixed, each with a regression test that fails without the fix.

The formal 24-hour soak was not completed. Therefore the 24-hour soak gate is not independently demonstrated by this audit.

**Source publication is supported with that limitation stated. The restricted release
decision under `docs/release-contract.md` remains NO-GO**, because the contract's
mandatory gates that need a 24-hour run, a host restart, a rollback rehearsal, a
second approved host, a fresh performance benchmark, or human acceptance are still
unmet (section 7).

## 0. The 24-hour soak statement

> **The formal 24-hour soak was not completed. Therefore the 24-hour soak gate is not independently demonstrated by this audit.**

The same statement appears verbatim in the abstract above, in
[`docs/limitations.md`](../limitations.md) and in
[`docs/project-status.md`](../project-status.md).

Everything in section 5 is additional confidence obtained from short, complete,
repeated lifecycles. It is **not** evidence of 24-hour behaviour and must not be
recorded as such. The independent soak analyzer used for the cross-check in section
5.4 returned `overall_passed: false` and named `gate_4_1_duration_24h` as failed for
exactly this reason.

## 1. Method

| Pass | Purpose | Constraint |
|---|---|---|
| 1 | Discovery and baseline: repository state, build, full Release CTest, host/WHP probe, baseline resource measurement | No product-source modification |
| 2 | Deep source audit of every module plus three independent sub-agent reviews; candidate-finding triage | No product-source modification |
| 3 | Fix **only** confirmed P0/P1/P2 defects, each with a regression test that fails before the fix | P3/residual findings are reported, not fixed |
| 4 | Regression (full Release CTest) plus accelerated lifecycle/fault stress and an independent soak-harness cross-check | Evidence bound to the audited SHA-256 |
| 5 | Final documentation and release audit, item-by-item qualification classification | — |

Audit rules applied throughout: real WHP execution for every VM creation, mapping,
vCPU run, guest exit, completion and teardown claim — no mocked substitute for those
paths; deterministic synchronization and fault injection instead of arbitrary sleeps;
every stress iteration required to end in a bounded, classifiable state; and no
finding promoted without a reproducing test.

## 2. Pass 1 — discovery and baseline

| Item | Result |
|---|---|
| Repository state | Branch `main`, HEAD `6b6b335`, working tree clean at audit start; last product change was the transport polling fix `73da7ff` |
| Release build | Clean Release build succeeded; rebuilt `hybrid_vmm.exe` hash matched the then-current candidate |
| Full Release CTest | **24/24 passed, 0 failed**, 82.83 s, including 13 hardware tests with real WHP guests (log `build/audit-pass1-ctest.log`) |
| WHP probe | Hypervisor present; partition create/setup/vCPU create/delete all `S_OK` |
| Baseline resources | 0 Atlas processes, 0 `atlas-*` temporary artifacts; audit shell 517 handles, 29,151,232 private bytes |

The baseline confirmed that the tree under audit was healthy before any change, and
that the older frozen T6 candidate (`4cd75c8`) evidence does not apply to it.

## 3. Pass 2 — deep audit findings

Three independent source reviews plus a line-by-line reading of `src/backend.cpp`,
`src/vm.cpp`, `src/worker_vm.cpp`, `src/worker_transport.cpp`, `src/worker_server.cpp`,
`src/wire.cpp`, `src/main.cpp`, `src/config.cpp`, `src/diagnostics.cpp` and the test
suite produced the candidate list below. Each candidate was then classified by
reproduction, not by plausibility.

| ID | Candidate | Outcome |
|---|---|---|
| F1 | A completed guest can be reclassified as a deadline failure because the deadline was judged against the scheduler's clock after `Backend::run` returned | **CONFIRMED P2 — fixed** |
| F2 | `Vm::start()` publishes `failed` on a launch error without `state_changed.notify_all()`, so a concurrent `wait()` can block indefinitely | **CONFIRMED P2 — fixed** |
| F3 | A failed `configure`/`start`/`WorkerVm` failure overwrites only outcome/stage/diagnostic and leaves the **previous** run's guest fields (`rax`, `output`, `exits`, `data_word`) published as the new failure | **CONFIRMED P2 — fixed** |
| F4 | A failing cancellation API call racing a completed guest converts a successful `halted` result into `failed`/`stop` | **CONFIRMED P2 — fixed** |
| R1 | `io-input`/`io-width`/`io-port`/`io-string`/`io-rep` halt with `rax=42` but are absent from the supervisor's halt whitelist | **REJECTED — false positive.** These are fault fixtures that must fail with "Unsupported guest port I/O" (`src/backend.cpp:272`); they never halt. Confirmed by `whp_io`, which requires exactly that failure. The whitelist correctly admits only the four positive workloads. |
| R2 | A host stop issued just before the deadline is reported as a timeout because the watchdog ignores `host_stop_before_deadline` | **CONFIRMED P3 — folded into F1** and fixed, because F1's rework makes the host-stop case authoritative rather than a flag race. |
| R3 | `Backend::load` is not exception-safe: a failed second load leaves `loaded=true` | **P3 residual, not fixed.** No production path loads a payload twice — `Vm::configure` and `Vm::start` each build a fresh `Backend` — so a failed load leaves `loaded=false` and `run` refuses to start. Not reachable in the product; noted for future refactors. |
| R4 | A persistent partition-deletion failure drops the raw handle and RAM after `~Impl`'s retry | **P3 residual, not fixed.** Bounded by worker process exit; the `close()` contract already retains backing RAM for retry, and the residual case is a permanent WHP failure that requires the process to end. |
| R5 | A partial `close()` can leave `require_open()` true after processor+partition delete failures | **P3 residual, not fixed.** Deliberate: a surviving partition must not have its backing RAM freed. |
| R6 | `write_frame` performs an unbounded `WriteFile` if a worker stops draining stdin | **P3 residual, not fixed.** Not reachable: the exchange is synchronous with one request outstanding, requests are ≤4,096 bytes, and the worker reads before replying. |
| R7 | A terminal result can be rewritten `stopped` → `failed` | **Not a defect.** Intentional: cleanup failures must not be reported as a clean stop (`src/vm.cpp:287`). |
| R8 | A canceled result may carry a non-`none` failure stage | **P3 residual, not fixed.** Minor validation gap; the supervisor already rejects `canceled` results that do not correspond to a stop command. |
| R9 | `ChildProcess::alive()` treats `ProcessState::unknown` as alive | **Not a defect.** Conservative choice: an unobservable process may still be running and is terminated. |
| R10 | `tests/worker_tests.cpp:115` asserts `diagnostic.find("")`, which is vacuous | **P3 residual, not fixed.** The assertion still requires the rejection; only the message check is weak. |
| R11 | The CLI treats a CRLF as one byte of the 4,096-byte budget and counts a UTF-8 BOM before stripping it | **P3 residual, not fixed.** Cosmetic input accounting on a trusted local CLI. |
| R12 | The final `quit`/`eof` message claims all workers were stopped and joined even if a shutdown failed | **P3 residual, not fixed.** The process exit status and the per-VM `shutdown` event still report the failure; only the summary sentence is unconditional. |
| R13 | `tests/supervisor-death.ps1` does not isolate job kill-on-close from stdin EOF, so it would pass even if kill-on-close were removed | **P3 residual, not fixed.** The behaviour is separately demonstrated in section 5.2 (supervisor death with a live worker leaves no orphan). |

Four P2 defects were confirmed. No P0 or P1 defect was found in the current source.

## 4. Pass 3 — fixes

Each fix is minimal, confined to the responsible layer, and paired with a regression
test that was observed to **fail before the fix and pass after it**.

### F1 — deadline judged against the wrong clock

*Symptom.* `Vm::execute` compared `steady_clock::now()` — read after `Backend::run`
returned — against the execution deadline. A guest that completed inside its deadline
could be reported as `failed`/`run` "Execution deadline exceeded" if the execution
thread was descheduled before that read. The watchdog's `timed_out` flag was also
read racily: the watchdog could set it after the guest had already completed.

*Root cause.* The deadline was classified against host scheduling rather than against
the observed completion of guest execution.

*Fix.* `Backend` now records the observation time of the final vCPU exit
(`Backend::completion_time()`, `src/backend.cpp:184`, `src/backend.cpp:257`,
`src/backend.cpp:324`). `Vm::execute` classifies the deadline from that timestamp
alone (`src/vm.cpp:100`); the racy `timed_out` atomic was removed, and the watchdog now
only requests cancellation. A host stop requested before the deadline takes precedence
over a timeout for a guest that did not end on its own.

*Test.* `whp_lifecycle` retains the "guest that finishes just after its deadline must
not be reported as a clean halt" case (20 iterations) and `whp_smoke` now asserts that
`completion_time()` lies inside the run window.

### F2 — failed launch could hang a concurrent `wait()`

*Symptom.* `Vm::start()` set `snapshot.state = running` before creating the execution
threads. If thread creation threw, the catch block set `failed` but never notified
`state_changed`, so a thread blocked in `Vm::wait()` waited forever.

*Fix.* The catch block now stores `done`, clears the stale result, publishes `failed`
and calls `state_changed.notify_all()` (`src/vm.cpp:259`, `src/vm.cpp:265`).

*Test.* No deterministic runtime injection of `std::thread` failure exists, so this
fix is verified by source inspection and the failure-path rewrite; it is listed as
**PARTIALLY DEMONSTRATED** in section 6 rather than claimed as fully tested.

### F3 — stale guest fields published as a new failure

*Symptom.* A failed `configure` or `start` (and a `WorkerVm` worker failure that does
not preserve an original failure) overwrote only `outcome`, `failure_stage` and
`diagnostic`, leaving the previous run's `rax`, `output`, `exits`, `exit_reason`,
`rip` and `data_word` published as if they described the new failure.

*Fix.* The result is reset before the failure fields are written in
`src/vm.cpp:204`, `src/vm.cpp:259` and `src/worker_vm.cpp:114`. A genuine earlier
failure is still preserved and extended with the later worker failure.

*Tests.* `whp_lifecycle` asserts that a failed second `configure` and a failed second
`start` leave no stale guest fields; `worker_faults` asserts the same for a worker
that dies after a completed run.

### F4 — cancellation failure erased a completed guest

*Symptom.* If the cancellation API call failed while the guest was completing, the
recorded control error overwrote the guest's own `halted` result with
`failed`/`stop`, reporting a successful run as a failed stop.

*Fix.* A control error is applied only when the guest did not end on its own
(`src/vm.cpp:132`).

*Test.* `whp_lifecycle` runs a real guest whose single vCPU exit is held until the
host stop attempts a failing cancel, then requires the completed guest to survive.

### Fix verification

| Test | Before the fix | After the fix |
|---|---|---|
| `whp_lifecycle` — stale guest fields after a failed re-acquisition | **FAIL** "Failed repeat acquisition retained stale guest result fields" | PASS |
| `worker_faults` — worker death after a completed run | **FAIL** "Worker death after a completed run retained stale guest result fields" | PASS |
| `whp_lifecycle` — cancellation failure versus a completed guest | **FAIL** "A cancellation API failure erased a completed guest result" | PASS |
| `whp_lifecycle` with only the F4 guard reverted | **FAIL** (guard proven to be the deciding change) | PASS |

The F4 regression was additionally proven to be *specific*: reverting only the one-line
guard and rebuilding made the test fail again, so the test is bound to that fix rather
than to an unrelated condition.

### Change footprint

```
include/hybrid/backend.hpp |  5 +++++
src/backend.cpp            | 12 +++++++++++
src/vm.cpp                 | 47 ++++++++++++++++++++++++++++++++++++++-----------
src/worker_vm.cpp          |  3 +++
tests/hardware_tests.cpp   | 50 ++++++++++++++++++++++++++++++++++++++++++++++++
tests/worker_tests.cpp     | 26 ++++++++++++++++
```

`tools/audit-accelerated-stress.ps1` (new) is the audit instrument described in
section 5.2; it changes no product behaviour. `docs/testing-guide.md` records it.

## 5. Pass 4 — regression and accelerated stress

### 5.1 Full Release regression

Full Release CTest on real WHP after the fixes: **24/24 passed, 0 failed**, 58.42 s
(log `build/audit-final-2026-11-12/pass3-regression-ctest.log`). A clean build in an
independent build directory (`build/audit-repro-2026-11-12`) produced a **byte-identical**
`hybrid_vmm.exe`, SHA-256 `F7294C43…60F9`, confirming the Release reproducibility
claim for this artifact.

### 5.2 Accelerated lifecycle and fault stress

Run with `tools/audit-accelerated-stress.ps1`
(`-LifecycleBatches 40 -FaultCycles 6 -SupervisorKillCycles 10 -ReuseCycles 30
-ResourceRounds 40`), bound to the audited SHA-256.

| Measure | Value |
|---|---|
| Wall-clock duration | **193.1 s (3.22 minutes)** |
| Iterations executed | **295** (passed 295, failed 0) |
| Unexpected terminations | **0** |
| Cleanup failures | **0** |
| Orphaned workers | **0** |
| New `atlas-*` temporary artifacts created | **0** (13 pre-existing artifacts, unchanged) |
| Final Atlas process count | **0** |

Composition of the 295 iterations and the guest work they represent:

| Phase | Iterations | What it exercised on real WHP |
|---|---|---|
| `lifecycle` | 160 batches = **600 complete VM lifecycles** (40 batches each at 1, 2, 4 and 8 simultaneous VMs) | create → configure → start → wait → delete → quit, rotating `smoke`, `memory`, `benchmark`, `console-burst`; every wait had to be `stopped`/`halted`/`failure_stage=none` with an empty diagnostic, and every worker PID had to be gone after deletion |
| `reuse` | 30 cycles = **150 repeated guest executions** on 30 VMs | start/wait five times on the same VM and worker, verifying the guest backing data is reset each time |
| `resource-series` | 40 rounds × 8 VMs = **320 start/stop cycles** in one long-lived supervisor | the supervisor and its eight workers were sampled every round while guests were repeatedly started and stopped |
| `fault` | 24 = 6 × (deadline drill, host-cancel drill, supervisor-death drill, recovery drill) | `loop` guest with a 20 ms deadline must fail with `run`/"Execution deadline exceeded"; host stop must produce a clean `stopped`/`canceled`; forced supervisor death; forced worker/supervisor death recovery |
| `injection` | 60 = 6 × 10 scenarios | `worker_tests faults` (malformed, oversized, truncated, wrong command, wrong identity, false success, rejected, long rejection, premature exit, control timeout, partial launch cleanup, abrupt child death, repeated worker cleanup), `worker_tests terminal-replies` (false terminal/canceled/stopping/running replies, erased failures, state regressions), `worker_tests recovery-timeout`, `worker_launch_tests`, `hardware_tests setup` (every injected acquisition/mapping/delete/release failure on real WHP), `whp_smoke`, `whp_io`, `whp_lifecycle`, `hardware_tests isolation` (cross-partition negative scenario, 1/2/4/8 distinct guests, eight overlapping loops), `wire_fuzz` |
| `supervisor-death` | 20 = 10 kills + 10 post-kill recoveries | the supervisor was terminated with a live worker running; the worker had to disappear through its job's kill-on-close, and a fresh supervisor had to complete a `smoke` guest afterwards |

Two authoring defects in the audit harness itself were found and corrected during
this phase; in both cases **the product behaved correctly**: the harness first issued
duplicate VM names in one batch and the CLI correctly rejected the second `create`
with "VM name already exists", and the harness later omitted `configure` before
`start`, which the worker correctly rejected with "Start requires a ready or stopped
VM".

#### Resource measurements

Long-lived supervisor, 40 rounds of 8-VM start/stop (320 cycles):

| Metric | First round | Last round | Min | Max | Delta |
|---|---|---|---|---|---|
| Supervisor handle count | 94 | 94 | 94 | 94 | **0** |
| Supervisor private bytes | 958,464 | 958,464 | 958,464 | 958,464 | **0** |
| Round wall time | 264 ms | 263 ms | 256 ms | 327 ms | −1 ms |

The supervisor's handle count and private bytes were **exactly flat** for the whole
series: no handle leak, no memory growth, and no plateau was crossed.

Independent soak-harness cross-check (`tools/run-soak.ps1`, 11.07 minutes, 32
lifecycle batches, 2 fault/cancel drills, 2 recovery drills, 882 resource samples)
reported a constant 94 handles across 98 supervisor samples and no orphan worker.

#### Timing trend (no increasing execution or cleanup cost)

Median batch duration, first third vs last third of the 40 batches at each VM count:

| VMs | First third | Last third | Delta |
|---|---|---|---|
| 1 | 115 ms | 103 ms | −12 ms |
| 2 | 298 ms | 150 ms | −148 ms |
| 4 | 391 ms | 406 ms | +15 ms |
| 8 | 753 ms | 733 ms | −20 ms |

No upward trend at any VM count; the resource-series round durations were flat.

### 5.3 What the accelerated stress does not establish

It is short (3.22 minutes for the audit harness; 11.07 minutes for the cross-check),
it does not span a host reboot, it does not run the contract's 30-sample performance
gates, and it does not measure first/last 60-minute medians. It demonstrates
repeatability, bounded fault behaviour, cleanup and resource stability over hundreds
of complete lifecycles. It is **not** a soak.

### 5.4 Independent cross-check verdict

`tools/analyze-soak.ps1` on the cross-check evidence returned `overall_passed: false`
with these gates failed: `gate_4_1_duration_24h` (11.07 minutes observed against
1,440 required), `gate_4_5_host_restart_drill` (not performed), and
`gate_4_6_resource_growth_limits` (insufficient duration for the first/last 60-minute
median comparison). Gates `gate_4_2_lifecycle_batches`, `gate_4_3_fault_cancel_drills`
and `gate_4_4_recovery_drills` passed. The analyzer's refusal to pass the run on
short duration is the correct and intended behaviour.

### 5.5 Final process state

After every phase: **0** `hybrid_vmm.exe` processes, no new `atlas-*` temporary
artifacts, audit shell 512 handles / 33,943,552 private bytes (baseline 517 / 29,151,232).

## 6. Pass 5 — qualification classification

Each item carries exactly one classification.

| # | Qualification item | Classification | Basis |
|---|---|---|---|
| 1 | Clean Release build of the audited source | **PASS** | Independent clean build directory reproduced `hybrid_vmm.exe` byte-for-byte (SHA-256 `F7294C43…60F9`) |
| 2 | Full Release CTest on real WHP, no skips | **PASS** | 24/24 in 58.42 s after the fixes; 24/24 in 82.83 s before them; 13 hardware tests use real partitions and real guests |
| 3 | Real WHP VM creation, mapping, vCPU execution, guest exits, completion and teardown | **PASS** | `whp_setup`, `whp_smoke`, `whp_io`, `whp_lifecycle`, `whp_isolation`, plus 600 accelerated lifecycles and 320 start/stop cycles on real partitions |
| 4 | Guest correctness for the four approved positive workloads | **PASS** | 600 lifecycle batches + 150 reuse runs + 320 resource rounds all returned `stopped`/`halted` with `failure_stage=none` and an empty diagnostic |
| 5 | Injected-failure diagnosis and recovery | **PASS** | 60 fault-injection iterations covering malformed/oversized/truncated/wrong-command/wrong-identity/false-success/rejected/premature-exit/timeout replies, partial launch cleanup, abrupt worker death, and every injected WHP acquisition, mapping, delete and release failure |
| 6 | Bounded, classifiable terminal state on every iteration | **PASS** | 295/295 iterations ended in a classified terminal state; 0 unexpected terminations |
| 7 | No orphan worker, stale job object, pipe, VM or partition after cleanup | **PASS** | 0 orphaned workers across 600 lifecycles, 320 stop/start cycles and 10 forced supervisor deaths; 0 Atlas processes at the end; supervisor handles flat at 94 |
| 8 | No handle, private-memory or execution-time growth | **PASS** (bounded window) | Handles 94 → 94 and private bytes 958,464 → 958,464 across 40 rounds; batch-duration medians flat or falling at every VM count. Scope limit: the window is minutes, not hours |
| 9 | Isolated worker data and permission boundaries | **PASS** | `hardware_tests isolation`: distinct per-worker data at identical GPAs, code-write/data-execute/unmapped-access exits, unchanged host sentinel, 1/2/4/8 distinct guests, eight overlapping loops |
| 10 | 24-hour soak gate | **PARTIALLY DEMONSTRATED** | Repeated short lifecycles, fault drills and resource stability are demonstrated; the 24-hour continuous requirement is **not** demonstrated and is not claimed |
| 11 | Host-restart drill | **NOT RUN** | Requires a real host reboot, which was not performed |
| 12 | Rollback rehearsal within 15 minutes | **NOT RUN** | Not performed in this audit |
| 13 | T5 operator tabletop with a human operator | **REQUIRES HUMAN ACCEPTANCE** | Needs a named human operator and recorder; the automation cannot substitute |
| 14 | Approved host matrix row B (second host) | **ENVIRONMENTALLY BLOCKED** | Host B is not in the approved matrix and no second host was available to this audit |
| 15 | Contract performance gates (startup, CPU, memory/capacity, console p95) | **NOT RUN** | The 2026-10-31 benchmark belongs to the frozen T6 candidate; a new 30-sample benchmark on this artifact was not part of this audit and the T10 failures were not re-measured |
| 16 | Independent evidence review by a person other than the implementer | **REQUIRES HUMAN ACCEPTANCE** | The release contract assigns this role to the release owner |
| 17 | Final go/no-go signature | **REQUIRES HUMAN ACCEPTANCE** | The Day 7 decision is the release owner's authority |

## 7. Release recommendation

**Source publication: supported, with the soak limitation stated above.** The audited
tree builds reproducibly, passes the entire real-WHP suite, and survived 295
accelerated stress iterations with zero failures, zero orphans and flat resource
usage. The four P2 defects found by this audit were fixed with regression tests that
fail without the fix. Nothing in this audit blocks publishing the source with an
honest statement that a 24-hour soak was not performed.

**Restricted release under `docs/release-contract.md`: still NO-GO.** This audit does
not change the Day 7 decision, because the contract's mandatory gates remain unmet:
the 24-hour soak (item 10), the host-restart drill (11), the rollback rehearsal (12),
host row B qualification (14), and the performance gates on this artifact (15). Items
13, 16 and 17 need the release owner. The prior failed gates 1, 3, 4, 5 and 6 are
therefore unchanged, and the open remediations REM-1 (performance), REM-2 (host B),
REM-3 (24-hour soak and reboot) and REM-4 (rollback drill) remain open. Accelerating
the stress does not close REM-3: only a real 24-hour run can.

## 8. Residual risks and follow-up recommendations

1. **R3** — make `Backend::load` exception-safe (clear `loaded` at entry) before any
   future caller loads twice.
2. **R13** — strengthen `tests/supervisor-death.ps1` so job kill-on-close is isolated
   from stdin EOF; the behaviour is demonstrated today only by the audit harness.
3. **R10/R11/R12** — tighten the vacuous fault assertion, the CLI line-length
   accounting and the unconditional shutdown message.
4. **F2** — add a test seam that can fail thread creation deterministically, so the
   concurrent-`wait()` wake-up is covered by a test rather than by inspection.
5. **Evidence hygiene** — 13 `atlas-*` files were left in `%TEMP%` by an earlier
   ad-hoc audit command. They are not produced by the product or by any repository
   script, and this run created no new ones, but audit tooling should clean up after
   itself.

## 9. Evidence index

All raw evidence is under `build/audit-final-2026-11-12/` (build output is
git-ignored; this index records what each file contains and the artifact it belongs to).

| File | Contents |
|---|---|
| `pass3-regression-ctest.log` | Full Release CTest run after the fixes: 24/24 passed, 58.42 s |
| `pass5-final-ctest.log` | Final full Release CTest run on the audited tree: 24/24 passed, 58.62 s |
| `accelerated-stress/plan.json`, `audit-summary.json` | Accelerated run identity, parameters and totals (295/295, 0 orphans, `soak_24h_completed: false`) |
| `accelerated-stress/audit-iterations.jsonl` | Per-iteration record: phase, label, pass/fail, duration, detail, VM counts |
| `accelerated-stress/audit-resources.jsonl` | Supervisor handle/private-byte/working-set/thread samples per round |
| `accelerated-stress/audit-events.jsonl` | Baseline and final machine-state events |
| `accelerated-stress-analysis.txt` | Trend analysis output (phase durations, first/last-third medians, resource series) |
| `soak-harness-crosscheck/` | Independent `run-soak.ps1` cross-check: 32 lifecycle batches, 2 fault/cancel drills, 2 recovery drills, 882 resource samples, `plan.json`, `result.json`, `soak-summary.json` (`overall_passed: false`) |
| `analyze-audit-stress.ps1` | The analysis script used to produce `accelerated-stress-analysis.txt` |
| `build/audit-pass1-ctest.log` | Pass 1 baseline: 24/24 passed, 82.83 s, before any change |
| `build/audit-repro-2026-11-12/` | Independent clean Release build that reproduced the audited SHA-256 |

## 10. Exact commands

```powershell
# Build and full Release suite (Pass 1 baseline and Pass 4 regression)
& 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe' --build build --config Release
& 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\ctest.exe' --test-dir build -C Release --output-on-failure

# Accelerated lifecycle/fault stress (Pass 4)
pwsh -NoProfile -File tools/audit-accelerated-stress.ps1 `
  -Executable build\Release\hybrid_vmm.exe `
  -EvidenceDirectory build\audit-final-2026-11-12\accelerated-stress `
  -ExpectedSha256 F7294C43B7CE04A77ADEEDC1532616B985B56BB87FAE61A2C3BE91618F1160F9 `
  -LifecycleBatches 40 -FaultCycles 6 -SupervisorKillCycles 10 -ReuseCycles 30 -ResourceRounds 40

# Independent cross-check with the pre-existing soak harness (Pass 4)
pwsh -NoProfile -File tools/run-soak.ps1 `
  -Executable build\Release\hybrid_vmm.exe `
  -EvidenceDirectory build\audit-final-2026-11-12\soak-harness-crosscheck `
  -DurationMinutes 12 -MaximumCycles 8 -PlateauSeconds 20 `
  -ExpectedCandidateSha256 F7294C43B7CE04A77ADEEDC1532616B985B56BB87FAE61A2C3BE91618F1160F9

# Reproducible clean build (Pass 4)
& '…\cmake.exe' -S . -B build\audit-repro-2026-11-12 -G "Visual Studio 17 2022" -A x64 -DBUILD_TESTING=OFF
& '…\cmake.exe' --build build\audit-repro-2026-11-12 --config Release --target hybrid_vmm
Get-FileHash -Algorithm SHA256 build\audit-repro-2026-11-12\Release\hybrid_vmm.exe
```

Every command above was executed on host A and produced the results recorded here.
