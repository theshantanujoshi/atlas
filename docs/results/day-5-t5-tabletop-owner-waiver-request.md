# T5 tabletop: owner waiver request

**Status (2026-10-30): Requested, not decided.** This document asks the release owner, Shantanu Joshi, to decide whether T5's timed six-card tabletop requirement is waived. It contains no new tabletop session, recorder output, timestamps, or card scores, and it does not mark T5 complete.

## Request

Devaansh Pathak reports that he cannot attend a new timed tabletop session. He also reports that Shantanu has permitted using his existing 2026-10-27 answers in place of a new session. That permission was relayed by Devaansh; Shantanu has not yet stated it directly in the project record. The waiver takes effect only once Shantanu records the decision below in his own words, for example in a comment on issue #3.

## Evidence offered

- [`day-5-t5-devaansh-source/recovery-runbook-with-my-responses.md`](day-5-t5-devaansh-source/recovery-runbook-with-my-responses.md) contains the runbook with Devaansh's six answers headed "My Responses". It was copied unchanged from Devaansh's own file (SHA-256 `803bc9b0ba36f93a687b898de70cf8b16c05034d8edfcbdea5296e6b0b404dab`). That file was last modified 2026-10-27 22:05:22 IST, inside the reported 22:00–22:10 IST session window. A file modification time is weak provenance, not a per-card timeline.
- The same six answers are already preserved in the [owner-submitted record](day-3-t5-devaansh-owner-submitted-tabletop.json), which also holds the owner-reported cumulative 12:00 stopwatch. An English version is in the [raw submission snapshot](day-3-t5-devaansh-submission-raw.md).

## What a waiver would accept, stated plainly

- **No per-card timing.** No `tools/recovery-tabletop.ps1` session exists for these answers, so there are no per-card reveal or answer UTC times. Operator unfamiliarity and the timing are owner-reported only.
- **Every card incomplete.** The [provisional review](day-3-t5-devaansh-owner-submitted-tabletop-review.md) and the [submission review](day-3-t5-devaansh-tabletop-review.md) found every card missing a required return-to-service step under the [observer guide](../recovery-tabletop-observer.md). No card was scored as a pass. A waiver accepts those gaps; it does not convert them into passes.
- **No practical evidence.** These answers include no practical drill, host reboot or rollback evidence.

## Not covered by this waiver

- **T5 practical evidence:** retained real-WHP forced worker failure, control timeout, supervisor death/restart, probe and fresh smoke logs within the 10-minute limit. These stay required unless the owner waives them separately and explicitly. They are planned for host B after its row is approved (#4, #7).
- **Later gates:** actual reboot, rollback, soak, second-host and release gates.

## Owner decision

To be completed by Shantanu Joshi only.

| Field | Value |
|---|---|
| Decision (waive / do not waive the timed six-card tabletop requirement) | Pending |
| Accepted known gaps | Pending |
| Effect on the T5 checkbox | Pending |
| Name, date (UTC) and link to the decision comment | Pending |
