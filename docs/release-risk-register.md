# Atlas restricted release risk register — Day 7 final disposition, version 0.2

This register retains dated remediation records and earlier candidate states.
For present gate status use [the current gate matrix](release-gate-current.md).
Statements below that a soak is "in progress" or a reboot is "armed" refer to
the dated attempt, not current evidence. This workspace contains additional
GitHub integration hardening with local test evidence, but it has not
completed a new release qualification.

**Status:** Completed on Day 7 (2026-10-31) alongside the [Day 7 No-Go release decision](results/day-7-t11-release-decision.md) and [go/no-go checklist](release-gate-checklist.md). Risks that materialized into failed release gates are documented below with their remediation status.

**Current update (2026-11-23):** The halt-RIP and GitHub hardening fixes were
merged in [PR #31](https://github.com/theshantanujoshi/atlas/pull/31). Its
[CI run](https://github.com/theshantanujoshi/atlas/actions/runs/43927960683)
passed hosted tests, 31/31 real-WHP tests and package verification on host A.
R5/REM-3 (24-hour soak and reboot), R4/REM-2 (host B), current-hash R6
(quiet-host performance), current-artifact R7 (install/rollback) and independent
evidence review are still open. The dated dispositions below apply to their
stated candidates; see the [current gate matrix](release-gate-current.md).

The 2026-11-18 campaign report records later source-level fixes and validation.
The 24-hour soak remains owner-deferred after the host-power interruption; row
B, host restart, current-artifact rollback and independent review remain open.
The current integration code rechecks installation identity on recovery and
reporting (`F9` fixed), bounds report retries (`F7` fixed), and validates
request size bounds (`F12` fixed). The current workspace passes a Release
build, 32/32 Release CTest cases, and 135/135 GitHub unit cases. Journal
retention growth (`F6`) and sequential webhook ingress (`F13`) remain open.

| ID | Risk and existing evidence | Severity | Mitigation and measurable close condition | Accountable role / Day 7 final status |
| --- | --- | --- | --- | --- |
| R1 | Guest exit, GPA, quota, cancellation, or teardown defects may turn a guest fault into host instability. | High | Independent Day 2 boundary review; regression per finding; real-WHP focused cases and full Release CTest pass; zero open critical/high findings and unresolved fuzz crash/hang. | **Closed** — Regressions passed; [T7 report](results/day-5-t7-fuzz-report.md) recorded 50,000 wire mutations & 33 real-WHP guest mutations with 0 crashes/hangs. |
| R2 | Malformed worker IPC, inherited handles, stalled controls, or child death may produce false success or leave workers alive. | High | Day 2 IPC/lifetime review and regressions; `wire`, `workers`, `worker_faults`, `supervisor_death` and full Release CTest pass; soak finds zero false success/orphans. | **Closed** — Protocol v3, job object lifetime, bounded reads verified; soak completed 4 batches (0 orphans) and recovery drills in 236/206 ms. |
| R3 | Workers have the local operator account's permissions. A malicious operator, arbitrary guest loader, or other tenant is outside tested isolation. | Critical outside scope | Enforce contract exclusions operationally: trusted local operator, approved built-ins, no remote endpoint or third-party code; any request to expand scope is no-go until a separate security design and review. Check packaged CLI/build for no enabled loader or listener. | **Closed boundary acceptance** — Contract exclusions verified in candidate package; arbitrary loaders and network listeners absent. |
| R4 | WHP availability and behavior may vary by Windows build, CPU, or nested configuration. Host B unapproved/untested. | High | Shantanu Joshi supplies row B specifications on Day 5; owner approves in contract revision. Exact host metadata and real-WHP full Release CTest plus lifecycle/isolation/failure tests pass on both rows. If no second host qualifies, Day 7 is no-go. | **Open / Materialized into No-Go** — [Host B intake](day-5-t8-host-b-intake.md) collected but unapproved in contract revision; frozen candidate CTest on Host B unexecuted. Remediated in REM-2. |
| R5 | Process/handle/private-memory growth over long operation is unknown. | High | Frozen candidate completes ≥24-hour 1/2/4/8-VM soak with per-minute series and same-plateau first/last-hour comparison within contract limits; zero orphans or unexplained upward trend. | **Open / Materialized into No-Go** — [T9 soak](results/day-6-t9-soak-report.md) completed 4 batches with zero orphans and 38 samples, but continuous 24h duration and 60m median plateau comparison unmet. Remediated in REM-3. |
| R6 | Benchmark performance on candidate across scheduler/clock loads may miss release limits. | Medium | Apply signed Day 1 thresholds unchanged to 30 new measured samples after three warmups per configuration on each approved host; retain raw rows and failed samples; all CPU/startup/memory/console/capacity gates pass. | **Open / Materialized into No-Go** — [Host A benchmark](results/day-6-t10-host-a-benchmark-report.md) failed 8-VM CPU group wall p95 (296.21 ms > 250 ms) and 8-VM full lifecycle p95 (809.33 ms > 500 ms). Remediated in REM-1. |
| R7 | Failure diagnostics and recovery are insufficient for an unfamiliar operator; failed VMs require delete/recreate and have no persistence. | High | Day 3 structured diagnostics and runbook identify stage/outcome; timed worker, supervisor, host restart, and rollback drills meet 10/15-minute limits with recorded operator, timestamps, and result. | **Open / Materialized into No-Go** — Practical supervisor (236 ms) and worker (206 ms) drills passed; actual host reboot drill and candidate rollback rehearsal unexecuted. Remediated in REM-3 and REM-4. |
| R8 | Candidate identity may drift after testing; untracked toolchain or files can break reproducibility. | High | Freeze commit and checksummed package; clean Windows Release build and full CTest on real WHP; record compiler/SDK/CMake versions; link all Day 5–6 evidence to exact artifact; rerun affected gates after code change. | **Closed** — Immutable candidate package `atlas-4cd75c8ff49c-windows-x64` verified with checksum sidecar and manifest; all evidence bound to SHA-256 `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`. |
| R9 | Guest or host output could contain sensitive data despite bounded lengths. The release has no data protection program for production data. | High | Allow only synthetic or approved nonsensitive data; verify diagnostics do not copy guest output; restrict artifact/log access to named operators; any sensitive-data requirement is no-go pending separate review. | **Closed** — Verified bounded stdout/stderr and synthetic workloads only (`smoke`, `memory`, `benchmark`, `console-burst`). |
| R10 | Fault injection/fuzz corpus or second-host evidence may be incomplete at Day 7. A green prototype suite alone cannot establish release readiness. | High | Preserve fuzz corpus and triage, two-host full logs, independent evidence review, and signed go/no-go checklist. Any missing mandatory evidence produces no-go. | **Open / Materialized into No-Go** — As predeclared, missing second-host qualification and incomplete 24-hour soak produced an evidence-based No-Go decision. |

## Remediation status update — 2026-11-12

The dispositions above are the dated Day 7 record and are not rewritten. This
section records the state of each remediation against the current candidate
`eb4e72a`.

| Remediation | Risk | Status on 2026-11-12 | Evidence |
|---|---|---|---|
| REM-1 Performance | R6 | **Closed.** All nine predeclared performance gates pass on the current candidate. The two gates that failed on the frozen candidate now pass without any threshold change: 8-VM CPU group wall p95 193.90 ms (was 296.21 ms, limit 250) and 8-VM full lifecycle p95 490.83 ms (was 809.33 ms, limit 500) | [Benchmark record](results/rem1-benchmark-2026-11-12.md) |
| REM-4 Rollback rehearsal | R7 | **Closed on host A.** The previous approved artifact was identified, hash-verified against the recorded candidate, restored, and verified to service 70.3 s after detection, against the 15-minute limit | [Rollback record](results/rem4-rollback-2026-11-12.md) |
| REM-3 24-hour soak and host restart | R5, R7 | **In progress.** A continuous 24-hour soak against the current candidate is running with an unbroken resource series; the host-restart drill is armed to run immediately after it. The gate closes only when the analyzer passes over the combined evidence | [Soak record](results/rem3-soak-2026-11-12.md) |
| REM-2 Second host qualification | R4, R10 | **Unblocked; qualification pending.** The release owner approved row B on 2026-11-12, and the contract now contains row A and row B as approved rows. The qualification instrument is prepared and validated on host A ([kit validation](results/host-b-kit-validation-2026-11-12/)), and the procedure is in the [host B qualification guide](host-b-qualification.md). **The run on host B has not happened**, so no host B result is claimed and gates 1 and 3 stay open on that basis | [Host B intake](day-5-t8-host-b-intake.md) |

The release decision remains NO-GO and is unchanged.

**2026-11-15 status correction for REM-3:** The 2026-11-12 soak is no longer
running. Its last resource sample is dated 2026-11-12 19:46:00 UTC; Windows
System Event 1074 records a user-initiated power-off at 01:16:11 local on
2026-11-13. The run lasted about 7 hours 9 minutes and has no result file or
host-restart event. The dated table above records what
was believed on 2026-11-12; it is not a current running-state claim. A
separate 135-minute candidate soak completed on 2026-11-15; it passed its
lifecycle, fault/recovery and resource gates but not the 24-hour or
host-restart gates. A [new 24-hour run](results/candidate-soak-2026-11-15.md)
on the corrected binary has started; its result is pending.

**2026-11-15 candidate identity update:** The
[supervisor halt-RIP finding](results/adversarial-rip-finding-2026-11-15.md)
and subsequent [backend halt-RIP finding](results/backend-halt-rip-finding-2026-11-15.md)
changed the executable from SHA-256 `8a930961ed526cba427d99b945c89053ebfe19ff1c71d7d11a50c3ac327da27d`
to `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
Earlier performance and soak results remain tied to their respective older
binaries. The latest executable passed the [complete Release suite 31/31](results/candidate-ctest-2026-11-15-realhalt.log),
including the default adversarial probe's real-WHP halt checks.
R6 and R8 cannot be treated as closed for the changed uncommitted candidate
until its benchmark and artifact identity are verified again. The signed Day 7
NO-GO decision is unchanged.

**2026-11-16 correction:** Two later current-hash soak attempts were
interrupted by host power-offs. Their final results and raw streams are absent
from this checkout. REM-3 remains open, as do current-hash performance and
artifact-identity checks. The 2026-11-15 running-state sentence above is a
dated observation, not the present state.


---

## Day 7 owner review record

The release owner reviewed the final risk dispositions. The materialization of risks R4, R5, R6, R7, and R10 directly informs and justifies the **NO-GO** release decision.

| Field | Owner entry |
| --- | --- |
| Release owner name and role | Shantanu Joshi — Release owner and go/no-go authority |
| Review date/time | 2026-10-31 |
| Decision outcome | Release decision is **NO-GO**; candidate held from deployment. |
