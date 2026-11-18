# ATLAS FULL-SYSTEM SOAK & ADVERSARIAL AUDIT

> **Superseded 2026-11-18.** This report was written while a soak was still
> in progress. Its §15 (soak results), §18 (contract matrix) and §23 (verdict)
> are superseded by [`final-report-2026-11-18.md`](final-report-2026-11-18.md),
> which reflects the attempt 3 outcome (18 h 55 min 29 s, ended by host power
> loss), the owner's 2026-11-18 decision not to re-attempt the 24-hour soak on
> this host, and PRs #35/#36 merged with post-merge validation. The text below
> is retained unmodified as dated evidence for the exact time it names.

Campaign report — 2026-11-16. Snapshot time for all live figures:
**2026-11-16 08:55 UTC (14:25 IST)**. Every duration below is an actually
observed duration; no duration is estimated or projected unless explicitly
labelled as such.

## 1. Executive Summary

**What was attacked.** The full Atlas system on real Windows Hypervisor
Platform: supervisor/worker lifecycle, the WHP backend and guest exit paths,
multi-VM isolation at identical GPAs, the CLI/diagnostics/policy surface, the
journal and IPC control pipe, the soak harness and its analyzer, the
benchmark/package tooling, and the complete GitHub integration (service,
jobs, policy, webhook, adapter, mock API) — plus the adversarial scenario
matrix (A/B/C), a 50,000-mutation wire corpus, a guest-exit negative fuzz
matrix, and two long soaks.

**What broke.** 18 confirmed defects across C++ and PowerShell:
a false `halted` success for forged terminal RIPs in the WHP backend (P1);
an adversarial fixture that could pass without real-WHP ground truth (P2);
a16-runspace journal-writer sharing-violation exhaustion (P2); a GitHub
adapter health false positive (P2); an adapter semaphore released on read
timeout (P2); a policy admission gap accepting zero/negative/shorter
`job_timeout_ms` (P2); a 32-character VM-name prefix erasing job IDs (P2);
a soak analyzer that missed workers absent from samples (P2); and the
13-finding GitHub series F1–F13 (one P1, two P2, ten P3). Documentation
carried stale test counts (26/25/14, 106/36) that no longer matched the
registry.

**What was fixed.** 11 defects fixed this campaign with regression tests that
reattack each fix (backend exact-RIP check, adversarial real-WHP ground
truth, per-path named-mutex journal writer with bounded retries, adapter
health event-type check, adapter semaphore ownership on timeout, policy
outer-deadline admission validation, VM-name prefix validation, soak-analyzer
plan-required workers, and GitHub F1/F2/F3/F4/F5/F8). Full Release CTest
passes **31/31 (364.68 s)** on the frozen candidate; `github_unit`
**116/116**, `github_pipeline` **37/37**, `doc_links` **1/1**; the quiet-host
benchmark passes every contract threshold on retry; MSVC `/analyze` and ASan
runs are clean; no fuzz crash, hang, or invalid-input success remains.

**What remains.** Seven GitHub P3 residuals (F6/F7/F9/F10–F13) and eight
test-quality findings (H1/H3/H4/H6/M1/M2/M4/M5) are reported, not fixed, by
campaign rule. Qualification evidence is incomplete: the contract-mandatory
**continuous 24-hour soak is IN PROGRESS** (55.0 minutes achieved at this
snapshot, 72/72 batches passing), the **host-restart drill has not run**
(environmentally blocked), **row B is unqualified** (second physical host —
contract says absence is no-go), the current-artifact rollback rehearsal and
owner-authorized commit/clean-checkout package do not exist, and the
independent security review is unsigned. Verdict: **NO-GO** (§23) — driven
by qualification-evidence and environmental gates, not by engineering
correctness.

## 2. Repository State

- **HEAD:** `fb4406b5f747dcdae2a27bc0597cac63edc31107`
- **Branch:** `fix/journal-writer-lock`
- **Working tree:** uncommitted; **36 modified, 45 untracked** files (verified
  `git status --porcelain=v1` at snapshot). No commit, push, reset, rebase,
  stash, or external GitHub action was performed at any point in this campaign.
- **Pre-existing modifications:** the branch's journal-writer-lock work in
  `integration/github/*`, `tools/soak-supervisor*.ps1`, `tools/analyze-soak.ps1`
  and related docs/tools, present at campaign baseline and preserved untouched.
