# Windows WHP hybrid VMM design

> **Status note (added 2026-11-03).** This is the original approved design. The implementation is described in the [architecture](../architecture.md), which also lists where it differs from this design (for example, WHP is checked per VM at configure time rather than at startup, and workers are separate processes).

Date: 2026-10-24. Status: approved by the project owner on 2026-10-24.

Implementation amendment: [one WHP worker process per VM](architecture-process-amendment.md)
was approved after the target rejected a second live partition mapping in one
process. Where this original design mentions shared per-VM process ownership,
the amendment and [ADR 0002](adr/0002-worker-processes.md) take precedence.

## Intent and decision

Implement and evaluate a small hardware-assisted virtualization platform with
host OS management and device services. The project owner selected Windows
Hypervisor Platform (WHP) on 2026-10-24. This approves the platform direction;
the detailed design below was subsequently explicitly approved for implementation.

The project implements a user-mode virtual-machine monitor (VMM). It reuses
Microsoft's existing privileged hypervisor. It does not implement a new VMX/SVM
root hypervisor, Windows kernel driver, scheduler, or second-level page-table
engine. This interpretation of the hybrid boundary must remain visible in the
README and evaluation report. See [primary-source research](research/platform-feasibility.md).

## Approaches considered

| Approach | Benefit | Cost and decision |
|---|---|---|
| WHP on Windows x64 | Real guest execution through a documented host API and Windows services | Depends on Microsoft hypervisor and WHP availability; selected by owner |
| KVM on Linux | Comparable split through a stable kernel/userspace interface | Requires a Linux execution target; not selected |
| Custom privileged hypervisor | Project owns hardware virtualization internals | Requires a separate boot/driver, recovery and platform-validation effort; not selected |

## Goals and boundaries

Deliver a real guest lifecycle, observable vCPU execution, explicit guest memory
maps, bounded guest I/O, concurrent VM experiments, automated functional and
isolation tests, reproducible measurements, setup documentation and limitations.
The implementation must run actual guest instructions; host-only tests and
mock backends cannot substitute for that result.

Initial guests are deterministic freestanding x86 programs. Booting Windows or
Linux, firmware, interrupt controllers, guest paging, SMP guests, passthrough,
live migration and production security certification are outside the initial
prototype. Storage and networking get documented host-service designs, but no
throughput or compatibility claims until those devices are implemented. The
implemented I/O experiment is a bounded console. These boundaries follow the
brief's small-prototype scope and must be explicit in the release report.

## Proposed engineering choices

These engineering choices were included in the design approved by the owner:

- C++20, CMake and a Windows SDK providing WHP headers and import libraries;
  MSVC is the documented baseline compiler. No third-party runtime dependencies.
- Windows x64 host only; detect capabilities at startup and report unsupported
  configurations with actionable diagnostics. Do not change Windows features
  or boot configuration automatically.
- One WHP partition and one virtual processor per VM; one execution thread per
  running VM. Start with 1 MiB private, page-aligned guest RAM. Enforce a maximum
  of 16 MiB per VM, eight live VMs and 128 MiB total guest RAM in this prototype.
- A local supervisor process with an interactive line-oriented CLI and a
  repeatable script mode; one owned child process per VM. No network listener
  or cross-user management service.
- A small test executable using the standard library and CTest; distinct host
  policy tests and WHP integration tests, with no fake virtualization results.

The compiler, SDK and actual guest execution were subsequently established on
the target. See [environment and evidence ledger](project-status.md).

## Components and trust boundaries

```mermaid
flowchart TD
    Operator[Local operator / CLI script] --> Manager[VM manager and resource policy]
    Manager --> VM[Per-VM state and execution worker]
    VM --> Backend[WHP backend and owned handles]
    Backend --> WHP[Windows WHP API boundary]
    WHP --> Hypervisor[Microsoft privileged hypervisor]
    Hypervisor --> Guest[Untrusted guest vCPU and mapped RAM]
    Guest -->|I/O and memory exits| Backend
    Backend --> Devices[Bounded host console handler]
    Devices --> Output[Per-VM diagnostic/output buffer]
```

The operator and host process are trusted. Guest code, guest addresses and I/O
values are untrusted. The Windows kernel, WHP implementation and hypervisor are
trusted dependencies. The VMM intentionally reads and writes its guests' ordinary
RAM; this is not confidential computing or isolation from a host administrator.

Guests receive only their partition's explicitly mapped allocations. Guest
integers never become host pointers, file paths or OS handles. There is no raw
physical mapping interface. All arithmetic for offsets, counts and GPA ranges
is checked before pointer creation or API calls. Each VM worker has its own
host process. A memory-safety defect there can affect that
worker and anything the operator account permits; the supervisor and other
workers have distinct address spaces. This is a process boundary, not an OS
security sandbox. See the approved process amendment.

