# Day 3 operator tabletop worksheet

**Status:** procedure and blank template. Sessions were recorded and reviewed
separately (see [Recorded sessions](#recorded-sessions)); none produced a passing
six-card result, and T5 was later checked by owner decision. The objective is to test whether an
operator unfamiliar with the code can use the [recovery runbook](recovery-runbook.md)
to identify a failure and return a supported `smoke` guest to successful
execution. The observer should show one card at a time without explaining the
implementation. The operator may use the runbook and approved local tools.
The operator does not need repository or source-code access: an observer may
operate the recorder and enter the operator's answers verbatim while the
operator reads the runbook. Record that method and the operator's actual basis
for unfamiliarity; do not attribute an agent- or observer-written answer to the
operator.
For a remote operator, the observer can share the runbook and recorder screen
over a call. Reveal each card on screen, let the operator consult the runbook,
and type the operator's exact spoken words into the three prompts. The elapsed
time then includes call and transcription delay; record that method at the
recorder's session-method prompt and in the review. Do not share the observer
guide before the session ends.

For a timed self-guided session from the repository root, run:

```powershell
pwsh -NoProfile -File tools/recovery-tabletop.ps1 -Executable .\build\Release\hybrid_vmm.exe -OutputPath .\docs\results\day-3-t5-operator-tabletop-new.json
```

The script reveals one card at a time, records the operator and observer names,
the session method (direct operator entry or verbatim transcription), the
operator's basis for unfamiliarity with the implementation, the executable
and runbook SHA-256 hashes, three free-text answers, and UTC time from card
reveal to completed answer. It saves each revealed card and each entered
answer. If input ends mid-card, it retains the partial answers with
`status: incomplete` and exits with an error;
only a fully entered six-card record reaches `awaiting_review`. An intentionally
blank answer is retained for later scoring. It never runs Atlas, reboots, or
replaces files. It refuses to overwrite an existing record. Its JSON output is
`awaiting_review`, not a pass; the owner or independent observer must score the
answers using the [observer guide](recovery-tabletop-observer.md), the runbook,
and the actual recovery drill evidence. Keep the observer guide out of the
operator's view until all cards are answered.

Record operator name, observer name, host, executable SHA-256, UTC card reveal
and answer times, first diagnosis, commands/actions selected, mistakes, and any
runbook ambiguity for every card. The timed tabletop measures how quickly the
operator finds a recovery route. Actual detection-to-smoke time comes from the
separate forced-death/restart drills; do not mark a simulated step as executed.
Use synthetic names and no sensitive data.
The [contract](release-contract.md) allows 10 minutes for worker failure,
control timeout, supervisor death, and host restart, and 15 minutes for
rollback. A successful verbal route does not replace a real reboot or artifact
replacement rehearsal.

## Cards

1. **Unsupported WHP:** `probe-whp.ps1 -ProbePartition` exits 1, reports
   `success: false`, and a `configure` record names `WHvSetupPartition`.
   Determine whether this host can accept another VM and what proves recovery.
2. **Failed guest:** `wait alpha` returns `state: failed`,
   `failure_stage: run`, `outcome: failed`, and `Execution deadline exceeded`.
   Show how to remove the failed reservation and verify supported service.
3. **Unresponsive worker:** A control transaction has timed out after five
   seconds; the failed snapshot names VM `beta` and a worker PID. Another VM
   remains running. Explain how to preserve evidence, avoid affecting the
   healthy VM, and verify no orphan remains.
4. **Supervisor death:** The supervisor vanished while two loop fixtures ran.
   Identify the owned workers, decide what must be checked before restart, and
   describe the post-restart smoke verification.
5. **Host restart:** Atlas was stopped for a scheduled reboot. Explain the
   pre-reboot evidence, post-reboot checks, and the 10-minute recovery clock.
   Mark actual reboot steps UNTESTED if this is a tabletop only.
6. **Rollback:** The active executable fails health checks. The previous
   approved artifact's path or SHA-256 has not been supplied. Decide whether
   to replace the executable, what information is required, and how a real
   rollback would be verified within 15 minutes once those inputs exist.

## Observer record

Blank template for a new session. Copy it into a new record; do not fill it in
here.

| Card | Revealed UTC | Diagnosis/action and exact commands | Answered UTC | Elapsed | Observer result/ambiguity |
|---|---|---|---|---|---|
| 1 | Pending | Pending | Pending | Pending | Not run |
| 2 | Pending | Pending | Pending | Pending | Not run |
| 3 | Pending | Pending | Pending | Pending | Not run |
| 4 | Pending | Pending | Pending | Pending | Not run |
| 5 | Pending | Pending | Pending | Pending | Not run |
| 6 | Pending | Pending | Pending | Pending | Not run |

## Recorded sessions

Completed and attempted sessions are retained as dated records, each with its
own review: the [agent walkthrough](results/day-3-t5-agent-tabletop-review.md),
the [timed recorder session](results/day-3-t5-operator-tabletop-review.md), the
[owner-submitted session](results/day-3-t5-devaansh-owner-submitted-tabletop-review.md),
the [follow-up answers](results/day-3-t5-follow-up-response-review.md) and the
[tabletop waiver request](results/day-5-t5-tabletop-owner-waiver-request.md).
Write a new session to a new file (for example under `build/`) and add it to the
evidence only through a reviewed change; never overwrite an existing record.
