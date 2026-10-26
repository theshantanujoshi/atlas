# Atlas operator recovery runbook

Status: procedure drafted; timed tabletop, host-restart, and rollback rehearsals
remain release gates. This runbook does not by itself satisfy T5 or authorize a
production rollout.

## Safety boundary

Operate Atlas only as the trusted local account and only with built-in payloads.
Do not enable Windows features, alter firmware/boot settings, attach arbitrary
guest images, or treat worker processes as an OS security sandbox. Preserve the
JSON-lines output and the exact executable SHA-256 when collecting evidence.

## Initial checks

1. Stop submitting commands and retain the CLI output and exit code.
2. Record host identity, Windows build, Atlas commit/artifact hash, and time.
3. Run `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition`. Exit 0 with
   `success: true` establishes only that partition/vCPU setup and cleanup work.
4. If supported, run the clean Release suite with
   `ctest --test-dir build -C Release --output-on-failure`. A skip or unsupported
   host is not a pass.

Snapshot fields identify the VM and outcome. Use `failure_stage` to route the
incident: `configure`/`start` indicate setup or lifecycle failure; `run` covers
guest execution/deadline failure; `stop` covers cancellation; `worker` covers
abnormal child exit or the supervisor execution bound; `protocol` covers pipe or
frame failure; `shutdown` covers worker exit; and `cleanup` covers WHP or memory
teardown. Retain the bounded `diagnostic`; do not substitute guest console output
for host diagnostics.

## Recovery procedures

### WHP unsupported or preflight failure

- Do not run or mark hardware tests passed.
- Confirm Windows x64 and WHP prerequisites from `docs/build-and-test.md`.
- Move the workload to an approved WHP-capable host or escalate the host issue.
- Re-run the probe and full hardware suite; never convert unsupported to success.

### Failed guest

- Save the failed snapshot, especially name, payload, `failure_stage`, outcome,
  exit reason, memory GPA/access, and diagnostic.
- Issue `delete NAME`. Failed VMs are not restarted in place.
- Recreate only after correcting input or confirming the failure is understood.
- If the same built-in workload repeats, stop service use and run the focused
  lifecycle/I/O tests before returning the host to use.

### Unresponsive or crashed worker

- Allow the five-second control bound to expire. Atlas terminates only that
  worker's owned job and records a failed snapshot.
- Verify other VMs remain inspectable/stoppable; do not kill unrelated workers.
- Issue `delete NAME`, retain logs, and recreate the VM if policy allows.
- If the worker remains alive after supervisor cleanup, treat that as an orphan:
  stop Atlas use, record PID/process details, and escalate. Do not report recovery
  until the orphan is removed and `worker_faults` passes.

### Supervisor termination

- The supervisor-owned kill-on-close jobs should terminate all workers.
- Verify no process launched from the affected Atlas executable remains. Preserve
  evidence before terminating an orphan manually.
- Restart the supervisor; VM state is intentionally not persisted. Recreate only
  the known intended reservations and run `supervisor_death` before restoring use.

### Cleanup or shutdown failure

- Treat `cleanup` or `shutdown` as service failure even if guest work completed.
- Stop creating VMs, request normal quit/EOF cleanup, and retain every shutdown
  snapshot. Confirm no worker remains.
- Run `whp_setup` and `worker_faults`. Repeated cleanup failure requires host
  restart and investigation before reuse; a restart is not evidence of a fix.

### Host restart and rollback

- Before restart, request `quit` and preserve output. After restart, confirm no
  stale worker exists, run the WHP probe, then the full Release suite.
- Rollback means stopping Atlas, replacing the candidate with the previously
  approved artifact identified by hash, and repeating probe plus full suite.
- Record elapsed time, operator, old/new hashes, commands, results, and any manual
  cleanup. A timed successful rehearsal is still required before release.

## Escalation and return-to-service criteria

Escalate any orphan, repeated worker/protocol failure, cleanup failure, cross-VM
effect, malformed-input success, missing evidence, or unexpected host difference
to the incident/release owner in `docs/release-contract.md`. Return the host only
when the cause is understood, affected focused tests and the full Release suite
pass on real WHP, artifact identity is recorded, and no worker remains from the
incident. The second-host, fuzz, 24-hour soak, recovery rehearsal, and signed
go/no-go gates remain mandatory and open until their evidence exists.
