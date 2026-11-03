# Host diagnostic records

Atlas emits newline-delimited JSON on stderr. Stdout remains the CLI result
stream, including guest output in `output_hex`. A host diagnostic record never
contains `output`, `output_hex`, guest memory contents, or guest register values.

Each record has these string fields:

| Field | Meaning | Bound before JSON escaping |
|---|---|---:|
| `event` | `health`, `vm_failure`, or `command_failure` | 32 bytes |
| `vm` | Validated VM name; empty if failure happened before identity was known or is supervisor-wide | 32 bytes |
| `stage` | For `health` and `vm_failure`: `initialize`, `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown` or `cleanup`. For `command_failure`: the command word as typed (including an unknown word), or `input` for an oversized line or an input read failure | 32 bytes |
| `outcome` | `ready`, `stopped`, `degraded`, or `failed` | 32 bytes |
| `message` | Bounded host-side reason and actionable operation/error detail | 512 bytes |

The emitter escapes controls and non-ASCII bytes so every record remains one
valid JSON line. It deliberately does not include raw guest output. The emitter
does not throw into VM control paths; operators must still preserve the CLI
snapshot and exit code alongside stderr diagnostics.

`health` with `initialize/ready` means the supervisor is accepting commands.
`health` with `shutdown/stopped` means the session ended without an observed
failure. `shutdown/degraded` means a command, VM, or cleanup failure was observed.
A fatal invocation or script-open error emits `initialize/failed`. These are
process-lifetime signals, not a remote readiness or liveness endpoint.

`vm_failure` records identify failed WHP setup, execution, worker control/exit,
and teardown. The same underlying failure can appear at its origin and again in
the final VM snapshot; count a failure by VM and incident, not by stderr lines.
`command_failure` records are failures rejected at the supervisor command
boundary. For malformed names, the `vm` field is a bounded token and may not be
a valid VM identity. The `vm` field is empty for commands that do not target a
VM, including unknown commands, even if extra tokens were supplied.

Example:

```json
{"event":"vm_failure","vm":"demo","stage":"run","outcome":"failed","message":"Execution deadline exceeded"}
```

Worker processes write to the same stderr as their supervisor. A worker that
receives a malformed request before `initialize` writes a `vm_failure` record
with stage `protocol` and an empty `vm` field, then exits.

A few rare paths write plain-text lines rather than JSON records: VM or worker
teardown errors reported from a destructor (`VM teardown:`, `Worker shutdown:`),
backend cleanup errors after a failed `start` (each is first written as a
`cleanup`-stage `vm_failure` record, then repeated as a `VM cleanup:` line, and a
`start`-stage `vm_failure` record follows), a failed handle close
(`Worker CloseHandle failed:`) and an unconfirmed worker termination
(`Owned worker cleanup unresolved:`).
`hybrid_benchmark.exe` also writes plain-text progress and failure lines.

Read stderr line by line, parse lines that begin with `{` as JSON records, and
keep the other lines as raw text. Correlate records by `vm` and stage with the
stdout snapshot from the same process invocation. The diagnostic stream
is local to the process; Atlas does not retain or ship it. The operator must
capture it for incident evidence as described in the recovery runbook.
