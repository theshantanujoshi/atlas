# Glossary

Terms as used across the Atlas documentation and source. Where a term names code,
the [architecture](../architecture.md) gives the location. WHP's own object and
address terminology is defined in Microsoft's
[Hypervisor Platform overview](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform)
and [GPA mapping contract](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvmapgparange).

## Architecture

| Term | Meaning |
|---|---|
| Hypervisor | Microsoft's existing privileged virtualization layer beneath WHP. Atlas does not implement one. |
| WHP | Windows Hypervisor Platform: the user-mode API through which Atlas creates and runs partitions |
| VMM | Atlas itself: the user-mode virtual-machine monitor that owns VM lifecycle, memory policy, exit handling and the console device |
| Hybrid boundary | The split between the existing privileged hypervisor and the host-side services Atlas implements; it does not mean stacking two hypervisors |
| Supervisor | The `hybrid_vmm.exe` process started by the operator. It owns the CLI, the VM registry, admission and the worker processes. `hybrid_benchmark.exe` acts as a supervisor for its own workers. |
| Worker | A `hybrid_vmm.exe --worker` process that owns exactly one VM, its partition, vCPU and guest RAM |
| Job (Job Object) | The Windows job each worker is created in, configured to kill the worker when the supervisor's job handle closes |
| Wire protocol | The private binary request/reply format between supervisor and worker over anonymous pipes; see [wire protocol](wire-protocol.md) |
| Frame | One wire message: a 16-byte header and a bounded body |
| Control exchange | One request and its reply between supervisor and worker; limited to five seconds |
| Execution bound | The supervisor's limit of `deadline_ms` plus five seconds after `start`, after which a non-terminal VM is failed |
| Run thread | The worker thread that calls `WHvRunVirtualProcessor` for a VM and then tears down its backend. It classifies the deadline against the time the final vCPU exit was observed. |
| Watchdog | The worker thread that requests cancellation of the vCPU when a VM's deadline passes. It does not classify the result; the run thread does. |
| Backend | The per-VM object that owns the WHP partition, vCPU, guest RAM and mappings |

## Virtual machines and guests

| Term | Meaning |
|---|---|
| VM | A named, configured instance with a lifecycle state, its own worker and, once configured, a partition |
| Reservation | A VM's slot in the supervisor's admission budget (at most 8 VMs and 128 MiB of configured RAM). It is held until the VM is deleted, whatever its state. |
| Partition | A WHP virtualization container identified by an opaque handle; Atlas uses one per VM |
| vCPU | A virtual processor with guest register state; Atlas uses one per partition |
| Guest | The code running in a partition and its architectural state; treated as untrusted |
| Payload | One of the 16 built-in guest programs in [`src/payload.cpp`](../src/payload.cpp), with fixed bytes and an expected result. Atlas cannot load other guest code. |
| Seed | A 32-bit configuration value that becomes the payload's initial data, written to guest address `0x2000` each time the payload is loaded (at `configure` and on each restart). `io-string` and `io-rep` (fixed 42) and `execute-data` (fixed `0xf4f4f4f4`) ignore it. It also sets the expected result of the `memory` and `benchmark` payloads. The CLI always uses 0; `hybrid_benchmark.exe` sets its own seeds |
| Data word | The 32-bit value at guest address `0x2000` after a run |
| GPA | Guest physical address: an address in a partition's guest physical space, not a host pointer |
| Backing allocation | The host memory (`VirtualAlloc`) that backs a VM's guest RAM; only three pages of it are mapped |
| Mapping permission | Read, write or execute access granted on a GPA range; the hypervisor enforces it |
| Entry and exit | Entering guest execution through `WHvRunVirtualProcessor`, and returning from it with an exit reason such as port I/O, memory access, halt or cancellation |
| Console device | The bounded host handler for single-byte `OUT` to port `0xE9`, limited to 65,536 bytes per run |
| Guest virtual address | An address translated by guest paging; guest paging is disabled in Atlas |

