# Security model

This page describes Atlas's trust boundaries, the protections the code
implements, the assumptions it depends on, and the risks that remain. It covers
the core supervisor and worker implementation. Atlas's intended GitHub App
product direction uses the separate integration in `integration/github/`, with
its own credentials, webhook listener and named pipes; its trust model and residual
risks are assessed in [GitHub integration security](integrations/github-security.md)
and are not covered by the core claims below. Atlas is a prototype: it makes no
claim of production isolation, of resistance to a malicious host user, or of
recovery from every host failure. Release-specific risk ownership is in the
[release risk register](release-risk-register.md); operational limits are in
[limitations](limitations.md).

Status labels: **Implemented** means present in the code; **Tested** names the
CTest that exercises it ([testing guide](testing-guide.md)); **Assumption**
means Atlas relies on it without enforcing it.

## Assets and actors

| Asset | Where it lives |
|---|---|
| Host operating system and the operator's Windows account | Outside Atlas; every Atlas process runs as that account |
| Supervisor process (`hybrid_vmm.exe`) | Owns the VM registry, worker jobs, pipes, CLI and diagnostics |
| Worker processes (`hybrid_vmm.exe --worker`) | One per VM; owns that VM's WHP partition, vCPU and guest RAM |
| Guest RAM | A private `VirtualAlloc` allocation inside each worker |
| Results and diagnostics | Supervisor stdout (snapshots, including guest output) and stderr (host diagnostics) |
| Release evidence | Files under [`docs/results/`](results/), identified by SHA-256 values |

| Actor | Trust |
|---|---|
| Local operator or script | Trusted. Commands are validated for correctness, not as an attack surface. |
| Guest code | Untrusted in principle. In practice only the 16 built-in payloads in [`src/payload.cpp`](../src/payload.cpp) can run; there is no guest-image loader. |
| Worker process | Atlas code running as the operator; the supervisor nonetheless validates every reply. |
| Windows, the Windows hypervisor, WHP | Trusted dependencies. Atlas does not defend against their defects. |

## Trust boundaries

```mermaid
flowchart TB
    subgraph Host["Operator's Windows account (trusted)"]
        Operator[Operator or script] -->|CLI commands| Supervisor[Supervisor process]
        Supervisor <-->|"Boundary B: anonymous pipes, wire protocol v3"| Worker[Worker process]
    end
    subgraph WHP["Windows hypervisor + WHP (trusted dependency)"]
        Partition[Partition: 1 vCPU, 3 mapped GPA pages]
    end
    Worker <-->|"Boundary C: WHP API"| Partition
    Partition <-->|"Boundary A: guest exits"| Guest[Guest code]
```

**A — guest to host.** The guest runs inside a WHP partition. The hypervisor
enforces the guest physical address (GPA) mappings; the worker interprets each
VM exit. **B — worker to supervisor.** The supervisor treats worker replies as
untrusted input. **C — Atlas to WHP and Windows.** Atlas trusts the platform to
enforce mappings, cancellation and process termination.

## Implemented protections

### Guest execution (boundary A)

| Protection | Implementation | Tested by |
|---|---|---|
| Only built-in guests | Payload names are validated against a fixed list; code is copied from `src/payload.cpp` | `policy`, `cli` |
| Minimal address space | Three 4 KiB pages are mapped: code `0x1000` read+execute, data `0x2000` and stack `0x3000` read+write. Every other GPA is unmapped. | `whp_isolation` |
| Memory faults fail the run | A memory-access exit records the GPA and access type and fails the VM; execution never resumes | `whp_isolation` |
| Minimal device surface | Only single-byte `OUT` to port `0xE9` in real mode is handled; input, wider, string, `REP` and other-port I/O fail the run | `whp_io` |
| Bounded output | Console output is capped at 65,536 bytes per run; the next `OUT` fails the run. The code also stops a run after 100,000 handled exits, but every exit that continues the run is a one-byte `OUT`, so the output cap is always reached first | `whp_io` (output cap) |
| Bounded execution time | A watchdog thread enforces the 1–60,000 ms deadline by repeated `WHvCancelRunVirtualProcessor` | `whp_lifecycle`, `workers` |
| Unknown exits fail closed | Any unhandled exit reason fails the run rather than being retried | Code inspection (no test drives an unknown exit) |
| Result validation | A halt counts as success only if RAX and the console output equal the payload's expectation | `whp_io` |
| Separate VMs, separate memory | Each VM has its own worker process, partition and RAM allocation; concurrent guests at identical GPAs keep distinct data | `whp_isolation`, `workers` |

### Worker processes (boundaries B and C)

