# Skill Usage Guide

## 1. Purpose

This document defines how the selected agent-skill repositories should be used during the development of the **Hybrid Type-1 and Type-2 Hypervisor** project.

The repositories provide general software-engineering workflows. They do not, by themselves, provide hypervisor expertise. Technical decisions about CPU virtualization, memory virtualization, device emulation, privilege levels, and hardware interfaces must be grounded in processor and operating-system documentation, authoritative specifications, and experiments on the target platform.

The goal is to use a small, deliberate set of skills at each stage rather than invoke every installed skill for every task.

## 2. Repository Responsibilities

| Repository | Primary responsibility in this project | Recommended usage |
|---|---|---|
| [mattpocock/skills](https://github.com/mattpocock/skills) | Requirements clarification, domain modelling, architecture, implementation discipline, and code review | Use for turning the project idea into a precise domain model, architecture, specifications, and reviewable implementation tasks. |
| [obra/superpowers](https://github.com/obra/superpowers) | End-to-end engineering workflow, brainstorming, planning, TDD, debugging, and verification | Use as the main workflow guardrail from design through implementation and completion. |
| [addyosmani/agent-skills](https://github.com/addyosmani/agent-skills) | Spec-driven development, research, security, API/interface design, documentation, and delivery | Use to structure engineering phases and ensure decisions are documented, tested, and security-conscious. |
| [juliusbrussee/caveman](https://github.com/juliusbrussee/caveman) | Concise, focused agent behavior and task execution | Use when a task benefits from short, direct execution and reduced unnecessary output. Keep the mode conservative for architecture and security work. |
| [dietrichgebert/ponytail](https://github.com/dietrichgebert/ponytail) | Minimal, complete changes and codebase review/audit | Use to avoid unnecessary complexity and to review changes for scope, duplication, and maintainability. |

## 3. Priority Levels

- **P0 — Core:** Use regularly or at important project gates.
- **P1 — Supporting:** Use when the relevant activity is being performed.
- **P2 — Occasional:** Use for specialized tasks, cleanup, or project milestones.

Skill names below refer to the names used by the respective repositories. Check each repository's current README and installed skill files for exact invocation syntax and availability in your agent environment.

## 4. Skills by Repository and Priority

### 4.1 Matt Pocock — `mattpocock/skills`

| Priority | Skill | When to use it |
|---|---|---|
| P0 | `setup-matt-pocock-skills` | Initial repository setup; run once as directed by the repository. |
| P0 | `grill-with-docs` | Establish shared terminology, clarify assumptions, and create a glossary and architecture decision records (ADRs). |
| P0 | `research` | Investigate virtualization concepts, processor manuals, OS interfaces, and existing implementations before making design claims. |
| P0 | `domain-modeling` | Model VMs, vCPUs, guest memory, devices, host services, and their relationships. |
| P0 | `codebase-design` | Define module boundaries, interfaces, and dependency direction. |
| P0 | `tdd` | Implement behavior through tests and small verified changes. |
| P1 | `to-spec` | Convert requirements and design decisions into an implementable specification. |
| P1 | `to-tickets` | Break specifications into small, dependency-aware tasks. |
| P1 | `implement` | Execute implementation tasks using the repository's implementation workflow. |
| P1 | `diagnosing-bugs` | Investigate failures in guest execution, memory mapping, I/O, or host integration. |
| P1 | `code-review` | Review correctness, maintainability, and risk before merging. |
| P2 | `improve-codebase-architecture` | Periodically survey the codebase for architectural weaknesses. |
| P2 | `wayfinder` | Navigate an unfamiliar or large codebase. |
| P2 | `retro` | Review completed milestones and improve the development process. |

### 4.2 Superpowers — `obra/superpowers`

| Priority | Skill | When to use it |
|---|---|---|
| P0 | `using-superpowers` | Follow the repository's skill-discovery and skill-use rules. |
| P0 | `brainstorming` | Explore architecture options before committing to a design. |
| P0 | `writing-plans` | Produce a concrete implementation plan after the design is approved. |
| P0 | `test-driven-development` | Use red-green-refactor for testable implementation work. |
| P0 | `systematic-debugging` | Investigate failures by gathering evidence and testing hypotheses. |
| P0 | `verification-before-completion` | Run relevant tests and inspect results before claiming work is complete. |
| P1 | `executing-plans` | Carry out an approved implementation plan. |
| P1 | `requesting-code-review` | Request review at meaningful milestones. |
| P1 | `receiving-code-review` | Evaluate review feedback carefully and verify proposed fixes. |
| P1 | `using-git-worktrees` | Isolate parallel or risky work in separate worktrees. |
| P1 | `finishing-a-development-branch` | Validate and close out a completed branch. |
| P2 | `subagent-driven-development` | Delegate independent, well-bounded tasks when parallel work is appropriate. |
| P2 | `dispatching-parallel-agents` | Coordinate parallel research or implementation tasks with explicit interfaces. |
| P2 | `writing-skills` | Create project-specific skills after stable workflows have emerged. |

### 4.3 Addy Osmani — `addyosmani/agent-skills`

| Priority | Skill | When to use it |
|---|---|---|
| P0 | `using-agent-skills` | Understand and select the appropriate skills for each phase. |
| P0 | `spec-driven-development` | Keep implementation tied to explicit requirements and acceptance criteria. |
| P0 | `source-driven-development` | Ground low-level technical decisions in authoritative documentation and source code. |
| P0 | `doubt-driven-development` | Challenge assumptions, especially around privilege boundaries, isolation, and performance. |
| P0 | `incremental-implementation` | Build and validate the prototype in small increments. |
| P0 | `test-driven-development` | Add tests before or alongside implementation. |
| P0 | `debugging-and-error-recovery` | Debug failures and recover from implementation mistakes systematically. |
| P0 | `security-and-hardening` | Review trust boundaries, privilege transitions, input validation, and guest isolation. |
| P0 | `code-review-and-quality` | Review changes for correctness, quality, and maintainability. |
| P1 | `planning-and-task-breakdown` | Turn milestones into manageable tasks. |
| P1 | `api-and-interface-design` | Design stable interfaces between privileged and host-side components. |
| P1 | `documentation-and-adrs` | Record architecture decisions, assumptions, and trade-offs. |
| P1 | `context-engineering` | Keep project context, constraints, and technical references organized for agents. |
| P1 | `code-simplification` | Remove unnecessary abstractions and complexity. |
| P1 | `performance-optimization` | Optimize only after establishing representative measurements. |
| P1 | `observability-and-instrumentation` | Add logs, counters, traces, and diagnostic information. |
| P2 | `git-workflow-and-versioning` | Establish consistent branching, commits, and versioning. |
| P2 | `ci-cd-and-automation` | Automate builds, tests, and static checks where the platform permits. |
| P2 | `deprecation-and-migration` | Manage changes to internal interfaces and project configuration. |
| P2 | `shipping-and-launch` | Prepare a reproducible prototype release and its documentation. |

### 4.4 Julius Brussee — `juliusbrussee/caveman`

| Priority | Skill | When to use it |
|---|---|---|
| P0 | `caveman` | Use for concise, focused execution of routine, well-scoped tasks. |
| P1 | `caveman-review` | Use as a focused review pass when available in the installed repository version. |
| P1 | `caveman-commit` | Use to prepare clear, appropriately scoped commits. |
| P2 | `caveman-compress` | Use to compress or summarize context when appropriate. |
| P2 | `caveman-help` | Use to inspect the repository's available commands and modes. |

**Mode caution:** The `juliusbrussee/caveman` repository has its own mode and skill conventions. Do not assume that mode names or behavior documented in Julius Brussee's separate `skills` repository apply here. Check the current `juliusbrussee/caveman` README and `CLAUDE.md`. Avoid aggressive brevity modes for architecture, security, and low-level debugging tasks where detailed reasoning and evidence are essential.

### 4.5 Ponytail — `dietrichgebert/ponytail`

| Priority | Skill | When to use it |
|---|---|---|
| P0 | `ponytail` | Keep changes minimal and complete; explicitly identify relevant work that remains out of scope. |
| P1 | `ponytail-review` | Review a proposed change for unnecessary complexity and missed requirements. |
| P1 | `ponytail-audit` | Audit a subsystem or milestone for quality and technical risk. |
| P2 | `ponytail-debt` | Identify and prioritize technical debt. |
| P2 | `ponytail-gain` | Look for useful improvements after the core behavior is stable. |
| P2 | `ponytail-help` | Inspect the available Ponytail commands and usage. |

## 5. Recommended Workflow for This Project

| Phase | Main activities | Recommended skill combination | Expected output |
|---|---|---|---|
| 1. Feasibility research | Select target CPU, host OS, virtualization interface, and prototype scope | Matt `research`; Addy `source-driven-development`, `doubt-driven-development`; Superpowers `brainstorming` | Research notes, feasibility assessment, explicit assumptions |
| 2. Domain and architecture | Define VM lifecycle, vCPU, memory, I/O, host services, privilege boundaries | Matt `grill-with-docs`, `domain-modeling`, `codebase-design`; Addy `api-and-interface-design`, `documentation-and-adrs` | Glossary, component diagram, interface definitions, ADRs |
| 3. Specification and planning | Define MVP behavior, acceptance criteria, dependencies, and milestones | Matt `to-spec`, `to-tickets`; Superpowers `writing-plans`; Addy `spec-driven-development`, `planning-and-task-breakdown` | Approved specification and task plan |
| 4. Prototype implementation | Implement one vertical slice at a time | Superpowers `test-driven-development`; Matt `tdd`, `implement`; Addy `incremental-implementation`; Ponytail `ponytail` | Small, tested increments of the prototype |
| 5. Debugging and validation | Diagnose faults, run tests, verify isolation and failure handling | Superpowers `systematic-debugging`, `verification-before-completion`; Matt `diagnosing-bugs`; Addy `debugging-and-error-recovery` | Reproducible test results and resolved defects |
| 6. Security and performance | Review trust boundaries; instrument and benchmark before optimizing | Addy `security-and-hardening`, `observability-and-instrumentation`, `performance-optimization`; Ponytail `ponytail-audit` | Security findings, measurements, prioritized improvements |
| 7. Review and release | Review code, simplify, document, and prepare a reproducible build | Matt `code-review`; Addy `code-review-and-quality`, `documentation-and-adrs`, `shipping-and-launch`; Superpowers `requesting-code-review`, `finishing-a-development-branch` | Reviewed prototype, setup guide, test report, known limitations |

## 6. Project-Specific Skills to Add Later

The five repositories provide general-purpose engineering workflows. Once the architecture and target platform are selected, create project-specific skills for specialist knowledge and repeatable procedures:

| Suggested project skill | Responsibility |
|---|---|
| `virtualization-research` | Research processor virtualization extensions, architecture manuals, and host OS virtualization APIs. |
| `vcpu-lifecycle` | Define and test vCPU creation, guest state, entry/exit, scheduling, and shutdown. |
| `guest-memory-management` | Handle guest physical memory, mappings, address translation, and isolation tests. |
| `device-and-io-virtualization` | Define virtual device models, I/O paths, and host-side device services. |
| `host-hypervisor-bridge` | Specify and test communication between privileged virtualization components and host services. |
| `hypervisor-security-review` | Review privilege boundaries, attack surfaces, guest isolation, and unsafe interfaces. |
| `hypervisor-benchmarking` | Run repeatable CPU, memory, I/O, startup, and scalability benchmarks. |

These skills now exist in [`.agents/skills/`](.agents/skills/), together with a
`hypervisor-workflow-orchestrator` skill that routes between them. They are
project-defined, not skills from the five linked repositories. Their technical
statements were checked against the implementation on 2026-11-03; where a skill
and the code disagree, the code and [ARCHITECTURE.md](ARCHITECTURE.md) are
authoritative. The skills from the five external repositories in section 4 are
not vendored in this repository; install them separately if you use them.

## 7. Usage Rules

1. **Do not invoke every skill on every task.** Select one primary workflow skill and only the supporting skills that add a distinct capability.
2. **Research before implementation.** Low-level virtualization decisions must be supported by processor manuals, operating-system documentation, specifications, or inspected source code.
3. **Get architecture decisions reviewed.** Do not let an agent silently choose a privilege model, memory model, or security boundary.
4. **Use tests as evidence.** A successful build alone does not demonstrate correct virtualization or isolation.
5. **Measure before optimizing.** Record a baseline and use representative workloads before making performance claims.
6. **Keep changes small.** Prefer incremental, reviewable changes over broad rewrites.
7. **Record limitations.** Clearly distinguish implemented behavior from planned behavior and unverified assumptions.
8. **Avoid duplicate workflows.** For example, use either Superpowers TDD or another repository's TDD guidance as the primary process for a particular task; do not mechanically run all overlapping TDD skills.

## 8. Default Skill Stack

For a typical implementation task, use this compact sequence:

1. Superpowers: `using-superpowers` and the relevant workflow skill.
2. Matt Pocock: `research` or `domain-modeling` for design work; `tdd` and `implement` for implementation.
3. Addy Osmani: `source-driven-development` or `security-and-hardening` when the task requires technical evidence or security review.
4. Ponytail: `ponytail` to keep the change minimal.
5. Superpowers: `verification-before-completion` before reporting completion.

For architecture changes, add a design discussion and explicit approval step before implementation. For routine, low-risk changes, keep the workflow lighter.

---

**Guiding principle:** Use the skills to improve the engineering process, not to replace engineering judgment. The hypervisor's correctness, isolation, and performance must be established through sound architecture, authoritative technical sources, and repeatable tests.
