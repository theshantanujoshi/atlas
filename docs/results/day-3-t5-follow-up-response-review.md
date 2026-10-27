# T5 follow-up answers and mock drill entries: review

On 2026-10-28, Shantanu Joshi supplied another six-card set in the task
conversation, saying Devaansh ran everything again. Each card contains a
diagnosis, safe action, and return-to-service answer, followed by a section
explicitly labeled **"companion record with populated mock values"**. This
review treats the answers as owner-attributed operator words and the companion
entries as examples, not executed-drill evidence. No new card reveal/answer
times, session date/time, operator JSON, or actual log files accompanied this
set. It cannot be joined to the earlier 12-minute session without a source
record tying them together.

The mock paths checked on the local host under `C:\Atlas\Logs`,
`C:\Atlas\Diagnostics`, `C:\Atlas\TestResults`, `C:\Atlas\CrashDumps`,
`C:\Atlas\Audit`, and `C:\Atlas\Approvals` were absent. The repeated mock
"Host SHA-256" is `e3b0c442...b855`, the SHA-256 of zero bytes, and is not a
host identity. The mock executable digest `7f83b165...d9069` differs from
the local `build/Release/hybrid_vmm.exe` digest
`0d7e4242fd546138578b69a40609ab784b560da3969f83257ff299457c96d2a1`.
No "Pass" or no-orphan claim in a mock entry is an observed result. Card 6's
mock "rollback authorized & verified" result also conflicts with the card's
missing-target refusal; the submitted record does not prove a rollback.

Against the [observer guide](../recovery-tabletop-observer.md):

| Card | Follow-up answer assessment | Still needed in the operator's own answer |
|---|---|---|
| 1 — WHP | Safe hold, escalation, probe/smoke/teardown. Incomplete. | Failed WHP operation/HRESULT, approved-host prerequisite check, and the real-WHP hardware suite after correction. |
| 2 — failed guest | Safe failure/cleanup and separate smoke. Incomplete. | Understand or correct alpha's deadline cause before new admission. |
| 3 — timeout | Covers focused `worker_faults`/`recovery_timeout`, ownership uncertainty, peer isolation, and smoke. Content route can pass. | A timed source record for this specific new answer if it is to replace an earlier answer; actual checks separately need logs. |
| 4 — supervisor death | Safe hold/reconciliation and fresh smoke. Incomplete. | Verify the approved executable against its expected hash and run `supervisor_death` on real WHP. |
| 5 — host restart | Ordered plan and clock origin. Incomplete. | Full current Release CTest on real WHP; actual reboot requires separate non-mock evidence. |
| 6 — rollback | Correct refusal of unknown target. Incomplete as a complete return-to-service route. | Full current Release CTest after any separately authorized rollback; do not claim the mock replacement occurred. |

The [existing test-owned practical drill](day-3-t5-current-practical-verification.md)
already records forced supervisor/worker recovery. A new human drill or host
reboot is an additional claim that requires actual records. The mock entries
cannot substitute for them. T5 remains unchecked pending a complete timed
operator answer record and review; no release approval is inferred.