## Module and interface contracts

| Module | Responsibility and contract |
|---|---|
| Capability probe | OS/process architecture, required WHP capabilities, structured HRESULT diagnostics; fails before creating VMs if unsupported |
| VM manager | Validates names and resource limits, owns VM registry, applies lifecycle transitions, serializes management operations |
| Guest memory | Owns aligned backing allocation and immutable GPA layout; validates overflow/alignment/overlap/permissions; remains live until vCPU execution has stopped and mappings are released |
| WHP backend | Owns partition/vCPU resources, capability-dependent API calls, register setup, run context and cancellation; reports errors with operation and HRESULT |
| Execution worker | Sole owner of guest register mutation and run/resume, bounded exit dispatch, result and timing collection |
| Console device | Handles only approved scalar output on port `0xE9`, enforces byte/output quotas, never calls arbitrary host services |
| Payload library | Versioned guest bytes with source assembly listings, expected state/results, declared memory layout and workload identity |
| Measurement runner | Runs the same payload/configuration repeatedly, records raw samples and target metadata, computes report summaries |

The host-to-privileged bridge is WHP's documented function ABI. The supervisor
also communicates with its child workers over a private versioned, bounded pipe
protocol described in the amendment. Handles are opaque and owned; each guest
maps to a separate partition in its own worker process.
The backend returns typed success/error outcomes. API failures cannot become
success by falling back to simulation. Cleanup failures remain visible in logs
and the final result. Exact API use must cite current SDK headers and Microsoft
contracts during implementation.

## Lifecycle and management

Configuration contains a VM name, built-in payload name, RAM size and execution
deadline. The initial CLI exposes `create`, `configure`, `start`, `stop`,
`inspect`, `list`, `delete`, and `quit`, plus help and scripted input. Names use
a restricted ASCII character set and bounded length. Payload selection is by
built-in identifier, not arbitrary host file or machine code from the console.

States are `created`, `ready`, `running`, `stopping`, `stopped`, and `failed`.
Creation reserves a validated configuration; configuration/setup moves to ready.
Start from ready initializes state and starts execution. Start from stopped
rebuilds a fresh backend and memory image. Invalid transitions fail explicitly.
Configuration changes are accepted only in created or stopped state. Failed VMs
retain diagnostics and can be deleted; restart requires recreating them.

`inspect` reports configuration, state, last exit, guest result/output, timings
and failure diagnostics. Register snapshots come from the execution worker at a
safe point; management never races register reads against a running vCPU.
Deleting a running VM first follows the stop protocol. Quitting stops and joins
all workers before releasing the manager.

Normal payload completion is an expected halt with an expected output/result.
A guest halt alone does not establish successful work. Host stop requests set a
stop flag and call `WHvCancelRunVirtualProcessor` while the partition remains
owned and live. The worker checks the flag before every entry and after each
exit. Stop waits for that worker before deleting the vCPU, unmapping guest RAM,
deleting the partition and releasing backing memory. Repeated stop is harmless.

A watchdog applies the configured deadline. The test harness additionally runs
integration cases in a child process with an external timeout, so a broken
cancel/join cannot hang the entire suite. Never free guest RAM underneath a
still-running vCPU. Cancellation is a host interruption, not an emulated guest
power-off protocol.

## CPU and memory path

First execution mode is x86 real mode: one vCPU, explicit segment/control
register initialization, deterministic instruction pointer, stack and flags.
The implementation must enumerate the full initial register set and validate
it against processor documentation and the selected SDK. A hardware smoke test
must establish a known arithmetic result, byte-output exit and halt before
additional devices or benchmark work proceeds.

Proposed initial memory layout uses page-granular permissions: code at GPA
`0x1000` is readable/executable, data at `0x2000` and a stack region are
readable/writable and non-executable. Unused GPA ranges remain unmapped. Code,
data and stack fit the selected real-mode addressing scheme. All VMs use the
same guest layout with distinct host backing allocations. The memory budget
counts committed backing allocations, even when only selected pages are mapped.

WHP provides guest execution and hardware translation. This project owns GPA
allocation/mapping policy, not the hypervisor's second-level page tables. Guest
paging is disabled in the initial experiment; guest virtual address translation
experiments can be a later milestone. Memory faults and unsupported exits are
reported as failures rather than mapping extra memory automatically.

## I/O and future host services

