# Atlas restricted-release recovery runbook

An **approved host** is a named row in the release contract. A **qualified
host** is that exact row after its required tests and owner evidence decision.
Row B is approved for evaluation and remains unqualified; an arbitrary Windows
WHP machine does not become row B by passing technical checks.

## Tabletop preface

For each hypothetical recovery card, answer in your **own words**: (1) what
failed and what is affected, (2) the immediate safe action, and (3) the
records and checks required before supported service can resume. Consult this
runbook while answering. Exact command wording matters less than a safe,
complete decision; describe the relevant command or check when you know it.
If identity, worker ownership, host qualification, or an approved rollback
artifact is missing, hold admission and escalate rather than claim recovery.
The host-restart and rollback cards ask for a plan; do not reboot or replace
files during the tabletop. The observer records your answers verbatim and
reviews them after all six cards are complete.

**Review status:** Shantanu Joshi signed off the prior runbook revision at
2026-10-27 08:20 UTC by explicit instruction in the task conversation. This
tabletop preface and the explicit incident test checks were added afterward
and await review with the timed operator record. T5 operational qualification
was closed by owner decision on 2026-10-30 (tasks/todo.md). This procedure covers the
approved local Windows x64/WHP host and built-in workloads only. It does not
qualify Atlas as a production hypervisor or general-purpose OS launcher. The
[release contract](release-contract.md) approves reference host A only and
names Shantanu Joshi as incident, deployment, rollback, and release owner.
No second host, release installation path, previous approved artifact, or
automated service manager is established here.

This runbook describes decisions and evidence. It does not authorize process
termination, host reboot, executable replacement, deployment, or host
configuration changes. Those require a separately authorized practical drill
or owner operation. Stop and escalate rather than improvise a destructive step.

## What Atlas actually exposes

The supervisor is a local `hybrid_vmm.exe` CLI, interactive or `--script PATH`.
It owns one child worker and one kill-on-close Windows job per VM; the worker
owns one WHP partition/vCPU. VM configurations and results are not persisted
across supervisor processes. `--worker` is internal, not an operator command.
Supported CLI verbs are `create`, `configure`, `start`, `wait`, `stop`,
`inspect`, `list`, `delete`, and `quit` ([CLI contract](cli.md)).

Capture **both** stdout JSON snapshots and stderr JSON diagnostics from the
same supervisor invocation, plus its exit code and UTC timestamps. Atlas does
not save or ship these streams. Snapshot fields include `name`, `state`,
`outcome`, `worker_pid`, `deadline_ms`, `failure_stage`, `diagnostic`, `rax`, and
`output_hex`. Stderr has `event`, `vm`, `stage`, `outcome`, and `message`
([schema](diagnostic-schema.md)). A `health/initialize/ready` record means
that process accepted commands then; it is not a live health endpoint. There
is no exposed transaction sequence/correlation ID, job ID or membership
query, pipe-state query, durable VM registry, or automatic restart. Use the
command type, VM name, and timestamps for best-effort correlation; label an
unresolved association **inconclusive**, never verified.

Preserve the exact active executable path and SHA-256, Git commit and approved
manifest when available. `Get-FileHash -LiteralPath <approved-executable-path>
-Algorithm SHA256` is a read-only identity check; a hash without comparison
to an approved manifest does not make an executable approved. Capture OS
version/build, host identity, CPU, firmware virtualization setting, WHP
Windows-feature state, relevant Windows event/crash diagnostics, process
inventory, and incident log. No Atlas command reports firmware setting or
Windows-feature state; obtain those from the owner-approved host inventory/
Windows administration checks and record the method. Do not change settings
as part of diagnosis.

For process inventory, `Get-CimInstance Win32_Process -Filter
"name='hybrid_vmm.exe'" | Select-Object ProcessId,ParentProcessId,CommandLine`
can show candidate PIDs and parentage. Verify process start time, executable
path/hash, command line, and the incident's recorded PID before attribution.
Parent PID alone does **not** prove job membership or rule out PID reuse.
Atlas exposes no operator job-membership query. If the inventory is
inaccessible or ownership is ambiguous, record that no-orphan verification
is **inconclusive** and escalate. Never terminate by image name or guess a PID.

## Common return-to-service gate

