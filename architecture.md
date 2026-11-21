# Atlas architecture

This document describes the architecture implemented in this repository: what
each component owns, how a VM moves through its lifecycle, how the supervisor
and worker processes communicate, how guests execute on the Windows Hypervisor
Platform (WHP), and how failures propagate and resources are released. Every
statement refers to the current source; links point to the files that implement
it. Design history is summarised at the end.

Atlas is a Windows x64, C++20 virtual-machine monitor (VMM) prototype. Microsoft's
hypervisor performs the privileged work (hardware virtualization, vCPU
scheduling and second-level address translation) and WHP exposes it to user mode.
Atlas implements everything above that: VM lifecycle, guest memory policy, guest
setup, exit handling, a bounded console device, worker process supervision,
supervisor–worker communication, diagnostics and measurement. Guests are
built-in 16-bit real-mode programs; there is no guest image loader.

## Contents

- [How to read this document](#how-to-read-this-document)
- [System overview](#system-overview)
- [Components and ownership](#components-and-ownership)
- [Supervisor](#supervisor)
- [Supervisor lifecycle](#supervisor-lifecycle)
- [Worker launch and job ownership](#worker-launch-and-job-ownership)
- [Worker lifecycle](#worker-lifecycle)
- [Supervisor–worker communication](#supervisorworker-communication)
- [VM lifecycle](#vm-lifecycle)
- [WHP backend](#whp-backend)
- [Guest execution and exits](#guest-execution-and-exits)
- [Cancellation and deadlines](#cancellation-and-deadlines)
- [Cleanup](#cleanup)
- [Failure propagation and diagnostics](#failure-propagation-and-diagnostics)
- [Threads and synchronization](#threads-and-synchronization)
- [Trust boundaries](#trust-boundaries)
- [Source map](#source-map)
- [Design history and known differences](#design-history-and-known-differences)

## How to read this document

The document separates five kinds of statement, so that a reader can tell which
rules may change and which may not:

| Kind | Meaning | Where |
|---|---|---|
| **Architecture** | Structure and ownership: processes, components, boundaries, state machines | Most sections below |
| **Implementation detail** | How the current code realises the architecture; may change without changing the architecture | Source map, and the file/line pointers throughout |
| **Policy** | A deliberate choice about what Atlas will and will not do | Trust boundaries, the CLI reference, the security model |
| **Operational behaviour** | What an operator observes, including output formats and failure stages | Failure propagation and diagnostics, the CLI reference, the diagnostic schema |
| **Known limitation** | Something the current implementation does not do, or does not guarantee | [Design history and known differences](#design-history-and-known-differences), [limitations](docs/limitations.md), [security model](docs/security-model.md) |

Behavioural statements refer to the current source. Where a dated record or an
older design document disagrees, this document and the code describe the
implementation; the other documents remain historical.

## System overview

```mermaid
flowchart LR
    Operator[Operator or script] -->|"CLI commands (stdin or --script)"| Supervisor
    subgraph Supervisor["Supervisor: hybrid_vmm.exe"]
        CLI[CLI, VM registry, admission] --> Proxy["WorkerVm proxy (one per VM)"]
    end
    Proxy <-->|"Anonymous pipes, wire protocol v3"| Worker
    subgraph Worker["Worker: hybrid_vmm.exe --worker (one per VM, in its own job)"]
        Server[Command loop] --> VM[Vm: state, run thread, watchdog]
        VM --> Backend[Backend: partition, vCPU, guest RAM, exits]
    end
    Backend <-->|WHP API| WHP[Windows Hypervisor Platform]
    WHP <--> Guest[Guest code in 3 mapped GPA pages]
    Supervisor -->|"stdout: JSON results; stderr: JSON diagnostics"| Operator
```

One executable, `hybrid_vmm.exe`, runs in two modes. Started normally, it is the
**supervisor**: it reads commands, owns the VM registry and launches a
**worker** process for each VM by running itself with the internal `--worker`
argument. Each worker owns exactly one VM, one WHP partition, one virtual
processor (vCPU) and that VM's guest RAM. A worker failure therefore affects only
its VM. The process-per-VM design was adopted after the reference host rejected
a second live partition mapping inside one process; see the
[process amendment](docs/architecture-process-amendment.md) and
[ADR 0002](docs/adr/0002-worker-processes.md).

## Components and ownership

| Component | Source | Owns | Responsibility |
|---|---|---|---|
| CLI and registry | [`src/main.cpp`](src/main.cpp) | `WorkerVm` objects, process exit status | Parse commands, admit VMs, emit JSON results, shut workers down on `quit` or end of input |
| Validation and payloads | [`src/config.cpp`](src/config.cpp), [`src/payload.cpp`](src/payload.cpp) | — | Name, payload, RAM, deadline and budget rules; built-in guest bytes and expected results |
| Worker proxy | [`src/worker_vm.cpp`](src/worker_vm.cpp) | Worker process, job, pipes | Serialize exchanges, enforce control and execution bounds, validate replies, fail closed |
| Process transport | [`src/worker_transport.cpp`](src/worker_transport.cpp) | Handles, attribute lists | Launch workers in jobs, frame I/O with deadlines, termination and cleanup |
| Wire codec | [`src/wire.cpp`](src/wire.cpp) | — | Encode and validate frames, configurations and replies |
| Worker server | [`src/worker_server.cpp`](src/worker_server.cpp) | The worker's `Vm` | Dispatch commands to the `Vm`; reply; exit on `shutdown` or protocol error |
| VM | [`src/vm.cpp`](src/vm.cpp) | `Backend`, run thread, watchdog thread | Lifecycle state machine, deadline, stop, result collection |
| Backend | [`src/backend.cpp`](src/backend.cpp) | Partition handle, vCPU, guest RAM, GPA mappings | WHP setup, register state, run loop, exit handling, teardown |
| Diagnostics | [`src/diagnostics.cpp`](src/diagnostics.cpp) | — | Bounded JSON-line records on stderr |
| Benchmark | [`src/benchmark.cpp`](src/benchmark.cpp) | Its own `WorkerVm` objects | Measurement harness; see [benchmarking](docs/benchmarking.md) |

CMake groups these into three static libraries: `hybrid_policy` (validation and
payloads; no WHP calls), `hybrid_backend` (backend, VM, diagnostics; links
`WinHvPlatform`) and `hybrid_control` (wire, worker proxy, server, transport;
links `Psapi`). `hybrid_vmm` and `hybrid_benchmark` link `hybrid_control`.

## Supervisor

The supervisor reads one command per line from standard input or a `--script`
file. Lines are limited to 4,096 bytes and five tokens; lines whose first token
starts with `#` are ignored. The full syntax, defaults and output fields are in
the [CLI reference](docs/cli.md).

- **Admission.** `create` validates the configuration, then checks the budget:
  at most eight VMs and 128 MiB of requested guest RAM across all reservations,
  including stopped and failed VMs until they are deleted. `configure` re-checks
  the budget with the new size.
- **Registry.** Each VM name maps to a `WorkerVm` proxy. A failed VM keeps its
  snapshot and must be deleted and recreated; there is no persistence across
  supervisor runs.
- **Results.** Every command produces one JSON object on stdout. Errors produce
  an `error` event and the loop continues.
- **Exit status.** 0 if no command and no VM failed, 1 if any did (even if later
  commands succeeded), 2 for invalid invocation or an unreadable script.
- **Shutdown.** On `quit` or end of input, the supervisor shuts down every
  remaining worker and emits a final `shutdown` snapshot for each.

## Supervisor lifecycle

```mermaid
stateDiagram-v2
    [*] --> starting
    starting --> ready: arguments accepted, health/initialize/ready emitted
    starting --> failed: invalid invocation or unreadable script
    failed --> [*]: exit 2
    ready --> ready: command accepted (one JSON event per command)
    ready --> ready: command rejected (error event, VM unaffected)
    ready --> ready: worker failure (VM failed, worker terminated)
    ready --> stopping: quit or end of input
    stopping --> stopped: every worker shut down, per-VM shutdown snapshots
    stopped --> [*]: exit 0 (no failure) or 1 (a command or a VM failed)
```

The supervisor is single-threaded: it reads one command, produces one JSON
event, and reads the next. A command that fails does not end the session; it
emits an `error` event and the loop continues. The exit status is 1 if any
command was rejected or any VM ended `failed`, even if later commands succeeded.

## Worker launch and job ownership

```mermaid
sequenceDiagram
    participant S as Supervisor (WorkerVm)
    participant W as Windows
    participant C as Worker process
    S->>W: CreatePipe x2 (65,536-byte buffers), duplicate stderr
    S->>W: CreateJobObject + JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    S->>W: CreateProcess(hybrid_vmm.exe --worker, CREATE_SUSPENDED,<br/>HANDLE_LIST = stdin/stdout/stderr, JOB_LIST = job)
    S->>W: Query job limits and IsProcessInJob
    alt verified
        S->>W: ResumeThread
        S->>C: initialize (configuration)
        C-->>S: reply: state created
    else job verification or ResumeThread fails
        S->>W: Terminate exact process, wait up to 5 s
        S-->>S: throw with cleanup diagnostic
    end
```

A failure before the process exists (`CreatePipe`, `CreateJobObject`,
`SetInformationJobObject`, the attribute list or `CreateProcess`) throws directly;
handles already created are closed as the launch unwinds.

[`launch_worker`](src/worker_transport.cpp) runs `hybrid_vmm.exe` from the
directory of the current executable. The worker inherits only its standard
input, output and error (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`); the supervisor's
pipe ends and the job handle are not inheritable. The job is assigned at process
creation (`PROC_THREAD_ATTRIBUTE_JOB_LIST`), so the worker never runs outside
it, and the supervisor verifies the kill-on-close limit and job membership
before the worker's first thread resumes.

Because the job has `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, Windows terminates the
worker when the supervisor closes the job handle, including when the supervisor
itself is killed. To terminate a worker deliberately, the supervisor calls
`TerminateJobObject` (or `TerminateProcess` before the job is verified), waits up
to five seconds, falls back to `TerminateProcess` if the process is still
observable, and treats the worker as gone only when it observes the exit. Jobs
manage lifetime; the worker runs with the supervisor's account and token (see
[security model](docs/security-model.md)).

## Worker lifecycle

```mermaid
stateDiagram-v2
    [*] --> created: CreateProcess suspended, assigned to its job
    created --> initialized: job limits and membership verified, resumed, initialize accepted
    created --> [*]: launch verification failed (process terminated, launch fails)
    initialized --> serving: command loop serving one VM
    serving --> serving: configure, start, stop, inspect
    serving --> failed: protocol error, malformed request or reply, or an unreadable request
    failed --> [*]: exit 2
    serving --> shut_down: shutdown accepted
    serving --> shut_down: shutdown rejected
    shut_down --> [*]: exit 0 (accepted) or 1 (rejected)
```

A worker owns exactly one VM for its whole life; it never creates a second
partition or a second `Vm`. The worker exits on `shutdown` (0 when the shutdown
was accepted, 1 when it was rejected) or with status 2 on a protocol error,
after which the supervisor observes the exit and fails the VM.

## Supervisor–worker communication

```mermaid
sequenceDiagram
    participant S as Supervisor (WorkerVm, per-VM mutex held)
    participant C as Worker command loop
    S->>C: header (magic, v3, command, size) + body
    C->>C: decode, dispatch to Vm, take snapshot
    C-->>S: header (same command) + reply body
    S->>S: decode and validate reply (5 s limit for the whole exchange)
    alt valid and accepted
        S->>S: store snapshot, add worker PID and timings
    else invalid, rejected, timed out, or worker exited
        S->>C: terminate job
        S->>S: VM failed (stage protocol, worker, or the command's stage)
    end
```

Exchanges are synchronous and one at a time per VM. The six commands are
`initialize`, `configure`, `start`, `stop`, `inspect` and `shutdown`. Requests
are at most 4,096 bytes and replies at most 262,144 bytes. The supervisor reads
replies by polling the pipe so that a silent worker cannot block it; it detects
worker exit while waiting and still drains a reply written just before exit.
The supervisor validates each reply against the command it sent, the VM's
configuration, the previous state and, for a successful halt, the payload's
exact expected result. The full format and every validation rule are in the
[wire protocol](docs/wire-protocol.md).

Beyond the five-second control bound, the supervisor fails a VM that is still not
terminal `deadline_ms` + 5 s after `start` (checked on `inspect` and `wait`).
`wait` polls `inspect` every 2 ms.

## VM lifecycle

```mermaid
stateDiagram-v2
    [*] --> created: create (worker launched, initialize)
    created --> ready: configure
    created --> failed: configure fails
    ready --> running: start
    ready --> stopped: stop (canceled before execution)
    ready --> failed: start fails, or stop reports a cleanup error
    running --> stopped: guest halts with the expected result
    running --> stopping: stop requested
    stopping --> stopped: execution joined
    stopping --> failed: deadline passed, racing guest fault or WHP error, cancellation or cleanup error
    running --> failed: guest fault, wrong result, deadline, WHP or cleanup error
    stopped --> ready: configure
    stopped --> running: start (fresh backend)
    stopped --> failed: configure, start or cleanup fails
    failed --> [*]: delete
    stopped --> [*]: delete
    created --> [*]: delete
    ready --> [*]: delete
```

| State | Meaning |
|---|---|
| `created` | Worker running, configuration recorded, no WHP resources |
| `ready` | Partition, vCPU and memory set up; payload loaded |
| `running` | Run thread executing the guest |
| `stopping` | `stop` in progress inside the worker; never appears in a reply |
| `stopped` | Terminal: outcome `halted` (correct result) or `canceled` (host stop) |
| `failed` | Terminal: outcome `failed` with a failure stage and diagnostic |

`configure` is accepted only in `created` or `stopped`; `start` only in `ready` or
`stopped`. Starting from `stopped` builds a fresh backend and reloads the payload,
so every run begins from zeroed memory. A `failed` VM rejects `configure` and
`start`; it must be deleted and recreated. In the supervisor, a command that the
worker rejects (for example `start` on a `created` VM or `configure` on a `ready`
VM) also moves the VM to `failed` and terminates its worker, as does any protocol
or worker failure.

## WHP backend

[`Backend`](src/backend.cpp) is created by `configure` (and by `start` from
`stopped`) and performs, in order:

1. `validate_config`, then `WHvGetCapability(WHvCapabilityCodeHypervisorPresent)`;
   a missing hypervisor fails with `UNSUPPORTED: WHP hypervisor absent`.
2. `WHvCreatePartition`.
3. `VirtualAlloc` of the configured RAM size (`MEM_RESERVE | MEM_COMMIT`,
   `PAGE_READWRITE`).
4. `WHvSetPartitionProperty(ProcessorCount = 1)`, `WHvSetupPartition`,
   `WHvCreateVirtualProcessor(0)`.
5. `WHvMapGpaRange` for three 4 KiB pages backed by the allocation at the same
   offset as the GPA:

| GPA | Permission | Use |
|---|---|---|
| `0x1000`–`0x1fff` | read, execute | Guest code (at most 4,096 bytes) |
| `0x2000`–`0x2fff` | read, write | Data; the 32-bit word at `0x2000` is the initial seed and final result |
| `0x3000`–`0x3fff` | read, write | Stack |

Every other GPA is unmapped, even though the whole RAM size is committed on the
host. Any failure releases what was acquired and reports the failing WHP call
with its `HRESULT`.

Loading a payload zeroes the RAM, copies the code to `0x1000`, writes the initial
data word to `0x2000` and sets the vCPU registers: general-purpose registers 0,
`RSP = 0x3ffe`, `RIP = 0x1000`, `RFLAGS = 0x2` (interrupts disabled),
`CR0 = 0x10` (protection and paging disabled, so the guest runs in real mode),
`CR2`, `CR3`, `CR4`, `CR8` and `EFER` 0, all segment bases 0 with limit `0xffff`,
`IDTR` limit `0x3ff` and `GDTR` limit `0xffff`. Every WHP call except
`WHvGetCapability`, `WHvSetVirtualProcessorRegisters` and
`WHvGetVirtualProcessorRegisters` goes through the injectable `WhpApi` table in
[`include/hybrid/backend.hpp`](include/hybrid/backend.hpp), which the hardware
tests use to inject failures.

## Guest execution and exits

```mermaid
flowchart TD
    Run["WHvRunVirtualProcessor"] --> Reason{exit reason}
    Reason -->|Canceled| Cancel[outcome canceled]
    Reason -->|I/O port| IO{"OUT 0xE9, 1 byte, real mode,<br/>not string/REP?"}
    IO -->|no| Fail["failed: Unsupported guest port I/O<br/>(or unsupported I/O instruction state)"]
    IO -->|"yes, but 64 KiB output already written"| Quota[failed: output or exit quota exceeded]
    IO -->|yes| Emit[append byte, advance RIP] --> Stop{host stop?}
    Stop -->|no| Run
    Stop -->|yes| Cancel
    Reason -->|Halt| Check{"RAX and output equal<br/>the payload's expectation?"}
    Check -->|yes| Halted[outcome halted]
    Check -->|no| Wrong[failed: unexpected result or output]
    Reason -->|Memory access| Fault["failed: GPA and access type recorded"]
    Reason -->|other| Other{"host stop requested?"}
    Other -->|yes| Cancel
    Other -->|no| Unsupported["failed: Unsupported guest exit"]
```

The run loop classifies each exit by its reason first. A halt, an I/O exit and a
memory-access exit keep the guest's own result even when a host stop arrives at
the same moment; only a cancellation exit, another exit during a stop, or a run
the guest never finished becomes `canceled` with the diagnostic
`Host stop requested`. After the loop, the run thread reads the data word at
`0x2000` and tears the backend down (see [cleanup](#cleanup)).

The only device is a console: single-byte `OUT` to port `0xE9`. Each byte is
appended to the run's output, which is limited to 65,536 bytes. Input, other
ports, wider accesses and string or `REP` forms fail the run. The 16 built-in
payloads, their code and their expected results are described in
[guest execution](docs/guest-execution.md).

## Cancellation and deadlines

`Vm::start` starts two threads: the **run thread**, which calls `Backend::run`
and then tears the backend down, and the **watchdog thread**, which enforces the
VM's `deadline_ms` (1–60,000 ms).

- The watchdog only *requests* cancellation. At the deadline it sets the stop flag
  and calls `WHvCancelRunVirtualProcessor` repeatedly, every 2 ms, until the run
  thread finishes. It does not classify the result.
- The **run thread** classifies the deadline. `Backend::run` records the time the
  final vCPU exit was observed (`Backend::completion_time()`), and the run thread
  compares that timestamp with the deadline. Classifying against the observed
  completion, rather than against the clock when the run thread is next
  scheduled, means a guest that finished inside its deadline is never reported
  as a timeout because the thread was descheduled, and a guest that finished
  after its deadline is still reported as timed out even if the watchdog had not
  run yet. The result becomes `failed` with `Execution deadline exceeded`.
- `stop` sets the stop flag and likewise repeats cancellation until the run
  thread acknowledges completion, then joins both threads. A cancellation can
  arrive just before the vCPU enters the guest, so a single cancel is never
  assumed to be sufficient. A host stop requested before the deadline yields
  `canceled` and takes precedence over a timeout for a guest that did not end on
  its own.
- A cancellation API failure is recorded as a control error. It fails the run
  with stage `stop`, except when the guest has already completed on its own: a
  guest that halted keeps its own result, because the failed cancellation had no
  effect on it.

## Cleanup

`Backend::close` is idempotent and returns every error rather than stopping at
the first one. It refuses to run while the vCPU is running, then:

1. deletes the vCPU;
2. unmaps the three GPA ranges in reverse order;
3. deletes the partition;
4. frees the guest RAM, but only if the partition was deleted. If partition
   deletion failed, the RAM is kept so that a surviving partition can never
   reference freed memory; a later `close` retries.

Cleanup errors fail the VM with stage `cleanup`. A worker exits after replying to
`shutdown`; the supervisor waits up to five seconds for it and requires exit code
0, otherwise it fails the VM with stage `shutdown`. A worker left running by any
failure is terminated through its job.

## Failure propagation and diagnostics

Failures are never converted into success. Each result carries an outcome
(`halted`, `canceled`, `failed`) and, for failures, a failure stage and
diagnostic:

| Stage | Raised when |
|---|---|
| `initialize` | Worker launch or `initialize` fails |
| `configure` | Configuration rejected or backend setup fails |
| `start` | `start` rejected or threads cannot start |
| `run` | Guest fault, rejected exit, wrong result, deadline, or a WHP call failing during the run |
| `stop` | Cancellation fails |
| `worker` | Worker exited unexpectedly or exceeded its execution bound |
| `protocol` | A reply is malformed, mismatched, untimely or inconsistent |
| `shutdown` | Worker shutdown rejected, slow or unsuccessful |
| `cleanup` | WHP or memory cleanup reports an error |

Host diagnostics are JSON lines on stderr. The supervisor writes `health` records
when it starts accepting commands and when it exits (`stopped` or `degraded`), or
a single `initialize/failed` record when the invocation is invalid or the script
cannot be opened. It also writes `vm_failure` records for VM failures it observes
and `command_failure` records for rejected commands. Workers share the
supervisor's stderr and write their own `vm_failure` records for configure,
start, run, stop, cleanup and protocol failures, from both the backend and the VM
layer. One VM failure therefore usually produces several records: for example,
a WHP setup failure gives a backend record (always stage `configure`, even during
a restart from `stopped`), a VM-layer record and a supervisor record, and each
cleanup error gives its own backend record. Count failures by VM and incident,
not by line.
Messages are bounded to 512 bytes and never contain guest output. The schema is
in [diagnostic schema](docs/diagnostic-schema.md). Operator recovery procedures
are in the [recovery runbook](docs/recovery-runbook.md).

## Threads and synchronization

| Process | Threads | Synchronization |
|---|---|---|
| Supervisor | One command loop | Each `WorkerVm` has a mutex held for a whole exchange, so `wait` and `stop` on the same VM are serialized |
| Worker | Command loop; per run, a run thread and a watchdog thread | `Vm` uses a management mutex (serializes `configure`, `start`, `stop`), a snapshot mutex with a condition variable (`wait`), a resource mutex (cancellation never overlaps teardown) and a timer mutex with a condition variable (watchdog wake-ups) |

`hybrid_benchmark` starts and inspects workers from several threads at once; each
`WorkerVm` remains internally serialized.

## Trust boundaries

The operator, the supervisor, the workers, Windows and WHP are trusted; guest
code and worker replies are treated as untrusted input. Workers run with the
operator's account and full token, so a job controls a worker's lifetime but is
not a sandbox. The core supervisor has no network listener or remote interface.
The intended GitHub App product integration is separate from this core; it adds
a loopback webhook listener and local named pipes, described in
[the integration architecture](docs/integrations/github.md) and its
[security assessment](docs/integrations/github-security.md). The
[security model](docs/security-model.md) lists every implemented protection,
assumption and residual risk for the core.

## Source map

| Path | Contents |
|---|---|
| [`include/hybrid/`](include/hybrid/) | Public interfaces: `backend.hpp`, `config.hpp`, `diagnostics.hpp`, `payload.hpp`, `vm.hpp`, `wire.hpp`, `worker_vm.hpp` |
| [`src/`](src/) | Implementation, including the private `worker_transport.hpp` |
| [`tests/`](tests/) | C++ test executables, PowerShell scenario tests, a Python test and fixtures; see the [testing guide](docs/testing-guide.md) |
| [`tools/`](tools/) | WHP probe, recovery, soak, fuzz, benchmark summary and release packaging scripts |
| [`cmakelists.txt`](cmakelists.txt) | Targets and the CTest registry |

## Design history and known differences

The [approved design](docs/architecture-design.md) records the original
in-process design and its rationale. The
[process amendment](docs/architecture-process-amendment.md) and
[ADR 0002](docs/adr/0002-worker-processes.md) supersede it for worker
ownership. [ADR 0001](docs/adr/0001-whp.md) records the choice of WHP, and the
[platform feasibility note](docs/research/platform-feasibility.md) records the
research behind it. These are historical records: where they differ from this
document, the code and this document describe the current implementation.

**Known limitations of the current implementation**, recorded here so that they
are not mistaken for design intent:

- WHP availability is checked per VM when the backend is created (on
  `configure`), not once at supervisor startup. The supervisor reports itself
  ready, and `create` launches a worker, without probing WHP; an unsupported
  host fails at `configure` with a `configure`-stage diagnostic.
- Built-in guest payloads are not versioned; their bytes and expected results are
  defined only by [`src/payload.cpp`](src/payload.cpp) in each build.
- The command set includes `wait`, which observes completion by polling
  `inspect`.

Further limitations, and the ones that bound what the release contract can
claim, are in [limitations](docs/limitations.md) and the
[security model](docs/security-model.md).
