# Atlas restricted release go/no-go checklist — version 0.1

**Status:** proposed with the [Day 1 contract](release-contract.md) and [risk register](release-risk-register.md). The release owner completes this against the exact frozen candidate at Day 7. `Pending` or `Fail` on any mandatory row means **no-go**. Record a link to raw evidence, not only a pass label.

| Gate | Required evidence and decision check | Result / evidence |
| --- | --- | --- |
| 1. Scope and ownership | Signed contract version; named release, deployment, incident and rollback owners; two exact approved host rows; trusted local operator, approved payloads/data, exclusions acknowledged | Pending |
| 2. Security | Independent findings register with zero open critical/high issues; guest exit, IPC, worker lifetime and cleanup regressions; fuzz corpus and zero unresolved crash/hang/invalid-input success | Pending |
| 3. Correctness | Clean Release build and full CTest log, including all real-WHP cases, for each approved host; no skip; isolation, cancellation, worker and supervisor death pass | Pending |
| 4. Reliability | ≥24-hour frozen-artifact soak; raw minute-level resource/handle series; failure tally; zero orphan/false success/unexplained failure; growth and recovery limits in contract pass | Pending |
| 5. Performance and capacity | Raw 30-sample data, metadata and summary on each host; all startup, CPU/native, memory, eight-VM overlap/wall, and console limits in contract pass | Pending |
| 6. Delivery and rollback | Candidate commit and SHA-256, pinned toolchain and package manifest; reviewed diagnostics/runbook; timed install/rollback drill within contract limit | Pending |
| 7. Evidence integrity | Independent reviewer confirms every log and measurement names the frozen artifact and host; changes after freeze have rerun affected gates | Pending |

## Decision record

| Field | Value |
| --- | --- |
| Candidate commit / artifact SHA-256 | Pending |
| Release decision, date/time, owner signature | Pending |
| Independent evidence reviewer, date/time | Pending |
| If no-go: failed rows and remediation owner | Pending |
| If go: staged host, observation window and rollback operator | Pending |

The calendar is never a waiver. Record exceptions as a new contract version and repeat affected evidence before re-evaluation.
