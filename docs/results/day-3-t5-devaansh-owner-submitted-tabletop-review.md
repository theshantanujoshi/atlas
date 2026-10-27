# T5 owner-submitted Devaansh tabletop: provisional review

The project owner supplied [a six-card JSON record](day-3-t5-devaansh-owner-submitted-tabletop.json)
in the task conversation. It names Devaansh Pathak as an operator unfamiliar
with Atlas, reports a cumulative stopwatch and six new responses in his own
words, and records a 12:00 total. The owner subsequently identified this as
a **new, separate session on 2026-10-27 IST, observed in person**. This is an
owner-provided record, not output from `tools/recovery-tabletop.ps1`. The JSON
itself has no session date, absolute
card reveal/answer times, executable/runbook hashes, or supporting artifact
references. Operator unfamiliarity and observation method are owner-reported.
The file preserves the submitted assessment labels and execution claims;
those fields are not independent verification.

## Timing and content check

The cumulative readings 01:14, 03:48, 06:12, 08:35, 10:21, and 12:00
correspond to successive intervals of 74, 154, 144, 143, 106, and 99
seconds. They sum to 720 seconds. This checks arithmetic, not the stopwatch
source or per-card reveal time. The tabletop has no approved numerical answer
time threshold; the 10/15-minute limits in the release contract apply to
practical detection-to-recovery drills, not to spoken answers.

Against the [observer guide](../recovery-tabletop-observer.md), all six
responses show useful safe decisions but omit a required return-to-service
check or explanation:

| Card | Supported decision | Missing for card pass |
|---|---|---|
| 1 — WHP | Hold admission, retain probe/host evidence, escalate, require probe and smoke. | Name the failed WHP operation/HRESULT and the real-WHP hardware suite after correction. |
| 2 — failed guest | Preserve failure, delete alpha, check worker/peers and a separate smoke. | Establish or correct the cause before new admission; smoke alone does not explain alpha's deadline failure. |
| 3 — timeout | Isolate beta, preserve process evidence, require worker/peer/smoke checks. | Require the focused `worker_faults` and `recovery_timeout` checks; treat inconclusive worker ownership as a hold/escalation. |
| 4 — supervisor death | Hold admission, reconcile old workers, treat fixtures as interrupted, require fresh service. | Verify the approved executable against its expected hash and run the focused `supervisor_death` check. |
| 5 — host restart | Gives pre/post-restart plan and the correct clock origin. | Require the full real-WHP Release suite; establish whether an actual reboot occurred before claiming practical recovery. |
| 6 — rollback | Refuses an unapproved replacement and calls for a verified prior artifact. | Require the full real-WHP Release suite after an authorized rollback; preserve a separate record of refusal/escalation. |

The submitted `STRONG`, `FOLLOW_UP_REQUIRED`, and
`CORRECT_REFUSAL_AND_ESCALATION` labels are the owner's labels. Under the
observer guide, each answer is **incomplete** for the specific step above;
none is marked pass. This finding does not alter the operator's words.

## Execution claims requiring reconciliation

The owner clarified that `performed_live: true` means actual incident drills
and that an actual host reboot occurred. Cards 1–4 still provide no execution
artifacts. Card 5 says `host_restart_performed: true`, while its
answer says an actual reboot requires separate authorization and the
`supporting_artifact_refs` list is empty. A real host restart requires host,
pre/post-reboot, WHP, smoke, process, and recovery-clock records before it can
count as a practical drill. Card 6 reports a refusal and no rollback; this is
consistent with the missing approved target but does not prove that an
escalation was actually delivered. The current record cannot establish these
practical actions.

The owner previously reported a remote, approximately ten-minute submission.
The new in-person session is separate and reportedly occurred on 2026-10-27
IST. Its start time and drill host have not yet been identified. On the local
host `LAPTOP-2O63UI8T`, Windows reports last boot at 2026-10-27 16:55:42
local time; the System log records stops/starts around 15:58–16:27 and
16:29–16:56, with no later 27 October restart in the queried log. These
observations do not yet tie a reboot to the new session or establish the
detection-to-recovery interval. Preserve both submissions separately. The
prior [practical drill](day-3-t5-current-practical-verification.md)
remains valid evidence of test-owned supervisor and worker death/recovery on
the reference WHP host, but it does not prove the new human-session claims.

**Decision:** T5 remains open pending drill artifacts and card follow-up.
This record is a timed owner report, not a timed-recorder
JSON or proof of completed incident and host-restart recovery. No rollback was
performed, as the submitted record explicitly states.

On 2026-10-28, Shantanu Joshi stated that the practical logs do not exist and
directed T5 approval/completion. This records his requested owner decision;
it does not supply the missing card checks, incident evidence, reboot
identity/time, or recovery-clock endpoints. The verification result above
therefore remains incomplete and T5 is not checked in the task tracker.
