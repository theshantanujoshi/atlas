# Project requirements and evidence ledger

Historical snapshot dated 2026-10-24. Later task and test status is in
[the task tracker](../tasks/todo.md) and [the debugging audit](results/project-debug-audit.md).
Source requirements: [problem statement](../PROBLEM_STATEMENT.md)
and [skill usage guide](../SKILL_USAGE.md).

## Current state

The workspace began with only the two source documents. It is now a Git
repository with an approved design, implementation plan,
working C++ WHP backend, lifecycle, process-per-VM supervisor and CLI. Actual
arithmetic, memory, I/O and benchmark guests execute. The approved
[process amendment](architecture-process-amendment.md) resolved the tested WHP
same-process mapping constraint. The current full Release CTest passes 13/13 on
the recorded WHP host; the retained 2026-10-24 raw log is the earlier 12/12 run.
30-sample benchmarks and a native baseline are recorded. The owner approved the
workload-specific performance criteria after baseline review; the measured
results pass every criterion. The [final acceptance audit](results/acceptance-audit.md)
records direct evidence and scope limits for each requirement.

The full goal includes a real virtualization proof of concept. A simulation,
mock backend, successful compilation, or documentation alone cannot satisfy it.
Platform selection must explicitly distinguish reuse of an existing privileged
hypervisor from implementation of a new privileged hypervisor.

## Observed environment

Environment observations and the explicitly requested local feasibility probe:

| Observation | Evidence | Limit |
|---|---|---|
| Windows x64 | .NET RuntimeInformation reports `Microsoft Windows 10.0.26300` and `X64` | Does not establish CPU virtualization support or Windows edition |
| WHP DLL exists | `Test-Path "$env:WINDIR/System32/WinHvPlatform.dll"` returns True | Does not establish hypervisor availability or successful partition creation |
| Hardware inventory now available with full access | AMD Ryzen 5 5600H, 6 cores/12 logical processors; firmware virtualization enabled; HP Victus host | WMI reports SLAT false despite successful WHP execution; do not treat that flag as the execution gate; physical/nested status remains unverified |
| WSL status unavailable | `wsl.exe --status` returns `Wsl/EnumerateDistros/Service/E_ACCESSDENIED` | Does not establish that a Linux/KVM target is absent |
| Build Tools installed after full access was enabled | Winget exit 0; MSVC 19.44.35229, CMake 3.31.6-msvc6, SDK 10.0.26100.0, WHP header/import library; successful Release builds | Regular terminal PATH may need Developer PowerShell; see build instructions |
| Python PATH launcher is broken | A historical capability-query attempt exited with `No pyvenv.cfg file`; direct `D:/python.exe` runs the benchmark summarizer | Python launcher failure no longer blocks reporting |
| WHP reports a hypervisor present | P/Invoke and C++ capability queries succeed | Not itself isolation evidence |
| WHP partition and vCPU setup succeed | [Raw preflight](results/whp-preflight.json): create, configure, setup, create vCPU, delete vCPU and delete partition all return S_OK | Feasibility probe only; no guest instructions or C++ backend were tested |
| Actual guest execution succeeds | whp_smoke computes 42, emits `*`, halts; I/O/lifecycle/CLI/worker tests pass | Scoped target result, not OS boot support |
| Mapping permissions and cross-worker scenarios succeed | Code-write, data-execute, unmapped-read/write exits; live victim/attacker, host sentinel, 1/2/4/8 workers, eight overlapping loops | Does not establish production security across all guest programs |
| Baseline benchmark completed | [930 raw samples](results/benchmark-samples.csv), [summary](results/benchmark-summary.json) and [report](results/benchmark-report.md) | Reviewed criteria pass on the recorded target; no platform-wide claim |

Do not enable Windows features, alter boot settings, or assume nested
virtualization support from these observations. A target-machine capability
probe established partition/vCPU creation, and subsequent C++ hardware tests
executed real guests. The recorded isolation and performance results apply to
the selected scenarios and hardware only.

