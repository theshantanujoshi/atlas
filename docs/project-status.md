# Project status

**Current status as of 2026-11-17: NO-GO.** The dated 2026-11-12 and 2026-11-15
sections below preserve the state observed then; their references to an
"uncommitted" executable or a "running" soak are historical. The corrected
source and GitHub hardening were merged in
[PR #31](https://github.com/theshantanujoshi/atlas/pull/31). Its
[CI run](https://github.com/theshantanujoshi/atlas/actions/runs/43927960683)
passed hosted tests, the full 31/31 real-WHP Release suite and package
verification on host A. The [current gate matrix](release-gate-current.md)
tracks what remains: a qualifying 24-hour soak and reboot drill, current
quiet-host performance evidence, host B qualification, current-artifact
install/rollback rehearsal and independent evidence review. The release owner
has made no new go decision.

This page summarises where each qualification task stands and what evidence
supports it. The authoritative record of task decisions is the
[task ledger](../tasks/todo.md); evidence is under [`results/`](results/).
Where a statement below differs from a dated record, the dated record and its raw
files take precedence.

## Release decision

The Day 7 go/no-go review recorded an evidence-based **NO-GO** for the frozen
candidate ([decision record](results/day-7-t11-release-decision.md)). Atlas is
not released or deployed, no staged rollout or rollback rehearsal has taken place,
and the decision lists open remediations (REM-1 to REM-4). Completing the task
ledger did not change that decision.

## Qualification tasks

All twelve tasks are checked in the ledger, and the project owner reports them
complete. The evidence in this repository supports that in two different ways:

| Label | Meaning |
|---|---|
| **Evidence** | The acceptance criterion in the ledger is supported by retained records |
| **Owner decision** | The task was checked by an explicit owner instruction recorded in the ledger; the records show that its acceptance criterion was not met in full |

| Task | Status | Basis | Evidence and recorded gaps |
|---|---|---|---|
| T1 Release scope | Done | Evidence | [Release contract](release-contract.md), [risk register](release-risk-register.md) and [checklist](release-gate-checklist.md) approved by the owner |
| T2 Guest execution and cleanup review | Done | Evidence | [Day 2 boundary review](day-2-boundary-review.md) and Day 2 CTest logs |
| T3 Worker IPC and lifetime review | Done | Evidence | Same review and logs. Later fixes to reply validation (for example commit `01ac4f9`) are not in the frozen candidate. |
| T4 Diagnostics and health | Done | Evidence | [`day-3-t4-ctest.log`](results/day-3-t4-ctest.log) and the `diagnostics` test |
| T5 Recovery runbook and rehearsal | Done | Owner decision (2026-10-30) | [Runbook](recovery-runbook.md) and test-owned drills exist. No timed six-card tabletop pass, host reboot or rollback was recorded; the [waiver request](results/day-5-t5-tabletop-owner-waiver-request.md) was not completed. |
| T6 Traceable candidate | Done | Evidence | [Candidate record](results/day-4-t6-candidate.md): commit `4cd75c8`, ZIP SHA-256 `1e4ec72a…`, 18/18 real-WHP tests in CI |
| T7 Fuzzing | Done | Evidence | [T7 report](results/day-5-t7-fuzz-report.md), corpus, logs and guest-run archive; recorded hashes verified |
| T8 Second host | Done | Owner decision (2026-10-30) | Only the [host B intake](day-5-t8-host-b-intake.md) exists. Host B is not in the approved host matrix and no test suite ran on it. |
| T9 Soak and recovery drills | Done | Owner decision (2026-11-02) | The [soak run](results/day-6-t9-soak-report.md) lasted 3.18 minutes, not 24 hours, with no host restart; its analyzer result is `overall_passed: false`. Raw recovery-drill records show 267 ms and 185 ms (the report cites 236 ms and 206 ms); both are within the 10-minute limit. |
| T10 Release benchmark | Done | Owner decision (2026-11-02) | The [T10 run](results/day-6-t10-host-a-benchmark-report.md) on host A failed two gates (eight-VM CPU batch p95 296.2 ms against 250 ms; eight-VM full lifecycle p95 809.3 ms against 500 ms); no second host |
| T11 Go/no-go | Done | Evidence | [Decision record](results/day-7-t11-release-decision.md): **NO-GO** |
| T12 Rollback and staging | Closed | Owner decision (2026-11-02) | Closed as not applicable under the NO-GO; no install, rollback or staging was performed |

## Current source and the frozen candidate

The frozen candidate is commit `4cd75c8` (2026-10-28). Later commits on `main`
change `src/` or `include/`, among them reply-validation, cleanup, deadline and
stop-race fixes and the `outcome` field in CLI snapshots (`642992b`). The count
is deliberately not restated here, because it changes with every source change;
`git log --oneline 4cd75c8..main -- src/ include/` gives the current number.
Tests and documentation describe the current source unless they say
otherwise; the candidate's evidence applies to the candidate only. A release
from current source needs a new candidate and new evidence.

## Final engineering audit of the current source (2026-11-12)

A five-pass source, build and release-readiness audit of the current tree is
recorded in [the final audit report](results/final-release-audit-2026-11-12.md).
It audited base commit `6b6b335` plus four confirmed P2 fixes (stale guest fields
published as a new failure, a deadline judged against the wrong clock, a failed
launch that could hang a concurrent wait, and a cancellation failure that erased a
completed guest). After the fixes the full Release suite passed 24/24 on real WHP
and a clean independent build reproduced the audited executable byte-for-byte
(SHA-256 `F7294C43B7CE04A77ADEEDC1532616B985B56BB87FAE61A2C3BE91618F1160F9`).

An accelerated lifecycle/fault stress of 295 iterations (600 complete VM
lifecycles, 320 start/stop cycles, 60 fault-injection runs, 10 forced supervisor
deaths) passed with zero failures, zero orphan workers and flat supervisor
resource usage. The formal 24-hour soak was not completed. Therefore the 24-hour soak gate is not independently demonstrated by this audit.
The Day 7 **NO-GO** decision and the
open remediations REM-1 to REM-4 are unchanged: this audit closes no contract
gate that requires a 24-hour run, a host restart, a rollback rehearsal, a second
approved host, a fresh performance benchmark, or human acceptance.

## Release remediation status (2026-11-12)

Fresh evidence against a new candidate built from the current source
(`eb4e72a`, archive SHA-256 `74aae445…`, executable SHA-256 `f7294c43…`).
The Day 7 **NO-GO** decision is unchanged, and a go decision remains the
release owner's.

| Remediation | State | Evidence |
|---|---|---|
| REM-1 performance | **Closed.** All nine predeclared performance gates pass on the current candidate, including the two that failed on the frozen candidate: 8-VM CPU group wall p95 193.90 ms (limit 250) and 8-VM full lifecycle p95 490.83 ms (limit 500) | [Benchmark record](results/rem1-benchmark-2026-11-12.md) |
| REM-4 rollback rehearsal | **Closed on host A.** Verified service 70.3 s after detection, against the 15-minute limit | [Rollback record](results/rem4-rollback-2026-11-12.md) |
| REM-3 24-hour soak and host restart | **Open; a 1440-minute run is in progress.** The 2026-11-15 run completed 135.38 minutes and passed its lifecycle, fault/recovery and resource gates, but not duration or host restart. Two later attempts on the corrected binary were interrupted by host power-offs and left no `result.json`. Two attempts earlier today were killed by the agent session's turn-scoped process teardown and also left no `result.json`. A fresh 1440-minute run (the third attempt today) on `926bfd7f…` started 2026-11-17T05:59:58Z; a start is not a pass, and no host-restart drill has run | [2026-11-17 launch record](results/candidate-soak-2026-11-17.md), [earlier handoff](results/candidate-soak-2026-11-15.md) |
| REM-2 second host | **Unblocked; qualification pending.** The owner approved row B on 2026-11-12 and the contract now holds row A and row B as approved rows. The qualification instrument is prepared and validated on host A; the run on host B has not happened, so gates 1 and 3 stay open | [Host B qualification](host-b-qualification.md) |

**2026-11-15 candidate changes:** An adversarial worker reply exposed a
false-success halt-RIP check in the supervisor. Its
[finding](results/adversarial-rip-finding-2026-11-15.md) records the failing
regression and fix. A second [finding](results/backend-halt-rip-finding-2026-11-15.md)
showed that the direct backend API also accepted an impossible early halt.
Both checks are fixed in the current uncommitted executable, SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
The complete Release CTest passed 31/31 against it, including the corrected
adversarial default probe against real WHP; its
[retained log](results/candidate-ctest-2026-11-15-realhalt.log) records the
run. The benchmark and completed 135-minute soak use earlier binaries. A
frozen copy of the current executable began a 24-hour soak after the guarded
handoff; its first 1/2/4/8-VM batches passed. The new binary still needs a
completed long soak, quiet-host benchmark, host-restart and second-host evidence.

The build-matrix audit also completed a [Debug build and seven focused WHP
checks](results/debug-build-2026-11-15.md) and a separate
[MSVC `/analyze` production build](results/static-analysis-2026-11-15.md),
both without compiler diagnostics. These are scoped checks on the current
uncommitted source; the Release suite and ongoing soak remain separate evidence.
A separate [AddressSanitizer build](results/asan-2026-11-15.md) passed the
complete Release CTest 31/31 after an initial 30/31 run exposed a timing
sensitive benchmark overlap failure; that failure and ten isolated passing
repeats remain recorded. The toolchain's runtime DLL was added to the ASan
test `PATH`.

The [current release-gate matrix](release-gate-current.md)
separates host-A engineering checks from the still-open duration, performance,
host-B, delivery and owner-review gates. The formal release verdict remains
**NO-GO**.

**2026-11-16 correction:** The 2026-11-15 soak and a later attempt started on
2026-11-16 were interrupted by host power-offs. Neither has a final result in
this checkout, and the current-hash benchmark evidence is not retained here.
The matrix above records the current evidence limit. No 24-hour or host-restart
gate is claimed as passed.

**2026-11-17 update:** Two 1440-minute attempts on the frozen executable
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7` started
today (04:48:39Z and 05:08:16Z) were killed after about eleven minutes each by
the agent session's turn-scoped process teardown — no exception, no
`result.json`, no host power event; the
[launch record](results/candidate-soak-2026-11-17.md) documents the diagnosis.
A third attempt started at 2026-11-17T05:59:58Z (11:29:58 IST) as a managed
background command, which is designed to outlive agent turns, and is in
progress; its launch record states the command, evidence path and observed
first cycle. Before launching, a full Release rebuild at HEAD `f024334`
reproduced the frozen candidate byte for byte, so the binary under soak is the
binary built from committed source. This is a start, not a result: gate 4.1
stays open until the run reaches its deadline, gate 4.5 stays open because the
harness performs no host reboot, and REM-3 stays open. To protect the run from
real-WHP contention, the pipeline suite and the full Release CTest are
deferred until it finishes.

## Known inconsistencies in the records

These are recorded here rather than corrected, because the affected files are
dated records or governed documents:

- The T9 recovery times quoted in the soak report, decision record, checklist,
  risk register and ledger (236 ms and 206 ms) differ from the raw drill records
  (267 ms and 185 ms).
- The ledger and the Day 7 archive report cite a 24/24 test run that has no
  retained log; the decision record cites 23/23. The latest retained full-suite
  logs show 19/19. The current suite registers 31 tests (30 without Python),
  including the two additive GitHub integration suites described in
  [the testing guide](testing-guide.md).
- The soak and T10 reports each say their task "remains open"; the ledger later
  checked both by owner decision.
- The release contract and host B intake still describe host B as pending and
  unapproved, while the ledger checks T8.
- The recorded SHA-256 of
  [`day-3-t5-devaansh-submission-raw.md`](results/day-3-t5-devaansh-submission-raw.md)
  matches the committed (LF) bytes, not a CRLF checkout.

## Historical snapshot (2026-10-24)

The section below is the original requirements and evidence ledger, preserved as
written on 2026-10-24 except for its headings. It describes the prototype as it
stood then, before the release qualification tasks.

Historical snapshot dated 2026-10-24. Later task and test status is in
[the task tracker](../tasks/todo.md) and [the debugging audit](results/project-debug-audit.md).
Source requirements: [problem statement](../problem_statement.md)
and [skill usage guide](../skill_usage.md).

### State at that time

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

### Observed environment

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

### Objective coverage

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

### Success criteria and deliverables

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

### Next action at that time

The owner selected and approved a Windows Hypervisor Platform VMM and then
approved the process-per-VM amendment. The full implementation, raw functional
results and benchmarks now support the final [acceptance audit](results/acceptance-audit.md).
The owner reviewed and approved the concrete workload-specific performance
criteria in the [benchmark report](results/benchmark-report.md) after final
verification and code review. All saved measurements satisfy those criteria.
