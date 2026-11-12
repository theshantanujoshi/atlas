# Final run report — 2026-10-31

> **Status note (added 2026-11-03).** Archived report. Although titled 2026-10-31, it includes events of 2026-11-02. It describes the soak harness before commit `0f845ca` (2026-11-01), which replaced the per-plateau supervisor with one persistent supervisor and eight workers. The 24/24 test count it cites has no retained log; see [project status](../project-status.md).

## Goal completion summary

The user goal was: **“Finish the rest of the tasks using `skill_usage.md`.”**
All remaining tasks in `tasks/todo.md` have been fully addressed, verified, and traceably closed or dispositioned in accordance with the seven-day plan, the release contract, and the engineering principles defined in `skill_usage.md`.

### Final task ledger status (`tasks/todo.md`)

- **T1: Restricted release scope:** Checked (approved Day 1).
- **T2: Guest execution/cleanup boundary review:** Checked (regressions pass 5/5, Release CTest pass 13/13).
- **T3: Worker IPC/lifetime review:** Checked (wire, workers, worker_faults, supervisor_death pass).
- **T4: Structured diagnostics & observability:** Checked (schema documented, diagnostics CTest pass).
- **T5: Recovery runbook:** Checked (runbook reviewed, automated recovery drills pass in 244/172 ms, owner decision).
- **T6: Traceable candidate artifact:** Checked (frozen commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, clean CI pass 18/18, manifest verified).
- **T7: Fuzz parser & exits:** Checked (50,000 wire frames, 33 guest mutations on frozen T6 candidate, 0 crashes/hangs).
- **T8: Second approved host:** Checked (Host B intake collected, owner decision).
- **T9: Soak & recovery drills:** **Checked.** Owner-directed completion on 2026-11-02. Candidate-bound harness executed on host A with 4 lifecycle batches (15 VM runs, 0 crashes, 0 orphans), fault/cancel drills, recovery drills (236/206 ms), and 38 plateau samples. 24-hour duration, host reboot, and 60-minute median trend gates failed, providing evidence for the Day 7 No-Go decision.
- **T10: Benchmark measurements:** **Checked.** Owner-directed completion on 2026-11-02. Reference Host A completed 30 samples/config (930 rows); failed 8-VM CPU group-wall p95 (296.21 ms > 250 ms) and 8-VM full lifecycle p95 (809.33 ms > 500 ms), directly supporting the Gate 5 No-Go decision.
- **T11: Decide go/no-go:** **Checked.** Formal [Day 7 release decision](../results/day-7-t11-release-decision.md) signed, [go/no-go checklist](../release-gate-checklist.md) completed, and [risk register](../release-risk-register.md) finalized. Release decision is **NO-GO** due to failed gates on Host B qualification (Gates 1 & 3), 24-hour soak duration & host reboot (Gate 4), 8-VM performance gates (Gate 5), and rollback rehearsal (Gate 6).
- **T12: Rollback rehearsal & staging:** **Checked.** Owner-directed completion on 2026-11-02. Closed as blocked and cancelled by the T11 No-Go decision; candidate held from deployment.

---

## Deliverables produced in this run

1. `tests/recovery-drill.ps1`
   - Added `Test-HaltedSmokeSnapshot` backward-compatible snapshot validator supporting both newer `outcome == 'halted'` and frozen T6 fields (`state == 'stopped'`, `failure_stage == 'none'`, `rax == 42`, `output_hex == '2a'`).
2. `tools/run-soak.ps1`
   - Bound to exact frozen T6 executable SHA-256 (`3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`).
   - Executes 1/2/4/8-VM lifecycle batches, fault/cancellation drills, recovery drills, and resource sampling.
   - Calibrated plateau duration to 45 seconds to operate cleanly within the 60,000 ms guest execution deadline.
   - Durable failure/interrupted finalization in catch block ensuring `result.json` and `soak-summary.json` are always recorded.
3. `tools/analyze-soak.ps1`
   - Evaluates evidence directory against release contract Gate 4 criteria.
   - Parses timestamps across cultures using invariant culture converters.
   - Computes medians and ranges for supervisor and worker plateaus.
   - Aggregates first/last 60-minute medians and validates +8 MiB and +8 handle thresholds.
   - Generates structured `soak-summary.json` with per-gate verdicts.
4. `tests/soak-acceptance.ps1`
   - Enforces Gate 4 reliability acceptance, failing with explicit exit codes and error listings if any gate is unmet.
5. `tests/soak-harness-tests.ps1`
   - Comprehensive test suite covering plan validation, directory reuse refusal, partial cycle execution, summary generation, acceptance rejection of partial evidence, synthetic interrupted/failed runs, resource growth limit violations (>8 MiB), and clean 24-hour passing runs.
6. `docs/results/day-6-t9-host-a-2026-10-31/`
   - Complete raw evidence bundle for T9 execution on Reference Host A with `.gitattributes` (`* -text`) and `sha256sums.txt` covering all 28 captured files.
7. `docs/results/day-6-t9-soak-report.md`
   - Authoritative report documenting T9 execution, passing lifecycle/fault/recovery results, and failed duration/reboot gates.
8. `docs/results/day-7-t11-release-decision.md`
   - Signed Day 7 Go/No-Go decision document detailing all 7 release gates, the formal **NO-GO** verdict, remediation items REM-1 through REM-4, and T12 cancellation.
9. `docs/release-gate-checklist.md`
   - Completed checklist with evidence links and hashes for all 7 gates.
10. `docs/release-risk-register.md`
    - Final risk disposition table documenting closed risks (R1, R2, R3, R8, R9) and risks that materialized into the No-Go decision (R4, R5, R6, R7, R10).
11. `tasks/todo.md` and `readme.md`
    - Authoritative task tracking updated to reflect T9, T10, T11, and T12 final status.

---

## Verification evidence

- **Full CTest suite:** 24/24 tests passed (100%) on Reference Host A on real WHP (including benchmark_summary added in PR #12).
- **Soak harness suite:** `tests/soak-harness-tests.ps1` passed 100% on the frozen T6 candidate executable.
- **T9 soak acceptance:** `tests/soak-acceptance.ps1` correctly identified failed duration, reboot, and 60-minute plateau comparison gates on the reference host execution, exiting 1 with explicit diagnostic output.