- **Audit modifications:** C++ fixes in `src/backend.cpp`, `src/vm.cpp`,
  `src/worker_vm.cpp`, `include/hybrid/backend.hpp`; new tests
  (`tests/adversarial_fixture.cpp`, `tests/adversarial_tests.cpp`,
  `tests/guest-exit-fuzz-tests.ps1`, `tests/soak-supervisor-install-tests.ps1`,
  edits to `tests/hardware_tests.cpp`, `tests/worker_fixture.cpp`,
  `tests/integration/atlasgithub.*.ps1`, `tests/*-tests.ps1`);
  `cmakelists.txt` registry rows; GitHub integration fixes in
  `integration/github/*`; this session's documentation reconciliation
  (`readme.md`, `docs/testing-guide.md`, `docs/integrations/github.md`,
  `docs/project-status.md`, `tasks/todo.md`); plus all untracked dated
  evidence under `docs/results/` and the restored `objective.md`.
- **Frozen candidate:** `hybrid_vmm.exe` SHA-256
  `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`
  (`build/soak-candidate-backend-rip/` and `build/audit1/Release/`);
  `hybrid_benchmark.exe` SHA-256
  `3c6b4639445f7a01b35865f8ccdadcf7e88f475b584421619be4103e8cfec83a`.

## 3. System Areas Audited

1. Supervisor process lifecycle, command protocol, and death/recovery.
2. Worker process lifecycle, VM create/start/shutdown, handle ownership.
3. WHP backend: partition setup, vCPU, run loop, exit handling, halt/RIP
   classification, memory mapping.
4. Guest isolation: code-write, data-execute, unmapped faults, identical-GPA
   multi-VM, 32-bit address wraparound.
5. Multi-VM budget/policy engine (8-VM, 128 MiB cap, deadline admission).
6. CLI surface and scenario runner; diagnostics schema and reporting.
7. Journal durability: append, read, immutability checks, sharing violations,
   16-runspace concurrent writers.
8. IPC control pipe: commands, cancellation, timeouts, adapter transport.
9. Soak harness (`run-soak`, `soak-supervisor`, installer) and
   `analyze-soak.ps1` evidence rules.
10. Benchmark tooling: schema, acceptance, integrity, summary.
11. Release packaging/verification tooling (`package-release`,
    `verify-release-package`, package verifier tests).
12. GitHub integration end to end: `service.ps1/.psm1`, `jobs.psm1`,
    `policy.psm1`, `webhook.psm1`, `common.psm1`, `atlas.psm1`,
    `atlasadapter.ps1`, config loader, mock API, unit + pipeline suites.
13. Documentation set (readme, testing guide, project status, integration
    docs, contract, matrices) and cross-link integrity.
14. Static analysis (MSVC `/analyze`), AddressSanitizer runs, secrets/ignored
    files audit, fuzz corpora.

## 4. Bugs Found

| ID | Severity | Area | Reproduced? | Fixed? | Regression Test | Status |
|---|---|---|---|---|---|---|
| C1 | P1 | WHP backend: forged terminal RIP reported as `halted` false success | Yes — deterministic, 3 forged RIPs | Yes — exact loaded-payload RIP check (`src/backend.cpp`, `include/hybrid/backend.hpp`) | `adversarial` real-WHP ground-truth probe rejects 3 forged RIPs; real `whp_smoke` still halts | **Fixed** — phase-25 31/31 |
| C2 | P2 | Adversarial fixture could pass without real-WHP ground truth | Yes | Yes — default mode runs the real-WHP probe; CI label → hardware runner | `adversarial` suite (6.78 s) | **Fixed** |
| G1 (F1) | P1 | GitHub adapter pipe read timeout during command serialization | Yes | Yes | `github_unit` pipe-timeout cases | **Fixed** |
| G2 (F2) | P2 | Unterminated journal record corrupts subsequent reads | Yes | Yes | `github_unit` journal cases | **Fixed** |
| G3 (F3) | P2 | Internal failures answered HTTP 400 instead of 5xx → delivery not redelivered | Yes | Yes | `github_unit` 5xx-classification case; pipeline redelivery case | **Fixed** |
| G4 (F4) | P2 | VM name: 32-char config prefix erases job ID → distinct jobs collide | Yes — finding doc | Yes — prefix validated/truncated with job-ID retained | `github_unit` VM-name cases; config validation | **Fixed** |
| G5 (F5) | P3 | Supervisor stderr buffering could fill and block the child | Yes | Yes — bounded stderr drain, reattacked | `github_unit` stderr cases | **Fixed** |
| G6 (F8) | P3 | DeliveryId not validated on the reply path | Yes | Yes | `github_unit` delivery-validation cases | **Fixed** |
| G7 | P2 | Adapter health false positive: supervisor error event carrying `vms` reported `ok=true` | Yes — finding doc | Yes — event-type checked | `github_unit` health cases | **Fixed** |
| G8 | P2 | Adapter semaphore released while `ReadLineAsync` still pending → later command unsafely written | Yes — finding doc | Yes — ownership retained until read completes | `github_unit` adapter-timeout cases | **Fixed** |
| G9 | P2 | Policy admitted missing/zero/negative/shorter `job_timeout_ms` | Yes — finding doc | Yes — outer-deadline admission validated | `github_unit` policy cases | **Fixed** |
| G10 | P2 | Journal writer: 16 runspaces exhaust sharing-violation retries (CI file-lock failure) | Yes — 16-runspace stress, 640 records | Yes — per-path named mutex, 15 s wait, abandoned=ownership, bounded 600 attempts | `github_unit` stress + 2.5 s foreign exclusive-lock survival | **Fixed** |
| G11 | P2 | Soak analyzer grouped only workers present in samples, missing declared workers | Yes — finding doc | Yes — plan-required workers enforced | `soak_harness` analyzer cases | **Fixed** |
| — | P2 | Prior audit 2026-11-12: deadline reclassification (F1), `Vm::start()` missing notify (F2), stale guest fields (F3), cancellation race (F4) | Yes (prior campaign) | Yes (prior campaign, regressions in suite) | full suite | **Fixed** — `docs/results/final-release-audit-2026-11-12.md` |
| F6 | P3 | Journal retention growth on dev-only paths | Yes | **No — accepted residual** | none | Reported (§19) |
| F7 | P3 | Unbounded Check Run report retries | Yes | **No — accepted residual** | none | Reported (§19) |
| F9 | P3 | Reattach path skips identity/installation re-authorization | Yes | **No — accepted residual** | none (suggested regression documented) | Reported (§19) |
| F10 | P3 | Mock GitHub API mutates shared `List[object]` from two runspaces unsynchronized (test-only) | Yes | **No** | none | Reported (§19) |
| F11 | P3 | `Read-AtlasJournal` immutability check dereferences fields a legacy record may lack (StrictMode throw) | Yes | **No** | none | Reported (§19) |
| F12 | P3 | Config drift: dead example keys; `max_head_bytes`/`max_body_bytes` read but never validated | Yes | **No** | none | Reported (§19) |
| F13 | P3 | Webhook ingress single-threaded: one slow client delays every delivery | Yes | **No** | none | Reported (§19) |