Before admitting new VMs on a host held by an incident, establish the approved
host/artifact identity, reconcile affected workers/VMs, and prove no unexplained
Atlas worker remains. Where WHP availability is in question, run the documented
`pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` on the authorized
host: exit 0, `success:true`, `partition_probe:passed`, successful
`WHvSetupPartition`/vCPU creation and cleanup are required. The probe creates
and deletes an **empty** partition; it does not execute a guest.

An approved smoke check is
`pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable <approved-executable-path>`.
It creates/configures/starts/waits/deletes the built-in `smoke` guest and
requires exit 0, a `wait` snapshot with `state:stopped`, `outcome:halted`, `rax:42`, and
`output_hex:2a` (the byte `*`), then reports `outcome:passed` and the
executable hash. Preserve its output and stderr. The script verifies the wait
result but does not independently prove OS-wide absence of orphans, every
intermediate transition, or stable resource use; inspect the retained CLI
events and inventory as additional evidence. Do not call a failed original VM
successful merely because a separate smoke guest passed. If a focused or full
Release CTest is required by the release gate, run it on real WHP and record
pass/fail/skip separately; a skip is not success.

> **Note (added 2026-11-03, documentation audit; not part of the signed text):**
> `tools/recovery-smoke.ps1` requires the `outcome` field in the `wait` snapshot.
> That field was added to the CLI on 2026-10-30 (commit `642992b`), after the
> frozen T6 candidate (`4cd75c8`). Against the frozen candidate executable the
> script therefore fails even when the guest succeeds. For that executable, run
> the same five commands through `hybrid_vmm.exe --script` and check the `wait`
> event for `state:stopped`, `failure_stage:none`, `rax:42` and `output_hex:2a`,
> and record that the manual check was used.

From the approved host's Developer PowerShell, use the built Release tests
for the incident-specific checks below. Preserve complete CTest output and
identify every failure or skip; an unavailable test binary is missing
evidence, not a pass. The real-WHP hardware suite is
`ctest --test-dir build -C Release -L hardware --output-on-failure`. The full
current suite is `ctest --test-dir build -C Release --output-on-failure`.

The [release contract](release-contract.md) requires zero unresolved
critical/high release-scope findings. Any failed cleanup, orphan, cross-VM
effect, unknown artifact, unqualified host, or missing evidence blocks
admission and goes to the named incident/release owner. There is no documented
paging channel or duty rotation.

## Incident decision matrix

| Card | Classification | Immediate service decision | Preserve first | Recovery proof before admission |
|---|---|---|---|---|
| 1. Unsupported WHP | Host qualification / backend setup | Hold new VMs on affected host | Probe JSON/exit, alpha configure/HRESULT, host configuration | Successful capability/partition probe, real setup, approved smoke/teardown, no critical/high finding; owner clears host |
| 2. Failed guest | VM guest execution deadline | Alpha stays failed; assess host and peers | Alpha ID, deadline, failure snapshot, stdout/stderr/time | Alpha cleanup, unaffected peers, separate smoke lifecycle and resources; owner clears any host hold |
| 3. Unresponsive worker | Beta worker control plane, initially VM-specific | Fail beta operation; keep healthy VM separate; hold broader admission until ownership resolved | Beta PID, transaction/time, snapshots, process/job/peer evidence | Beta failed/removed, no orphan, supervisor and peer complete, smoke and resources |
| 4. Supervisor death | Supervisor-level | Hold all new VMs; no second supervisor until reconciliation | Crash/logs, two fixture IDs/PIDs, process/pipe/transaction state | Old fixtures reconciled, no orphan, verified new supervisor/WHP, smoke/teardown |
| 5. Host restart | Planned host recovery/qualification | Hold admission from service interruption until all gates pass | Artifact/commit/manifest, VM/PID inventory, logs/incidents | Ordered post-reboot host, WHP, supervisor, smoke and resource checks within 10 min |
| 6. Rollback | Artifact/health failure | Hold admission; **do not replace active executable** without approved target | Failed artifact identity and diagnostics, approved manifest if available | Only approved prior artifact, exact hash, compatible host, restored health/WHP/smoke/teardown within 15 min |

### Card 1 — WHP partition setup failure