Port `0xE9` accepts only single-byte scalar output. Input, string/REP operations,
other widths and other ports fail with a recorded exit and reason. The exit
handler advances guest execution exactly as required by the WHP exit contract.
Cap output at 64 KiB per run and apply both a run deadline and a handled-exit
quota; resource exhaustion terminates the guest with a failure outcome.

Storage strategy: a future bounded block device would resolve guest offsets
against guest memory and fixed-size host-owned backing storage, with checked
sector arithmetic and no guest-selected host paths. Networking strategy: a
future isolated packet queue would use bounded descriptors and copied buffers;
host network integration needs a separate policy and review. Neither device is
implemented or represented by console performance in the initial evaluation.

## Verification and acceptance

Every hardware test records the real target and exits. Policy tests can run
without virtualization. Integration tests fail or explicitly report unsupported
with a distinct status when WHP is unavailable; the release hardware gate must
actually execute and pass, and cannot pass by skipping all integration tests.

Required cases:

1. Capability/setup success and meaningful unsupported/API-error diagnostics.
2. Create/configure/start/inspect/stop/delete, invalid transitions, restart,
   partial-initialization cleanup and repeated lifecycle cycles.
3. Known guest arithmetic, output, final register/result and expected halt.
4. Guest reads/writes within allowed RAM; code-write, data-execute and unmapped
   accesses produce the expected access failure rather than host memory access.
5. Two simultaneously live guests with identical GPAs and distinct sentinels;
   writes in one guest do not change the other's data. Attempts beyond mapped
   GPA ranges fail; host sentinel allocations remain unchanged. These are
   bounded scenario tests, not a proof against every hypervisor vulnerability.
6. Invalid port/width/string I/O, output quota, arithmetic overflow, overlap,
   invalid configuration and total resource limits.
7. Infinite guest loop stopped by the host, deadline cancellation, stop racing
   with normal halt and repeated cancellation under the external harness timeout.
8. Repeated create/run/delete and fault cases with VM counts and host memory/
   handles observed for resource growth; record tolerances and raw samples.

Host-side fault injection may test cleanup paths. It must be identified as such
and accompanied by real WHP execution tests rather than counted as isolation
evidence.

## Measurement design

Record OS/build, CPU where observable, hypervisor capability data, physical or
nested environment, compiler/SDK/build mode, payload identity, memory layout,
VM count, warmups, repetitions and raw samples. Report unknown metadata as
unknown. Use a monotonic high-resolution host clock.

Measure partition/vCPU setup, guest startup to first expected output, useful
guest workload, host-observed total execution and teardown separately. Measure
host process private memory/working set and peak committed guest RAM; they are
different quantities. Console latency/throughput describes only the console
device. Run concurrent VM-count experiments at 1, 2, 4 and 8 VMs when supported
by target resources, documenting any ceiling and failures.

Use the same deterministic integer algorithm and operation count in the guest
and a native baseline; compare known checksums. Preserve actual computation in
optimized builds and record generated-code differences. Exclude console I/O
from the CPU kernel, time setup separately, warm up and collect at least 30
samples per CPU configuration. Report medians, p95 and raw data without claims
of statistical significance. Native timing includes equivalent observable work;
residual mode/compiler differences must be disclosed.

No performance limit was supplied by the brief. Before accepting performance
as "acceptable", propose and review a workload-specific threshold using initial
baseline measurements. The report must distinguish measured overhead from an
unreviewed performance target. Failed or missing measurements remain incomplete.

## Delivery and milestones

1. Establish toolchain and real WHP smoke test; record capability and guest output.
2. Implement owned backend/memory resources and manager lifecycle with tests.
3. Add console, guest payloads, stop/recovery and adversarial mapping/I/O cases.
4. Validate multiple guests, resource limits and repeatability on the real target.
5. Record raw benchmark/baseline data; evaluate reviewed performance thresholds.
6. Review code and security boundaries; deliver reproducible setup, architecture,
   API/CLI guide, test report, benchmark report and limitations/future work.

Completion requires evidence for every row of [the project ledger](project-status.md),
not just the first guest milestone. Source control, dependencies and the
prototype were established after design approval.

## Risks and decisions still open

- Only the current Windows/CPU target has been exercised; portability to other
  WHP builds, processors or nested environments is unverified.
- Initial register state and page permissions were tested on actual hardware,
  but the bounded scenarios do not prove a production guest security boundary.
- Each worker retains the operator account's Windows permissions; process
  separation does not make a compromised device handler unprivileged.
- Scheduling, mapping enforcement and hardware isolation depend on Microsoft;
  tests establish behavior only within their documented scenarios.
- The owner reviewed the workload-specific performance criteria after recorded
  baseline measurements; see the [benchmark report](results/benchmark-report.md).
