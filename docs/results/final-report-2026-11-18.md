# ATLAS FULL-SYSTEM SOAK & ADVERSARIAL AUDIT

Campaign report — 2026-11-18. Snapshot time for all live figures:
**2026-11-18 10:20 IST (04:50 UTC)**. Every duration below is an actually
observed duration; no duration is estimated or projected unless explicitly
labelled as such. Derived figures are labelled **DERIVED** and are never
presented as an analyzer verdict.

This report supersedes [`final-report-2026-11-16.md`](final-report-2026-11-16.md)
for repository state, test results, soak results and the release contract
matrix. That report is retained unmodified as dated evidence; its sections 15,
18 and 23 described a soak that was then in progress and predate the
2026-11-18 owner decision recorded in §21 below.

## 1. Executive Summary

**What was attacked.** The full Atlas system on real Windows Hypervisor
Platform: supervisor/worker lifecycle, the WHP backend and guest exit paths,
multi-VM isolation at identical GPAs, the CLI/diagnostics/policy surface, the
journal and IPC control pipe, the soak harness, its analyzer and its
host-restart supervisor, the benchmark/package tooling, the host-B
qualification instrument, and the complete GitHub integration (service, jobs,
policy, webhook, adapter, mock API) — plus the adversarial scenario matrix
(A/B/C), a 50,000-mutation wire corpus, a guest-exit negative fuzz matrix, and
five long-soak attempts totalling **30 h 56 min** of measured run time.

**What broke.** 25 distinct defects fixed this campaign across C++ and
PowerShell, plus 15 reported-unfixed residuals and 8 test-quality findings.
The most serious: a false `halted` success for forged terminal RIPs in the WHP
backend (P1); a soak supervisor that treated a persisted restart-armed phase as
authority to **reboot the host** (P1, latent — no supervisor was installed on
this host); a GitHub adapter pipe read timeout during serialization (P1); an
uncertain Check Run POST that could double-post (P2); worker frame deadlines
checked only after a failed peek, letting a trickling peer hold a control
transaction past its bound (P2); a worker that lingered after a cleanup-stage
failure with WHP guest RAM still mapped (P2); precheck failures that produced
no GitHub-visible result at all (P2); a 16-runspace journal-writer
sharing-violation exhaustion (P2); a policy admission gap accepting
zero/negative/shorter `job_timeout_ms` (P2); a 32-character VM-name prefix
erasing job IDs (P2); a soak analyzer that missed workers absent from samples
and could still exit 0 on failing gates (P2); unbounded GitHub REST response
bytes before buffering (P2); a host-B kit with no independent root of trust
(P2); and the 13-finding GitHub series F1–F13 (one P1, two P2, ten P3).
Documentation carried stale test counts (26/25/14, 106/36) that no longer
matched the registry.

**What was fixed.** 25 defects fixed with regression tests that reattack each
fix — the original 13 (backend exact-RIP check, adversarial real-WHP ground
truth, per-path named-mutex journal writer, adapter health event-type check,
adapter semaphore ownership on timeout, policy outer-deadline admission
validation, VM-name prefix validation, soak-analyzer plan-required workers, and
GitHub F1/F2/F3/F4/F5/F8) plus 12 from the second-pass pre-release review
(worker frame deadline, worker exit-after-cleanup, structured cleanup
diagnostic, REST response bounding, precheck-failure reporting, uncertain-create
marker, queue 503-before-create, VM ownership binding, policy numeric bounds,
host-B kit root of trust, soak-supervisor reboot authority, analyzer exit code).
Full Release CTest passes **31/31 (412.51 s)** at merged HEAD; `github_unit`
**134/134**, `github_pipeline` **38/38**, `doc_links` **126 documents / 977
relative links / 0 broken**; PR CI passes both `Build and host-only tests`
(3 m 38 s) and `Real WHP hardware tests` (9 m 31 s); MSVC `/analyze` and ASan
runs are clean; no fuzz crash, hang, or invalid-input success remains.

**What remains.** Seven GitHub P3 residuals (F6/F7/F9/F10–F13) and eight
test-quality findings (H1/H3/H4/H6/M1/M2/M4/M5) are reported, not fixed, by
campaign rule. Qualification evidence is incomplete and, for the central gate,
**owner-deferred**: the contract-mandatory **continuous 24-hour soak does not
exist** — the longest attempt reached **18 h 55 min 29 s** and ended on host
power loss with no `result.json`, and on 2026-11-18 the release owner decided
**not to re-attempt it on this host** because this machine's supply has cut
short every attempt. The **host-restart drill has not run**, **row B is
unqualified** (contract says absence is no-go), the current-artifact rollback
rehearsal and owner-authorized clean-checkout package do not exist, and the
independent security review is unsigned. Verdict: **NO-GO** (§23) — driven by
qualification-evidence and environmental gates, not by engineering
correctness.

## 2. Repository State

- **HEAD:** `91c84a603a1f9dbf033c219b86889bea9b6d2ac4`
- **Branch:** `fix/github-bounded-api-response` — identical to
  `origin/fix/github-bounded-api-response`; **no unpushed commits**.
- **Working tree:** **clean**. Only two untracked files remain:
  `objective.md` and `goal.md`. Zero modified, zero staged.
- **Pre-existing modifications:** none outstanding. The 36 modified / 45
  untracked files reported at the 2026-11-16 snapshot have since been
  committed through PRs #31–#37. `git status --porcelain=v1` at snapshot shows
  only the two untracked specs above.
- **Audit modifications:** 30 commits and **98 files changed (+15,134 / −674)**
  since the previous report's HEAD `fb4406b` (which is an ancestor of HEAD).
  These are already committed; no uncommitted audit work exists.
- **Pull requests:** #31–#36 **merged** (merge commits `c31c2b6`, …,
  `48c88eb` for #35, `7c1a00f` for #36); **#37 open and green**. Post-merge CI
  on `main` is green.
- **Git-write operations by this session:** none. No commit, push, reset,
  rebase, stash, or external GitHub action was performed by this session at
  any point; the commits above were made by the parallel working session in
  the same tree.