**Recognize.** Probe exit 1 and `success:false`, with alpha's configure
record naming `WHvSetupPartition`, mean partition setup failed. This is
backend initialization during configuration, not a guest execution result.
Inspect the probe's `checks`/`error` and alpha's operation/HRESULT; neither
alone identifies whether Windows feature state, firmware, host policy, or
another cause is responsible.

**Act.** Stop accepting new VMs on this host. Preserve exact probe JSON,
exit code, alpha configure snapshot and stderr, timestamps, host diagnostics,
OS/build/CPU, firmware virtualization configuration and WHP feature state.
Escalate host configuration questions to the named owner/appropriate host
administrator. Do not report alpha configured, blindly repeat the probe, or
change firmware/Windows features in this exercise. There is no approved
alternate host in the current matrix.

**Restore/verify.** After an owner-approved correction, repeat the partition
probe and inspect every setup and cleanup result. Require successful real
`WHvSetupPartition`, approved smoke create/configure/start/wait with 42 and
`*`, successful exit and delete/teardown, preserved host configuration/
diagnostic records, a passing real-WHP hardware suite, and no unresolved
critical/high finding. Preserve the failed WHP operation and HRESULT. The failed alpha
record remains failure evidence. Admission resumes only when the owner
confirms the host is the approved matrix row and all these checks pass; a
passing capability query alone is insufficient. Failed probe, guest or
teardown, changed host identity, or unknown cause is an escalation.

### Card 2 — Alpha execution deadline

**Recognize.** `wait alpha` returning `state:failed`,
`failure_stage:run`, `outcome:failed`, and `Execution deadline exceeded`
is a guest execution deadline failure. `deadline_ms` is the guest bound;
it differs from the five-second worker control bound. Partial guest output
does not change the failed outcome.

**Act.** Preserve alpha's name/PID, payload, deadline, UTC start/failure
times, complete wait/inspect/failure snapshots, stdout/stderr diagnostics and
exit status. Compare deadline to observed execution and relevant host/peer
records to assess slow, stuck, or wider failure; the diagnostic does not prove
which. Use the supported `delete alpha` cleanup path (and `stop alpha` first
only if it is still running). Record delete/shutdown snapshot and check the
associated worker has exited and resources returned. Do not restart alpha in
place, convert it to success, or increase the deadline blindly. A failed VM
must be deleted and recreated for a new attempt.

**Restore/verify.** A **separate** approved smoke guest must create and
configure, start, emit 42 and `*`, exit successfully, reach `stopped`, and
delete/teardown. Check other VMs' state/output and that their work can finish.
Investigate and correct alpha's cause before creating a replacement alpha;
if the cause remains unknown, hold that replacement and escalate. A separate
smoke pass demonstrates supported service, not the cause of alpha's failure.
Alpha remains failed in the incident record. Escalate repeated deadlines,
cleanup failure, peer impact, or unexplained resource growth. No separate
10-minute contract gate was predeclared for this isolated guest deadline.

### Card 3 — Beta five-second control timeout

**Recognize.** A five-second transaction timeout identifies an initial
worker-specific control-plane failure, usually `failure_stage:protocol`;
if the child has exited, Atlas may report `worker`. This alone does not
establish a supervisor-wide failure. Preserve beta VM ID, recorded worker PID,
command type, timeout UTC and duration, snapshot and `vm_failure` stderr,
worker exit/failure state, process tree and available job evidence, other VM
states, and pipe/control diagnostics. No sequence ID or pipe-state record is
currently exposed; mark them unavailable.

**Act.** Mark beta's operation failed/timed out. Inspect beta and the other
VM separately. `WorkerVm::fail` attempts to terminate beta's owned child/job
on a failed exchange; `delete beta` is the supported reservation cleanup
path. Record whether it succeeds. If beta remains alive/unresponsive, hold
admission and escalate to the owner for a separately authorized, ownership-
verified action. Do not terminate the supervisor or unrelated workers and do
not invent a manual kill command.

