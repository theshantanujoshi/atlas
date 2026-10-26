# Day 3 tabletop attempt

**Status:** incomplete; no T5 tabletop acceptance claim.

The owner offered to act as the operator for the prepared
[worksheet](../recovery-tabletop.md). Card 1 was presented at
**2026-10-26 22:16:55 UTC** with a hypothetical failed WHP partition probe and
`WHvSetupPartition` configuration failure. The owner replied **“Execute.”**
That response did not state a diagnosis, safe action, or return-to-use evidence,
so the card cannot be scored as a successful unfamiliar-operator tabletop.
The response arrival time was not captured separately; no elapsed tabletop
duration is claimed. Cards 2–6 were not presented.

In response to the instruction to execute, the following safe read-only/local
checks were performed on the actual reference host:

| Command | Observed result |
|---|---|
| `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` | Exit 0; `success: true`, `partition_probe: passed`, all WHP setup/cleanup HRESULTs `0x00000000`, recorded at 2026-10-26 22:18:23 UTC. |
| `ctest --test-dir build -C Release -R '^whp_setup$' --output-on-failure` | Passed 1/1. |
| `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable build/Release/hybrid_vmm.exe` | Passed; 224 ms, executable SHA-256 `d6d2ab3e3568aa8ca044bfcbd9799f53b7e420235b37ec49cb23941267863598`. |

These checks show the current host is healthy. They do not reproduce the
hypothetical unsupported-WHP failure or qualify the operator's response.

The owner then chose to continue the tabletop. Card 1 was restarted at
**2026-10-26 22:19:41 UTC**. The owner replied “Consult docs,” then “Consult
docs for everything” when asked for the resulting diagnosis and actions. No
operator decision or recovery verification was given; the restarted card is
also unscored. The observer switched to the document-guided walkthrough below
as directed. Cards 2–6 were not presented to the operator, and no timed
six-card operator result is claimed.

## Document-guided walkthrough by the author

This is an answer key extracted from the [runbook](../recovery-runbook.md),
[diagnostic schema](../diagnostic-schema.md), and approved
[recovery limits](../release-contract.md). It was not an independent operator
test.

| Card | Diagnosis and safe route | Return-to-use proof or blocker |
|---|---|---|
| 1. WHP setup | Failed probe means stop VM admission; inspect Windows/WHP prerequisites and recorded WHP operation/HRESULT. Use only an already approved alternate host. | Repeat probe and real-WHP suite. If probe later passes after failed configure, run `whp_setup`; do not erase the earlier failure. |
| 2. Failed guest | Preserve VM snapshot, issue `delete NAME`, correct or understand the cause before creating a supported built-in VM. | Recovery smoke passes; repeat failure escalates. |
| 3. Unresponsive worker | Wait for the five-second bound, preserve PID and `worker`/`protocol` record, verify other VMs, delete affected VM only. Escalate a confirmed orphan. | No orphan, `worker_faults` and smoke pass within 10 minutes. |
| 4. Supervisor death | Confirm old supervisor and its owned workers exited; preserve hash/logs; restart from the same artifact and recreate only intended reservations. | `supervisor_death` and smoke pass within 10 minutes; [automated drill](day-3-t5-drill.md) passed on host A. |
| 5. Host restart | Owner schedules reboot only after stopping Atlas and preserving evidence; after reboot check stale workers, artifact hash, WHP probe, smoke, and full suite. | Actual reboot remains UNTESTED; 10-minute clock requires a real drill. |
| 6. Rollback | Stop Atlas, preserve current hash, verify no workers; require previously approved artifact and expected hash before replacement. | No prior approved artifact or install path exists yet; real rollback is blocked until T6/T12, then probe, smoke, and full suite must pass within 15 minutes. |

The walkthrough found no missing route in the current runbook. It does not
replace the unfamiliar-operator tabletop or a host reboot/rollback drill.