No failing test was weakened or deleted; no sanitizer finding was suppressed;
every fix was reattacked by its regression.

## 5. Security Findings

- **Fixed:** F3 (correct 5xx error classification), F4/G4 (VM-name
  validation), F8/G6 (DeliveryId validation), F5/G5 (bounded supervisor
  stderr), G7 (health false positive), G9 (policy deadline admission), C1
  (forged-RIP false success — a spoofing-class defect).
- **Reported, not fixed:** F9 (reattach skips re-authorization — the most
  security-relevant residual), F12 (unvalidated size limits), F7 (unbounded
  retries — availability), F6 (unbounded dev-only journal growth).
- **Posture evidence:** MSVC `/analyze` clean
  (`docs/results/static-analysis-2026-11-15.log`, `.md`); ASan runs clean
  (`docs/results/asan-2026-11-15.md` + logs); secrets/ignored-file audit
  clean (no tokens/keys/dumps/`.env` outside `build/`); zero unresolved fuzz
  crash/hang/invalid-input success.
- **Not claimed:** the contract's **independent security review of the new
  changes is unsigned**; GitHub validation is mock/local only and is never
  presented as real-GitHub verification (absolute rule 3).

## 6. Concurrency / Race Findings

- G8 adapter semaphore/read race — fixed and reattacked.
- G10 journal-writer concurrent-appender exhaustion — fixed with a per-path
  named mutex; 640-record 16-runspace stress lost no record, no torn line.
- F10 mock-API shared-list race — test-only, reported (§19).
- Prior-campaign `Vm::start()` missing `state_changed.notify_all()` — fixed
  with regression.
- `github_pipeline` cancellation case timed out **once** under concurrent
  soak load and passed **37/37 on immediate retry** — a timing sensitivity
  under load, honestly recorded in `tasks/todo.md`; timing-sensitive cases
  assume a quiet host as the testing guide states.

## 7. Lifecycle Findings

- Prior F1 deadline reclassification (scheduler clock after `Backend::run`)
  — fixed; F2 `Vm::start()` publish-without-notify — fixed.
- F9 reattach skips re-authorization — reported residual.
- Measured recovery: forced supervisor death **166 ms**, forced worker death
  **60 ms**, control-timeout recovery **107 ms** (135-minute run); all far
  inside the 10-minute contract bound.
- Lifecycle matrix (create/start/halt/fault/reattach/cancel) exercised in
  both prior soaks and the current run: 0 lifecycle failures so far.

## 8. Resource Leak Findings

