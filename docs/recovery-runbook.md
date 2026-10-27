# Atlas operator recovery runbook

Status: DRAFT. The local supervisor death/restart drill passed on reference
host A. An unfamiliar-operator tabletop, actual host reboot, and artifact
rollback remain UNTESTED. This runbook does not authorize a rollout.

Shantanu Joshi is the deployment, incident/recovery, and rollback owner under
the [release contract](release-contract.md). Only that owner may restart the
host, terminate a confirmed orphan, or replace an installation. Commands below
assume PowerShell 7 in the repository root; the release package path is pending
T6. The approved recovery limit is 10 minutes from detection to successful
`smoke` for worker failure, control timeout, supervisor death, and host restart;
rollback has a 15-minute limit.

## Safety boundary

Operate Atlas only as the trusted local account and only with built-in payloads.
Do not enable Windows features, alter firmware/boot settings, attach arbitrary
guest images, or treat worker processes as an OS security sandbox. Preserve the
JSON-lines output and the exact executable SHA-256 when collecting evidence.

## Initial checks

1. Stop submitting commands and retain stdout snapshots, stderr host diagnostic
   JSON lines, and the CLI exit code. Record detection time in UTC. Stdout may
   contain guest output and must be handled as approved nonsensitive data.
2. Record host identity, Windows build, Atlas commit/artifact hash, and time.
   From the repository root, use `git rev-parse HEAD` and
   `Get-FileHash -LiteralPath .\build\Release\hybrid_vmm.exe -Algorithm SHA256`.
   A missing or mismatched artifact hash is an escalation condition.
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

The [diagnostic schema](diagnostic-schema.md) defines stderr fields. Its
`health` record says whether the supervisor accepted commands or exited after
a failure. `vm_failure` gives the VM, stage, outcome, and bounded host reason.
An empty VM means identity was not known before initialization. Correlate
stderr and stdout from the same process invocation; Atlas does not retain
either stream itself.

| Observation | Procedure below |
|---|---|
| Probe fails or `configure` names a WHP operation | WHP unsupported/preflight |
| `run` failure stage | Failed guest |
| `worker`/`protocol` failure stage or timeout | Unresponsive/crashed worker |
| Supervisor vanished | Supervisor termination |
| `cleanup`/`shutdown` failure stage | Cleanup/shutdown failure |

## Recovery procedures

### WHP unsupported or preflight failure

- Do not run or mark hardware tests passed.
- Confirm Windows x64 and WHP prerequisites from `docs/build-and-test.md`.
- The approved version 0.1 matrix has only reference host A. If A fails, there
  is currently no approved alternate; stop use and escalate. Move work only if
  the release owner has since approved another exact host matrix row.
- Re-run the probe and full hardware suite; never convert unsupported to success.
- If the probe passes but `configure` failed, inspect the recorded WHP operation
  and HRESULT, then run `ctest --test-dir build -C Release -R '^whp_setup$' --output-on-failure`.
  Probe success does not erase the prior failure.

### Failed guest

- Save the failed snapshot, especially name, payload, `failure_stage`, outcome,
  exit reason, memory GPA/access, and diagnostic.
- Issue `delete NAME`. Failed VMs are not restarted in place.
- Recreate only after correcting input or confirming the failure is understood.
- If the same built-in workload repeats, stop service use and run the focused
  lifecycle/I/O tests before returning the host to use.
- Confirm recovery with
  `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable .\build\Release\hybrid_vmm.exe`.
  It must emit `outcome: passed`; a failed delete or remaining worker routes to
  cleanup recovery below.

### Unresponsive or crashed worker

- Allow the five-second control bound to expire. Atlas terminates only that
  worker's owned job and records a failed snapshot.