- **Frozen candidate:** `hybrid_vmm.exe` SHA-256
  `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`,
  re-verified byte-identical against a clean Release rebuild at `f024334`;
  `hybrid_benchmark.exe` SHA-256
  `3c6b4639445f7a01b35865f8ccdadcf7e88f475b584421619be4103e8cfec83a`.

## 3. System Areas Audited

1. Supervisor process lifecycle, command protocol, and death/recovery.
2. Worker process lifecycle, VM create/start/shutdown, handle ownership,
   frame-transport deadlines, cleanup-failure exit behaviour.
3. WHP backend: partition setup, vCPU, run loop, exit handling, halt/RIP
   classification, memory mapping.
4. Guest isolation: code-write, data-execute, unmapped faults, identical-GPA
   multi-VM, 32-bit address wraparound.
5. Multi-VM budget/policy engine (8-VM, 128 MiB cap, deadline admission) and
   workload-policy input validation.
6. CLI surface and scenario runner; diagnostics schema and reporting.
7. Journal durability: append, read, immutability checks, sharing violations,
   16-runspace concurrent writers, offline compaction.
8. IPC control pipe: commands, cancellation, timeouts, adapter transport,
   ownership of replies.
9. Soak harness (`run-soak`, `soak-supervisor`, installer), its analyzer's
   evidence rules, and the host-restart drill's authorization gate.
10. Benchmark tooling: schema, acceptance, integrity, summary.
11. Release packaging/verification tooling (`package-release`,
    `verify-release-package`, package verifier tests) and the host-B
    qualification kit/instrument.
12. GitHub integration end to end: `service.ps1/.psm1`, `jobs.psm1`,
    `policy.psm1`, `webhook.psm1`, `common.psm1`, `atlas.psm1`,
    `atlasadapter.ps1`, config loader, mock API, journal compaction tool,
    unit + pipeline suites, REST response handling.
13. Documentation set (readme, testing guide, project status, integration
    docs, contract, matrices, publication policy) and cross-link integrity.
14. Static analysis (MSVC `/analyze`), AddressSanitizer runs, secrets/ignored
    files audit, fuzz corpora.

## 4. Bugs Found

Rows `C*`, `G*`, `F*` are the first-pass campaign findings. Rows `W*`, `A*`,
`B*`, `Q*`, `R*` are the second-pass pre-release review findings of
2026-11-17/18. Severity is the campaign's judgement, stated per row.

| ID | Severity | Area | Reproduced? | Fixed? | Regression Test | Status |
|---|---|---|---|---|---|---|
| C1 | P1 | WHP backend: forged terminal RIP reported as `halted` false success | Yes — deterministic, 3 forged RIPs | Yes — exact loaded-payload RIP check (`src/backend.cpp`, `include/hybrid/backend.hpp`) | `adversarial` real-WHP ground-truth probe rejects 3 forged RIPs; real `whp_smoke` still halts | **Fixed** — 31/31 |
| C2 | P2 | Adversarial fixture could pass without real-WHP ground truth | Yes | Yes — default mode runs the real-WHP probe; CI label → hardware runner | `adversarial` suite (8.42 s) | **Fixed** |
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
| W1 | P2 | Worker frame reader checked its deadline only after a failed peek — a trickling peer could hold a control transaction past its 50 ms bound (slow-loris) | Yes — new fixture writes 1 byte/10 ms against a 50 ms deadline | Yes (`86e7f96`, `src/worker_transport.cpp`): deadline checked on entry and after every partial read; poll wait bounded at 2 ms instead of `INFINITE` | `tests/worker_tests.cpp` requires the read to time out **and** to do so within 1 s | **Fixed** — 31/31 at HEAD |
| W2 | P2 | Worker published a failed VM reply with `failure_stage=cleanup` and then **lingered**, leaving WHP guest RAM mapped | Yes — code-path review | Yes (`86e7f96`, `src/worker_server.cpp`): worker exits so process teardown releases the partition | `worker_faults` / `workers` suites | **Fixed** — 31/31 at HEAD |
| W3 | P3 | Failed termination appended a bare diagnostic string instead of the structured one | Yes | Yes (`86e7f96`, `src/worker_vm.cpp`), still bounded to 4000 bytes | `workers` suite | **Fixed** |
| A1 | P2 | GitHub REST response bytes were buffered without a bound | Yes | Yes (`f024334`, `integration/github/atlasgithub.common.psm1`): bounded before buffering, mock API extended | `github_unit` grew by these cases | **Fixed** — 134/134 at HEAD |
| B1 | P2 | A precheck failure (credentials, token mint, repository/installation lookup, Check Run confirmation) ended in a terminal state with **no GitHub-visible result** | Yes — review finding | Yes (`dfb2177`): journals to `REPORTING_FAILED` with a durable FAILED result; recovery publishes a terminal failure without re-executing the guest | `github_unit` precheck-failure-then-recovered-Check-Run case; 2 pipeline cases | **Fixed** — 134/134, 38/38 |
| B2 | P2 | An **uncertain** Check Run POST outcome could be blindly re-posted on restart → duplicate run | Yes — review finding | Yes (`dfb2177`): `check_create_attempted` marker before every non-idempotent POST; restart searches GitHub for the exact App/job/commit/check name and never blind-posts; clearing the marker needs operator confirmation | `github_unit` uncertain-create marker case | **Fixed** |
| B3 | P2 | A full queue journal-REJECTED then answered **202**, so the capacity rejection was deduplicated and never redelivered | Yes — review finding | Yes (`dfb2177`): 503 answered **before** any job is created or journalled; the journal-REJECTED-then-202 path is gone | `github_unit` queue cases; docs' queue row and failure-stage table follow the code | **Fixed** |
| B4 | P2 | Adapter inspected and **reused** a pre-existing VM whose owner, policy fingerprint, payload, RAM or deadline did not match the request | Yes — review finding | Yes (`dfb2177`): mismatch is refused instead of silently reused; owner table cleared on cleanup | `github_unit` VM-ownership cases | **Fixed** |
| B5 | P2 | `Import-AtlasPolicy` accepted unbounded/fractional/missing `ram_kib`, `deadline_ms`, `seed`, `max_console_bytes` before fingerprinting; result parsing did not treat `rax` as `uint64` | Yes — review finding | Yes (`dfb2177`): bounded-integer validation, `expect.outcome=halted` required for approved positives, `rax` parsed as `uint64`, console output bounds enforced | `github_unit` policy-bound rejections | **Fixed** |
| Q1 | P2 | Host-B qualification kit had **no independent root of trust** — the operator ran the script from the kit it was meant to verify | Yes — review finding | Yes (`dc6568d`): `-ExpectedKitSha256` and `-ExpectedCandidateCommit` required before extraction/execution; `qualified_host_b` stays false until the owner confirms the machine and records a separate decision; `-VerifyKitOnly` for transfer integrity | Parse-checked; **the instrument runs on host B and has not been re-executed against the new parameters** | **Fixed, not yet re-executed** |
| R1 | P1 | `soak-supervisor.ps1` treated a persisted `restart-armed` phase as authority to **reboot the host**; an interrupted or legacy state could fire a reboot | Yes — code-path review | Yes (`b1e6ff5`): `soak-complete` written only on harness exit 0 and only the same invocation may proceed; legacy `restart-armed` refuses and goes to `failed`; `Assert-SoakReadyForRestart` gates on both result files, matching hashes, agreeing run IDs, elapsed ≥ 1440 min, `missing_required_evidence == ["host-restart"]`, gates 4.1–4.4 and 4.6 passing, and a pre-restart WHP probe exiting 0 | `tests/soak-harness-tests.ps1` + full suite | **Fixed** — 31/31 at HEAD. **Latent in this environment**: no supervisor is installed and no logon hook is armed, so the path could not fire during any run here |
| R2 | P2 | `analyze-soak.ps1` wrote a warning and could **exit 0** when gates failed and `-AllowPartial` was absent | Yes — review finding | Yes (`b1e6ff5`): it now throws; `run-soak.ps1` passes `-AllowPartial` at both call sites so the in-flight harness path is unchanged | `soak_harness` case runs the analyzer without `-AllowPartial` against a failing fixture and requires a non-zero exit plus a persisted non-passing summary | **Fixed** — 31/31 at HEAD |
| F6 | P3 | Journal retention growth on dev-only paths | Yes | **No — accepted residual** | none | Reported (§19) |
| F7 | P3 | Unbounded Check Run report retries | Yes | **No — accepted residual** | none | Reported (§19) |
| F9 | P3 | Reattach path skips identity/installation re-authorization | Yes | **No — accepted residual** | none (suggested regression documented) | Reported (§19) |
| F10 | P3 | Mock GitHub API mutates shared `List[object]` from two runspaces unsynchronized (test-only) | Yes | **No** | none | Reported (§19) |
| F11 | P3 | `Read-AtlasJournal` immutability check dereferences fields a legacy record may lack (StrictMode throw) | Yes | **No** | none | Reported (§19) |
| F12 | P3 | Config drift: dead example keys; `max_head_bytes`/`max_body_bytes` read but never validated | Yes | **No** | none | Reported (§19) |
| F13 | P3 | Webhook ingress single-threaded: one slow client delays every delivery | Yes | **No** | none | Reported (§19) |