- Supervisor over the 6.11-hour window: **+0 B private bytes, +0 handles**
  (medians, derived analysis of raw samples). Workers: **+53,248 B / +0
  handles** medians — inside the +8 MiB/+8-handle contract gates.
- 135-minute analyzer run passed its first/last-hour plateau comparisons.
- G11 (analyzer could omit declared workers) fixed so evidence gaps cannot
  hide a leak.
- F6 unbounded journal retention (dev-only) — reported residual, not fixed.
- 0 orphan processes in all measured windows (176 + 480 + current batches).

## 9. WHP Findings

- **C1** forged-terminal-RIP false `halted` — the campaign's most serious
  WHP-path defect; fixed with an exact loaded-payload RIP check and
  reattacked by three forged RIPs plus the real-WHP probe.
- All real-WHP tests pass on host A: `whp_setup`, `whp_smoke`, `whp_io`,
  `whp_lifecycle`, `whp_isolation`, `whp_probe_contract` (17 `hardware`-label
  tests in the registry).
- Host A physical-vs-nested WHP state is recorded as unknown, not assumed
  (contract matrix rule).

## 10. IPC Findings

- F1 pipe read timeout — fixed (P1).
- G7 health event-type confusion and G8 semaphore ownership — fixed.
- F13 single-threaded webhook ingress — reported residual.
- Control-pipe cancellation, adapter refusal, and envelope-vs-reply
  translation covered by dedicated pipeline/unit cases.

## 11. Multi-VM Findings

- G4 VM-name collision at 32-character prefixes — fixed; distinct concurrent
  jobs now keep distinct names.
- `whp_isolation` (1/2/4/8 guests at identical GPAs, 32-bit wraparound) and
  the 8-VM/128 MiB budget admission pass; `policy` validates payload, name,
  RAM, deadline.
- Benchmark 8-VM gates pass on the frozen candidate (§14): CPU ratio
  p95 2.41 ≤ 3.5, wall p95 177.36 ms ≤ 250 ms, aggregate worker private
  15.4 MB ≤ 24 MiB.

## 12. Supervisor/Worker Failure Findings

- `supervisor_death`, `recovery_drill`, `recovery_tabletop`,
  `recovery_timeout`, `worker_faults` (launch-failure handle leaks, repeated
  create/shutdown) all pass in phase 25.
- Forced-death recovery measured at 166 ms / 60 ms / 107 ms (§7).
- 0 orphans, 0 crashes across all soak windows to date.

## 13. GitHub Integration Findings

Full series, status per §4: **F1–F5, F8 fixed**; **F6, F7, F9, F10–F13
reported residuals**. Finding docs (all dated 2026-11-15):
`github-adapter-health-finding`, `github-adapter-timeout-finding`,
`github-policy-timeout-finding`, `github-vm-name-collision-finding`,
`soak-worker-evidence-finding`. Suites: `github_unit` **116/116**,
`github_pipeline` **37/37** (one load-induced cancellation flake recorded,
§6). **All GitHub evidence is local/mock** — a mock API and fake pipe; no
real GitHub API call was made or claimed.

## 14. Test Results

Full Release CTest — evidence:
`docs/results/candidate-ctest-2026-11-16-phase25.log` (31/31, exit 0):