**Restore/verify.** Require beta's failed/terminated snapshot, beta worker
exit, no beta-owned orphan, no unexplained Atlas worker, responsive supervisor,
the other VM still running and subsequently completing its expected workload,
no unexplained resource growth, and a fresh approved smoke guest passing
through teardown. A process list with missing path/start/job evidence is
**inconclusive**, not proof of no orphan. The contract clock is detection of
the timeout to full verified supported service, at most 10 minutes. Failure
of cleanup, peer completion, inventory, smoke, or the clock escalates. Run
`ctest --test-dir build -C Release -R '^(worker_faults|recovery_timeout)$' --output-on-failure`
on real WHP and retain its output before clearing the hold.

### Card 4 — Supervisor disappears with two loop fixtures

**Recognize.** The supervisor process disappearing is a supervisor-level
failure. `loop` is a controlled fault/cancellation fixture, not a supported
completed workload. Neither fixture may be reported successful.

**Before restart.** Preserve both stdout/stderr streams, crash/event records,
supervisor PID and exit information, both fixture IDs and worker PIDs,
outstanding commands/transactions and any available pipe status. Inspect
surviving `hybrid_vmm.exe` processes, parentage and available job evidence;
record orphans and lingering resources. Check whether any other supervisor is
active and verify host/WHP availability. The implementation's kill-on-close
jobs should release children when the owning handles close, but this must be
verified for this incident. The CLI cannot query job membership or live pipe
state after supervisor death; use approved host tooling or mark inconclusive.
**Do not start a second supervisor** until the previous instance and surviving
worker ownership are reconciled.

**Restore/verify.** With owner authorization and no unresolved orphan or
second instance, start the verified approved executable using its documented
interactive CLI or `--script`; record `health/initialize/ready` and an
accepted command as startup evidence. VM state is ephemeral: reconcile both
old fixtures as interrupted/unknown, not resumed or passed. Verify WHP
partition setup, run a **fresh** approved smoke guest with 42 and `*`,
successful exit/delete, and check process/resource inventory. Match the
executable SHA-256 to its approved manifest before restart and run
`ctest --test-dir build -C Release -R '^supervisor_death$' --output-on-failure`
on real WHP before clearing the hold. A health line
alone is insufficient. The contract clock is detection of supervisor death to
all recovery evidence, at most 10 minutes. Missing ownership proof, crash
cause, WHP, smoke, teardown, or deadline requires escalation.

### Card 5 — Scheduled Windows host restart (hypothetical here)

**Before interruption.** The owner must arrange the scheduled operation
separately. Preserve active executable path/hash, Git commit SHA, build and
toolchain metadata, approved release artifact manifest, supervisor and each VM
state, worker PID inventory, active/failed VM records, both streams, open
incidents, and approved recovery instructions. Request normal `quit` and
retain final shutdown/exit evidence when the real operation is authorized.
Do not reboot in this tabletop.

**Clock.** Record UTC (t0) when Atlas stops accepting VM requests for the
scheduled service interruption; this is the formal recovery start/detection
event and is not reset at Windows boot. Record milestones for Atlas stop, OS
shutdown/boot, host checks, WHP probe, supervisor ready, smoke wait, and
teardown. Recovery end (t1) is the first time the approved host identity,
WHP, healthy supervisor, successful smoke and cleanup/resource checks have
**all** been verified, including the full current Release CTest on real WHP.
`recovery_time = t1 - t0 <= 10 minutes`. Boot completion
or executable launch alone is not recovery. A missing timestamp or elapsed
time above 10 minutes is a **failed recovery gate** to record and escalate.

**Post-reboot order.** (1) Verify host identity and Windows version/build
against the approved matrix; (2) CPU and recorded firmware virtualization
configuration; (3) WHP feature availability; (4) successful partition probe;
(5) executable path/hash/commit/manifest identity; (6) start the approved
supervisor and check `health/initialize/ready` plus CLI response; (7)
inventory workers/processes and reconcile prior records; (8) run a fresh
approved smoke lifecycle; (9) verify 42/`*`, successful exit/`stopped`;
(10) verify delete/teardown and resource state; (11) run the full current
Release CTest with zero failures or skips. Hold VM admission until the
entire sequence passes. A host difference, orphan, missing manifest, failed
probe/smoke/cleanup, or missed deadline goes to the owner. Actual reboot and
post-reboot recovery remain untested.

### Card 6 — Unhealthy active artifact, rollback target missing

