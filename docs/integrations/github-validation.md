# GitHub integration validation and private pilot record

**Status as of 2026-11-23:** Local regression coverage consists of **135**
mock/unit cases (`github_unit`) and **38** live end-to-end cases (`github_pipeline`)
registered in [`cmakelists.txt`](../../cmakelists.txt) (32 total CTest targets).
The [2026-11-18 campaign report](../results/final-report-2026-11-18.md) records
the prior 134/38 baseline; the 135th unit case adds recovery-path installation
re-authorization verification. Local suites use a mock GitHub REST API. A
separate private pilot on **2026-11-13** exercised earlier code against real
GitHub.com. Current-source real-GitHub validation, public TLS ingress, and
production qualification remain open.

## Local test suites (`github_unit` and `github_pipeline`)

- `tests/integration/atlasgithub.unit.ps1` (`github_unit`, CTest label `policy;integration`):
  pure PowerShell logic, crypto, policy, state machine, journal concurrency,
  reattachment, bounded REST responses, and fake-pipe recovery; **135 cases**,
  no supervisor or WHP required.
- `tests/integration/atlasgithub.pipeline.ps1` (`github_pipeline`, CTest label `hardware;integration`):
  real `atlasgithub.service.ps1`, real named pipes, real `atlasgithub.atlasadapter.ps1`,
  real `hybrid_vmm.exe` supervisor/workers, and real WHP guests against a local
  HTTP mock of GitHub; **38 cases**.

### Scenario-to-evidence map

| Scenario | Automated evidence | Scope & limit |
|---|---|---|
| Signed `check_suite.requested` -> completed Check Run | Pipeline end-to-end Check Run case | Full local pipeline against mock GitHub API |
| Invalid signature, disallowed event, signed `ping` | Unit signature/event cases; pipeline tampered-signature and `ping` cases | Local ingress & unit parser |
| Malformed JSON, malformed installation ID, `.` / `..` repo components | Unit parser regressions; live pipeline HTTP 400 rejections | Local ingress against mock API |
| Oversized declared body & malformed HTTP framing | Unit reader framing tests; live pipeline rejects `Content-Length: 1048577` pre-read (`400`) | Local ingress for size; reader unit for chunked/header bounds |
| Unknown/path-shaped workload ID, steering fields, policy bounds | Unit policy engine & boundary validation cases | Policy boundary only |
| Policy drift between service, job, and adapter | Unit fingerprint mismatch; live pipeline policy change before execution (`policy` failure) | Full local pipeline against mock API |
| Repository ID mismatch, installation mismatch, deferred-report recheck | Pipeline ID mismatch, unauthorized installation, ID change during mock PATCH outage; unit recovery re-authorization test (case 135) | Local mock API; GitHub rename race between lookup and PATCH remains |
| Delivery replay, logical job conflict (`409`), legacy ledger migration | Pipeline duplicate delivery & restart redelivery; pipeline `409` conflict; unit journal replay | Local durable journal |
| Crash during uncertain `CHECK_CREATING` POST | Pipeline seeded queued run with `external_id`; unit multi-lookup visibility lag | Local mock API; remote search lag orphan window remains |
| Queue backpressure (`503`), post-`VALIDATED` failure recovery | Pipeline capacity rejection (`503`, no journal) and injected post-`VALIDATED` exit + clean restart | Process failure; not disk/power-loss durability |
| Concurrent journal writes (320 / 640 records, 8 / 16 runspaces, torn tails, 160 shared-job deliveries) | Unit concurrent mutex & replay corruption tests | Process concurrency; no power-loss durability test |
| Exclusive journal lease & offline compaction/inspection preflight | Unit lease & `inspect`/`compact` tests; pipeline refuses second service on live journal | Same-journal coordination; separate journals independent |
| Split-account SID & pipe ACL construction | Unit rejects broad SIDs, checks exact ACL entries, verifies service SID mismatch refusal | Logic only; two-account execution untested |
| Local control pipe (`cancel`, `status`, `retry-report`) | Unit unknown/terminal rejection & `REPORT_ABANDONED` recovery; pipeline live cancellation | Local pipe only; no GitHub-driven cancellation API |
| Mid-guest worker loss, supervisor loss, and service restart | Pipeline kills test-owned worker (`FAILED`), kills supervisor (`SUPERVISOR_LOST`), kills/restarts ingress during `RUNNING` | Single mid-guest timing each; host reboot untested |
| Worker or control runspace exit | Pipeline forces runspace exit in isolated integration copies and verifies clean ingress exit | Local supervision only |
| GitHub API 503 outage, backoff, 1 MiB response ceiling, bounded API attempts | Pipeline outage-before-run & outage-during-report; unit 1-attempt budget, exponential backoff, over-limit stream/404 rejection | Local HTTP mock; real GitHub overload untested |
| Secret redaction & bounded diagnostics | Unit logger redaction & Check output format tests; pipeline journal inspection | Local outputs only |

