# Atlas documentation

This index lists the key maintained documents by audience and labels their status.
Start with the [project README](../readme.md) for an overview. Atlas's intended
product direction is a GitHub App integration backed by its constrained WHP
guest runtime; its current integration is still in development and not
production-qualified.
Use the [results index](results/README.md) to distinguish current gate status
from preserved historical evidence.

| Label | Meaning |
|---|---|
| **Current** | Describes the implementation or procedure in this revision; kept up to date |
| **Governed** | Owner-approved release document; changes require the release owner |
| **Historical** | A dated record of a decision, plan or observation; not updated to match later code |
| **Evidence** | A dated result tied to a specific commit, executable and host; preserved as recorded |
| **Planned** | Future work; nothing in it is implemented |
| **Owner-gated** | Preparation exists, but the external action is not performed or authorized |

## Understanding Atlas

| Document | Status | Contents |
|---|---|---|
| [README](../readme.md) | Current | What Atlas is, what it supports, quick start, status |
| [Problem statement](../problem_statement.md) | Historical (with current scope note) | The original engineering brief and how Atlas scoped it |
| [Architecture](../architecture.md) | Current | Components, processes, IPC, VM lifecycle, WHP backend, failure handling |
| [Glossary](glossary.md) | Current | Terms used across the documentation |
| [Limitations](limitations.md) | Current | Supported scope, unsupported features, security and measurement limits |
| [Security model](security-model.md) | Current | Trust boundaries, implemented protections, assumptions, residual risks |
| [Security policy](../security.md) | Current | How to report a vulnerability, what is in scope, what the project can do about it |
| [License](../license) | Current | MIT terms covering the source, tests, documentation and tooling |

## Using Atlas

| Document | Status | Contents |
|---|---|---|
| [CLI reference](cli.md) | Current | Commands, defaults, validation, JSON output, exit codes |
| [Diagnostic schema](diagnostic-schema.md) | Current | stderr health and failure records |
| [Guest execution](guest-execution.md) | Current | Built-in payloads, register state, memory map, exits |
| [Recovery runbook](recovery-runbook.md) | Governed | Operator procedures for the six recovery scenarios |
| [Host B qualification](host-b-qualification.md) | Current | Qualifying the second approved host: the instrument, the operator steps and the acceptance criteria |

## Developing Atlas

| Document | Status | Contents |
|---|---|---|
| [Contributing](../contributing.md) | Current | Workflow, standards, pull-request checklist |
| [Build guide](build-and-test.md) | Current | Prerequisites, configuration, build, first run, troubleshooting |
| [Testing guide](testing-guide.md) | Current | Test layers, CTest registry, labels, CI, real-WHP runner, evidence retention |
| [Wire protocol](wire-protocol.md) | Current | Supervisor–worker frame format and validation rules |
| [Benchmarking](benchmarking.md) | Current | Workloads, metrics, statistics and thresholds |
| [Roadmap](roadmap.md) | Future work and release gaps | Remaining work for Atlas's intended GitHub App product direction and runtime |
| [GitHub integration](integrations/github.md) | Intended product direction; implemented for development; private pilot; public deployment unqualified | Architecture, trust model, policy, operations and known limits |
| [GitHub App guide](integrations/github-app.md) | Implemented; private pilot | Registration, authentication and pilot acceptance |
| [GitHub App permissions](integrations/github-app-permissions.md) | Current | Metadata read and Checks write matrix, with exact API operations |
| [GitHub development pilot](integrations/github-development.md) | Executed | Preflight, acceptance matrix, sanitized pilot record and stop conditions |
| [GitHub security](integrations/github-security.md) | Assessment | Integration trust boundaries and residual risks |
| [GitHub validation](integrations/github-validation.md) | Assessment | Scenario-to-test coverage and evidence limits |
| [GitHub Actions action](integrations/github-actions.md) | Evaluation | Whether a custom action is needed; specified only, not implemented |
| [GitHub Actions runner analysis](integrations/github-actions-runner-analysis.md) | Assessment | Models A, B and C; general-purpose runner explicitly rejected |
| [GitHub storage migration](integrations/github-storage.md) | Proposal | GH-7 transactional-store design; not implemented |
| [GitHub proposal](integrations/github-proposal.md) | Proposal | Scope, limits, local evidence and private pilot |
| [GitHub Developer Program](integrations/github-developer-program.md) | Assessment | Program criteria and Atlas applicability |
| [GitHub readiness](integrations/github-developer-program-readiness.md) | Assessment | Evidence and owner actions remaining |
| [GitHub App registration packet](integrations/github-app-registration.md) | Owner-gated worksheet | Public App fields, permissions, credential handling and rollback |
| [GitHub deployment runbook](integrations/github-deployment.md) | Owner-gated runbook | Public host, TLS reverse proxy, supervision, verification and limits |
| [Developer Program application packet](integrations/github-developer-program-application.md) | Owner-gated draft | Criteria mapping, draft answers, evidence index and claims to avoid |
| [GitHub primary-source research](integrations/github-primary-source-research.md) | Assessment | GitHub documentation checked on 2026-11-12 and 2026-11-14 |
| [Operating protocol](../operating_protocol.md) and [skill usage](../skill_usage.md) | Current | Rules for agent-assisted work in this repository |