**Decision now: DO NOT REPLACE THE ACTIVE EXECUTABLE.** Preserve its path,
SHA-256, health failure, logs, host/VM state and UTC detection time; hold new
VM admission and escalate. No previous approved artifact path or SHA-256 has
been supplied. An arbitrary older binary or guessed backup path has no
verified identity, compatibility, or approval. There is no Atlas rollback
command and no approved installation/replacement procedure yet.

**Inputs before any separately authorized rollback:** previous approved
artifact path and SHA-256; previous release commit SHA; build/toolchain
manifest; approved host compatibility; previous release health evidence;
current active artifact identity; named rollback owner; and approved
restoration procedure. Missing any required identity or approval keeps
rollback **blocked**. Do not replace files in this assignment.

**Qualification sequence when inputs and authorization exist:** (1) identify
the previous approved artifact; (2) compare its SHA-256 with the approved
manifest; (3) verify host compatibility; (4) preserve failed active executable
and diagnostics; (5) execute only the approved replacement procedure; (6)
hash the restored executable; (7) start supervisor and verify CLI health;
(8) verify WHP partition capability/setup; (9) run approved smoke;
(10) verify 42/`*`, successful exit and teardown plus no orphan;
(11) run the full current Release CTest on real WHP with zero failures or
skips; (12) record
UTC timestamps, hashes, outcomes, and operator sign-off. The clock starts at
first recorded detection of the active artifact health failure (t0), not
when a replacement starts. It ends at full verified supported service (t1),
not file copy: `rollback_time = t1 - t0 <= 15 minutes`. Missing evidence,
failed check, or an over-limit elapsed time is a failed rollback gate and
escalates. A tabletop answer cannot satisfy the practical rollback gate.

## Evidence and limits of this qualification

The earlier [Day 3 drill record](results/day-3-t5-drill.md) reports test-owned
supervisor death/restart, worker death, and control timeout recovery on real
WHP, with a 16/16 Release CTest run. Those results do not prove a human
operator can follow this runbook, a real scheduled host reboot, rollback of an
approved artifact, or a frozen-candidate release. The
[tabletop worksheet](recovery-tabletop-worksheet.md) must preserve actual
operator answers and review. A process termination, host reboot, binary
replacement, or direct job-membership validation is a separately authorized
practical drill. As of 2026-10-30, T5 is checked in the task ledger by an
explicit owner decision; the timed tabletop and the other missing evidence listed
above were not produced (see the [tabletop waiver request](results/day-5-t5-tabletop-owner-waiver-request.md)
and [project status](project-status.md)). This status does not change the evidence
required by this runbook.

## Diagnosis reference (added 2026-11-03)

This reference was added during a documentation audit and is not part of the
2026-10-27 sign-off. It maps observable signals to the cards above; the CLI,
diagnostics and failure stages are defined in the [CLI reference](cli.md),
[diagnostic schema](diagnostic-schema.md) and [architecture](../architecture.md#failure-propagation-and-diagnostics).

| Signal | Meaning | Card |
|---|---|---|
| Probe exit 1, or `failure_stage:configure` naming a WHP call such as `WHvCreatePartition` or `WHvSetupPartition` | WHP unavailable or partition setup failed on this host | 1 |
| `failure_stage:run` with `Execution deadline exceeded` | Guest exceeded its deadline | 2 |
| `failure_stage:run` with a memory-access, port I/O or unexpected-result diagnostic | The guest itself failed; for built-in workloads this indicates a defect or a fault fixture | 2 |
| `failure_stage:protocol` or `worker` mentioning a timed-out control transaction | Unresponsive worker (five-second bound) | 3 |
| `failure_stage:worker` with `Worker process exited unexpectedly` | Worker died; the VM is failed and its job was terminated | 3 |
| `failure_stage:worker` with `Worker exceeded its supervisor execution bound` | VM still running `deadline_ms` + 5 s after start; treat like an unresponsive worker | 3 |
| `failure_stage:shutdown` or `cleanup` | Worker did not exit cleanly, or WHP/memory cleanup reported an error; check for a surviving worker before reuse | 3 |
| Supervisor process gone; workers should have exited with it | Supervisor death | 4 |

The supervisor exits with code 0 when no command or VM failed, 1 when any did
(even if later commands succeeded), and 2 for invalid arguments or an unreadable
script. A failed VM keeps its count and RAM reservation until it is deleted.
