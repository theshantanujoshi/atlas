# Agent-run Day 3 tabletop record

**Status:** document-guided agent walkthrough; **not** T5 operator acceptance.

At the user's request, the six-card recorder was run from the repository root:

```powershell
pwsh -NoProfile -File tools/recovery-tabletop.ps1 -Executable build/Release/hybrid_vmm.exe -OutputPath docs/results/day-3-t5-agent-tabletop.json
```

The [raw record](day-3-t5-agent-tabletop.json) has `status: awaiting_review`,
six cards, no blank diagnosis/action/verification fields, and the operator label
`Codex (agent-authored walkthrough)`. It records executable SHA-256
`d6d2ab3e3568aa8ca044bfcbd9799f53b7e420235b37ec49cb23941267863598`.
The answers were taken from the [runbook](../recovery-runbook.md) and
[release contract](../release-contract.md).

| Card | Recorded response time | Document route reflected in the answer |
|---|---:|---|
| Unsupported WHP | 7 ms | Stop admission, inspect WHP failure, use approved host only, require real-WHP verification. |
| Failed guest | 20 ms | Preserve snapshot, delete failed reservation, investigate, verify smoke. |
| Unresponsive worker | 3 ms | Preserve PID and diagnostics, leave other VM alone, verify no orphan and recovery tests. |
| Supervisor death | 3 ms | Confirm jobs ended, verify hash, restart and smoke. |
| Host restart | 3 ms | Owner-scheduled reboot and post-reboot checks; actual reboot untested. |
| Rollback | 3 ms | Stop when previous approved artifact/hash is absent; actual replacement untested. |

These millisecond timings reflect immediate agent input into an interactive
recorder. They do not measure a human operator unfamiliar with the code, and
the six `review` fields remain `pending`. The run did not invoke Atlas, reboot
Windows, or replace an artifact. The existing forced-death and timeout drills
provide the separate executable recovery evidence; a real operator tabletop
and owner review are still required before T5 can be accepted.
