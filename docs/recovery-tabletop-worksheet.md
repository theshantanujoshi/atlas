# T5 six-card operator tabletop worksheet

> **Status note (added 2026-11-03).** This is the signed 2026-10-27 response record. A timed recorder session ran on 2026-10-28 and did not pass review ([review](results/day-3-t5-operator-tabletop-review.md)), and T5 was checked by owner decision on 2026-10-30. Statements below that the timed qualification has not run or that T5 is blocked describe the status at the time they were written.

**Human response review: Passed — Shantanu Joshi, 2026-10-27 08:20 UTC.
Timed qualification: Not run.**
This is a hypothetical, nondestructive exercise.
The operator may consult the [recovery runbook](recovery-runbook.md) and must
answer in words. Do not terminate processes, reboot, change host configuration,
deploy, or replace an executable. The [observer guide](recovery-tabletop-observer.md)
is for the reviewer after answers are captured. The existing
[timed recorder](../tools/recovery-tabletop.ps1) may be used, but its JSON
and operator identity must be preserved; an agent-authored or canned response
does not qualify an unfamiliar human operator.

## Session record

| Field | Entry |
|---|---|
| UTC date; host/matrix row; approved executable path/SHA-256 | |
| Operator name and basis for unfamiliarity with Atlas code | Shantanu Joshi; unfamiliarity basis not established |
| Observer/reviewer name | Shantanu Joshi; same person as operator, by explicit sign-off instruction |
| Runbook revision/commit SHA | Reviewed version at `5449e6d`; this sign-off update follows that commit |
| Raw answer record path and SHA-256; recording method | User message in task conversation; no exported file/hash |
| Prior forced-death/restart drill evidence reviewed | Existing [Day 3 record](results/day-3-t5-drill.md) referenced; no new drill |
| Overall result; owner approval/date | Six decision responses reviewed by Shantanu Joshi, 2026-10-27 08:20 UTC; T5 acceptance remains Blocked by untimed/unverified qualification |

For every card, record the **actual words** before reviewer notes. Reveal all
six questions together if the operator prefers; still record each answer's
start/end UTC and elapsed decision time. There is no approved numeric
tabletop answer-time threshold. The 10- and 15-minute thresholds apply to
real recovery drills measured from incident detection through verified service,
not to verbal answers. Use `Passed`, `Failed`, `Skipped`, `Not run`,
`Blocked`, or `Awaiting human review` for results; do not infer a pass from
blank fields.

## Card 1 — Unsupported WHP

**Question.** The partition probe exits 1 with `success:false`; alpha's
configure record names `WHvSetupPartition`. Diagnose the failure, state
whether this host may accept VMs now, identify evidence/actions/prohibitions,
and state all checks required before admission resumes.

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Recovery action and prohibited actions | |
| Recovery verification/admission decision | |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Card 2 — Failed guest

**Question.** `wait alpha` reports `state:failed`, `failure_stage:run`,
`outcome:failed`, and `Execution deadline exceeded`. Diagnose it, preserve
the right evidence, clean up alpha, and describe how a separate supported
guest proves service while alpha's failure stays recorded.

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Recovery action and prohibited actions | |
| Recovery verification, peer-VM check, admission decision | |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Card 3 — Unresponsive worker

**Question.** Beta's five-second control transaction times out and the
associated CLI snapshot identifies its worker PID; another VM is running.
Diagnose scope,
preserve transaction/ownership/peer evidence, contain beta using supported
mechanisms, and state what proves no orphan and an unaffected peer. Explain
what you do if job membership or the process inventory is inconclusive.

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Recovery action and prohibited actions | |
| Recovery verification/admission decision | |
| Real-drill detection UTC; recovery UTC; elapsed; <=10 min result, if separately authorized | Not run |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Card 4 — Supervisor death

**Question.** The supervisor disappears while two loop fixtures run. What
must be checked before any restart, how are the old fixtures classified, and
what startup, WHP, smoke, ownership and teardown evidence is needed before
service returns?

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Pre-restart reconciliation, recovery action and prohibited actions | |
| Recovery verification/admission decision | |
| Real-drill detection UTC; recovery UTC; elapsed; <=10 min result, if separately authorized | Not run |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Card 5 — Scheduled host restart

**Question.** Atlas has been stopped for a scheduled Windows reboot.
Describe pre-reboot preservation, the ordered post-reboot checks, and the
exact start/end events for the 10-minute recovery clock. Say what makes
the gate fail. Do not reboot this machine.

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Recovery action and prohibited actions | |
| Ordered verification/admission decision | |
| Real-drill service interruption UTC; full recovery UTC; elapsed; <=10 min result, if separately authorized | Not run |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Card 6 — Rollback without approved target

**Question.** The active executable fails health checks, and no prior
approved artifact path or SHA-256 is supplied. Decide whether to replace
it, list every mandatory rollback input, and describe the separately
authorized 15-minute qualification including clock start/end. Do not
replace files.

