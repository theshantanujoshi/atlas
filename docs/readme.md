# Atlas documentation

Index of Atlas documentation organized by reader goal (Diátaxis), integration
guides, release governance, immutable evidence, and historical archives. Start
with the [project README](../readme.md) for an overview.

Atlas's intended product direction is a GitHub App integration backed by its
constrained WHP guest runtime; its current integration remains a development
implementation, and the overall release decision remains **NO-GO** as of
2026-11-23.

| Label | Meaning |
|---|---|
| **Current** | Matches the implementation and tooling in this tree |
| **Governed** | Owner-approved release document; changes require the release owner |
| **Historical** | Dated record of an earlier decision, plan, or design; preserved for provenance |
| **Evidence** | Dated result bound to a specific commit, executable, and host; never edited |
| **Planned / Owner-gated** | Future work or external owner actions; not implemented or deployed |

## Learning and quick start

- [Project README](../readme.md) — Current: overview, product direction, quick start, status, and scope boundaries
- [Development setup and build guide](build-and-test.md) — Current: toolchain installation, WHP probe, CMake build, and first run
- [Problem statement](../problem_statement.md) — Historical brief with current scope and product-direction summary

## How-to guides

| Document | Status | Goal |
|---|---|---|
| [Development setup and build guide](build-and-test.md) | Current | Install MSVC/SDK/pwsh, verify WHP, build Release, run first VM |
| [Testing guide](testing-guide.md) | Current | Run `policy`, `hardware`, single CTests, CI workflows, and manual verification tools |
| [Benchmarking methodology](benchmarking.md) | Current | Run `hybrid_benchmark.exe`, summarize CSVs, and interpret thresholds |
| [10-day stress suite](stress-testing-10-day-series.md) | Current | Run `tools/stress/` quick and standard stress stages and inspect evidence |
| [Host B qualification](host-b-qualification.md) | Current | Assemble and execute the second-host qualification kit ([kit README](../tools/host-b-qualification-readme.md)) |
| [Recovery runbook](recovery-runbook.md) | Governed | Operator procedures for the six recovery cards and common return-to-service gate |
| [GitHub App registration & deployment](integrations/github-deployment.md) | Owner-gated | Public App registration worksheet, TLS reverse proxy, supervision, compaction, and rollback |

## Technical reference

