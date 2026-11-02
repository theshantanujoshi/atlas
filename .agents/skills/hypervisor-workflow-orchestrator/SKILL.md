---
name: hypervisor-workflow-orchestrator
description: >-
  Orchestrate and route engineering workflows across all 13 skill domains for the Atlas
  hypervisor project, combining general software engineering discipline with low-level WHP virtualization.
---

# Atlas Hypervisor Master Workflow Orchestrator

Use this skill to navigate, select, and orchestrate engineering procedures across the 13 skill domains established for the Atlas virtual-machine monitor project.

## The 13 Skill Domains Architecture

```text
+-----------------------------------------------------------------------------------+
|                        1. Skill Discovery & Workflow Management                   |
+-----------------------------------------------------------------------------------+
        |                                                              |
        v                                                              v
+-------------------------------+                     +---------------------------------+
| 2. Research & Investigation   |                     | 4. Planning & Task Management   |
| - virtualization-research     |                     | - spec-driven-development       |
| - source-driven-development   |                     | - planning-and-task-breakdown   |
+-------------------------------+                     +---------------------------------+
        |                                                              |
        v                                                              v
+-------------------------------+                     +---------------------------------+
| 3. Domain Modelling & Arch    |                     | 5. Code Implementation          |
| - vcpu-lifecycle              |                     | - test-driven-development (TDD) |
| - guest-memory-management     |                     | - incremental-implementation    |
| - device-and-io-virtualiz.    |                     | - ponytail (minimal changes)    |
| - host-hypervisor-bridge      |                     +---------------------------------+
+-------------------------------+                                      |
        |                                                              v
        +--------------------------------------------->+---------------------------------+
                                                       | 6. Bug Hunting & Debugging      |
                                                       | - systematic-debugging          |
                                                       | - observability & diagnostics   |
                                                       +---------------------------------+
                                                                       |
        +--------------------------------------------------------------+
        |                              |                               |
        v                              v                               v
+-----------------------+    +-----------------------+    +-----------------------------+
| 7. Code Auditing & QA |    | 8. Security & Hardening|    | 9. Performance & Capacity   |
| - ponytail-audit      |    | - hypervisor-sec-rev  |    | - hypervisor-benchmarking   |
| - code-review         |    | - doubt-driven-dev    |    | - performance-optimization  |
+-----------------------+    +-----------------------+    +-----------------------------+
        |                              |                               |
        +------------------------------+-------------------------------+
                                       |
                                       v
                     +-----------------------------------+
                     | 10. Documentation & Tech Debt     |
                     | - recovery runbook & ADRs         |
                     | - ponytail-debt                   |
                     +-----------------------------------+
                                       |
                                       v
                     +-----------------------------------+
                     | 11. Git, CI/CD & Release Mgmt     |
                     | - reproducible builds & CI        |
                     | - release gates & go/no-go        |
                     +-----------------------------------+
                                       |
                                       v
                     +-----------------------------------+
                     | 12. Delegation & Parallel Agents  |
                     | - subagent isolation & review     |
                     +-----------------------------------+
```

## Domain Routing Guide

| Task Objective | Primary Skills to Activate | Verification Artifact |
|:---|:---|:---|
| **Investigate hardware/WHP APIs** | `virtualization-research`, `source-driven-development` | [tools/probe-whp.ps1](file:///D:/hypervisor/tools/probe-whp.ps1) output |
| **Inspect vCPU states or exits** | `vcpu-lifecycle`, `doubt-driven-development` | [tests/hardware_tests.cpp](file:///D:/hypervisor/tests/hardware_tests.cpp) |
| **Manage GPA/HVA memory** | `guest-memory-management`, `tdd` | WHP isolation & mapping CTests |
| **Console & I/O handling** | `device-and-io-virtualization` | `whp_io` CTest suite |
| **IPC, Pipes & Job containment** | `host-hypervisor-bridge`, `ponytail` | `supervisor_death`, `wire` CTests |
| **Audit security & isolation** | `hypervisor-security-review`, `security-and-hardening` | `wire_fuzz`, `fuzz-guest-exits.ps1` |
| **Measure speed/memory/scaling** | `hypervisor-benchmarking`, `performance-optimization` | `hybrid_benchmark.exe` CSV & summary |
| **Track debt and simplifications** | `ponytail-debt`, `ponytail-audit`, `code-simplification` | `docs/release-risk-register.md` |
| **Candidate packaging & release** | `git-workflow-and-versioning`, `ci-cd-and-automation` | [tools/package-release.ps1](file:///D:/hypervisor/tools/package-release.ps1) |

## Default Working Stack for Any Hypervisor Task

1. **Clarify Requirements:** Review [tasks/plan.md](file:///D:/hypervisor/tasks/plan.md), [ARCHITECTURE.md](file:///D:/hypervisor/ARCHITECTURE.md), and [docs/release-contract.md](file:///D:/hypervisor/docs/release-contract.md).
2. **Ground in Source Code:** Inspect exact C++20 and Windows WHP interfaces before writing code.
3. **Red-Green-Refactor:** Add focused regression test in `tests/` before modifying implementation in `src/`.
4. **Keep Changes Minimal:** Favor standard library and native Win32/WHP primitives (`ponytail`).
5. **Verify on Real Hardware:** Always run full Release CTest on actual WHP (`LAPTOP-2O63UI8T`) before reporting completion.