## Real GitHub private pilot (2026-11-13)

A private GitHub App (`Atlas WHP Check Pilot 261113`, App ID `5739497`, slug
`atlas-whp-check-pilot-261113`) was installed on one private repository
(`theshantanujoshi/atlas-gh5-pilot`, repository ID `1456171913`, installation ID
`181481232`) via an ephemeral HTTPS tunnel to the loopback receiver. Only
Metadata read and Checks write permissions were granted (`check_suite`
subscription). Credentials, journal, and ledger remained outside the repository.

### Pilot procedure & stop conditions

The pilot verified live GitHub.com delivery against the pre-hardening build
and required immediate termination on any signature bypass, cross-repo
acceptance, duplicate guest/Check Run, leaked secret, or unexplained worker
loss.

### Sanitized pilot observations

| Case | Observation on GitHub.com |
|---|---|
| Valid `check_suite.requested` | Delivery `3327d7c0-df21-11f1-9132-f1ef9fefcf0d` created job `211050c9f60517887a3e36920cfbdd40` and Check Run `131709598760` on commit `91caba8e3f886670b878440abe70b6f643c61375`. Conclusion `success` (`atlas-ci-v1`, `halted`, `matched`, `released`). |
| Installation authority | App JWT lookup returned installation `181481232`; installation token scoped strictly to `theshantanujoshi/atlas-gh5-pilot` (`REPO_COUNT=1`). |
| Duplicate delivery | Re-sending the same delivery ID returned `202` (`duplicate_delivery`); Check Run count stayed at 1. |
| Tampered signature | Modified body returned HTTP `400`; commit `63c1163a3921fb511503378b89984d3e4843f02b` had 0 Check Runs. |
| Non-requested action | `check_suite.completed` (`3853761537246232576`) returned `202` and created no job. |
| Repository outside installation | `theshantanujoshi/atlas` (`1432403998`, commit `fc4cc76d32244b37f6162d7006f9a1ef2b89c0ec`) rejected pre-execution as `REJECTED` (`github_authorization`); pilot App created 0 Check Runs. |
| Cancellation | Controlled policy variant using `benchmark` payload (restored to `memory` afterward): delivery `d2365250-df27-11f1-840d-c1f40934af24` produced job `6cd14fea13d28f27d97d03216780eeae` and Check Run `131722356596` on commit `71431c4247ae7d337edee9a83d4494d9dc9b0659` (`cancelled`). An earlier cancellation attempt (`2c1cd244533a9bdc6cef3fe65a636238f1c25153`, Check Run `131711015296`) failed due to a stale pre-cancel snapshot that was subsequently fixed. |

## Evidence limits

The 2026-11-13 pilot predates immutable repository-ID rechecks, policy
fingerprinting, mid-guest loss drills, bounded REST streaming, and
`REPORT_ABANDONED` handling. Local suites prove behavior against mocks and cannot
be cited as real-GitHub verification, public TLS ingress qualification,
split-account qualification, or release-contract closure.
