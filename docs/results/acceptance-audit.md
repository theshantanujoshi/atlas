# Acceptance audit — 2026-10-24

Source scope: [problem statement](../../problem_statement.md),
[skill usage guide](../../skill_usage.md),
[approved design](../architecture-design.md) and
[approved process amendment](../architecture-process-amendment.md).
This audit uses the current Release executable, test sources and direct target
results. A green test is evidence only for its named scenario.

## Problem statement objectives

| Objective | Direct evidence and boundary | Assessment |
|---|---|---|
| 1. Research architectures | [Feasibility research](../research/platform-feasibility.md) cites Microsoft WHP and alternative platform sources; [ADR 0001](../adr/0001-whp.md) records the owner's WHP choice and reuse of Microsoft's privileged hypervisor | Met |
| 2. Define architecture | [Design](../architecture-design.md), [process amendment](../architecture-process-amendment.md), [ADR 0002](../adr/0002-worker-processes.md) and [glossary](../glossary.md) define privilege, process, guest and device boundaries | Met |
| 3. Minimal lifecycle | `Vm`/`WorkerVm`, real `whp_smoke`, `workers`, `whp_lifecycle`, `cli`, `supervisor_death` tests and [raw CTest log](functional-test-output.txt) demonstrate create/configure/start/halt/stop/shutdown | Met on target |
| 4. CPU virtualization | `Backend::load/run` sets x86 state, enters WHP and dispatches exits; [guest path](../guest-execution.md), arithmetic/checksum and cancellation tests record behavior | Met within one-vCPU real-mode scope |
| 5. Memory virtualization | Three page permissions, checked GPA access, private allocations, unmapped/permission faults, a live victim during attacker fault, distinct data in 1/2/4/8 workers and eight overlapping loops in `whp_isolation` | Met for tested mappings; WHP owns hardware enforcement |
| 6. Device/I/O handling | Bounded port `0xE9` console in backend, negative I/O tests and [console samples](benchmark-samples.csv); [limitations](../limitations.md) specifies storage/network host-service extension requirements | Met for implemented console; storage/network deliberately unimplemented |
| 7. Management | Local JSON-lines CLI supports create/configure/start/stop/inspect/list/delete/wait/quit, validates names/budgets and isolates workers; [CLI guide](../cli.md) and `cli` test | Met |
| 8. Correctness/isolation | `whp_smoke`, `whp_io`, `whp_lifecycle`, `whp_isolation`, worker-fault and supervisor-death tests, all run against real WHP except labeled policy/fault-injection cases | Met for tested scenarios; no production security claim |
| 9. Performance | [930 raw rows](benchmark-samples.csv), [metadata](benchmark-metadata.json), [validated summary](benchmark-summary.json), [comparison report](benchmark-report.md) with 30 samples and 3 warmups for CPU/startup at 1/2/4/8 plus console; owner-approved limits all pass | Met within reviewed target/workload scope |
| 10. Limitations | [Limitations and future work](../limitations.md), platform caveats, security assumptions, unsupported devices and benchmark fairness limits | Met |

## Success criteria and deliverables

| Required outcome or artifact | Evidence | Assessment |
|---|---|---|
| Coherent hybrid architecture and initialization | Approved design/amendment, [probe](whp-preflight.json), real `whp_setup` and [platform ADRs](../adr/0001-whp.md) | Met |
| Guest startup, execution and shutdown | `whp_smoke`, lifecycle/CLI tests and worker shutdown log | Met |
| CPU and memory path, protected-resource separation | Real arithmetic/benchmark guests, permission exits, live victim and host sentinel test | Met for bounded scenarios |
| Functioning privileged/host communication | WHP ABI exercised by real backend; versioned bounded supervisor-worker pipe protocol tested by `wire`, `workers`, `worker_faults` | Met |
| Repeatable functional and isolation tests | [CTest source registrations](../../cmakelists.txt), [exact command/report](functional-results.md), [raw output](functional-test-output.txt), no hardware skip counted as pass | Met |
| Native baseline comparison | Equal recurrence/iterations/seeds and verified checksums; timing and optimization differences stated in [report](benchmark-report.md) | Met within stated fairness limits |
| Build/setup instructions and working proof of concept | [README](../../readme.md), [build guide](../build-and-test.md), `hybrid_vmm.exe` from fresh Release build and actual WHP guest runs | Met on target |
| Performance results and limitations/future work | Raw/summary/report artifacts and [limitations](../limitations.md) | Met as artifacts |

The problem statement's evaluation areas are covered by lifecycle startup and
shutdown, paired CPU timings, guest commitment and host process memory,
supported-console latency/throughput, 1/2/4/8 worker scaling, test/fault
results, and bounded isolation cases. There is no disk/network metric because
those devices do not exist in this prototype. Separate worker processes use
Windows services but do not confer a new guest privilege level or production
security certification.

## Design and process invariants

| Approved invariant | Current evidence | Assessment |
|---|---|---|
| One partition/vCPU per VM and no simulated success fallback | `Backend` creation/run uses WHP; worker server owns one local `Vm`; real smoke and worker tests pass | Met |
| At most eight reservations, 16 MiB per VM, 128 MiB total and validated GPA layout | `config.cpp`, policy/CLI tests, permission/isolation tests | Met |
| Restrict guest I/O/output and reject unsupported operations | Backend exit checks, quota and negative I/O cases | Met |
| Stop/deadline/cleanup ownership | `Vm` resource lock, cancellation/watchdog, lifecycle races, injected cleanup failures and diagnostics | Met for tested paths |
| Private, bounded, versioned worker protocol with strict parsing | Field-wise wire v2, 4 KiB request/256 KiB reply, output/diagnostic caps, malformed request/reply tests | Met |
| Child assigned to kill-on-close job before resume, inherited-handle allowlist | `worker_transport.cpp`, invalid-launch cleanup, supervisor-only death test | Met on target |
| Failure cannot appear as guest success | Worker fault tests, failed snapshots, benchmark rejects failed run/shutdown, sticky CLI error status | Met for tested cases |
| Eight simultaneously running guests and cross-worker memory separation | Live-loop inspections plus distinct seeds at identical GPAs, live-victim/attacker and host sentinel | Met for tested cases |
| Process/IPC/guest setup/execution/teardown measured separately | [Raw benchmark](benchmark-samples.csv) has worker startup/control/shutdown, WHP setup/teardown and full group wall columns | Met |
| Performance threshold reviewed after baseline | Owner approved the [reported criteria](benchmark-report.md) on 2026-10-24; all eight measured checks pass against the saved summary | Met within stated scope |

The skills guide's architecture approval gate was met twice: the original WHP
design and the process amendment were approved before their respective code
changes. The implementation used research, plan, red/green tests, systematic
debugging, a fresh independent code review and full verification as recorded
in [progress](../implementation-progress.md). The independent review's four
substantive findings led to a live-victim test, observed CPU overlap, preserved
deadline diagnostics and inclusion of process shutdown in cold-start samples.

## Conclusion

All required artifacts, named functional and isolation scenarios, raw
measurements, fair-baseline explanation and approval gates have direct evidence
on the recorded Windows/WHP target. The owner reviewed the measured baseline
and approved the workload-specific performance criteria on 2026-10-24; the
saved summary passes every limit. The prototype meets the problem statement
within its documented freestanding-guest and console-device scope. This is
neither a general-purpose OS launcher nor a production security claim.
