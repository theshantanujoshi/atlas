# Scope, limitations and future work

**Status as of 2026-11-23.** Atlas is a research prototype. It is not released,
not deployed and not qualified for release: the restricted-release decision is
**NO-GO** ([decision record](results/day-7-t11-release-decision.md);
[current gates](release-gate-current.md)). The formal 24-hour soak qualification
was not completed and was owner-deferred on 2026-11-18, so that gate is not
independently demonstrated. Read this page before relying on any Atlas behaviour
outside a single-operator laboratory setting.

| Limitation class | Where it is described |
|---|---|
| Supported host environment | [Supported prototype](#supported-prototype) |
| Supported guest workload | [Supported prototype](#supported-prototype) |
| Architecture and process model | [Isolation and security boundary](#isolation-and-security-boundary) |
| WHP dependency | [Platform and runtime limits](#platform-and-runtime-limits) |
| Guest OS and image limitations | [Supported prototype](#supported-prototype) |
| Device, storage and networking limitations | [Supported prototype](#supported-prototype) |
| Lifecycle and persistence limitations | [Platform and runtime limits](#platform-and-runtime-limits) |
| Scalability limits | [Platform and runtime limits](#platform-and-runtime-limits) |
| Performance limits | [Measurement limits and next work](#measurement-limits-and-next-work) |
| Qualification and evidence limits | [Measurement limits and next work](#measurement-limits-and-next-work) |
| Non-production status | This page, and the [security model](security-model.md) |

## Supported prototype

The tested target is Windows 11 x64 build 26300 on an AMD Ryzen 5 5600H with
WHP present. The build requires C++20 MSVC, CMake and a Windows SDK with WHP
headers/library. One worker process owns each VM, one WHP partition, one vCPU,
up to 16 MiB of reserved guest RAM and three initially mapped pages: code
read/execute at GPA `0x1000`, data read/write at `0x2000`, stack read/write at
`0x3000`. The CLI admits at most eight reservations and 128 MiB total guest RAM.
Only built-in deterministic 16-bit real-mode guests are accepted. There is no
general guest image loader, firmware, boot protocol or OS guest support.

The device experiment is a scalar byte output port `0xE9`, with a 64 KiB
per-run output cap and no input. Unexpected port, width, string/REP and mapped
permission violations fail the guest. The host can inspect a bounded final
data word and output, not an arbitrary guest pointer. Storage and networking
are defined as future host services: each would need a bounded request format,
device-specific validation, a per-VM namespace, explicit access policy, error
and cancellation semantics, and separate performance/isolation tests before
enablement. Console performance does not measure these devices.

## Isolation and security boundary

Microsoft's hypervisor owns hardware virtualization, vCPU scheduling and
second-level mapping enforcement. The project owns host backing allocation,
mapping permissions, guest state, exit handling, process/IPC lifetime and
management policy. The CLI supervisor and its workers run under the operator's
Windows account; they are trusted host code with that account's permissions.
Jobs control lifetime, and separate processes avoid accidental in-process RAM
sharing, but they are not a Windows security sandbox or a defense against a
malicious operator/administrator. The VMM does not implement confidential
computing, secure boot, IOMMU policy, device passthrough or a custom privileged
hypervisor. A bug in Windows/WHP or the worker's device handler is outside the
tested isolation guarantee.

Tests show distinct per-worker guest data at identical GPAs, code-write,
data-execute and unmapped-access failures, an unchanged host sentinel, bounded
IPC rejection, worker crash/timeout handling and job cleanup after supervisor
death. The [T7 campaign](results/day-5-t7-fuzz-report.md) also exercised 50,000
deterministic wire mutations and 66 real-WHP negative guest runs across the
current and frozen T6 executables; their recorded diagnostics also satisfy the
stricter per-payload check that `tools/fuzz-guest-exits.ps1` applies since
2026-10-31. These are specified scenarios, not a proof
that arbitrary guest code cannot exploit the VMM or underlying platform. No
independent penetration test or production security certification has been
performed.

The worker protocol is anonymous-pipe-only and currently version 3. It transmits explicit
bounded fields rather than pointers/handles. Requests are at most 4,096 bytes,
replies at most 256 KiB, output at most 64 KiB and diagnostics at most 4,096
bytes. A five-second supervisor control transaction bound applies separately
from each guest's 1–60,000 ms worker watchdog, and the supervisor fails a VM
(stage `worker`) that is still not finished `deadline_ms` + 5 s after `start`. A WHP call or Windows cleanup
failure can still affect availability; process-level CTest timeouts and failure
snapshots make tested cases visible.

`Vm::stop_and_join` itself has no safe in-process timeout if WHP fails to
return from a vCPU operation. The production supervisor uses one worker process
per VM and can terminate its job/process after a bounded protocol wait; direct
in-process `Vm` callers do not have that escalation boundary. A failed WHP
partition deletion retains backing RAM until the worker exits to avoid freeing
memory still mapped by WHP. The current worker exits after reporting that
cleanup failure, but this change still needs real-WHP failure-path validation.

The GitHub-hosted Windows build job does not establish WHP availability. The
complete hardware suite is intentionally assigned to a labeled Windows x64
self-hosted runner; absence of such a runner leaves the hardware gate pending.
That runner executes checked-out repository build and test code as host code;
same-repository pull requests are not an isolation boundary. See the
[runner trust assessment](integrations/github-program-and-actions.md#2-actions-integration-models).

Atlas's intended GitHub App product integration in `integration/github/` is
implemented and tested locally against a mock of the GitHub REST API. A private real-GitHub pilot on
2026-11-13 exercised an installed App, a signed `check_suite.requested`
delivery, App JWT installation lookup, installation-token exchange, duplicate
and tampered deliveries, repository authorization, the Check Run lifecycle and
cancellation. Those results cover one private repository through an ephemeral
HTTPS tunnel. The integration has **not** been qualified for public
deployment: a reviewed TLS ingress, separate service and adapter accounts,
GitHub Enterprise, fork pull requests, concurrent load and journal retention
remain open. It remains outside the core VMM release contract's
qualification scope: it does not qualify the candidate, it does not close a
release gate, and the Day 7 decision is unchanged by it. See
[the integration architecture](integrations/github.md),
[security assessment](integrations/github-security.md), and
[validation map](integrations/github-validation.md).

## Platform and runtime limits

The original one-process design failed on the target when a second live
partition mapping returned `0xc0370008` (`ERROR_VID_PARTITION_ALREADY_EXISTS`).
One process per VM resolves the tested case, at process and IPC cost. Other WHP
versions/hardware have not been tested. The WMI SLAT flag reports false on this
machine despite successful actual WHP execution; physical versus nested
execution is unknown. Host CPU frequency scaling, scheduler load and Windows
build can change the benchmark significantly.

The manager is a local interactive/script CLI without persistence, remote API,
authentication, per-user quota enforcement beyond its process, multi-vCPU
scheduling controls, snapshot/restore or live migration. Failed VMs require
delete and recreate. Process startup is sequential; warm control polling adds
observable wall time. The resource tests bound growth over their cycles and
tolerances; they do not prove absence of leaks in every failure path or sustained
operation. A worker that ignores a control transaction is terminated with its
owned job; its guest work is lost and the failure is reported.

The 2026-11-12 [final audit](results/final-release-audit-2026-11-12.md) added an
accelerated lifecycle/fault stress of 295 iterations (600 complete VM lifecycles,
320 start/stop cycles on one long-lived supervisor, 60 repeated fault-injection
runs, 10 forced supervisor deaths) with zero failures, zero orphan workers and
flat supervisor handle and private-byte counts. Its duration was minutes, not
hours. The formal 24-hour soak was not completed. Therefore the 24-hour soak gate is not independently demonstrated by this audit.
The release contract's no-go that depends on that gate is unchanged.

## Measurement limits and next work

The native baseline runs the equivalent 32-bit recurrence in optimized C++;
guest execution uses explicit x86 bytes with WHP transitions. Their instruction
sequences and setup costs differ. The [benchmark report](results/benchmark-report.md)
states the paired timing boundary and separate process/WHP/IPC costs. The
2026-10-24 prototype dataset meets the reviewed thresholds on the recorded host.
The 2026-10-31 [T10 run](results/day-6-t10-host-a-benchmark-report.md) of the
frozen candidate on the same host failed two release gates: eight-VM CPU batch
wall-time p95 296.2 ms against 250 ms, and eight-VM full create-through-cleanup
p95 809.3 ms against 500 ms. The project does not claim the overhead is
generally acceptable on any host. See [benchmarking](benchmarking.md) for the
method.

Future milestones are a reviewed device protocol and real storage/network
backends, explicit guest loader/boot contract, tests on another Windows/CPU
target, longer and more varied workloads, sustained resource measurements,
broader guest-exit and worker-protocol fuzzing, security review of the new
devices, and possibly concurrent worker startup. Each new capability needs
its own functional, isolation and performance evidence.
