# GitHub integration validation and private pilot record

**Status as of 2026-11-23:** Local regression coverage consists of **135**
mock/unit cases (`github_unit`) and **38** live end-to-end cases (`github_pipeline`)
registered in [`cmakelists.txt`](../../cmakelists.txt) (32 total CTest targets at that date).
The [2026-11-18 campaign report](../results/final-report-2026-11-18.md) records
the prior 134/38 baseline; the 135th unit case adds recovery-path installation
re-authorization verification. Local suites use a mock GitHub REST API. A
separate private pilot on **2026-11-13** exercised earlier code against real
GitHub.com. Current-source real-GitHub validation, public TLS ingress, and
production qualification remain open.

The 2026-12-12 registry adds host-only journal/mock, reporting, Check recovery
and loopback ingress regressions (`github_residuals`, `github_reporting`,
`github_checks_recovery`, `github_ingress`), alongside the synthetic soak
analyzer and Host B kit tests: **38** total CTest targets with Python (**21**
policy / **17** hardware), or **37** without Python (**20** policy). Current
unit coverage is **137** cases; the pipeline remains **38** cases. Registry
and case counts describe source coverage, not a fresh integrated pass, and
do not replace the dated hardware or real-GitHub evidence above.

## Local test suites

- `tests/integration/atlasgithub.unit.ps1` (`github_unit`, CTest label `policy;integration`):
  pure PowerShell logic, crypto, policy, state machine, journal concurrency,
  reattachment, bounded REST responses, and fake-pipe recovery; **137 cases**,
  no supervisor or WHP required.
- `tests/integration/atlasgithub.residuals.ps1` (`github_residuals`, `policy;integration`):
  six regression groups cover stable mock snapshots, matching-fault latency,
  required core journal identities, legacy defaults and fail-closed replay.
- `tests/integration/atlasgithub.reporting-tests.ps1 -IncludeSupervision`
  (`github_reporting`, `policy;integration`): 503 and timeout faults at token,
  metadata, installation authorization, Check lookup, creation, identity read
  and completion boundaries; uncertain POST recovery and worker-loss supervision
  during downstream outages. Automatic reporting forwards its one-attempt,
  five-second per-request budget through every wrapper. Search pagination and
  uncertain-create visibility reads remain bounded separately; the timeout
  applies to each request, not the entire report. Results remain durable as
  `REPORTING_FAILED`, and non-idempotent Check creation always has one attempt.
- `tests/integration/atlasgithub.checks-recovery-tests.ps1`
  (`github_checks_recovery`, `policy;integration`): **23 named cases**, including
  seven malformed-response subfixtures within one case. Covers ten-page lookup
  saturation, duplicates across pages, visibility exhaustion/final-read recovery,
  accepted POST with dropped/malformed/503 response, outages, changed repository
  metadata, redirects, Check identity races, invalid IDs and incomplete lookup
  metadata. Fresh ephemeral loopback mocks and durable journal replay verify
  immutable identities/results and no blind repost; no supervisor or WHP.
- `tests/integration/atlasgithub.ingress-tests.ps1`
  (`github_ingress`, `policy;integration`): **five groups**, including six wire
  rejection fixtures. Runs the production loopback listener/parser/HMAC/journal
  with inert reconciliation, manager and control fixtures. Covers a stalled
  header delaying a healthy ping, the shared ten-second header/body read budget,
  queue-full rejection without a journal/delivery tombstone and later redelivery,
  malformed/over-limit input, and non-resetting trickle deadlines. No API,
  named-pipe adapter, supervisor or WHP execution occurs in this suite.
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
| Uncertain Check creation, incomplete lookup and remote identity changes | 23-case `github_checks_recovery` suite | Loopback mock schedules, not a transactional GitHub snapshot; bounded visibility can remain unresolved without reposting |
| Serial ingress stalls, shared read budget and queue-capacity recovery | Five-group `github_ingress` suite | Inert manager/control/reconciliation; one/few clients per group, not a load campaign or public edge qualification |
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

Check lookup scans at most **ten pages of 100** runs per visibility attempt;
a full tenth page or a short page advertising unseen runs fails closed even
after an early match. Automatic uncertain-create recovery permits **five**
visibility reads. These and the per-request REST budgets are separate bounds,
not an aggregate report deadline. The mock's opt-in response schedule is FIFO,
at most **32** one-shot entries; overrides precede endpoint effects unless
`-AfterEndpoint` explicitly models an accepted mutation with an unusable reply.

The current serial listener gives an accepted request one **10,000 ms** read
budget shared by header and body and a **1,000 ms** synchronous socket write
timeout. Header/body defaults are **65,536 / 1,048,576 bytes**, configurable
within **4,096–1,048,576 / 1,024–16,777,216 bytes**; the ingress fixture uses
the lower **4,096 / 1,024** limits. The job queue defaults to **16**, configurable
from **1–64**; it does not bound connections or parsing before authentication.
The read budget excludes kernel-backlog wait, parsing/authentication, journal
and log I/O, and response handling. A single stalled client still delays later
clients; the loopback suite does not establish fairness, aggregate throughput
or a bounded whole-handler/supervision interval. A blocked response write was
not reproduced. Any bounded edge or reader-pool design remains an owner-reviewed
proposal; see the [deployment runbook](github-deployment.md).

The 2026-11-13 pilot predates immutable repository-ID rechecks, policy
fingerprinting, mid-guest loss drills, bounded REST streaming, and
`REPORT_ABANDONED` handling. Local suites prove behavior against mocks and cannot
be cited as real-GitHub verification, public TLS ingress qualification,
split-account qualification, or release-contract closure.