The read-only capability query follows Microsoft's
[WHvGetCapability contract](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
where capability code 0 is `WHvCapabilityCodeHypervisorPresent`. The failed
Python attempt was superseded by the successful PowerShell query; it did not
require changing any Windows feature or boot configuration.

## Objective coverage

Implementation and guest-runtime evidence are recorded. Platform research
is available in [the feasibility note](research/platform-feasibility.md), and
[the detailed design](architecture-design.md) was explicitly approved. A separate builder
review found no consequential unanswered planning questions; that review does
not establish runtime correctness or replace owner approval.

| Problem statement objective | Evidence required |
|---|---|
| 1. Research architectures | Primary-source research comparing credible platforms, host interfaces, constraints, and feasibility; initial notes in `research/platform-feasibility.md` |
| 2. Define architecture | Approved [design](architecture-design.md) contains component/trust-boundary diagram, privilege model and module/interface contracts; [glossary](glossary.md) and [accepted ADR](adr/0001-whp.md) record terminology and ownership; implementation must still conform |
| 3. Minimum viable prototype | Real backend initialization and repeatable create/start/execute/stop/destroy guest test on the chosen target |
| 4. CPU virtualization | Documented register initialization, guest entry/exit handling, execution ownership/scheduling, bounded stop and failure recovery, observed guest result |
| 5. Memory virtualization | Documented allocations and GPA mappings, permissions, translation responsibilities, cleanup, access-failure and cross-guest tests |
| 6. Device and I/O | Defined host service boundary and implemented I/O experiment; storage and network strategy with unsupported devices explicitly recorded |
| 7. Management | Documented create/configure/start/stop/inspect interface with lifecycle and invalid-transition tests |
| 8. Correctness and isolation | Executed guest workloads, unmapped/protected access tests, distinct per-guest memory tests, malformed I/O tests, cleanup/failure tests; explicit limits on security conclusions |
| 9. Performance | Raw repeatable startup, CPU, memory and supported I/O measurements; VM-count experiment where supported; equivalent baseline workload and environment |
| 10. Limitations | Supported platform matrix, security assumptions, unsupported behavior, measured trade-offs, risks, and future work |

## Success criteria and deliverables

| Requirement | Completion evidence |
|---|---|
| Technically coherent hybrid architecture | Approved design explaining which layer owns hardware virtualization and which host services the project implements |
| Virtualization initialization | Recorded capability checks and successful backend initialization on the named target |
| At least one guest lifecycle | Automated real-hardware run with guest output, normal shutdown, bounded forced stop, and resource cleanup |
| CPU and memory path | Implementation, authoritative interface references, positive and negative execution tests |
| Guest and protected-host separation | Tested mapping/permission boundaries and cross-VM scenarios; no claim of production security |
| Privileged/host communication | Functioning documented OS interface or custom protocol, ownership/error contract and tests |
| Repeatable tests and measurements | Exact commands, target environment, raw results, failure/skip semantics and repeat runs |
| Fair baseline comparison | Equivalent guest/native work and documented timing boundaries, repetitions and differences; any infeasibility justified explicitly |
| Architecture documentation | Design, interfaces, decisions and diagrams |
| Working proof of concept | Executable code with a real backend, not only policy logic or mocks |
| Build/setup instructions | Reproducible toolchain and target requirements, commands, expected output and troubleshooting |
| Functional/isolation tests | Source tests plus recorded execution results on the target |
| Performance results | Raw measurements and a report distinguishing observed data from proposed experiments |
| Limitations/risks/future work | Maintained document reflecting what was actually implemented and tested |

Metric coverage must follow the problem statement's evaluation table: lifecycle,
CPU, memory, implemented I/O, scalability, reliability and security. Unsupported
metrics must be identified as unsupported rather than reported as passing or zero.

## Next action

The owner selected and approved a Windows Hypervisor Platform VMM and then
approved the process-per-VM amendment. The full implementation, raw functional
results and benchmarks now support the final [acceptance audit](results/acceptance-audit.md).
The owner reviewed and approved the concrete workload-specific performance
criteria in the [benchmark report](results/benchmark-report.md) after final
verification and code review. All saved measurements satisfy those criteria.