## Results and failures

| Term | Meaning |
|---|---|
| State | `created`, `ready`, `running`, `stopping`, `stopped` or `failed`; `stopping` exists only inside a worker and is never reported. See [VM lifecycle](../architecture.md#vm-lifecycle) |
| Outcome | The result of a finished run: `halted` (expected result), `canceled` (host stop) or `failed` |
| Normal completion | A halt whose RAX and console output match the payload's expectation; a halt alone is not success |
| Cancellation | A host-requested interruption of the run call, followed by joining the run thread before cleanup; not a guest power-off |
| Failure stage | Where a failure occurred: `initialize`, `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown` or `cleanup` |
| Timeout | The supervisor's five-second limit on one control exchange. It is a control-plane failure at stage `protocol`, and is distinct from a guest deadline overrun, which is a stage `run` failure. |
| Deadline overrun | A guest that did not finish inside its `deadline_ms`. The result is `failed` at stage `run` with the diagnostic `Execution deadline exceeded`. |
| Snapshot | A VM's configuration, state and result as reported by the supervisor |
| Health record | A stderr diagnostic reporting supervisor start or exit; `vm_failure` and `command_failure` records report failures. See [diagnostic schema](diagnostic-schema.md). |
| Fail closed | Treating anything unexpected (a malformed reply, a timeout, an unknown exit) as a failure rather than as success |

## Testing and qualification

| Term | Meaning |
|---|---|
| Real-WHP test | A test that executes guests on a host where WHP works (CTest label `hardware`) |
| Policy test | A test that needs no WHP (CTest label `policy`) |
| Preflight | The WHP capability and empty-partition probe (`tools/probe-whp.ps1`); it executes no guest |
| Unsupported | A host that cannot provide WHP; a distinct outcome, never a passing hardware test |
| Isolation scenario | A specific executed test of mapping or cross-VM separation, with recorded results and limits |
| Baseline | The equivalent native workload used for comparison in benchmarks |
| Host row | One approved Windows build, CPU and WHP configuration in the [release contract](release-contract.md)'s host matrix |
| Frozen candidate | The release-candidate build identified by commit `4cd75c8` and recorded SHA-256 values; see the [candidate record](results/day-4-t6-candidate.md) |
| Owner-directed completion | A qualification task closed by an explicit decision of the release owner rather than by meeting its acceptance evidence; see [project status](project-status.md) |
| Trusted computing base | Windows, WHP, Microsoft's hypervisor, Atlas's host code and the local operator |

## GitHub integration

| Term | Meaning |
|---|---|
| Workload ID | The only thing a GitHub event may influence: an identifier that the policy table maps to a fixed Atlas configuration. See [the integration architecture](integrations/github.md) |
| Policy table | `integration/github/config/workloads.json`: the only definition of what a GitHub event may run |
| Job | The unit of work between a GitHub event and a Check Run, with a durable state |
| Delivery | One GitHub webhook POST, identified by `X-GitHub-Delivery`; accepted at most once |
| Job journal | The append-only record of a job, its state transitions and its accepted deliveries; replayed at startup |
| Delivery ledger | A legacy append-only record of accepted deliveries; new workload deliveries are recorded in the job journal |
| Logical job key | `repository_id \| commit_sha \| workload_id \| policy_version`, hashed: one execution per key |
| Check Run | The GitHub Checks object that reports a job's result against its commit |
| Installation | The GitHub App's installation on a repository; the credential scope of every API call the integration makes |
| Integration failure stage | Where an integration failure occurred: `github_auth`, `github_api`, `github_authorization`, `atlas_adapter`, `guest_result`, `policy`, or historical `queue`. An Atlas failure keeps its Atlas stage, such as `run` or `configure`. |
| Control pipe | The local named pipe that carries cancellation and status requests to the GitHub-facing service |
