# Project requirements and evidence ledger

Date: 2026-10-24. Source requirements: [problem statement](../PROBLEM_STATEMENT.md)
and [skill usage guide](../SKILL_USAGE.md).

## Current state

The workspace began with only the two source documents. It is now a Git
repository on `feature/whp-vmm` with an approved design, implementation plan,
initial CMake/configuration-test scaffold and a working local WHP feasibility
probe. No C++ implementation tests or guest execution have run. Benchmark
results are absent. This ledger does not certify prototype completion.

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
| Hardware inventory unavailable through CIM | OS, processor, and computer-system queries return Access denied | CPU vendor, firmware settings, and hypervisor presence remain unknown |
| WSL status unavailable | `wsl.exe --status` returns `Wsl/EnumerateDistros/Service/E_ACCESSDENIED` | Does not establish that a Linux/KVM target is absent |
| Native compiler tools not found on PATH | `Get-Command cl.exe,clang.exe,gcc.exe,cmake.exe,ninja.exe` finds none | Tools may exist outside PATH |
| Standard MSVC/SDK discovery incomplete | Visual Studio Installer `vswhere.exe -products '*' -format json -utf8` returns `[]`; default Windows Kits/10/Include path is absent | No usable native toolchain has been established; this is not an exhaustive filesystem search |
| Python launcher cannot run | Capability-query attempt exits with `No pyvenv.cfg file` | No WHP capability result was obtained |
| WHP reports a hypervisor present | PowerShell P/Invoke capability query succeeds | Guest execution and isolation remain untested |
| WHP partition and vCPU setup succeed | [Raw preflight](results/whp-preflight.json): create, configure, setup, create vCPU, delete vCPU and delete partition all return S_OK | Feasibility probe only; no guest instructions or C++ backend were tested |
| Tool installation not established | Latest vswhere returns `[]`, no compiler/CMake or SDK Include directory, no running installer found | No live installation handle to wait on; system installation still requires external action |

Do not enable Windows features, alter boot settings, or assume nested
virtualization support from these observations. A target-machine capability
probe has established partition/vCPU creation; a successful real guest run is
still required.

The read-only capability query follows Microsoft's
[WHvGetCapability contract](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability),
where capability code 0 is `WHvCapabilityCodeHypervisorPresent`. The failed
Python attempt was superseded by the successful PowerShell query; it did not
require changing any Windows feature or boot configuration.

## Objective coverage

Implementation and guest-runtime evidence remain pending. Platform research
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

The owner selected a Windows Hypervisor Platform VMM on 2026-10-24, accepting
reuse of Microsoft's existing privileged hypervisor as the platform direction.
The approved implementation is specified in [the detailed design](architecture-design.md).

The architecture approval gate required by `SKILL_USAGE.md` section 8 is met.
The next dependency is a usable C++ Build Tools/CMake/Windows SDK installation.
The owner authorized CLI installation, but the sandbox could not launch winget
and the elevated retry was automatically rejected by session policy. The exact
command and setup requirements are in [build instructions](build-and-test.md).
After installation, observe the compiled policy-test failure, implement policy,
then proceed through the approved [plan](superpowers/plans/2026-10-24-whp-vmm.md).
