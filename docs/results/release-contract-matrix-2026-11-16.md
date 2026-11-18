# Phase 20 — release-contract evidence matrix — 2026-11-16

Maps every requirement of the approved [release contract](../release-contract.md)
(version 0.1 + revision 0.2) to evidence collected by this campaign. This is an
engineering assessment, not a release-owner decision. **Missing evidence is
never converted into PASS.** Snapshot: 2026-11-16 08:40 UTC (14:10 IST), worktree
uncommitted on `fix/journal-writer-lock` at HEAD
`fb4406b5f747dcdae2a27bc0597cac63edc31107`, frozen candidate
`hybrid_vmm.exe` SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.

*Restored 2026-11-17 from the session database after an overnight cleanup
deleted this file; four links to the deleted phase-25 CTest log and retry
benchmark directory now cite the [deletion and recovery record](evidence-recovery-2026-11-17.md),
which also carries the post-snapshot soak status that supersedes sections 15,
18 and 23 of the final report. All other bytes are the original.*

| Requirement | Evidence | Status |
|---|---|---|
| Scope | Contract v0.1 approved 2026-10-25 04:33 UTC by release owner; revision 0.2 (2026-11-12) added row B; roles all assigned to Shantanu Joshi; prohibited uses and approved workload set unchanged this campaign; no architectural scope change made. [Contract](../release-contract.md), [risk register](../release-risk-register.md). | **PASS** |
| Workloads | Approved positives (`smoke`, `memory`, `benchmark`, `console-burst`) enforced by the policy engine; fault fixtures kept separate. `policy` test validates payload/name/RAM/deadline and the 8-VM/128 MiB budget; passed in phase-25 CTest 31/31 (log removed from the tree 2026-11-17, archived and read there — [recovery record](evidence-recovery-2026-11-17.md)). | **PASS** (host A) |
| Windows matrix | Row A: this host, Windows 11 x64 build 26300, recorded in [benchmark metadata](benchmark-metadata.json) and every dated evidence log. Row B (Devaansh's laptop): approved as a matrix row 2026-11-12 but **not qualified** — no host B run exists. Contract: "If no row B qualifies, the release is no-go." | **FAIL** — row B unqualified (environmentally blocked) |
| CPU matrix | Row A CPU: Ryzen 5 5600H measured by the benchmark CPU gates (below). Row B CPU (Core Ultra 9 185H): no measurements. | **FAIL** — row B unmeasured (environmentally blocked) |
| WHP | `tools/probe-whp.ps1 -ProbePartition` passes; `whp_setup`, `whp_smoke`, `whp_io`, `whp_lifecycle`, `whp_isolation`, `whp_probe_contract` all real-WHP and passing in phase-25 31/31 (log removed from the tree 2026-11-17, archived and read there — [recovery record](evidence-recovery-2026-11-17.md)); 17 `hardware` label tests. Row A physical-vs-nested state unknown, recorded not assumed (contract §matrix). | **PASS** (host A) |
| Isolation | `whp_isolation` (code-write/data-execute/unmapped faults, live victim, 1/2/4/8 guests at identical GPAs, 32-bit wraparound), `guest_exit_fuzz` negative matrix (every fixture fails with its own diagnosis, no orphan workers), `wire_fuzz` 50,000 deterministic mutations — all pass in phase 25. | **PASS** (host A) |
| Cleanup | 0 orphan workers across the 135-minute run (176 batches), the interrupted 6.11-hour run (480 batches) and the current run; `supervisor_death`, `recovery_drill`, `worker_faults` (launch-failure handle leaks, repeated create/shutdown) pass; worker handle medians flat (+0) over 6.11 h. | **PASS** (host A, measured windows) |
| Fault handling | Fault/cancel drills passed in both prior soaks (135-min: 2 drills; 6.11-h run: drills scheduled later in cycle and not reached); 60-case fault-injection matrix in `worker_faults`; campaign fixes F1–F5 each with a regression that reattacks (see report §4). Current 1440-min run in progress (56/56 batches at snapshot). | **PASS** for exercised drills; full-run coverage **OPEN** |
| Performance | Retry benchmark (directory removed from the tree 2026-11-17, archived — [recovery record](evidence-recovery-2026-11-17.md)) on the frozen candidate passes every contract threshold: startup-8 group wall p95 316.38 ms ≤ 500; per-worker start p95 27.31 ms ≤ 60; CPU ratio median/p95 1.98/2.05 (1-VM ≤ 2.5/3.0) and 2.07/2.41 (8-VM ≤ 2.5/3.5); 8-VM CPU wall p95 177.36 ms ≤ 250; console execution p95 25.17 ms ≤ 40, exactly 4,096 bytes; 8-VM aggregate worker private 15.4 MB ≤ 24 MiB. CSV sha `5b83b4b3…c347d8`. The first attempt (p95 632.83 ms, saturated host) is retained as a failed run, not overwritten. | **PASS** (host A, quiet host) |
| Soak | 135.38 min on `8a930961…` (pre-fix, gates 4.2/4.3/4.4/4.6 pass, 4.1/4.5 fail); 6.11 h on the frozen candidate interrupted by host power-off (480/480 batches, 0 failures, derived analysis supervisor +0 B/+0 handles); fresh 1440-minute run started 2026-11-16 07:59:53 UTC and is passing (56/56 at snapshot). **No continuous 24-hour result exists yet.** | **OPEN / FAIL** — 24 continuous hours not demonstrated |
| CI | Local equivalents pass: `github_unit` 116/116, `github_pipeline` 37/37 (mock GitHub API only), phase-25 CTest 31/31 including both. **2026-11-17 correction:** the suites now report `github_unit` 128/128 and `github_pipeline` 38 cases (the live pipeline run is deferred until the current soak finishes), and commits now exist on `fix/github-bounded-api-response` through `763b5cb`, so the "uncommitted tree, no commits" statement in this row is the 2026-11-16 snapshot only. Real GitHub API validation is mock/local only - not claimed as real. Historical Actions runs cover earlier commits only. | **PARTIAL** |
| Recovery | Forced supervisor death recovered in 166 ms and forced worker death in 60 ms (135-min run); `recovery_timeout` (5 s control timeout then fresh smoke, 107 ms), `recovery_drill`, `recovery_tabletop` pass; owner-signed six-card tabletop recorded. **Host-restart drill (gate 4.5): NOT RUN** — requires a real host reboot, which `run-soak.ps1` cannot perform and this environment has not provided. | **PARTIAL** — host-restart drill environmentally blocked |
| Rollback | [REM-4 rehearsal closed on host A](rem4-rollback-2026-11-12.md): prior approved artifact hash-verified, restored, service verified 70.3 s after detection ≤ 15 min. Caveat: that rehearsal used a prior artifact; a current-candidate install/rollback rehearsal plus owner-authorized commit and clean-checkout package do not exist for `926bfd7f…`. | **PASS (mechanism/limit, host A)** / current-artifact rehearsal **OPEN** |
| Security | Campaign security-relevant fixes F3 (5xx classification), F4 (VM-name/DeliveryId validation), F5 (bounded supervisor stderr, reattacked) each carry regressions; MSVC `/analyze` clean ([log](static-analysis-2026-11-15.log) sha `e55d8a59…`); ASan runs recorded ([asan-2026-11-15.md](asan-2026-11-15.md)); secrets scan clean (no tokens/keys/dumps/.env outside `build/`); zero unresolved fuzz crash/hang/invalid-input success in scope. **The contract's independent security review of the new changes has not been signed off**; residual findings F6/F7/F9 and F10–F13 remain reported-unfixed (see report §19). | **PARTIAL** — review sign-off pending |

## Contract predeclared-gate cross-reference (feeds report §18)

| Contract gate | Current evidence | Status |
|---|---|---|
| Correctness and security | Clean Release build; 31/31 on real WHP (phase-25 log removed from the tree 2026-11-17, archived and read there — [recovery record](evidence-recovery-2026-11-17.md)); zero unresolved in-scope fuzz findings; independent security review of new changes unsigned | **PARTIAL** (review pending) |
| Reliability and errors (24 h) | 6.11 h interrupted + fresh run in progress; 0 crashes/orphans/false successes in all measured windows | **OPEN** — duration not yet met |
| Resource growth (+8 MiB/+8 handles) | 6.11-h derived analysis: supervisor +0 B/+0 handles, workers +53,248 B/+0 (medians), all within gates; 135-min run analyzer pass | **PASS** (measured windows; final 24-h window pending) |
| Recovery (≤10 min; rollback ≤15 min) | Death/timeout drills ≤166 ms; rollback 70.3 s; **host-restart drill not run** | **PARTIAL** |
| Startup (p95 ≤ 500 ms / ≤ 60 ms) | 316.38 ms / 27.31 ms on frozen candidate (quiet host) | **PASS** (host A) |
| CPU (ratios) | 1-VM 1.98/2.05; 8-VM 2.07/2.41 | **PASS** (host A) |
| Memory and capacity (≤ 24 MiB, wall ≤ 250 ms) | 15.4 MB aggregate; 177.36 ms | **PASS** (host A) |
| Console (p95 ≤ 40 ms, exact 4,096 B) | 25.17 ms, exact bytes, zero truncations | **PASS** (host A) |
| Delivery (indexing, runbook, rehearsal, signed decision) | Evidence indexed in `docs/results/`; runbook reviewed; REM-4 rehearsal exists (prior artifact); **no owner-authorized commit, clean-checkout package, or signed Day 7 decision** | **OPEN** |

Host-matrix rule (contract §0.1/0.2): row B qualification is a mandatory no-go
gate. The Day 7 decision recorded in the archived checklist is **NO-GO**; this
matrix does not change it.
