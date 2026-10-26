# Atlas seven-day release tasks

The [plan](plan.md) defines scope, schedule, and release gates. Check a task
only after recording evidence for its acceptance criteria.

## Day 1 — Release contract

- [x] **T1: Approve restricted release scope.** Define operator, allowed built-in workloads, Windows/CPU/WHP matrix, deployment and rollback owners, prohibited uses, numerical performance/resource/error gates. **Accept:** signed contract and risk register with measurable gates. **Verify:** release owner reviews it against `PROBLEM_STATEMENT.md`, `docs/limitations.md`, and `ARCHITECTURE.md`. **Depends:** none. **Files:** release contract and risk register in `docs/`. **Size:** small.
  - Evidence: [release contract](../docs/release-contract.md), [risk register](../docs/release-risk-register.md), and [go/no-go checklist](../docs/release-gate-checklist.md), version 0.1. Shantanu Joshi approved the scope/gates and register after review of the three named sources in this task conversation (recorded 2026-10-25 04:33 UTC) and accepted all named roles. The Day 1 approved matrix contains reference host A only. Shantanu Joshi will provide host B specifications on Day 5; a second host remains a mandatory T8 and Day 7 gate, and absent qualification, release is no-go.

## Day 2 — Boundary review

- [x] **T2: Review and fix guest execution/cleanup findings.** Inspect WHP exits, GPA checks, quotas, cancellation, and teardown; add a regression test per finding. **Accept:** no open critical/high finding in the release scope. **Verify:** focused hardware tests, full Release CTest, reviewer sign-off. **Depends:** T1. **Files:** `src/backend.cpp`, `src/vm.cpp`, `tests/hardware_tests.cpp`, review record. **Size:** medium.
  - Progress (2026-10-26): added retry/ownership regressions for unmap, partition deletion, and backing-memory release failures; focused WHP setup tests pass. Independent sign-off and frozen-candidate evidence are still required.
  - Retrospective qualification (2026-10-27): the added `whp_lifecycle` regression covers stale success after a failed second WHP partition acquisition. After integration with upstream, Release build and focused WHP tests passed 5/5; the full current Release CTest passed 13/13 with no skips. [Day 2 review](../docs/day-2-boundary-review.md), [prior log](../docs/results/day-2-release-ctest.log), and [combined-run log](../docs/results/day-2-combined-ctest.log) are retained. The [self-hosted WHP run](https://github.com/theshantanujoshi/atlas/actions/runs/40404686569) also passed 13/13. Shantanu Joshi directed T2 completion in this conversation on 2026-10-26 21:53 UTC; second-host, soak, and fuzz evidence remain separate gates.
- [x] **T3: Review and fix worker IPC/lifetime findings.** Inspect frame validation, inherited handles, timeouts, jobs, and failure snapshots; add regressions. **Accept:** malformed data and child failures cannot become successful guest results or leave live workers. **Verify:** `wire`, `workers`, `worker_faults`, `supervisor_death`, then full Release CTest. **Depends:** T1. **Files:** `src/wire.cpp`, `src/worker_transport.cpp`, `src/worker_vm.cpp`, relevant tests. **Size:** medium.
  - Progress (2026-10-26): replaced the cancel-and-join pipe timeout with deadline-aware bounded reads, retained job termination on failure, and added silent-worker plus active-worker-death regressions. Independent sign-off and frozen-candidate evidence remain open.
  - Retrospective qualification (2026-10-27): added wire consistency, false-success reply, rejection, and production-worker failure-snapshot regressions were reviewed. After integration with upstream, Release build and `wire`, `workers`, `worker_faults`, and `supervisor_death` passed 4/4; the full current Release CTest passed 13/13 with no skips. [Day 2 review](../docs/day-2-boundary-review.md), [prior log](../docs/results/day-2-release-ctest.log), and [combined-run log](../docs/results/day-2-combined-ctest.log) are retained. The [self-hosted WHP run](https://github.com/theshantanujoshi/atlas/actions/runs/40404686569) also passed 13/13. A structurally valid false halted `start`/`inspect` reply remains untested against expected guest results and is a documented follow-up. Shantanu Joshi directed T3 completion in this conversation on 2026-10-26 21:53 UTC.

## Day 3 — Operations

- [ ] **T4: Make failures observable.** Add bounded structured diagnostics and health signals for supervisor start, WHP setup, run, worker exit, and cleanup. **Accept:** each failure has VM identity, stage, outcome, and actionable message without leaking guest output into host diagnostics. **Verify:** inject existing worker/fault cases and inspect emitted records. **Depends:** T2, T3. **Files:** supervisor/worker source, tests, diagnostic schema. **Size:** medium.
  - Progress (2026-10-26): protocol v3 and CLI snapshots now carry a validated bounded `failure_stage`; deadline and worker-death cases assert stages. Startup health coverage and the complete failure-injection matrix remain open.
- [ ] **T5: Write and rehearse recovery runbook.** Cover unsupported WHP, failed guest, unresponsive worker, supervisor death, host restart, and rollback. **Accept:** an operator unfamiliar with the code can recover the supported service. **Verify:** timed tabletop plus forced-death/restart drill, recorded results. **Depends:** T4. **Files:** `docs/` runbook and drill record. **Size:** small.
  - Progress (2026-10-26): [operator runbook](../docs/recovery-runbook.md) drafted. Tabletop, host-restart, and rollback rehearsals have not been performed.

## Day 4 — Candidate build

- [ ] **T6: Build a traceable artifact.** Add clean Windows Release CI, real-WHP runner gate, toolchain/version record, packaged binary/docs, checksum and commit ID. **Accept:** an immutable candidate can be rebuilt from the recorded commit. **Verify:** clean checkout build and complete current CTest suite on actual WHP; compare artifact manifest. **Depends:** T2, T3, T4. **Files:** CI configuration, CMake/build scripts, release manifest/docs. **Size:** medium.
  - Progress (2026-10-26): workflow added for hosted build/policy checks and a labeled self-hosted WHP job, with JUnit/log/artifact uploads and commit/executable hashes. It has not run on GitHub, and no candidate has been frozen.

## Day 5 — Adversarial and second-host checks

- [ ] **T7: Fuzz and triage exposed parsers/exits.** Exercise wire frames and guest exit edge cases with a saved corpus. **Accept:** no unresolved crash/hang or invalid-input success. **Verify:** rerun all findings against T6 artifact and preserve corpus/logs. **Depends:** T6. **Files:** fuzz harness/tests, corpus, result report. **Size:** medium.
- [ ] **T8: Test a second approved host.** Run real-WHP lifecycle, isolation, negative I/O, and process-failure cases on another approved Windows/CPU configuration. **Accept:** no hardware skip or unexplained behavior difference. **Verify:** attach host metadata and full CTest output. **Depends:** T1, T6. **Files:** test result report and host metadata. **Size:** small.

## Day 6 — Sustained evidence

- [ ] **T9: Run soak and recovery drills.** Exercise 1/2/4/8 VMs, repeated lifecycle/fault/cancel cycles, and supervisor/host restart for at least 24 hours on the frozen candidate. **Accept:** no orphan, unhandled crash, or unexplained resource trend; day-1 reliability gates met. **Verify:** raw logs, handle/private-memory series, failure tally, drill record. **Depends:** T5, T6, T7. **Files:** soak harness and result report. **Size:** medium.
- [ ] **T10: Measure release workload.** Rerun startup, CPU/native, memory, console, and eight-VM capacity measurements. **Accept:** predeclared day-1 thresholds pass with raw data and environment. **Verify:** benchmark schema check and independent summary review. **Depends:** T6, T8. **Files:** benchmark artifacts and release comparison report. **Size:** small.
  - Progress (2026-10-26): a policy CTest now validates the retained prototype CSV hash, completeness, overlap, and approved thresholds. This does not replace the required rerun on the frozen candidate and second host.

## Day 7 — Decision and controlled rollout

- [ ] **T11: Decide go/no-go.** Review security findings, two-host tests, soak, benchmark, runbook, and exact artifact identity. **Accept:** signed decision listing every gate and evidence; any failed gate yields no-go. **Verify:** independent reviewer checks links to raw evidence. **Depends:** T1–T10. **Files:** release decision and evidence index. **Size:** small.
- [ ] **T12: Rehearse rollback and stage one host if go.** Install the candidate on one approved host with monitoring and named rollback owner. **Accept:** rehearsal restores the prior state; staged host remains within gates during the observation window. **Verify:** install/rollback drill log and monitored rollout record. **Depends:** T11 go decision. **Files:** deployment record and release notes. **Size:** small.