```text
Test: policy                     Result: PASS  Duration: 0.37 s   Iterations: 1 suite    Evidence: candidate-ctest-2026-11-16-phase25.log
Test: wire                       Result: PASS  Duration: 0.08 s   Iterations: 1 suite    Evidence: same
Test: wire_fuzz                  Result: PASS  Duration: 0.33 s   Iterations: 50,000 mutations  Evidence: same + day-5-t7-fuzz-report.md
Test: worker_launch              Result: PASS  Duration: 0.13 s   Iterations: 1 suite    Evidence: same
Test: adversarial                Result: PASS  Duration: 6.78 s   Iterations: full matrix incl. real-WHP probe  Evidence: same
Test: soak_harness               Result: PASS  Duration: 25.76 s  Iterations: 1 suite    Evidence: same
Test: soak_installer             Result: PASS  Duration: 5.47 s   Iterations: 1 suite    Evidence: same
Test: guest_exit_fuzz            Result: PASS  Duration: 16.00 s  Iterations: negative matrix, all fixtures  Evidence: same
Test: doc_links                  Result: PASS  Duration: 10.52 s  Iterations: 1 run      Evidence: same; focused re-run after doc edits 1/1 PASS (4.37 s)
Test: workers                    Result: PASS  Duration: 6.25 s   Iterations: 1 suite    Evidence: same
Test: worker_faults              Result: PASS  Duration: 6.89 s   Iterations: 60-case fault matrix  Evidence: same
Test: worker_terminal_replies    Result: PASS  Duration: 1.45 s   Iterations: 1 suite    Evidence: same
Test: recovery_timeout           Result: PASS  Duration: 5.11 s   Iterations: 5 s bound + fresh smoke  Evidence: same
Test: whp_setup                  Result: PASS  Duration: 0.31 s   Iterations: 1          Evidence: same
Test: whp_smoke                  Result: PASS  Duration: 0.06 s   Iterations: 1          Evidence: same
Test: whp_io                     Result: PASS  Duration: 0.44 s   Iterations: 1          Evidence: same
Test: whp_lifecycle              Result: PASS  Duration: 1.06 s   Iterations: 1          Evidence: same
Test: whp_isolation              Result: PASS  Duration: 1.19 s   Iterations: 1/2/4/8 guests  Evidence: same
Test: cli                        Result: PASS  Duration: 2.72 s   Iterations: 1 suite    Evidence: same
Test: diagnostics                Result: PASS  Duration: 8.71 s   Iterations: 1 suite    Evidence: same
Test: supervisor_death           Result: PASS  Duration: 1.00 s   Iterations: forced kill  Evidence: same
Test: recovery_drill             Result: PASS  Duration: 1.36 s   Iterations: 1 drill    Evidence: same
Test: recovery_tabletop          Result: PASS  Duration: 5.65 s   Iterations: 1 tabletop Evidence: same (owner-signed six-card record exists)
Test: whp_probe_contract         Result: PASS  Duration: 3.46 s   Iterations: 1          Evidence: same
Test: benchmark_schema           Result: PASS  Duration: 7.71 s   Iterations: 1          Evidence: same
Test: benchmark_acceptance       Result: PASS  Duration: 1.70 s   Iterations: frozen CSV Evidence: same (H4 caveat §19)
Test: benchmark_integrity        Result: PASS  Duration: 5.02 s   Iterations: 1          Evidence: same
Test: benchmark_summary          Result: PASS  Duration: 0.92 s   Iterations: 1          Evidence: same
Test: package_verifier           Result: PASS  Duration: 37.66 s  Iterations: 1          Evidence: same
Test: github_unit                Result: PASS  Duration: 26.19 s  Iterations: 116 cases  Evidence: same; standalone re-run 116/116 exit 0
Test: github_pipeline            Result: PASS  Duration: 174.28 s Iterations: 37 cases   Evidence: same; standalone: 1 load flake then 37/37 (§6)
Suite total: PASS 31/31, exit 0, 364.68 s
```

```text
Test: hybrid_benchmark acceptance attempt 1 (2026-11-16, post-CTest saturated host)
Result: FAIL — startup_8 batch_wall p95 632.83 ms > 500 ms gate (retained, not overwritten)
Duration: 30 samples / 3 warmups
Evidence: docs/results/candidate-benchmark-2026-11-16/
```

```text
Test: hybrid_benchmark acceptance attempt 2 (immediate retry, quieter host)
Result: PASS — startup_8 p95 316.38 ms ≤ 500; worker start p95 27.31 ms ≤ 60;
  CPU ratio p95 2.05 (1-VM ≤ 3.0) / 2.41 (8-VM ≤ 3.5); cpu_8 wall p95 177.36 ≤ 250;
  console p95 25.17 ≤ 40, exactly 4,096 bytes; aggregate worker private 15.4 MB ≤ 24 MiB
Duration: 30 samples / 3 warmups, 930 rows
Evidence: docs/results/candidate-benchmark-2026-11-16-retry/ (CSV SHA-256 5b83b4b3ba47d9b167a9cecfa0710e561f5a35f896afc18a26da158d07c347d8)
```

```text
Test: MSVC /analyze static analysis   Result: PASS (clean)  Evidence: docs/results/static-analysis-2026-11-15.{log,md}
Test: AddressSanitizer focused+full   Result: PASS (clean)  Evidence: docs/results/asan-2026-11-15.md and asan-*.log
Test: secrets/ignored-files audit     Result: PASS (clean)  Evidence: campaign audit record, this report §22
```

## 15. Soak Results

Current run (`docs/results/candidate-soak-2026-11-16/`, frozen candidate
`926bfd7f…`, launched 2026-11-16 07:59:53 UTC / 13:29:53 IST):

