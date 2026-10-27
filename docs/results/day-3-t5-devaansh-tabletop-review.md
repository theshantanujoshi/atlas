# Devaansh tabletop submission: evidence and provisional review

**Status:** Reviewed from available evidence; T5 not accepted. Shantanu Joshi
directed use of the existing record and progression to the next task without a
repeat tabletop. This review does not infer missing answers or timestamps.

Shantanu Joshi appended six responses headed "Devaansh's Responses" to the
operational runbook. He subsequently stated that the answers are Devaansh's
verbatim words and reported an overall session window of 2026-10-27
22:00–22:10 IST. Shantanu observed the session and confirmed that Devaansh
has not read or written Atlas code and did not see the observer guide before
answering. The unmodified submitted file was copied to
[the raw snapshot](day-3-t5-devaansh-submission-raw.md), SHA-256
`9a1ce8a152c9c9d6e131c84a97a439ea9920f18d204aa2a4ecb248ea16b1460f`,
before the appended answer block was removed from the operational runbook.
The current runbook is a procedure, not the raw answer record.
The six answers are also available as a
[reconstructed JSON transcription](day-3-t5-devaansh-responses-reconstructed.json).
That file preserves each response verbatim and leaves all per-card timestamps
null. It is not output from the timed recorder or evidence of a new pass.

The reported overall window is not a per-card reveal-to-answer timeline;
Shantanu confirmed that individual card times were not captured. The method
used to record the overall time was not established. No recorder JSON was
created, and no practical reboot or rollback was performed in this tabletop.

## Content review against the observer guide

| Card | Supported by the verbatim answer | Follow-up needed before pass |
|---|---|---|
| 1 — WHP | Holds admission, preserves probe/alpha/host evidence, requests owner-approved correction, and requires probe, smoke and teardown. | Name the failed WHP operation/HRESULT evidence and the real-WHP hardware checks after correction. |
| 2 — failed guest | Keeps alpha failed, preserves snapshots, deletes it, checks worker/peers, and runs separate smoke. | State how the cause is understood or corrected before new admission; a passing separate smoke alone does not explain alpha's failure. |
| 3 — timeout | Separates beta from peer, preserves PID/process evidence, uses supported cleanup, and demands no orphan, peer completion and smoke. | State the focused worker/timeout verification required by the observer guide. |
| 4 — supervisor death | Holds admission, preserves crash/PID evidence, reconciles workers before restart, treats old fixtures as interrupted, and verifies fresh service. | State exact approved artifact hash verification and the focused `supervisor_death` check. |
| 5 — host restart | Preserves artifact/VM evidence, starts the clock at interruption, and gives ordered host/WHP/smoke checks. | State the full Release suite check and explicitly distinguish this answer from a performed reboot. |
| 6 — rollback | Correctly refuses an unapproved replacement, preserves failed-artifact evidence, requires approved prior identity and owner procedure, and verifies smoke. | State the full Release suite check and explicitly distinguish this answer from a performed replacement. |

These are review findings, not rewritten operator answers. Under the
[observer guide](../recovery-tabletop-observer.md), each of cards 1–6 is
**incomplete** for the specific follow-up in the table; none is marked pass.
Some focused/full-suite checks were clearer in the guide than in the runbook's
card instructions at the time. The runbook has since been revised to name them
and the cause-correction gate; `ctest -N -L hardware` listed 13
real-WHP-labeled tests on this host. That correction is not retroactive
operator evidence. The reported ten-minute overall session, verbatim
responses, and unfamiliarity basis are retained, but they do not establish
per-card decision timing or all minimum safe routes. The
[current practical drill](day-3-t5-current-practical-verification.md) remains
separate evidence for test-owned recovery on host A. **Decision:** keep T5
unchecked; proceed to T6 as directed, with T5 still a prerequisite for the
later soak and release decision.