## Release governance

| Document | Status | Contents |
|---|---|---|
| [Release contract](release-contract.md) | Governed | Scope, host matrix, roles and release gates |
| [Current release gates](release-gate-current.md) | Current | Engineering status of each release gate and the evidence still needed |
| [Risk register](release-risk-register.md) | Governed | Release risks and owners |
| [Go/no-go checklist](release-gate-checklist.md) | Governed | Evidence required for the release decision |
| [Release candidate](release-candidate.md) | Governed | How a candidate is built, frozen and verified |
| [Task ledger](../tasks/todo.md) | Governed | Qualification tasks T1–T12 and their recorded decisions |
| [Project status](project-status.md) | Current summary, with a historical snapshot | Qualification status and where its evidence is |
| [Publication readiness](publication.md) | Owner-gated assessment | Repository visibility routes, publication findings, pre-publication checks and rollback |

## Recovery qualification (T5)

| Document | Status |
|---|---|
| [Tabletop guide](recovery-tabletop.md), [observer guide](recovery-tabletop-observer.md), [worksheet](recovery-tabletop-worksheet.md) | Governed procedure and record |
| [T5 operator clearance guide](archive/t5-operator-clearance-guide.md) | Historical (archived) |

## Design history

| Document | Status |
|---|---|
| [Approved design](architecture-design.md), [process amendment](architecture-process-amendment.md) | Historical; superseded in detail by the [architecture](../architecture.md) |
| [ADR 0001: WHP](adr/0001-whp.md), [ADR 0002: worker processes](adr/0002-worker-processes.md) | Historical decisions |
| [Platform feasibility research](research/platform-feasibility.md) | Historical |
| [Implementation progress](implementation-progress.md), [implementation plans](archive/plans/), [project plan](../tasks/plan.md) | Historical |
| [Day 2 boundary review](archive/day-2-boundary-review.md), [T7 fuzz plan](archive/day-5-t7-fuzz-plan.md), [T8 host B intake](day-5-t8-host-b-intake.md), [T10 reference-host plan](day-6-t10-reference-host-plan.md) | Historical plans and reviews |
| [10-day stress series](stress-testing-10-day-series.md) | Current (tooling live, Day 10 soak not run) | The implemented 10-stage stress campaign in `tools/stress/`; its quick campaign passes, its 24-hour stage has not run |
| [Archive](archive/) | Historical |

## Evidence

[`results/`](results/) holds dated qualification and test evidence: candidate
records, logs, benchmark data, soak data, tabletop records and reviews. Each file
applies only to its stated commit, executable and host. Do not edit, reformat or
delete these files; record new results in new files.

| Record | Status | Contents |
|---|---|---|
| [Final audit, 2026-11-12](results/final-release-audit-2026-11-12.md) | Evidence (2026-11-12 tree) | Five-pass audit of that day's source: findings, fixes with regression tests, accelerated stress results, item-by-item qualification classification |
| [Documentation audit, 2026-11-12](results/documentation-audit-2026-11-12.md) | Evidence (2026-11-12 tree) | Documentation and repository-presentation audit: cross-reference results, claims audit, GitHub metadata, owner decisions |
| [Host B kit validation, 2026-11-12](results/host-b-kit-validation-2026-11-12/) | Evidence (instrument validation) | The host B qualification instrument run end to end on host A: verdict, host metadata, toolchain, WHP probe, full suite and focused results. It validates the instrument, not host B |
| [Go/no-go decision record](results/day-7-t11-release-decision.md) | Evidence (owner decision) | The signed Day 7 NO-GO decision and the open remediations |
| [Benchmark report](results/day-6-t10-host-a-benchmark-report.md) | Evidence (frozen candidate) | 30-sample measurements on the frozen candidate, including two failed performance gates |
| [Soak report](results/day-6-t9-soak-report.md) | Evidence (frozen candidate) | The candidate-bound soak run; its analyzer records the unmet 24-hour gate |
| [Project debugging audit](results/project-debug-audit.md) | Evidence (running record) | Confirmed defects, their fixes and their verification, across the project's life |