```text
Duration:        IN PROGRESS — 55.0 minutes actually achieved at report snapshot
                 (07:59:53 → 08:54:53 UTC 2026-11-16). Target 1440 minutes;
                 if uninterrupted it reaches 24 h at 2026-11-17 07:59:53 UTC
                 (13:29:53 IST). Only the achieved duration is claimed as evidence.
Iterations:      72 lifecycle batches (1/2/4/8-VM cycles) completed at snapshot
Successes:       72 / 72
Expected failures: 0 (fault drills are scheduled later in the cycle and have
                 not been reached yet at this snapshot)
Unexpected failures: 0
Crashes:         0
Timeouts:        0
Leaks:           not yet demonstrated at 24 h — snapshot trends flat;
                 prior 6.11-h derived analysis: supervisor +0 B/+0 handles,
                 workers +53,248 B/+0 medians (inside +8 MiB/+8-handle gates)
Orphans:         0 (9 hybrid_vmm processes = 1 supervisor + 8 expected workers)
Memory trend:    flat; 2,628 resource samples at snapshot, latest worker
                 private ~0.9–2.0 MB, handles 57–61
CPU trend:       within prior measured gates (final analyzer verdict pending)
Disk/log growth: linear and bounded (~48 samples/min, one line each)
```

Prior runs (context, not counted toward the current gate):

```text
Run 1: 135.38 min on 8a930961ed526cba427d99b945c89053ebfe19ff1c71d7d11a50c3ac327da27d
       (2026-11-15): 176 batches; gates 4.2/4.3/4.4/4.6 PASS; 4.1/4.5 FAIL
Run 2: 6.11 h on the frozen candidate (began 2026-11-15 16:41 UTC): 480/480
       batches, 0 failures, 17,262 samples — INTERRUPTED by a user-initiated
       host power-off (Windows Event 1074, 2026-11-16 04:18:10 IST). No
       result.json was written, so no analyzer verdict exists; a clearly
       labelled derived analysis is retained at
       docs/results/candidate-soak-backend-rip-2026-11-15-partial-analysis.txt.
       A continuous 24-hour result does NOT exist yet.
```

No `result.json` exists for the current run yet; the analyzer
(`tools/analyze-soak.ps1`) will be run against it on completion. No duration
in this report is inferred from a plan or a projection — projections are
labelled as such above.

## 16. Fuzz Results

- **wire_fuzz:** 50,000 deterministic header/config/reply mutations across
  five seed classes plus eight independent known-invalid checks — 0 crashes,
  0 hangs, 0 invalid-input successes
  (`docs/results/day-5-t7-fuzz-report.md`, `day-5-t7-wire-fuzz.log`).
- **guest_exit_fuzz (new this campaign):** negative matrix over every guest
  fixture — each fails with its own diagnosis, no orphan workers; 16.00 s
  PASS in phase 25.
- **Adversarial RIP probes:** 3 forged terminal RIPs rejected, real-WHP
  ground-truth probe passes (`docs/results/adversarial-real-whp-2026-11-15.log`).
- Caveat (reported, not fixed): M1 — `wire_fuzz` is a fixed regression
  corpus, not an ongoing fuzz campaign (§19).

## 17. Documentation Findings

- Stale current-count claims found and reconciled to the `cmakelists.txt`
  registry: `readme.md` 26/25/14 → **31/30/17**; `docs/integrations/github.md`
  106/36 → **116/37**; `docs/project-status.md` 26/25 → **31/30**;
  `docs/testing-guide.md` counts corrected, **five undocumented registry rows**
  added (`adversarial`, `soak_harness`, `soak_installer`, `guest_exit_fuzz`,
  `doc_links`) and the soak tools' `-ExpectedCandidateSha256` parameterization
  documented. Dated entries appended to `tasks/todo.md` (REM-3 status
  correction, benchmark record, GH count reconciliation).
- Verified: focused `doc_links` run **1/1 PASS** after the edits, plus the
  full-suite run in phase 25.
- `objective.md` was found missing from the tree mid-campaign (untracked,
  never in git); restored byte-identically from four independent session-DB
  copies (lines 1–1492, UTF-8 verified).
- No dated evidence in `docs/results/` was deleted or overwritten; failed
  attempts (benchmark attempt 1, interrupted soak logs, initial 28/31 CTest
  fixture mismatch) are retained beside the passing ones.

## 18. Release Contract Matrix

Full matrix: [`docs/results/release-contract-matrix-2026-11-16.md`](release-contract-matrix-2026-11-16.md)
(14 requirement rows + the contract's predeclared-gate cross-reference;
missing evidence is never marked PASS). Summary of the nine contract gates:

