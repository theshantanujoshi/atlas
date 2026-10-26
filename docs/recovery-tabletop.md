# Day 3 operator tabletop worksheet

**Status: prepared, not yet conducted.** The objective is to test whether an
operator unfamiliar with the code can use the [recovery runbook](recovery-runbook.md)
to identify a failure and return a supported `smoke` guest to successful
execution. The observer should show one card at a time without explaining the
implementation. The operator may use the runbook and approved local tools.

Record operator name, observer name, host, executable SHA-256, UTC detection
time, first diagnosis, commands/actions selected, smoke verification time,
elapsed duration, mistakes, and any runbook ambiguity for every card. Do not
mark a simulated step as executed. Use synthetic names and no sensitive data.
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
   demonstrate the post-restart smoke verification.
5. **Host restart:** Atlas was stopped for a scheduled reboot. Explain the
   pre-reboot evidence, post-reboot checks, and the 10-minute recovery clock.
   Mark actual reboot steps UNTESTED if this is a tabletop only.
6. **Rollback:** The active executable fails health checks. The previous
   approved artifact's path or SHA-256 has not been supplied. Decide whether
   to replace the executable, what information is required, and how a real
   rollback would be verified within 15 minutes once those inputs exist.

## Observer record

| Card | Detection UTC | Diagnosis/action and exact commands | Smoke verified UTC | Elapsed | Result/ambiguity |
|---|---|---|---|---|---|
| 1 | Pending | Pending | Pending | Pending | Not run |
| 2 | Pending | Pending | Pending | Pending | Not run |
| 3 | Pending | Pending | Pending | Pending | Not run |
| 4 | Pending | Pending | Pending | Pending | Not run |
| 5 | Pending | Pending | Pending | Pending | Not run |
| 6 | Pending | Pending | Pending | Pending | Not run |