| Document | Status | Contents |
|---|---|---|
| [CLI reference](cli.md) | Current | `hybrid_vmm.exe` invocation, commands, validation rules, JSON stdout fields, exit codes |
| [Diagnostic schema](diagnostic-schema.md) | Current | Bounded stderr JSON-lines health and failure records |
| [Guest execution and memory path](guest-execution.md) | Current | GPA layout, initial CPU registers, 16 built-in payloads, exit policy |
| [Wire protocol](wire-protocol.md) | Current | Supervisor–worker binary protocol v3 frames, commands, reply validation |
| [Glossary](glossary.md) | Current | Shared terminology across VMM, lifecycle, testing, and GitHub integration |
| [Testing guide (CTest registry)](testing-guide.md#test-registry) | Current | All 38 registered CTests, labels, timeouts, and commands |
| [GitHub integration validation](integrations/github-validation.md) | Current | `137`-case unit / `38`-case pipeline scenario map, local recovery and ingress regressions, and 2026-11-13 private pilot record |

## Architecture and explanation

| Document | Status | Contents |
|---|---|---|
| [Atlas architecture](../architecture.md) | Current | Components, supervisor/worker lifecycles, IPC, WHP backend, cancellation, cleanup, diagnostics |
| [Security model](security-model.md) | Current | Core trust boundaries, implemented protections, assumptions, residual risks |
| [Scope, limitations and future work](limitations.md) | Current | Supported scope, non-goals, security/platform/measurement limits |
| [Roadmap](roadmap.md) | Planned | Remaining runtime and GitHub integration milestones and open questions |
| [GitHub integration architecture](integrations/github.md) | Current (dev) | Design rule, named-pipe transport, webhook ingress, permissions, policy, 16-state job machine, config reference |
| [GitHub integration security](integrations/github-security.md) | Assessment | Integration threat boundaries, hardened controls, and open risks (`F6`, `F13`) |
| [GitHub storage migration](integrations/github-storage.md) | Proposal | GH-7 SQLite store proposal and offline journal inspection/compaction |
| [GitHub Developer Program & Actions](integrations/github-program-and-actions.md) | Assessment | Program readiness packet, why Actions runners are rejected, and primary-source notes |

## Release governance and status

| Document | Status | Contents |
|---|---|---|
| [Project status](project-status.md) | Current | High-level status summary (**NO-GO**), runtime state, and open blockers |
| [Current release gates](release-gate-current.md) | Current | Engineering status of Gates 1–7 and environmentally blocked items |
| [Release contract](release-contract.md) | Governed | Revision 0.2 scope, approved host matrix (Rows A and B), roles, measurable gates |
| [Go/no-go checklist](release-gate-checklist.md) | Governed | Historical Day 7 checklist and dated remediation updates |
| [Risk register](release-risk-register.md) | Governed | Release risks R1–R10 and remediation disposition |
| [Release candidate](release-candidate.md) | Governed | Clean rebuild, packaging (`package-release.ps1`), and verification (`verify-release-package.ps1`) |
| [Publication readiness](publication.md) | Owner-gated | Public routes A/B/C, publication scanner findings (`tools/publication-accepted-findings.txt`), rollback |
| [Task ledger](../tasks/todo.md) | Governed | Qualification tasks T1–T12, RC-1–RC-8, REM-1–REM-4, GH-1–GH-7 |
| [Recovery tabletop](recovery-tabletop.md), [observer guide](recovery-tabletop-observer.md), [worksheet](recovery-tabletop-worksheet.md) | Governed | T5 operator tabletop procedure, scoring guide, and recorded human answers |

## Contributor and agent policy

- [Contributing](../contributing.md) — Workflow, library boundaries, C++20 standards, evidence rules, PR checklist
- [Security policy](../security.md) — Vulnerability reporting scope and expectations
- [Agent guidelines](../AGENTS.md) — Concise repository instructions, verified commands, and agent rules
- [MIT License](../license) — License terms

## Dated evidence (`docs/results/`)

[`results/`](results/README.md) holds dated logs, reports, raw captures, and hashes bound to specific commits and executables. **Never edit, reformat, or delete files in `docs/results/`.**

| Key record | Scope |
|---|---|
| [Evidence index](results/README.md) | Full provenance rules and primary records |
| [2026-11-18 campaign report](results/final-report-2026-11-18.md) | Full-system adversarial & soak campaign report (§1–§24) |
| [2026-11-12 final audit](results/final-release-audit-2026-11-12.md) | Five-pass engineering audit, fixes, and accelerated stress record |
| [2026-11-12 documentation audit](results/documentation-audit-2026-11-12.md) | Baseline repository presentation and link-check audit |
| [Day 7 release decision](results/day-7-t11-release-decision.md) | Formal signed **NO-GO** decision for frozen candidate `4cd75c8` |
| [Attempt 3 soak outcome (2026-11-18)](results/candidate-soak-attempt3-outcome-2026-11-18.md) | 18 h 55 min 29 s attempt ended on host power loss; owner decision deferring local soak |
| [Benchmark report](results/day-6-t10-host-a-benchmark-report.md) & [Soak report](results/day-6-t9-soak-report.md) | Frozen-candidate measurements and gate outcomes |
| [Host B kit validation (2026-11-12)](results/host-b-kit-validation-2026-11-12/) | Instrument self-validation on Host A (not Host B qualification) |
| [Project debugging audit](results/project-debug-audit.md) | Running log of confirmed defects, fixes, and regressions |

## Historical records and archive

- [Approved design](architecture-design.md), [process amendment](architecture-process-amendment.md), [ADR 0001](adr/0001-whp.md), [ADR 0002](adr/0002-worker-processes.md), [platform feasibility](research/platform-feasibility.md) — Early design rationale (superseded in detail by [architecture](../architecture.md))
- [Implementation progress](implementation-progress.md), [project plan](../tasks/plan.md), [Host B intake](day-5-t8-host-b-intake.md), [T10 host plan](day-6-t10-reference-host-plan.md) — Historical planning and intake records
- [Archive](archive/) — Superseded campaign briefs (`goal.md`, `objective.md`), Day 2/5 plans, `2026-10-24` implementation plans, archived Day 7/T5 notes, and superseded GitHub integration notes (`docs/archive/integrations/`)