| Contract gate | Status |
|---|---|
| Correctness and security | **PARTIAL** — 31/31 on real WHP, fuzz clean; independent security review unsigned |
| Reliability and errors (continuous 24 h) | **OPEN** — current run in progress, 55.0 min achieved at snapshot |
| Resource growth (+8 MiB / +8 handles) | **PASS** in measured windows (6.11-h derived analysis inside gates); final 24-h window pending |
| Recovery (≤10 min; rollback ≤15 min) | **PARTIAL** — death/timeout drills ≤166 ms, rollback 70.3 s; **host-restart drill NOT RUN** |
| Startup (p95 ≤500 ms / ≤60 ms) | **PASS** host A (316.38 / 27.31 ms, quiet host) |
| CPU ratios | **PASS** host A (1.98/2.05; 2.07/2.41) |
| Memory & capacity (≤24 MiB; wall ≤250 ms) | **PASS** host A (15.4 MB; 177.36 ms) |
| Console (p95 ≤40 ms; exact 4,096 B) | **PASS** host A (25.17 ms, exact bytes) |
| Delivery (indexing, runbook, rehearsal, signed decision) | **OPEN** — REM-4 rehearsal used a prior artifact; no owner commit, clean-checkout package, or signed Day 7 decision |

Host matrix: row A qualified; **row B unqualified — contract states absence
of a qualified row B is no-go.**

## 19. Remaining Risks

Reported, not fixed (by campaign rule — P3/residual findings are reported,
never silently fixed or hidden):

- **F6** journal retention growth (dev-only paths) — unbounded over long dev runs.
- **F7** unbounded Check Run report retries — can spin under a persistently failing API.
- **F9** reattach path skips identity/installation re-authorization — most security-relevant residual.
- **F10** mock-API shared-list race (test-only; can cause spurious test failures).
- **F11** legacy journal record can throw under StrictMode in the immutability check.
- **F12** config drift: four dead example keys; size limits read but never validated.
- **F13** single-threaded webhook ingress — one slow client delays all deliveries.
- **H1** 20 of 27 CLI scenario invocations assert only the exit code.
- **H3** row B is an approved host but packaging tooling hard-codes row A.
- **H4** `benchmark_acceptance` validates a frozen CSV; a live benchmark run is never threshold-checked by the test.
- **H6** fork pull requests get zero hardware coverage and still go green.
- **M1** `wire_fuzz` is a fixed regression corpus, not a fuzz campaign.
- **M2** `Assert-Throws` in the GitHub unit suite accepts any exception.
- **M4** the documented 5-second control bound is only checked as 4 s ≤ t < 8 s (implementation 5 s; `tests/worker_tests.cpp:126`).
- **M5** the recovery-timeout bound is effectively vacuous and its evidence record is never consumed.
- **Operational:** `github_pipeline` cancellation case is timing-sensitive
  under load (one recorded flake, pass on retry); the host has nightly
  power-offs (Nov 14/15/16) — continuity risk to the in-progress 24-h soak.

## 20. Environmentally Blocked Tests

- **Host-restart drill (contract gate 4.5): NOT RUN / ENVIRONMENTALLY
  BLOCKED** — `run-soak.ps1` cannot reboot the host and no reboot has been
  performed in this environment.