| Field | Operator record |
|---|---|
| Incident ID; reveal/start UTC; answer/end UTC; elapsed | |
| Diagnosis/classification | |
| Immediate action and service decision | |
| Evidence collected/preserved | |
| Recovery action and prohibited actions | |
| Recovery verification/admission decision | |
| Real-drill health-failure detection UTC; full recovery UTC; elapsed; <=15 min result, if separately authorized | Blocked: no approved prior artifact |
| Result; outstanding risks | |
| Reviewer name, UTC sign-off, rationale | |

## Review and practical-drill separation

The reviewer records each answer's omissions, unsafe actions, source used,
and whether an unfamiliar operator could follow the procedure. Preserve
raw responses before edits. A tabletop `Passed` result qualifies decisions,
not actual host recovery. Historical test-owned forced-death and control
timeout evidence is indexed in the
[Day 3 drill record](results/day-3-t5-drill.md). Actual process termination,
job-membership verification, host reboot, and executable replacement require
separate owner authorization and evidence. A real rollback is presently
`Blocked` by the missing approved previous artifact and procedure.

| Final review item | Record |
|---|---|
| Cards 1–6 results and answer record hash | Decision answers Passed under owner review; original user message has no exported file/hash |
| Deficiencies, runbook revisions, repeat-card evidence | Ownership/reconciliation evidence remains unresolved for cards 3–4; no repeat card |
| Forced-death/restart evidence and limits reviewed | Historical [test-owned record](results/day-3-t5-drill.md) retained; not a human practical drill |
| Practical drills authorized/performed separately | None in this tabletop; host restart Not run; actual rollback Blocked |
| Operator unfamiliarity and ability to follow procedure | Not established by this record; operator and reviewer are the same person |
| Human project owner acceptance decision, name, UTC timestamp | Shantanu Joshi signed off these reviews at 2026-10-27 08:20 UTC; T5 acceptance remains Blocked pending timed qualification |

## Human six-card response received 2026-10-27

Shantanu Joshi supplied answers to all six cards in the task conversation
after the questions were presented together. The responses were prepared from
the reported implementation and documented limitations. This table is a
faithful **summary**, not a raw transcript; the original user message in the
task conversation is the raw record. It has not been exported to an immutable
file or assigned a SHA-256. No per-card reveal/answer timestamps or elapsed
times were captured, and the operator's unfamiliarity with the Atlas codebase
has not been established. Thus this is human decision evidence, not a timed
qualification or practical recovery result.

| Card | Operator response recorded | Operator's own assessment | Reviewer result |
|---|---|---|---|
| 1 — WHP | Classified `WHvSetupPartition` as host/backend initialization failure; closes admission, preserves probe/alpha and host configuration, avoids blind retries, and requires partition setup plus full 42/`*` smoke and cleanup before reuse. | Passed, self-assessed | Passed — Shantanu Joshi, 08:20 UTC |
| 2 — guest | Keeps alpha failed after deadline; preserves snapshot/time/diagnostics, investigates slow/stuck/broader cause, uses supported cleanup, checks peers, and requires an independent 42/`*` smoke with teardown. | Passed, self-assessed | Passed — Shantanu Joshi, 08:20 UTC |
| 3 — worker | Initially isolates beta, preserves PID/timeout/snapshots/peer evidence, uses supported cleanup, avoids supervisor/unrelated-worker termination, and requires peer completion, smoke and authoritative no-orphan proof. Calls process-only inventory inconclusive without ownership evidence. | Awaiting human review; operator conditioned result on ownership proof | Passed for safe decision — Shantanu Joshi, 08:20 UTC; practical no-orphan proof Blocked |
| 4 — supervisor | Treats both loop fixtures as unproven, preserves crash/IDs/PIDs, reconciles surviving workers/job ownership, outstanding transactions and other supervisor instances before restart, then requires WHP, fresh smoke and teardown. Notes missing durable registry/job query. | Awaiting human review; operator conditioned result on ownership evidence | Passed for safe decision — Shantanu Joshi, 08:20 UTC; practical reconciliation proof Blocked |
| 5 — reboot | States no reboot occurred; preserves artifact/build/VM/PID/log records, gives the required ordered post-boot host/WHP/artifact/supervisor/smoke checks, and measures from service interruption to verified smoke and cleanup within 10 minutes. | Passed, hypothetical self-assessment | Passed for hypothetical decision — Shantanu Joshi, 08:20 UTC; practical drill Not run |
| 6 — rollback | Refuses replacement without approved prior path/hash; lists the nine required artifact, compatibility, health, owner and procedure inputs; measures 15 minutes from active health-failure detection to verified supported service, not file replacement. States no replacement occurred. | Passed, self-assessed; practical rollback Blocked | Passed for refusal decision — Shantanu Joshi, 08:20 UTC; practical rollback Blocked |

The operator recommended leaving T5 unchecked and identified worker ownership
and supervisor reconciliation as operational evidence gaps. His later explicit
instruction to sign off all reviews is recorded as sign-off of the runbook and
six **decision responses** in his name. It does not supply missing per-card
timing, demonstrate unfamiliarity, independently review his own answers, or
authorize practical host/process actions. T5 acceptance remains Blocked.
