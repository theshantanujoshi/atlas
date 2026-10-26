# Atlas architecture

This page describes the architecture implemented in this repository. The build
target and executable are currently named `hybrid_whp` and `hybrid_vmm`.
Atlas is a Windows x64, C++20 virtual-machine monitor (VMM) prototype built on
Windows Hypervisor Platform (WHP). It runs small, built-in x86 real-mode guests.
Microsoft's hypervisor executes the vCPU and enforces guest physical address
(GPA) mappings; this project manages VM lifetimes, memory policy, guest exits,
console output, and measurement.

## Runtime shape

```mermaid
flowchart LR
    Operator[Local operator or script] --> CLI[Supervisor CLI and VM registry]
    CLI --> Proxy[WorkerVm proxy and admission policy]
    Proxy <-->|Versioned, bounded anonymous pipes| Worker[One worker process per VM]
    Worker --> VM[Vm lifecycle, run thread, watchdog]
    VM --> Backend[Backend: partition, vCPU, guest RAM]
    Backend <--> WHP[Windows Hypervisor Platform]
    WHP <--> Guest[Guest instructions and mapped GPA pages]
    Backend --> Console[Bounded port 0xE9 console]
```

`hybrid_vmm.exe` runs the interactive or scripted CLI in supervisor mode and
relaunches the same executable with the internal `--worker` argument for each
VM. The supervisor owns the VM registry, validates the aggregate reservation
budget, and exposes JSON-line command results. Each worker owns one `Vm`, one
WHP partition, one vCPU, and its private RAM allocation. A supervisor-owned
Windows job kills its worker when the job closes. The process-per-VM design was
adopted after the target rejected a second live partition mapping in one
process; see the [process amendment](docs/architecture-process-amendment.md)
and [ADR 0002](docs/adr/0002-worker-processes.md).

| Component | Code | Responsibility |
| --- | --- | --- |
| CLI and registry | `src/main.cpp` | Parse commands, reserve VM count/RAM, emit snapshots and errors, shut down workers on quit or EOF. |
| Worker proxy and process transport | `src/worker_vm.cpp`, `src/worker_transport.cpp` | Launch and monitor children, exchange pipe frames, enforce control timeouts, collect worker metrics. |
| Worker protocol and server | `src/wire.cpp`, `src/worker_server.cpp` | Encode and validate requests/replies; dispatch commands to the worker's `Vm`. |
| VM lifecycle | `src/vm.cpp` | Own the backend, run thread and watchdog; coordinate stop, cancellation, result collection, and cleanup. |
| WHP backend and payloads | `src/backend.cpp`, `src/payload.cpp` | Create partition/vCPU, map RAM, initialize registers, run guests, handle exits, and define built-in guest code. |
| Benchmark runner | `src/benchmark.cpp` | Run repeatable guest/native workloads and record timings and resource measurements. |

The build groups these into `hybrid_policy`, `hybrid_backend`, and
`hybrid_control`; the CLI and benchmark executables link against the control
library. See [CMakeLists.txt](CMakeLists.txt) for the current target graph.

## Control and execution flow

1. `create` validates the name, built-in payload, RAM size, and deadline. The
   supervisor checks the eight-VM and 128 MiB aggregate RAM limits, starts a
   worker, and sends an `initialize` request. The initial state is `created`.
2. `configure` asks the worker to create a `Backend`, load the selected payload,
   and enter `ready`. The backend probes WHP, creates a partition and vCPU,
   commits private RAM, maps three pages, and sets the initial registers.
3. `start` launches a guest run thread and a deadline watchdog inside the
   worker. The run loop enters WHP through `WHvRunVirtualProcessor`, handles
   permitted console exits, and reports halt, cancellation, or failure.
4. `inspect` returns a bounded snapshot. `wait` polls inspection until the VM
   reaches `stopped` or `failed`. `stop` requests cancellation and joins the
   guest thread before resources are released. A restart from `stopped`
   constructs a fresh backend and reloads the payload.
5. `delete`, quit, or input EOF shuts down workers. Protocol failure, worker
   death, or a control timeout produces a failed snapshot and terminates the
   affected worker job.

The states are `created`, `ready`, `running`, `stopping`, `stopped`, and
`failed`. A failed VM retains diagnostics and requires deletion and recreation.
The CLI commands and snapshot fields are described in the [CLI guide](docs/cli.md).

## Guest CPU, memory, and I/O

Each guest has one vCPU initialized for 16-bit x86 real mode. Guest paging is
disabled. The backend commits the configured private RAM allocation (1 MiB by
default), while only these GPA pages are mapped:

| GPA range | Guest permission | Use |
| --- | --- | --- |
| `0x1000`–`0x1fff` | Read and execute | Built-in guest code |
| `0x2000`–`0x2fff` | Read and write | Guest data and final result word |
| `0x3000`–`0x3fff` | Read and write | Stack |

The supervisor admits 64 KiB–16 MiB of page-aligned RAM per VM. Unmapped
accesses and permission violations fail the run. The only implemented guest
device is scalar byte output on port `0xE9`; input, other ports or widths, and
string/REP I/O fail. Output is capped at 64 KiB per run, handled exits at
100,000, and each guest has a configured 1–60,000 ms execution deadline. A
halt succeeds only when the result and output match the selected payload's
expectations. The [guest execution guide](docs/guest-execution.md) records the
register setup, payloads, exit behavior, and mapping tests.

## Boundaries and failure handling

The local operator and host processes are trusted. Guest code, addresses, and
I/O operands are untrusted. Workers run with the operator account's Windows
permissions, so process separation and jobs control ownership and lifetime,
but do not form an OS security sandbox. Windows, WHP, and the privileged
hypervisor remain trusted dependencies. The VMM may inspect its own guest RAM;
it does not provide confidential computing.

The supervisor-worker interface uses inherited anonymous pipes, one serialized
request/reply at a time, explicit protocol-v3 fields, and no pointer or handle
transfer. Version 3 adds a bounded failure-stage enum to each result; both sides
ship in the same executable and reject any other wire version. Request bodies
are limited to 4,096 bytes and replies to 256 KiB.
Each control transaction has a five-second bound, separate from the guest
deadline. Malformed frames, broken pipes, unexpected worker exit, and timeouts
become visible failures. Backend cleanup stops and joins execution before
deleting the vCPU, unmapping GPA pages, deleting the partition, and releasing
backing RAM. The [limitations](docs/limitations.md) describe the tested
security boundary and unsupported capabilities.

## Design and evidence

The [approved design](docs/architecture-design.md) explains the original
choices, module contracts, and trust assumptions. The
[process amendment](docs/architecture-process-amendment.md) and
[ADR 0002](docs/adr/0002-worker-processes.md) take precedence for worker
ownership. [ADR 0001](docs/adr/0001-whp.md) records the WHP platform choice.
The [functional results](docs/results/functional-results.md),
[benchmark report](docs/results/benchmark-report.md), and
[acceptance audit](docs/results/acceptance-audit.md) contain the recorded
target-specific verification and its limits.