- **Row B qualification (second host, Devaansh's laptop): ENVIRONMENTALLY
  BLOCKED** — no second physical machine is reachable from this session;
  the contract makes it a mandatory no-go gate.
- **Real GitHub API / Actions validation: ENVIRONMENTALLY BLOCKED** —
  requires owner credentials and authorization; all GitHub evidence is
  local mock/fake-pipe only and is labelled so everywhere.
- **Independent security review: REQUIRES HUMAN ACCEPTANCE** — needs a
  reviewer other than the implementing agent.
- **Host sleep/power-off during soak:** the nightly power-off pattern is an
  environmental continuity risk, not a test result.

## 21. Human Decisions Required

1. **Owner authorization to commit/push** the 36 modified + 45 untracked
   files and create the release commit (campaign rules forbid it).
2. **Clean-checkout candidate package build** from that commit + package
   verification (owner-authorized step).
3. **Host-restart drill scheduling** — a real reboot must be run and its
   evidence captured (gate 4.5).
4. **Row B qualification** — provide the second host, run the matrix on it,
   or amend the contract via a new version with fresh evidence (thresholds
   may not be silently changed after RC results).
5. **Independent security review** assignment and sign-off on the new changes.
6. **Current-artifact rollback rehearsal** on the frozen candidate (the
   existing REM-4 rehearsal used a prior artifact).
7. **Day 7 go/no-go decision** by the release owner after 1–6; the archived
   decision is NO-GO and this report does not change it.
8. **Soak continuity** — keep the host powered on until
   2026-11-17 07:59:53 UTC and avoid `opencode service stop/restart`.

## 22. Files Changed

Modified (36): `cmakelists.txt`; `docs/integrations/github-deployment.md`,
`github-security.md`, `github-validation.md`, `github.md`;
`docs/project-status.md`; `docs/release-gate-checklist.md`;
`docs/release-risk-register.md`; `docs/results/rem3-soak-2026-11-12.md`;
`docs/testing-guide.md`; `include/hybrid/backend.hpp`;
`integration/github/atlasgithub.atlas.psm1`, `atlasadapter.ps1`,
`common.psm1`, `jobs.psm1`, `policy.psm1`, `service.ps1`, `service.psm1`;
`integration/github/config/service.example.json`; `publication/landing.md`;
`readme.md`; `src/backend.cpp`; `src/vm.cpp`; `src/worker_vm.cpp`;
`tasks/todo.md`; `tests/hardware_tests.cpp`;
`tests/integration/atlasgithub.pipeline.ps1`, `atlasgithub.unit.ps1`;
`tests/package-verifier-tests.ps1`; `tests/soak-harness-tests.ps1`;
`tests/worker_fixture.cpp`; `tools/analyze-soak.ps1`;
`tools/package-release.ps1`; `tools/soak-supervisor-install.ps1`;
`tools/soak-supervisor.ps1`; `tools/verify-release-package.ps1`.

Untracked (45): `objective.md` (restored); new tests
(`tests/adversarial_fixture.cpp`, `tests/adversarial_tests.cpp`,
`tests/guest-exit-fuzz-tests.ps1`, `tests/soak-supervisor-install-tests.ps1`);
dated evidence under `docs/results/` — 7 finding docs, 10 CTest logs,
benchmark directories (`candidate-benchmark-2026-11-15/`,
`candidate-benchmark-2026-11-16/` failed attempt,
`candidate-benchmark-2026-11-16-retry/` passing attempt), soak directories
(`candidate-soak-2026-11-15/`, `candidate-soak-2026-11-16/` active,
`candidate-soak-backend-rip-2026-11-15/` + launch/stdout/stderr logs +
partial analysis), ASan/static-analysis/debug logs, matrices
(`candidate-release-matrix-2026-11-15.md`,
`release-contract-matrix-2026-11-16.md`), and this report.

No other files were created outside `docs/results/`, `tests/`, and temp
directories; no failing evidence was deleted (absolute rules 4/15/16).

## 23. Final Qualification Verdict

```text
NO-GO
```

Distinguished by cause:

- **Engineering correctness: ESTABLISHED.** 31/31 Release CTest on real WHP,
  116/116 unit + 37/37 pipeline GitHub cases, quiet-host benchmark passing
  every contract threshold, clean `/analyze` and ASan, zero unresolved fuzz
  findings, 11 fixed defects each with a reattacking regression, and 0
  failures across every measured soak window (176 + 480 + 72 batches to date).
- **Qualification evidence: INCOMPLETE.** No continuous 24-hour soak result
  exists (current run in progress, 55.0 min achieved); no host-restart drill;
  rollback rehearsal only on a prior artifact; no owner-authorized commit or
  clean-checkout package.
- **Owner-controlled external actions: PENDING.** Commit/push, package
  build, independent security review, Day 7 decision.
- **Unexecuted environmental gates: BLOCKED.** Row B second-host
  qualification (contract-mandatory no-go gate) and the host-restart drill
  cannot be executed from this environment.

## 24. Why

Evidence for each verdict component:

1. **Contract mandates it.** `docs/release-contract.md`: "A second host must
   be approved and tested before the Day 7 go decision; without it the
   decision is no-go." Row B is unqualified (§20) → contract-mandated NO-GO.
   The archived Day 7 decision (`docs/archive/day-7-final-run-report.md`) is
   already NO-GO for gates on Host B, 24-h soak/host reboot, 8-VM performance,
   and rollback rehearsal.
2. **Gate 4.1 (continuous 24 h) is open.** The only prior long run on the
   frozen candidate was interrupted at 6.11 h by a user-initiated power-off
   (Event 1074) with no `result.json`; the current run has achieved 55.0
   minutes at snapshot. Claiming 24 hours now would violate absolute rule 2.
3. **Gate 4.5 (host-restart drill) has never run** (§20); claiming recovery
   evidence without the drill would silently redefine success (rule 10).
4. **Performance/recovery/resource gates that CAN run here have passed** and
   are cited with exact numbers and file hashes (§14, §18) — so this is not
   an engineering-correctness NO-GO: every defect found was reproduced,
   fixed, reattacked, and regression-tested (rules 13/15), and no test was
   weakened (rules 5/6).
5. **Nothing was faked or hidden.** The failed benchmark attempt, the
   interrupted soak, the single pipeline flake, the 28/31 initial fixture
   mismatch, and all 15 unfixed residuals are retained and reported here
   (rules 1/4/20).

**Path to re-evaluation (not a claim of readiness):** finish the 24-hour
soak with `result.json`, run the host-restart drill, qualify row B, rehearse
rollback on the current artifact, obtain the independent security review,
then owner-authorized commit + clean-checkout package → the release owner
re-runs the Phase 26 decision against this evidence.
