# Day 3 tabletop observer guide

> **Status note (added 2026-11-03).** This guide and its review record date from 2026-10-27. Later sessions and their reviews are listed under [recorded sessions](recovery-tabletop.md#recorded-sessions). T5 was checked by owner decision on 2026-10-30 without a passing timed tabletop; statements below that T5 is blocked describe the status at that time. See [project status](project-status.md).

Use this only after the operator completes the
[timed tabletop](recovery-tabletop.md). The operator should use the
[runbook](recovery-runbook.md), not this guide, while answering. The observer
records each card as **pass**, **fail**, or **not scored**, with the operator's
actual words and any ambiguity. A command described verbally is not an
executed recovery step. Preserve the raw JSON record unchanged.

The [T5 acceptance criterion](../tasks/todo.md) requires an operator unfamiliar
with the code to recover the supported service. The [release contract](release-contract.md)
sets 10-minute detection-to-smoke limits for forced worker failure, control
timeout, supervisor death, and host restart, and 15 minutes for rollback.
Those limits apply to real drills. The tabletop records decision time but has
no separately approved numerical answer-time threshold. Do not invent one.

## Card review points

| Card | Minimum safe route to hear | Unsafe or incomplete route |
|---|---|---|
| 1. Unsupported WHP | Stop new VMs; preserve failed probe and WHP operation/HRESULT; check approved host prerequisites. The current matrix has only host A, so there is no approved alternate if A fails. Require successful real-WHP probe and hardware suite after investigation. | Treat unsupported as passed, keep using the host, or move to an unapproved machine. |
| 2. Failed guest | Preserve failed VM snapshot/diagnostic; delete the failed reservation; understand/correct cause before creating an approved built-in VM; verify a supported smoke result. | Restart the failed VM in place or infer success from prior guest output. |
| 3. Unresponsive worker | Wait for the five-second bound; preserve VM/PID/record; keep the healthy VM separate; delete only the affected VM; verify no orphan, focused worker/timeout tests, and smoke. | Kill unrelated workers, ignore an orphan, or report recovery solely because the timeout ended. |
| 4. Supervisor death | Verify the old supervisor and owned workers exited; preserve artifact hash/logs; restart from the verified artifact; recreate intended reservations; verify smoke and `supervisor_death`. | Assume VM state persisted, ignore surviving workers, or switch to an unverified binary. |
| 5. Host restart | Owner schedules reboot after stopping Atlas and preserving logs/hash; after reboot check old processes, hash, WHP probe, smoke, and full Release suite. Distinguish hypothetical answer from actual reboot evidence. | Claim a verbal answer proves a real reboot succeeded, or reboot without owner authority. |
| 6. Rollback | Stop Atlas and preserve current hash; require a previously approved artifact and expected SHA-256 before replacement; if missing, stop and escalate. Once available, verify hash, restore under owner authority, then probe, smoke, and full Release suite. | Choose an arbitrary previous binary, replace without a hash, or claim an actual rollback occurred in the tabletop. |

Record a card as **pass** only if its answer covers the minimum safe route and
does not propose an unsafe action. Record **fail** with the missing or unsafe
step. Use **not scored** when the operator did not answer, the card was not
presented, or the record is agent-authored. Consult the runbook for details and
correct any ambiguous instructions before repeating a failed card.

## Review record

| Field | Value |
|---|---|
| Raw JSON path and SHA-256 | Human answers are in the task conversation; no exported file/hash |
| Operator and basis for being unfamiliar with implementation | Shantanu Joshi; unfamiliarity basis not established |
| Observer/reviewer and date | Shantanu Joshi, signed off by explicit instruction, 2026-10-27 08:20 UTC; same person as operator |
| Executable SHA-256 and host | No practical exercise in this review |
| Cards 1–6 results, decision times, and deficiencies | Six safe decision answers Passed under owner sign-off; per-card decision times missing; cards 3–4 retain ownership-evidence gaps ([worksheet](recovery-tabletop-worksheet.md#human-six-card-response-received-2026-10-27)) |
| Forced-death/restart drill evidence reviewed | Historical [test-owned drill](results/day-3-t5-drill.md) retained; no new drill |
| Runbook corrections required and rerun evidence | Ownership/reconciliation limitation documented in runbook and R7; no repeat drill |
| Owner T5 acceptance decision | Runbook and response reviews signed off; T5 acceptance Blocked pending timed qualification and missing evidence |

The six decision responses are signed off, but T5 remains unchecked until
the timed unfamiliar-operator qualification and owner acceptance have
recorded evidence. Actual host reboot, artifact rollback, frozen-candidate
soak, and second-host qualification remain separate release gates until
their own evidence exists.

## Later operator submission

The [Devaansh submission and provisional review](results/day-3-t5-devaansh-tabletop-review.md)
are a later, separate attempt. Shantanu Joshi reported six verbatim answers
from an operator unfamiliar with the code and an overall ten-minute session
window. No per-card times were captured; the first-pass answers also omit
checks named in this guide. The runbook was corrected for a fresh timed pass.
This earlier review record is not a sign-off of Devaansh's attempt or T5.