**Totals:** 25 distinct defects fixed (13 first-pass, 4 prior-campaign grouped
as one row, 12 second-pass), 7 GitHub P3 residuals reported, 8 test-quality
findings reported in §19. No failing test was weakened or deleted; no sanitizer
finding was suppressed; every fix was reattacked by its regression.

## 5. Security Findings

- **Fixed:** F3 (correct 5xx error classification), F4/G4 (VM-name
  validation), F8/G6 (DeliveryId validation), F5/G5 (bounded supervisor
  stderr), G7 (health false positive), G9 (policy deadline admission), C1
  (forged-RIP false success — a spoofing-class defect), **A1** (unbounded REST
  response buffering — a memory-exhaustion class defect), **B2** (uncertain
  create → duplicate Check Run), **B4** (silent reuse of a VM that does not
  match the request's identity/policy), **B5** (unvalidated policy numerics),
  **Q1** (qualification kit without an independent root of trust — an
  integrity-of-evidence defect), **R1** (stale state authorizing a host
  reboot).
- **Reported, not fixed:** F9 (reattach skips re-authorization — the most
  security-relevant residual), F12 (unvalidated size limits), F7 (unbounded
  retries — availability), F6 (unbounded dev-only journal growth).
- **Posture evidence:** MSVC `/analyze` clean
  (`docs/results/static-analysis-2026-11-15.log`, `.md`); ASan runs clean
  (`docs/results/asan-2026-11-15.md` + logs); secrets/ignored-file audit
  clean (no tokens/keys/dumps/`.env` outside `build/`); zero unresolved fuzz
  crash/hang/invalid-input success; a leaked personal address in an
  unpublished draft was removed on 2026-11-18 (§17).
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
- **W1** frame-deadline check ordered after a failed peek — fixed so a
  slow-loris peer cannot hold a control transaction indefinitely.
- **B2** uncertain-create double-POST race across a service restart — fixed
  with a persisted attempt marker and search-before-post.
- `github_pipeline` cancellation case timed out **once** under concurrent
  soak load and passed on immediate retry — a timing sensitivity under load,
  honestly recorded in `tasks/todo.md`; timing-sensitive cases assume a quiet
  host as the testing guide states.

## 7. Lifecycle Findings

- Prior F1 deadline reclassification (scheduler clock after `Backend::run`)
  — fixed; F2 `Vm::start()` publish-without-notify — fixed.
- F9 reattach skips re-authorization — reported residual.
- Measured recovery: forced supervisor death **166 ms**, forced worker death
  **60 ms**, control-timeout recovery **107 ms** (135-minute run); all far
  inside the 10-minute contract bound.
- Lifecycle matrix (create/start/halt/fault/reattach/cancel) exercised across
  all five soak attempts: **0 lifecycle failures in every measured window**,
  the largest being 1,488 consecutive passing batches over 18 h 55 min 29 s.
- **W2** fixes a lifecycle hole where a cleanup-stage failure did not end the
  worker process.

## 8. Resource Leak Findings

- **DERIVED (not an analyzer verdict), 18 h 55 min 29 s attempt:** supervisor
  first-hour vs last-hour median **+0 B private, +0 handles** (847,872 →
  847,872 B; handles constant at 92 for the whole run). Workers: median
  **+65,536 B (+0.0625 MiB), +0 handles** (929,792 → 995,328 B; 57 → 57).
  Both are far inside the contract's **+8 MiB / +8 handles** gates. Computed
  from `build/soak-evidence-2026-11-17/resource-samples.jsonl` (53,496
  samples: 5,944 supervisor + 47,552 worker).
- Supervisor whole-run private range 741,376–913,408 B; worker range
  643,072–2,187,264 B (active-worker median 2,076,672 B); handles ranges
  92–92 and 49–61 respectively. No monotonic growth.
- Prior 6.11-hour derived analysis: supervisor +0 B / +0 handles, workers
  +53,248 B / +0 handles medians — consistent with the above.
- 135-minute analyzer run passed its first/last-hour plateau comparisons.
- G11 (analyzer could omit declared workers) and **R2** (analyzer could exit 0
  on failing gates) are both fixed so evidence gaps and failed gates cannot
  pass silently.
- F6 unbounded journal retention (dev-only) — reported residual, not fixed.
- 0 orphan processes in every measured window (176 + 480 + 1,488 batches and
  the intervening attempts).

## 9. WHP Findings

- **C1** forged-terminal-RIP false `halted` — the campaign's most serious
  WHP-path defect; fixed with an exact loaded-payload RIP check and
  reattacked by three forged RIPs plus the real-WHP probe.
- All real-WHP tests pass on host A: `whp_setup`, `whp_smoke`, `whp_io`,
  `whp_lifecycle`, `whp_isolation`, `whp_probe_contract` (17 `hardware`-label
  tests, 290.85 s of the 412.51 s suite at HEAD).
- The PR CI job **`Real WHP hardware tests` passed in 9 m 31 s** on
  2026-11-18 (run 44236996768, PR #37), having previously been queued behind
  an offline self-hosted runner.
- Host A physical-vs-nested WHP state is recorded as unknown, not assumed
  (contract matrix rule).

## 10. IPC Findings

- F1 pipe read timeout — fixed (P1).
- G7 health event-type confusion and G8 semaphore ownership — fixed.
- **W1** frame-deadline ordering — fixed.
- F13 single-threaded webhook ingress — reported residual.
- Control-pipe cancellation, adapter refusal, and envelope-vs-reply
  translation covered by dedicated pipeline/unit cases.

## 11. Multi-VM Findings

- G4 VM-name collision at 32-character prefixes — fixed; distinct concurrent
  jobs now keep distinct names.
- **B4** fixes silent reuse of a pre-existing VM that does not match the
  request's owner, policy fingerprint, payload, RAM or deadline.
- `whp_isolation` (1/2/4/8 guests at identical GPAs, 32-bit wraparound) and
  the 8-VM/128 MiB budget admission pass; `policy` validates payload, name,
  RAM, deadline; **B5** adds bounded-integer validation of the policy's
  numeric inputs before fingerprinting.
- Benchmark 8-VM gates pass on the frozen candidate (§14): CPU ratio
  p95 2.41 ≤ 3.5, wall p95 177.36 ms ≤ 250 ms, aggregate worker private
  15.4 MB ≤ 24 MiB.

## 12. Supervisor/Worker Failure Findings

- `supervisor_death`, `recovery_drill`, `recovery_tabletop`,
  `recovery_timeout`, `worker_faults` (launch-failure handle leaks, repeated
  create/shutdown) all pass at HEAD (0.65–7.51 s each).
- Forced-death recovery measured at 166 ms / 60 ms / 107 ms (§7).
- **W2** ensures a worker cannot survive its own cleanup-stage failure.
- **R1** removes a latent path by which a stale supervisor phase could have
  rebooted the host mid-campaign; **R2** removes the analyzer's silent-pass
  path. Both are validated by `soak_harness` and the full suite at HEAD.
- 0 orphans, 0 crashes across all soak windows to date.

## 13. GitHub Integration Findings

First-pass series, status per §4: **F1–F5, F8 fixed**; **F6, F7, F9, F10–F13
reported residuals**. Second-pass review fixes: **A1, B1, B2, B3, B4, B5**
(all fixed, §4). Finding docs (all dated 2026-11-15):
`github-adapter-health-finding`, `github-adapter-timeout-finding`,
`github-policy-timeout-finding`, `github-vm-name-collision-finding`,
`soak-worker-evidence-finding`.

Suites at HEAD: `github_unit` **134/134 exit 0** (re-run standalone for this
report at 10:18 IST), `github_pipeline` **38/38** with a zero-case/count-drift
guard (retained log `build/postmerge-pipeline-2026-11-18.log`).

**All GitHub evidence is local/mock** — a mock API and fake pipe; no real
GitHub API call was made or claimed (absolute rule 3). The 2026-11-17/18
changes added a journal-compaction tool
(`tools/compact-atlas-github-journal.ps1`, exclusive lease, staged write,
replay validation, same-volume atomic replacement).

## 14. Test Results

Full Release CTest at merged HEAD — evidence:
`build/postmerge-ctest-2026-11-18.log` (**31/31, 100 % passed, 0 failed,
412.51 s**, run 2026-11-18 09:05 IST):

```text
Test: policy                     Result: PASS  Duration: 0.32 s   Iterations: 1 suite    Evidence: build/postmerge-ctest-2026-11-18.log
Test: wire                       Result: PASS  Duration: 0.07 s   Iterations: 1 suite    Evidence: same
Test: wire_fuzz                  Result: PASS  Duration: 0.29 s   Iterations: 50,000 mutations  Evidence: same + day-5-t7-fuzz-report.md
Test: worker_launch              Result: PASS  Duration: 0.28 s   Iterations: 1 suite    Evidence: same
Test: adversarial                Result: PASS  Duration: 8.42 s   Iterations: full matrix incl. real-WHP probe  Evidence: same
Test: soak_harness               Result: PASS  Duration: 20.56 s  Iterations: 1 suite + new analyzer non-zero-exit case  Evidence: same
Test: soak_installer             Result: PASS  Duration: 2.33 s   Iterations: 1 suite    Evidence: same
Test: guest_exit_fuzz            Result: PASS  Duration: 5.56 s   Iterations: negative matrix, all fixtures  Evidence: same
Test: doc_links                  Result: PASS  Duration: 2.20 s   Iterations: 1 run      Evidence: same; standalone re-run 126 docs / 977 links / 0 broken, exit 0
Test: workers                    Result: PASS  Duration: 5.86 s   Iterations: 1 suite incl. W1 trickle-peer fixture  Evidence: same
Test: worker_faults              Result: PASS  Duration: 7.51 s   Iterations: 60-case fault matrix  Evidence: same
Test: worker_terminal_replies    Result: PASS  Duration: 0.73 s   Iterations: 1 suite    Evidence: same
Test: recovery_timeout           Result: PASS  Duration: 5.12 s   Iterations: 5 s bound + fresh smoke  Evidence: same
Test: whp_setup                  Result: PASS  Duration: 0.10 s   Iterations: 1          Evidence: same
Test: whp_smoke                  Result: PASS  Duration: 0.02 s   Iterations: 1          Evidence: same
Test: whp_io                     Result: PASS  Duration: 0.37 s   Iterations: 1          Evidence: same
Test: whp_lifecycle              Result: PASS  Duration: 0.91 s   Iterations: 1          Evidence: same
Test: whp_isolation              Result: PASS  Duration: 1.65 s   Iterations: 1/2/4/8 guests  Evidence: same
Test: cli                        Result: PASS  Duration: 2.53 s   Iterations: 1 suite    Evidence: same
Test: diagnostics                Result: PASS  Duration: 9.04 s   Iterations: 1 suite    Evidence: same
Test: supervisor_death           Result: PASS  Duration: 0.65 s   Iterations: forced kill  Evidence: same
Test: recovery_drill             Result: PASS  Duration: 0.95 s   Iterations: 1 drill    Evidence: same
Test: recovery_tabletop          Result: PASS  Duration: 3.60 s   Iterations: 1 tabletop Evidence: same (owner-signed six-card record exists)
Test: whp_probe_contract         Result: PASS  Duration: 2.51 s   Iterations: 1          Evidence: same
Test: benchmark_schema           Result: PASS  Duration: 6.71 s   Iterations: 1          Evidence: same
Test: benchmark_acceptance       Result: PASS  Duration: 0.94 s   Iterations: frozen CSV Evidence: same (H4 caveat §19)
Test: benchmark_integrity        Result: PASS  Duration: 3.49 s   Iterations: 1          Evidence: same
Test: benchmark_summary          Result: PASS  Duration: 0.30 s   Iterations: 1          Evidence: same
Test: package_verifier           Result: PASS  Duration: 22.93 s  Iterations: 1          Evidence: same
Test: github_unit                Result: PASS  Duration: 81.57 s  Iterations: 134 cases  Evidence: same; standalone re-run 134/134 exit 0
Test: github_pipeline            Result: PASS  Duration: 214.89 s Iterations: 38 cases   Evidence: same + build/postmerge-pipeline-2026-11-18.log (38/38)
Suite total: PASS 31/31, exit 0, 412.51 s  (hardware label: 17 tests, 290.85 s)
```

```text
Test: PR CI — Build and host-only tests     Result: PASS  Duration: 3m38s   Evidence: actions/runs/44236996768 (PR #37)
Test: PR CI — Real WHP hardware tests       Result: PASS  Duration: 9m31s   Evidence: same
Test: PR CI — Required checks               Result: PASS  Duration: 6s      Evidence: same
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

**Qualification of these results:** every number above was re-measured for this
report at HEAD `91c84a6` except the benchmark pair and the `/analyze`/ASan
runs, which are dated evidence for the hashes they name. The earlier
`candidate-ctest-2026-11-16-phase25.log` (31/31, 364.68 s) is retained in the
evidence archive and describes the same frozen candidate.

## 15. Soak Results

**The 24-hour gate is not met and is owner-deferred.** Five attempts exist on
or around the frozen candidate; none produced a `result.json`, so **no
`tools/analyze-soak.ps1` verdict exists for any of them** and gates 4.1–4.4
and 4.6 are not closed by any of them.

```text
Longest attempt — run 44c3d727f3a74cbc8c9b5212f7bb150b (attempt 3):
Duration:        18 h 55 min 29 s  (68,129 s) ACTUALLY ACHIEVED
                 2026-11-17T05:59:58Z → 2026-11-18T00:55:27Z
                 Target 1440 min; ended 5 h 4 min 31 s short of the deadline.
                 Launched as a managed background shell (harness PID 17732,
                 watchdog PID 34276); survived every turn boundary.
Iterations:      1,488 lifecycle batches = 372 cycles × {1,2,4,8} VMs (372 each)
Successes:       1,488 / 1,488  (100 %)
Expected failures: 0
Unexpected failures: 0
Crashes:         0
Timeouts:        0
Leaks:           DERIVED (not an analyzer verdict) — supervisor +0 B / +0
                 handles first vs last hour; workers +65,536 B (+0.0625 MiB) /
                 +0 handles. Both inside the +8 MiB / +8-handle gates.
Orphans:         0 — every guest returned stopped/none; worker PIDs gone
                 after cleanup; final samples show workers inactive
Memory trend:    flat (numbers above); supervisor handles constant at 92 for
                 the entire 18 h 55 min; worker handles 49–61 with no drift
CPU trend:       NOT MEASURED — resource-samples.jsonl records private_bytes
                 and handles only. CPU gates are covered by the benchmark (§14).
Disk/log growth: 2,980 files / 49,353,309 bytes over the run (~47 MiB),
                 linear and bounded; sample interval median 12.3 s, max 31.1 s
Evidence:        build/soak-evidence-2026-11-17/ (gitignored, 2,980 files)
                 plan.json evidence_status: "incomplete"; result.json ABSENT
Outcome:         TERMINATED BY HOST POWER LOSS, not by the candidate or the
                 harness — see the timeline below
```

**Termination timeline (all IST, from the host System log):**

| Time | Event | Meaning |
|---|---|---|
| 04:56:09 | Kernel-Power 105 | AC lost (`IsOnline=False`), reported capacity 53,622/53,622 |
| 06:25:18 | Kernel-Power **524** | **Critical Battery Trigger Met** |
| 06:25:27.9 | evidence | last resource sample — harness still alive 10 s after the trigger |
| 06:25:42 | watchdog | expected heartbeat **absent**; last recorded 06:24:42 |
| 06:25:51 | User32 1074 | `winlogon.exe` initiated power-off |
| 06:25:57 | Kernel-Power 109 | `Power Action Shutdown Off` |
| 06:32:35 | 6009/6005 | host booted |
| 06:32:48 | User32 1074 | second power-off, 13 s into that boot |
| 07:01:25 | — | current boot; host now on AC and charging |

The observe-only watchdog logged **no `TARGET EXITED`** (1,136 lines, last
heartbeat 06:24:42 IST, 69 s before the power-off) because it was itself killed
by the shutdown; it is designed never to restart the run.

**All five attempts on/near the frozen candidate:**

| # | Window | Duration | Outcome |
|---|---|---|---|
| 1 | began 2026-11-15 16:41 UTC | **6.11 h** | user-initiated host power-off (Event 1074, 2026-11-16 04:18:10 IST); 480/480 batches, 0 failures, 17,262 samples; no `result.json` |
| 2 | 2026-11-16 07:59:53Z → 12:12:13Z | **4 h 12 min** | device shutdown; **332/332 batches**, cycles 1–83, 0 failures, 11,943 samples; no `result.json`; raw files recovered and re-verified from the evidence archive |
| 3 | 2026-11-17T04:48:39Z → 10:29:21 IST | **10 min 42 s** | killed by agent-shell turn teardown (foreground `Start-Process`); 16 batches, 0 failures |
| 4 | 2026-11-17T05:08:16Z → ~10:49:45 IST | **11 min 29 s** | same turn-teardown cause, taking its watchdog with it; 16 batches, 0 failures |
| 5 | 2026-11-17T05:59:58Z → 2026-11-18T00:55:27Z | **18 h 55 min 29 s** | host power loss (above); 1,488 batches, 0 failures |

Context runs: the **135.38-minute** run of 2026-11-15 on executable
`8a930961…` (176 batches; gates 4.2/4.3/4.4/4.6 PASS, 4.1/4.5 FAIL) is the
only **completed** soak result retained; it is on an older executable and
cannot satisfy the 24-hour gate.

**Launch-procedure finding (not an Atlas defect):** attempts 3 and 4 were
`Start-Process` children of foreground agent-shell commands and were reaped at
708 s and 698 s when the turn's process tree was torn down; attempt 5, launched
as a managed background shell, survived every turn boundary for 18 h 55 min.
A soak started from the operator's own terminal or a scheduled task is outside
the agent's process tree entirely.

**Power precondition (measured):** 13 Kernel-Power Event 105 power-source
changes occurred *inside* attempt 5 — 12 AC↔DC transitions between 12:34:39
and 17:13:12 on 2026-11-17, then 11 h 42 m 57 s of stability, then AC lost for
good at 04:56:09. The run survived all 12 earlier transitions with zero failed
batches. That is a robustness observation about the candidate, **not** a
contract gate; the same unstable supply is what ended the run.

No duration in this report is inferred from a plan or a projection.

## 16. Fuzz Results

- **wire_fuzz:** 50,000 deterministic header/config/reply mutations across
  five seed classes plus eight independent known-invalid checks — 0 crashes,
  0 hangs, 0 invalid-input successes
  (`docs/results/day-5-t7-fuzz-report.md`, `day-5-t7-wire-fuzz.log`).
- **guest_exit_fuzz:** negative matrix over every guest fixture — each fails
  with its own diagnosis, no orphan workers; 5.56 s PASS at HEAD.
- **Adversarial RIP probes:** 3 forged terminal RIPs rejected, real-WHP
  ground-truth probe passes (`docs/results/adversarial-real-whp-2026-11-15.log`).
- Caveat (reported, not fixed): M1 — `wire_fuzz` is a fixed regression
  corpus, not an ongoing fuzz campaign (§19).

## 17. Documentation Findings

- Stale current-count claims found and reconciled to the `cmakelists.txt`
  registry: `readme.md` 26/25/14 → **31/30/17**; `docs/integrations/github.md`
  106/36 → now **134/38**; `docs/project-status.md` 26/25 → **31/30**;
  `docs/testing-guide.md` counts corrected, **five undocumented registry rows**
  added (`adversarial`, `soak_harness`, `soak_installer`, `guest_exit_fuzz`,
  `doc_links`) and the soak tools' `-ExpectedCandidateSha256` parameterization
  documented.
- **Evidence-loss incident, corrected.** An overnight cleanup on
  2026-11-16 22:04–22:06 IST removed untracked evidence from `docs/results/`.
  The removal turned out to be an **archive-then-clean**: a 2,045-file /
  34,119,678-byte archive written one minute earlier was found, copied to
  `build/atlas-evidence-archive-2026-11-16/` and copy-verified, and the
  "permanently lost" claim was formally retracted. The report and matrix were
  independently confirmed byte-identical against that archive. Full record:
  [`evidence-recovery-2026-11-17.md`](evidence-recovery-2026-11-17.md).
- `objective.md` was found missing from the tree mid-campaign (untracked,
  never in git); restored byte-identically from a full-file read in the
  opencode session database (1,492 lines, zero gaps). It remains **untracked**
  (§22).
- A dated evidence file whose Status section had gone stale
  (`candidate-soak-2026-11-17.md`, "Running") was corrected **additively** —
  a supersession banner and a status pointer, with the original text retained
  verbatim — and superseded by
  [`candidate-soak-attempt3-outcome-2026-11-18.md`](candidate-soak-attempt3-outcome-2026-11-18.md).
- Publication policy: an unpublished landing-page draft carrying a real
  personal email address was deleted on 2026-11-18 and the decision recorded
  in `docs/publication.md`; the scanner now reports 359 text files / 19
  findings, all owner-accepted (15 host identifiers by evidence policy, 4
  synthetic in tests).
- Link integrity: `doc_links` passes **126 documents / 977 relative links / 0
  broken, exit 0** (re-run for this report). No dated evidence in
  `docs/results/` was deleted or overwritten; failed attempts (benchmark
  attempt 1, interrupted soak logs, the initial 28/31 CTest fixture mismatch)
  are retained beside the passing ones.

## 18. Release Contract Matrix

Current engineering assessment:
[`docs/release-gate-current.md`](../release-gate-current.md). Full row matrix:
[`docs/results/release-contract-matrix-2026-11-16.md`](release-contract-matrix-2026-11-16.md)
(14 requirement rows + the contract's predeclared-gate cross-reference;
missing evidence is never marked PASS). Summary of the nine contract gates:

| Contract gate | Status |
|---|---|
| Correctness and security | **PARTIAL** — 31/31 on real WHP at HEAD, PR CI 31/31 incl. `Real WHP hardware tests` 9 m 31 s, fuzz clean; **independent security review unsigned** |
| Reliability and errors (continuous 24 h) | **FAIL — OWNER-DEFERRED.** Longest attempt 18 h 55 min 29 s with 1,488/1,488 passing batches and no `result.json`; on 2026-11-18 the owner decided **not to re-attempt on this host** because its supply has ended every attempt |
| Resource growth (+8 MiB / +8 handles) | **PASS in measured windows** — DERIVED from the 18 h 55 min attempt: supervisor +0 B/+0 handles, workers +65,536 B/+0 handles. **No completed 24-h window, so no analyzer verdict** |
| Recovery (≤10 min; rollback ≤15 min) | **PARTIAL** — death/timeout drills ≤166 ms, rollback 70.3 s on a prior artifact; **host-restart drill (4.5) NOT RUN** |
| Startup (p95 ≤500 ms / ≤60 ms) | **PASS** host A (316.38 / 27.31 ms, quiet host) |
| CPU ratios | **PASS** host A (1.98/2.05; 2.07/2.41) |
| Memory & capacity (≤24 MiB; wall ≤250 ms) | **PASS** host A (15.4 MB; 177.36 ms) |
| Console (p95 ≤40 ms; exact 4,096 B) | **PASS** host A (25.17 ms, exact bytes) |
| Delivery (indexing, runbook, rehearsal, signed decision) | **OPEN** — REM-4 rehearsal used a prior artifact; no owner-authorized clean-checkout package or signed Day 7 decision |

Host matrix: **row A qualified; row B approved but UNQUALIFIED — the contract
states absence of a qualified row B is no-go.** The host-B instrument itself
was hardened on 2026-11-17 (**Q1**) but, by its own record, has not been
re-executed against the new parameters, so it neither qualifies row B nor
claims to.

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
- **Q1 (residual)** the host-B kit is hardened but has not been re-executed
  against its new required parameters — the fix is validated by parse/static
  checks only, not by a run.
- **Operational — power:** the host changed power source **13 times inside a
  single soak attempt** and then lost AC permanently at 04:56, ending the
  18 h 55 min run. This is the single largest environmental risk to any
  future 24-hour evidence on this machine.
- **Operational — launch context:** a soak started from a foreground agent
  shell command is reaped at the turn boundary (two attempts lost at 708 s and
  698 s). Only background-shell, scheduled-task or operator-terminal launches
  survive.
- **Operational — timing:** `github_pipeline`'s cancellation case is
  timing-sensitive under load (one recorded flake, pass on retry); the testing
  guide states timing-sensitive cases assume a quiet host.

## 20. Environmentally Blocked Tests

- **Continuous 24-hour soak (contract gate 4.1): NOT SATISFIED — owner
  deferred on 2026-11-18.** Not blocked by a missing tool but by this host's
  power reliability; the owner has decided not to re-attempt locally. Closing
  it requires an environment that can hold a continuous 24-hour window.
- **Host-restart drill (contract gate 4.5): NOT RUN / ENVIRONMENTALLY
  BLOCKED** — `run-soak.ps1` cannot reboot the host, no reboot has been
  performed here, and **R1** now additionally refuses to reboot from any state
  that is not a just-completed, fully-evidenced soak.
- **Row B qualification (second host, Devaansh's laptop): ENVIRONMENTALLY
  BLOCKED** — no second physical machine is reachable from this session; the
  contract makes it a mandatory no-go gate. The hardened kit must be carried
  to that machine and run there.
- **Real GitHub API / Actions validation: ENVIRONMENTALLY BLOCKED** —
  requires owner credentials and authorization; all GitHub evidence is
  local mock/fake-pipe only and is labelled so everywhere.
- **Independent security review: REQUIRES HUMAN ACCEPTANCE** — needs a
  reviewer other than the implementing agent.
- **Host power continuity:** measured, not assumed — see §15 and §19.

## 21. Human Decisions Required

**Decided (recorded 2026-11-18, in `docs/publication.md`, `tasks/todo.md`,
`docs/release-gate-checklist.md`):**

1. **Do not re-attempt the 24-hour soak on this host.** Gate 4.1 therefore
   stays open and is owner-deferred rather than in progress.
2. Host-identifier findings (15) accepted as-is; dated evidence never edited;
   personal names kept.
3. Unpublished landing draft containing a real email address deleted; no
   public App registration or Developer Program application pending.

**Still required:**

1. **Commit or reject `objective.md` and `goal.md`** — the only two untracked
   files left; a prior archive-then-clean pass has already removed untracked
   evidence once (§17).
2. **Merge or close PR #37** (open and green at snapshot) and decide the
   post-merge state of `main`.
3. **Row B qualification** — provide the second host, run the hardened kit
   there on mains power, or amend the contract via a new version with fresh
   evidence (thresholds may not be silently changed after RC results).
4. **Host-restart drill scheduling** — a real reboot must be run and its
   evidence captured (gate 4.5), by a path that now refuses stale-state
   reboots (**R1**).
5. **Independent security review** assignment and sign-off on the new changes.
6. **Current-artifact rollback rehearsal** on the frozen candidate (the
   existing REM-4 rehearsal used a prior artifact).
7. **Clean-checkout candidate package build** from a release commit + package
   verification (owner-authorized step).
8. **Day 7 go/no-go decision** by the release owner after the above; the
   archived decision is NO-GO and this report does not change it.
9. **A power-stable environment** for any future 24-hour evidence — AC
   verified connected and uninterrupted for the full window.

## 22. Files Changed

- **Working tree at snapshot:** clean. Untracked (2): `objective.md`
  (restored campaign spec, 27,208 bytes), `goal.md` (parallel session's spec,
  7,642 bytes). **Zero modified, zero staged, zero unpushed commits.**
- **Since the previous report's HEAD `fb4406b`:** 30 commits, **98 files
  changed, +15,134 / −674**, already committed. Principal areas:
  `src/worker_server.cpp`, `src/worker_transport.cpp`, `src/worker_vm.cpp`,
  `src/backend.cpp`, `src/vm.cpp`, `include/hybrid/backend.hpp`;
  `integration/github/*` (13 PowerShell files);
  `tools/soak-supervisor.ps1` (+142), `tools/analyze-soak.ps1`,
  `tools/host-b-qualification*.ps1`, `tools/compact-atlas-github-journal.ps1`
  (new), `tools/package-release.ps1`, `tools/verify-release-package.ps1`;
  `tests/worker_tests.cpp` (+55), `tests/soak-harness-tests.ps1`,
  `tests/integration/atlasgithub.{unit,pipeline}.ps1`; `cmakelists.txt`;
  `.github/workflows/windows-release.yml`; and the documentation set
  (`readme.md`, `docs/testing-guide.md`, `docs/integrations/github*.md`,
  `docs/host-b-qualification.md`, `docs/recovery-runbook.md`,
  `docs/limitations.md`, `docs/publication.md`, `docs/release-gate-checklist.md`,
  `docs/results/README.md`, `tasks/todo.md`).
- **New dated evidence written this campaign** under `docs/results/`:
  `final-report-2026-11-16.md`, this report,
  `candidate-soak-attempt3-outcome-2026-11-18.md`,
  `candidate-soak-2026-11-17.md`, `evidence-recovery-2026-11-17.md`,
  `release-contract-matrix-2026-11-16.md`, five 2026-11-15 finding docs,
  ASan/static-analysis/debug logs, benchmark directories, and the recovered
  archive copy at `build/atlas-evidence-archive-2026-11-16/` (gitignored).
- No failing evidence was deleted (absolute rules 4/15/16). No commit, push,
  reset, rebase, stash or external GitHub action was performed by this
  session.

## 23. Final Qualification Verdict

```text
NO-GO
```

Distinguished by cause:

- **Engineering correctness: ESTABLISHED.** 31/31 Release CTest on real WHP
  at merged HEAD (412.51 s), 134/134 unit + 38/38 pipeline GitHub cases,
  PR CI green including `Real WHP hardware tests` (9 m 31 s), quiet-host
  benchmark passing every contract threshold, clean `/analyze` and ASan,
  zero unresolved fuzz findings, 25 fixed defects each with a reattacking
  regression, and **0 failures across every measured soak window** (176 + 480
  + 332 + 16 + 16 + 1,488 batches). The two defects most dangerous to a
  release — a forged-RIP false success (**C1**) and a stale-state host-reboot
  path (**R1**) — are both fixed and reattacked.
- **Qualification evidence: INCOMPLETE, and for the central gate
  OWNER-DEFERRED.** No continuous 24-hour soak result exists — the longest
  attempt reached 18 h 55 min 29 s and ended on host power with no
  `result.json`, and the owner has decided not to re-attempt locally. No
  host-restart drill (4.5). Rollback rehearsal only on a prior artifact. No
  owner-authorized clean-checkout package. The hardened host-B instrument has
  not been re-executed.
- **Owner-controlled external actions: PENDING.** Row B qualification, the
  host-restart drill, independent security review, rollback rehearsal,
  clean-checkout package, Day 7 decision, and the disposition of PR #37 and
  of the two untracked spec files.
- **Unexecuted environmental gates: BLOCKED.** Row B second-host
  qualification (contract-mandatory no-go gate) cannot be executed from this
  environment, and a trustworthy 24-hour window requires a power-stable host
  this machine has repeatedly failed to provide.

## 24. Why

Evidence for each verdict component:

1. **Contract mandates it.** `docs/release-contract.md`: "A second host must
   be approved and tested before the Day 7 go decision; without it the
   decision is no-go." Row B is unqualified (§20) → contract-mandated NO-GO.
   The archived Day 7 decision (`docs/archive/day-7-final-run-report.md`) is
   already NO-GO for gates on Host B, 24-h soak/host reboot, 8-VM performance,
   and rollback rehearsal.
2. **Gate 4.1 (continuous 24 h) is open and owner-deferred.** Five attempts
   exist; the longest is **18 h 55 min 29 s** (68,129 s measured from
   `2026-11-17T05:59:58Z` to `2026-11-18T00:55:27Z`), 5 h 4 min 31 s short of
   1440 minutes, with `plan.json` `evidence_status: incomplete` and **no
   `result.json`**. Claiming 24 hours would violate absolute rule 2. The
   owner's 2026-11-18 decision not to re-attempt locally (§21) means no
   further local evidence is forthcoming; this is recorded as owner-deferral,
   not as a pass and not as an engineering failure.
3. **Gate 4.5 (host-restart drill) has never run** (§20); claiming recovery
   evidence without the drill would silently redefine success (rule 10). The
   fix **R1** deliberately refuses to fake it: the supervisor will not reboot
   unless a just-completed, fully-evidenced soak exists.
4. **Performance/recovery/resource gates that CAN run here have passed** and
   are cited with exact numbers, file hashes and re-measurement timestamps
   (§14, §15, §18) — so this is **not** an engineering-correctness NO-GO:
   every defect found was reproduced, fixed, reattacked and regression-tested
   (rules 13/15), and no test was weakened (rules 5/6). The DERIVED
   first/last-hour resource figures in §15 are labelled as derived precisely
   so they are not mistaken for an analyzer verdict.
5. **Nothing was faked or hidden.** The failed benchmark attempt (632.83 ms),
   all five interrupted soak attempts with their real durations, the single
   pipeline flake, the initial 28/31 fixture mismatch, the evidence-loss
   incident and its correction, the two turn-teardown launch deaths, the 13
   power-source changes, and all 15 unfixed residuals are retained and
   reported here (rules 1/4/20).

**Path to re-evaluation (not a claim of readiness):** obtain a power-stable
environment and complete one 24-hour soak with `result.json`, run the
host-restart drill, qualify row B with the hardened kit, rehearse rollback on
the current artifact, obtain the independent security review, then
owner-authorized clean-checkout package → the release owner re-runs the
Phase 26 decision against this evidence.
