# Design amendment: one WHP worker process per VM

Status: approved by the project owner on 2026-10-24.
Amends [the approved architecture](architecture-design.md); preserves its VM,
vCPU, guest RAM, device, lifecycle and evidence requirements.

A fresh builder review found no consequential unanswered planning questions.
That review does not replace owner approval or prove runtime correctness.

## Why the change is necessary

The current backend runs actual guests and passes configuration, acquisition/
cleanup, smoke, I/O, lifecycle and CLI tests. The new isolation test creates two
live partitions in one process. The second partition's `WHvMapGpaRange` fails
with 0xc0370008, defined by the installed Windows SDK as
`ERROR_VID_PARTITION_ALREADY_EXISTS`. A two-VM CLI reproduction fails at the
same point even after the first VM's payload is loaded. The
[reproduction script](../tests/fixtures/two-ready-vms.txt) and
[raw failure trace](results/multiple-partitions-reproduction.jsonl) preserve
that result. This rules out treating
the failure as only missing initial guest data.

Hyperlight's [surrogate-process documentation](https://raw.githubusercontent.com/hyperlight-dev/hyperlight/main/docs/hyperlight-surrogate-development-notes.md)
explains its workaround for the WHP partition-per-process restriction. Its
[process manager implementation](https://raw.githubusercontent.com/hyperlight-dev/hyperlight/main/src/hyperlight_host/src/hypervisor/surrogate_process_manager.rs)
also distinguishes a single-VM-per-process mode from surrogate-backed operation.
Our observed failure is consistent with that constraint. The original design
and feasibility research missed it; the successful one-VM tests did not cover it.

Serializing guests to keep tests green would not provide the intended concurrent
VM experiments. This proposal retains that scope and changes the host process
model instead. No change to WHP, firmware or privileged hypervisor code is needed.

## Options and recommendation

| Option | Consequences |
|---|---|
| **One execution worker process per VM — recommended** | Each process owns one WHP partition and its backing RAM. Supervisor owns CLI, registry, admission and worker lifetime. Requires bounded private IPC; avoids cross-process GPA mapping. Reuses existing local VM/backend code in the worker. |
| Surrogate backing processes with WHvMapGpaRange2 | Host execution remains centralized while each partition's memory source is a helper process. Requires remote/shared-memory ownership, helper coordination and the newer mapping API. More memory-lifetime complexity for this prototype. |

The owner explicitly approved the process-per-VM recommendation after review.
Implementation may proceed under this amendment.

## Component ownership

```mermaid
flowchart TD
    CLI[Local CLI / script] --> Supervisor[Supervisor registry and admission policy]
    Supervisor -->|bounded private pipe requests| WorkerA[VM A worker process]
    Supervisor -->|bounded private pipe requests| WorkerB[VM B worker process]
    WorkerA --> LocalA[Existing local Vm / worker / watchdog / backend]
    WorkerB --> LocalB[Existing local Vm / worker / watchdog / backend]
    LocalA --> PartitionA[WHP partition A and private backing RAM]
    LocalB --> PartitionB[WHP partition B and private backing RAM]
```

- Keep `Backend` and the existing local `Vm` inside a worker process. One worker
  owns exactly one managed VM; restarting that VM recreates its backend.
- Add a supervisor-side process proxy and use it in the CLI registry instead of
  constructing local `Vm` objects in the supervisor. Preserve current CLI syntax,
  state meanings, sticky error statuses and JSON result fields.
- Launch the same executable in an internal worker mode using its absolute
  executable path, not PATH lookup or a shell. Worker mode performs no CLI
  prompts and reserves stdout for the private protocol.
- Limit reservations/workers to eight and guest RAM to 16 MiB each/128 MiB
  total. Count process/IPC memory separately from committed guest RAM.

## Private communication contract

Use inherited anonymous pipes, with one serialized request/reply at a time per
worker. There is no listening socket or shared named management endpoint.

- Version the protocol. Serialize fields explicitly; never transmit raw padded
  C++ object layouts, pointers, partition handles, or process handles.
- Commands cover initialization/configuration, start, stop, inspect and shutdown.
  Supervisor `wait` polls inspect with short waits rather than blocking the child
  control loop, allowing stop to remain available while a guest executes.
- Validate command type, version, frame length, name/payload length, numeric
  fields and returned enum values before allocation or interpretation. Keep
  requests within 4096 bytes and responses within 256 KiB. Guest output remains
  capped at 64 KiB; diagnostics are also bounded.
- Handle short reads/writes, EOF, broken pipes, malformed responses and child
  exit as explicit failed VM outcomes. Do not invent a successful result or
  automatically restart a failed VM.
- Bound each control transaction, including startup/configuration, to five
  seconds. The guest's existing 1..60000 ms execution deadline remains a
  separate worker-side watchdog condition. A worker timeout becomes a visible
  failure; it must not hang the supervisor indefinitely.
- Capture the final data word at GPA 0x2000 in the worker before backend cleanup
  so isolation tests can inspect an actual guest-memory result through a bounded
  snapshot rather than passing a host address to the supervisor.

Microsoft documents [redirected child-process pipes](https://learn.microsoft.com/en-us/windows/win32/procthread/creating-a-child-process-with-redirected-input-and-output).
Implementation must restrict inherited handles to the specific required pipe
ends and diagnostic handle using a handle allowlist. Parent pipe ends, jobs and
unrelated file handles must not be inherited. Any partial launch failure must
unwind every acquired handle and process.

## Worker lifetime and failure handling

Each worker belongs to its own supervisor-owned Windows job with
`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. Create the child suspended, assign it to
the job before resuming, and fail safely if job assignment is unavailable. Do
not enable process breakaway. The child must not inherit the job handle, so
supervisor exit releases the final controlling reference.

Normal stop uses the existing repeated WHP cancellation/join/cleanup path in the
worker. Normal shutdown then exits the worker and closes process/pipe/job handles.
If a worker is unresponsive or its protocol fails, terminate only its owned job,
record failed/forced termination, and retain the diagnostic for inspect until
deletion. Other workers must remain manageable. Supervisor crash/EOF/quit must
not leave an executing worker orphaned. Microsoft's
[job object contract](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)
provides the process-lifetime mechanism; tests must verify its use here.

## Trust boundary and limits

Guest code and operands remain untrusted. Worker memory is distinct from other
workers and from the supervisor; the backend never maps supervisor or another
worker's RAM into a guest. Workers are trusted host applications running as the
operator, not additional Windows security sandboxes. This change does not claim
protection from a malicious host account or administrator. A device-handler
compromise still needs a security review; a process boundary alone does not
remove the worker's OS permissions.

The supervisor-to-worker protocol becomes a reviewed host interface. Restrict
commands to the existing built-in payload/configuration model. Guests cannot
choose host executables, filenames, inherited handles or worker destinations.

## Acceptance and measurement changes

1. Preserve all current policy, backend, smoke, I/O and local lifecycle tests.
2. Run the two-ready-VM CLI regression successfully with distinct live workers.
3. Execute 1/2/4/8 workers with identical guest GPAs and distinct data/checksums;
   verify own-RAM mutation, write-code/data-execute/unmapped faults, victim data
   and protected host sentinel results within their stated limits.
4. Test malformed/truncated/oversized protocol data, worker exit/crash, broken
   pipes, control timeout and partial launch cleanup. A failure cannot pass as
   unsupported or return a fake guest result.
5. Test stop while guest execution is active, repeated stop, deadline expiry,
   restart, EOF/quit, supervisor death and one failed worker while another runs.
6. Sample supervisor and aggregate worker handles/private memory plus guest
   commitment. Verify cleanup and the eight-worker/resource limits.
7. Benchmark process startup, WHP setup, guest startup/execution, IPC/control and
   teardown separately. Record concurrent worker count and raw samples. Include
   process overhead in end-to-end results; do not hide it in a native comparison.

The implementation plan needs an additional process/IPC slice before completing
isolation and measurement tasks. The full project acceptance criteria remain in
force. Performance acceptability still requires review after baseline data exists.

## Implemented status

The worker-process amendment was implemented after approval. The historical
same-process failure remains in the raw trace. The current Release suite runs
the two-ready-VM regression, 1/2/4/8 distinct-data scenarios, eight overlapping
guest loops, permission/fault cases, malformed private IPC, worker death and
supervisor-death cleanup. See the [current functional report](results/functional-results.md)
for the exact suite result and the [benchmark report](results/benchmark-report.md)
for measured process/IPC overhead. These results are bounded evidence, not
general production security proof.
