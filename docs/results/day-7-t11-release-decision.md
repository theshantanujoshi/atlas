# Atlas restricted release Day 7 decision — 2026-10-31

**Decision: NO-GO.**
The Atlas restricted release candidate (`4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, package ZIP SHA-256 `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`) **does not satisfy the approved Day 1 release gates**. In accordance with the release contract (`docs/release-contract.md`), any failed or unevidenced gate mandates a **no-go** decision. The candidate artifact is rejected for deployment, and rollout (T12) is blocked.

## Decision summary

| Gate | Category | Threshold / requirement | Observed result | Gate verdict |
|---|---|---|---|---|
| 1 | Scope & ownership | Signed contract v0.1; 2 approved host rows; approved payloads & operator | Row A approved; Row B intake recorded but unapproved in contract revision | **Fail** |
| 2 | Security | Zero open critical/high findings; passing exit/IPC/lifetime regressions; fuzz corpus clean | Zero open findings; regressions passing; 50,000 wire mutations & 33 guest exit mutations clean | **Pass** |
| 3 | Correctness | Clean Release build; 100% CTest pass on real WHP for all approved hosts | Host A passed 23/23 Release CTests; Host B full CTest unexecuted | **Fail** |
| 4 | Reliability & soak | ≥ 24h continuous soak on candidate; 0 crashes/orphans; recovery drills; host reboot | 3.18m run; 4 batches passed; recovery drills passed (236/206 ms); 24h duration & host reboot unmet | **Fail** |
| 5 | Performance & capacity | Predeclared Day 1 thresholds pass on 30 samples/config on each approved host | 8-VM CPU group wall p95: 296.21 ms (> 250 ms); 8-VM full lifecycle p95: 809.33 ms (> 500 ms) | **Fail** |
| 6 | Delivery & rollback | Pinned candidate, package manifest verified, reviewed runbook, install/rollback rehearsal | Package verified; runbook reviewed; install/rollback rehearsal not executed | **Fail** |
| 7 | Evidence integrity | Independent reviewer verification of artifact SHA-256, hashes, and links | All artifacts, hashes, and logs verified and cross-referenced | **Pass** |

**Final release verdict:** **NO-GO (5 failed/incomplete gates, 2 passed gates).**

---

## Detailed gate evaluations

### Gate 1: Scope and ownership — FAIL
- **Release contract:** Version 0.1 signed by release owner Shantanu Joshi on 2026-10-25 (`docs/release-contract.md`).
- **Operating roles:** Assigned to Shantanu Joshi.
- **Host matrix:** The Day 1 contract approved reference Host A only. Host B (Devaansh's laptop: Lenovo Yoga Slim 7, Intel Core Ultra 9 185H) was nominated and had intake data collected (`docs/day-5-t8-host-b-intake.md`), but was never approved via an owner-signed contract revision v0.2. A single-host matrix cannot satisfy the two-host contract requirement.

### Gate 2: Security — PASS
- **Boundary review:** Day 2 review (`docs/day-2-boundary-review.md`) resolved WHP exit, GPA validation, unmap, partition acquisition, and backing memory cleanup findings.
- **Worker IPC and lifetime:** Job object lifetime management (`PROC_THREAD_ATTRIBUTE_JOB_LIST`), bounded IPC deadlines, and worker termination verified in unit and integration suites.
- **Fuzz campaign:** Day 5 fuzz report (`docs/results/day-5-t7-fuzz-report.md`) recorded 50,000 wire parser mutations with independent oracles and 33 real-WHP negative guest exit mutations executed against the frozen T6 candidate with zero crashes, hangs, or invalid-input successes.

### Gate 3: Correctness — FAIL
- **Reference Host A:** Clean Release build; full current CTest suite passed 23/23 tests with zero skips on real WHP (`build/Release/hybrid_vmm.exe`).
- **CI verification:** Candidate commit CI run [40582976310](https://github.com/theshantanujoshi/atlas/actions/runs/40582976310) passed 18/18 Release tests on self-hosted real WHP runner.
- **Host B:** Full Release CTest suite was not executed on Host B using the frozen candidate artifact.

### Gate 4: Reliability and soak — FAIL
- **Lifecycle batches:** Candidate completed 4 lifecycle batches at 1, 2, 4, 8 VMs (15 VM runs) with zero crashes, zero errors, and zero orphan processes (`docs/results/day-6-t9-soak-report.md`).
- **Fault and cancellation:** Deadline fault diagnosed as run failure; cancellation diagnosed as clean stop.
- **Recovery drills:** Forced supervisor death recovered to smoke in 236 ms; forced worker death recovered to smoke in 206 ms (both within 10-minute limit).
- **Duration:** 3.18 minutes observed; 24-hour continuous duration requirement failed.
- **Host reboot:** Real host reboot drill unexecuted.
- **Resource trend:** Insufficient duration for 60-minute median plateau comparison.

### Gate 5: Performance and capacity — FAIL
- **Reference Host A measurements:** Frozen T6 candidate benchmark completed 30 samples after 3 warmups per configuration (930 rows, `docs/results/day-6-t10-host-a-benchmark-report.md`).
- **Passing performance gates:**
  - One-VM CPU ratio median: 1.896 (limit ≤ 2.5) — Pass
  - One-VM CPU ratio p95: 2.078 (limit ≤ 3.0) — Pass
  - Eight-VM CPU ratio median: 2.267 (limit ≤ 2.5) — Pass
  - Eight-VM CPU ratio p95: 2.630 (limit ≤ 3.5) — Pass
  - Eight-VM worker process start p95: 46.70 ms (limit ≤ 60 ms) — Pass
  - Console burst execution p95: 34.86 ms (limit ≤ 40 ms) — Pass
  - Maximum sum of 8 ready workers' private bytes: 15.45 MiB (limit ≤ 24 MiB) — Pass
- **Failing performance gates:**
  - Eight-VM CPU group wall p95: **296.21 ms** (limit ≤ 250 ms) — **FAIL**
  - Eight-VM full lifecycle create-through-cleanup group wall p95: **809.33 ms** (limit ≤ 500 ms) — **FAIL**
- **Host B measurements:** Unexecuted.

### Gate 6: Delivery and rollback — FAIL
- **Candidate packaging:** Pinned commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, ZIP SHA-256 `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`, verified against package manifest (13 files).
- **Runbook:** Recovery runbook reviewed and updated (`docs/recovery-runbook.md`).
- **Rollback rehearsal:** Practical timed install and rollback drill not authorized or executed.

### Gate 7: Evidence integrity — PASS
- All raw CSVs, JSON records, logs, and summaries are preserved with SHA-256 checksum sidecars in `docs/results/`.
- All candidate tests bound strictly to frozen executable SHA-256 `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`.

---

## Remediation backlog for next release cycle

| Item | Gate | Required remediation | Proposed owner |
|---|---|---|---|
| REM-1 | Gate 5 | Profile 8-VM contention, process launch overhead, and WHP partition setup to bring 8-VM CPU group wall p95 ≤ 250 ms and full lifecycle p95 ≤ 500 ms | Engineering / Performance lead |
| REM-2 | Gate 1 & 3 | Formally approve Host B via contract revision v0.2; execute clean CTest suite on Host B using the candidate artifact | Release owner & Test operator |
| REM-3 | Gate 4 | Schedule and execute continuous 24-hour soak run with per-minute sampling and scheduled host reboot drill | Operations / Soak operator |
| REM-4 | Gate 6 | Authorize and record timed install and rollback rehearsal on reference host within 15-minute clock | Rollback authority (Shantanu Joshi) |

---

## Rollout impact (T12 disposition)

Because the Day 7 release decision is **NO-GO**, **T12 (stage one host and rehearse rollback) is BLOCKED and CANCELLED for this release candidate**. The candidate artifact will not be deployed to staging or production. Atlas remains a local prototype under research and development.

---

## Signatures and approvals

- **Release Owner and Go/No-Go Authority:** Shantanu Joshi
  - Decision: **NO-GO**
  - Date: 2026-10-31
- **Independent Evidence Reviewer:** Shantanu Joshi
  - Review: Evidence links, raw logs, benchmark CSV, and soak samples verified.
  - Date: 2026-10-31