- Verify other VMs remain inspectable/stoppable; do not kill unrelated workers.
- Issue `delete NAME`, retain logs, and recreate the VM if policy allows.
- If the worker remains alive after supervisor cleanup, treat that as an orphan:
  stop Atlas use, record PID/process details, and escalate. The owner must
  verify the PID against the failed snapshot and process command line before
  terminating only that confirmed orphan. Inspect with
  `Get-CimInstance Win32_Process -Filter "name='hybrid_vmm.exe'" | Select-Object ProcessId,ParentProcessId,CommandLine`.
  If process inspection is denied, do not infer that no orphan exists; escalate
  to the incident owner for an authorized check.
  Do not report recovery until the orphan is removed,
  `ctest --test-dir build -C Release -R '^worker_faults$' --output-on-failure` passes,
  and the recovery smoke check passes within 10 minutes of detection.
  For an unresponsive control transaction, also run
  `ctest --test-dir build -C Release -R '^recovery_timeout$' -V`; it injects a
  silent worker and verifies a fresh `smoke` guest after the timeout.

### Supervisor termination

- The supervisor-owned kill-on-close jobs should terminate all workers.
- Verify no process launched from the affected Atlas executable remains. Preserve
  evidence before terminating an orphan manually.
- Restart the supervisor; VM state is intentionally not persisted. Recreate only
  the known intended reservations and run
  `ctest --test-dir build -C Release -R '^supervisor_death$' --output-on-failure`
  before restoring use.
  Check the artifact hash again and run the recovery smoke check. The repeatable
  test-owned forced-death/restart drill is
  `ctest --test-dir build -C Release -R '^recovery_drill$' -V`.
  An orphan, changed hash, or failed smoke requires escalation. Record elapsed
  time from detection; the limit is 10 minutes.

### Cleanup or shutdown failure

- Treat `cleanup` or `shutdown` as service failure even if guest work completed.
- Stop creating VMs, request normal quit/EOF cleanup, and retain every shutdown
  snapshot. Confirm no worker remains.
- Run `ctest --test-dir build -C Release -R '^(whp_setup|worker_faults)$' --output-on-failure`.
  Repeated cleanup failure requires host
  restart and investigation before reuse; a restart is not evidence of a fix.
- Run the recovery smoke check and full Release suite after the cause is
  understood. Completed guest output is not completed cleanup.

### Host restart — UNTESTED

Only the incident owner may schedule a host reboot after requesting `quit`,
preserving both output streams and hash, and checking for unrelated workloads.
After restart, confirm no stale worker exists, run the WHP probe, recovery
smoke check, then full Release suite. Abort on unsupported WHP, changed hash,
or failed smoke. Record elapsed time from UTC detection to smoke; limit 10
minutes. An actual host reboot has not been rehearsed for T5. The Day 6
frozen-candidate soak also requires a host restart drill.

### Artifact rollback — UNTESTED

Only the rollback owner may replace an installation. Stop Atlas, preserve the
current hash, verify no worker remains, and locate the *previously approved*
artifact and expected SHA-256. Compare its actual hash with that approved
value. If either artifact or hash is missing, stop and escalate; do not select
an arbitrary earlier build. After restoration, run the WHP probe, recovery
smoke check, then full Release suite. Record old/new hashes and UTC detection
and successful smoke times; limit 15 minutes. No previously approved artifact
or exact installation path exists yet in this repository, so a real rollback
rehearsal cannot be claimed at Day 3. T6/T12 supply those inputs and perform
the final install/rollback gate.

## Escalation and return-to-service criteria

Escalate any orphan, repeated worker/protocol failure, cleanup failure, cross-VM
effect, malformed-input success, missing evidence, or unexpected host difference
to the incident/release owner in `docs/release-contract.md`. Return the host only
when the cause is understood, affected focused tests and the full Release suite
pass on real WHP, artifact identity is recorded, and no worker remains from the
incident. The second-host, fuzz, 24-hour soak, recovery rehearsal, and signed
go/no-go gates remain mandatory and open until their evidence exists.

No paging channel or duty rotation is defined by the contract. Direct contact
with Shantanu Joshi is the current escalation path and an operational gap.
Provide host identity, UTC detection time, executable hash/commit, affected
VM/PID, both JSON streams, steps and results, and elapsed recovery time.