| Protection | Implementation | Tested by |
|---|---|---|
| Lifetime bound to the supervisor | Each worker is created suspended in its own job with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, assigned at creation (`PROC_THREAD_ATTRIBUTE_JOB_LIST`). The limit and membership are verified before the worker's thread resumes. If the supervisor exits or is killed, Windows terminates its workers. | `worker_launch`, `supervisor_death` |
| Minimal handle inheritance | `PROC_THREAD_ATTRIBUTE_HANDLE_LIST` limits inheritance to the worker's standard input, output and error. The job handle and the supervisor's pipe ends are not inherited. | `worker_launch` |
| No external endpoint in the core worker path | Supervisor–worker pipes are anonymous; the core supervisor has no named pipe, socket or network listener. The separate GitHub integration adds its own loopback webhook listener and local named pipes | Code inspection; see the [GitHub integration security](integrations/github-security.md) |
| Fail-closed termination | Cleanup terminates the job once verified (the process otherwise), waits up to five seconds, falls back to terminating the process, and reports cleanup as confirmed only when exit is observed | `worker_launch`, `worker_faults` |

### Supervisor–worker protocol (boundary B)

| Protection | Implementation | Tested by |
|---|---|---|
| Strict framing | Fixed magic and version, command range, 4,096-byte request and 262,144-byte reply bounds, length-checked text fields, no trailing bytes | `wire`, `wire_fuzz` |
| Semantic validation | Enum ranges, state/outcome consistency, legal state continuations, and exact match of a successful halt to the payload's expectation | `worker_terminal_replies`, `worker_faults` |
| Bounded waiting | Five-second limit per exchange; worker exit is detected while waiting; a VM still running `deadline_ms` + 5 s after start is failed | `worker_faults`, `recovery_timeout` (exchange limit and worker exit); `workers` (responsive worker execution-bound expiry, failed worker-stage result, confirmed process exit and refusal to restart; a stale bound does not fail a reconfigured idle VM) |
| Fail-closed handling | Any protocol violation, timeout or rejection marks the VM `failed` and terminates its worker; the VM cannot be reused | `worker_faults`, `diagnostics` |

The full message format and validation rules are in the
[wire protocol](wire-protocol.md).

### Resource limits

| Limit | Value | Enforced in |
|---|---|---|
| VMs per supervisor | 8 | `validate_budget` ([`src/config.cpp`](../src/config.cpp)) |
| Guest RAM | 64 KiB–16 MiB per VM, page-aligned; 128 MiB requested in total | `validate_config`, `validate_budget` |
| Guest deadline | 1–60,000 ms | `validate_config` |
| Console output | 65,536 bytes per run | `Backend::run` |
| CLI input | 4,096 bytes and 5 tokens per line | `src/main.cpp` |
| Diagnostic message | 512 bytes before escaping | `src/diagnostics.cpp` |

### Diagnostics and cleanup

- Host diagnostics on stderr never include guest output; control and non-ASCII
  bytes are escaped. Tested by `diagnostics`.
- Teardown deletes the vCPU, unmaps every range and deletes the partition, and
  reports each error. Guest RAM is released only after the partition is deleted,
  so memory that a surviving partition might still reference is never freed.
  Tested by `whp_setup`.

## Assumptions

- **Same account.** The supervisor and its workers run with the operator's full
  rights. There is no restricted token, AppContainer, lowered integrity level,
  or job limit other than kill-on-close. Jobs control lifetime; they are not a
  sandbox.
- **Trusted operator.** Any process running as the same user can inspect, debug
  or terminate Atlas processes and read their memory, including guest RAM.
- **Platform enforcement.** Guest memory isolation and vCPU confinement depend on
  the Windows hypervisor and WHP. Atlas adds no defence against hypervisor
  defects, side channels or speculative-execution attacks, and makes no claim
  about them.
- **Built-in guests.** Robustness against hostile guests has been exercised only
  with the negative payloads and the guest-exit fuzz campaign
  ([`tools/fuzz-guest-exits.ps1`](../tools/fuzz-guest-exits.ps1)), not with
  arbitrary code.
- **Evidence integrity** rests on recorded SHA-256 values and Git history. There
  are no signatures.

## Residual risks

| Risk | Notes |
|---|---|
| A defect in a WHP exit path could affect the worker process | Mitigated by fail-closed exit handling and separate processes; tracked as R1 in the [risk register](release-risk-register.md) |
| A compromised worker acts with the operator's rights | Out of scope for the prototype; tracked as R3 |
| Platform behaviour varies across Windows builds, CPUs and nested configurations | Each host needs its own qualification; tracked as R4 |
| Long-running resource growth | See the soak evidence and R5 |
| Output may contain sensitive data | Snapshots on stdout include guest output and register values by design; tracked as R9 |
| Host-wide exhaustion | Limits apply per supervisor; several supervisors can run at once |

## Out of scope

Arbitrary guest images, operating-system boot, storage, networking, device
passthrough, remote management, multi-user or multi-tenant operation, persistent
VM state, snapshots, live migration and confidential computing are not
implemented. See [limitations](limitations.md).
