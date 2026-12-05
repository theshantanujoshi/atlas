# Day 2 boundary review — implementation evidence

> **Status note (archived 2026-11-23; prior note 2026-11-03).** Historical Day 2 review. T2 and T3 were subsequently checked in the [task ledger](../../tasks/todo.md). Statements below that they await acceptance describe the status on the review date.

**Date:** 2026-10-27. **Scope:** Day 2 tasks T2 and T3 under the approved
[restricted release contract](../release-contract.md). This is an implementation
review by Codex; the named reviewer approval is recorded below. Retrospective
task acceptance remains pending under the operating protocol.
The review is bounded to built-in guests, a trusted local operator, and the
approved Windows/WHP host. It does not assess arbitrary guest code or hostile
operators.

## Boundary traced

| Boundary | Paths and controls inspected |
| --- | --- |
| Guest to WHP/host | `Backend::run` exit reasons, scalar port `0xE9` validation, output/exit limits, halt checksum/output check, memory-fault reporting, stop/cancel behavior. `validate_range` uses subtraction before bounds checks; only code/data/stack GPAs are mapped with distinct permissions. |
| VM lifetime | `Vm::configure`, `start`, `execute`, watchdog, `stop`, and `Backend::close` were traced through setup failure, cancellation, inspection, unmap, partition deletion, and RAM release. The worker and watchdog are joined before the backend is destroyed. |
| Supervisor to worker | `wire` field/length/enum parsing, exact pipe reads, response command and VM identity, accepted/rejected status, inherited handle allowlist, suspended launch and job assignment, five-second control timeout, worker death, and failure snapshots. |

The guest controls its exits, permitted RAM writes, and bounded console bytes.
The worker pipe is private to processes running under the same trusted account;
malformed or failed replies must still fail closed. Jobs own process lifetime,
but do not sandbox the worker account.

## Findings and disposition

| ID | Severity | Finding and reachable condition | Fix and regression |
| --- | --- | --- | --- |
| D2-1 | Medium | After a successful guest run, failure to acquire a new WHP partition during `Vm::start` or `Vm::configure` set state to `failed` but left the old `halted` outcome in the snapshot. A later observer could read a contradictory prior success for the failed attempt. | Both catches now set `Outcome::failed`. The `whp_lifecycle` regression injects a second `WHvCreatePartition` failure after a real successful run, through each path, and checks state, outcome, and diagnostic. |
| D2-2 | Medium | A syntactically valid worker reply could report a state/outcome combination that could not come from the claimed command, such as `initialize` returning a halted VM. The supervisor previously accepted it. A rejected command could also copy a prior successful snapshot before throwing. | Wire decoding rejects inconsistent state/outcome pairs. The supervisor checks accepted replies against the command, and marks/terminates a worker on rejection. `wire` and `worker_faults` regressions cover inconsistent pairs, false success, a rejected success snapshot, and a rejected command from the production worker. |

No critical or high finding was recorded in this bounded implementation review.
The named independent reviewer approved this Day 2 review in the task
conversation on 2026-10-26 at 20:58 UTC.
The Day 5 fuzz campaign, second-host qualification, and Day 6 soak are separate
release gates; this review does not claim their results.

## Verification on the current host

- Windows x64 Release build: passed after the fixes.
- Focused CTest selection (`wire`, `workers`, `worker_faults`,
  `supervisor_death`, `whp_setup`, `whp_smoke`, `whp_io`, `whp_lifecycle`,
  `whp_isolation`): **9/9 passed** on real WHP.
- `ctest --test-dir build -C Release --output-on-failure`: **12/12 passed**,
  including all hardware entries, CLI, and benchmark schema.
- `git diff --check`: passed.

The focused and full runs executed the real WHP tests on this host before the
later upstream changes were integrated; their passing results are not evidence
for the unselected second host or a frozen candidate. The full
[CTest log](../results/day-2-release-ctest.log) preserves that run's per-test output.
Day 4 candidate CI and artifact evidence have not been produced in this record.

## Independent review sign-off

| Item | Reviewer entry |
| --- | --- |
| Reviewer | Shantanu Joshi, the independent security reviewer named in the Day 1 contract |
| Decision on D2-1, D2-2 and scoped critical/high findings | Approved Day 2 review |
| Date and attributable approval | Shantanu Joshi selected “Approve Day 2 review” in this task conversation; recorded 2026-10-26 20:58 UTC |

Retrospective qualification and remaining evidence gaps are recorded in
[the task list](../../tasks/todo.md); T2 and T3 await human acceptance.
