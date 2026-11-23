# GitHub integration security and residual risk

**Status as of 2026-11-23:** Hardened in source with local unit (`135` cases)
and pipeline (`38` cases) coverage. The private real-GitHub pilot completed on
2026-11-13 against earlier code; current source has no repeat real-GitHub
validation. Public deployment, reviewed TLS ingress, split-account operation,
and GH-7 journal retention remain unqualified. Atlas's
[base security model](../security-model.md) and
[release contract](../release-contract.md) remain authoritative.

## Trust model and implemented controls

GitHub webhook bodies, repository metadata, and commit identities are untrusted
until raw-body `X-Hub-Signature-256` verification passes in constant time. The
receiver accepts only `POST` with `Content-Length` (no chunked bodies), rejects
`.`, `..` path components in repository full names, enforces a 40-character
commit SHA, and selects only the fixed `atlas-ci-v1` entry from
`integration/github/config/workloads.json`. No webhook field becomes a host
command, executable path, guest payload, RAM size, or deadline. The local Atlas
adapter re-validates the workload ID against its own policy copy across the
named pipe.

**Idempotency and policy drift.** Delivery IDs are recorded atomically inside
the job journal record, and logical job keys bind
`repository_id | commit_sha | workload_id | policy_version`. Conflicting
deliveries return HTTP `409`. Each job records a SHA-256 fingerprint of
`workloads.json` at acceptance; any mismatch between the job, worker, and
adapter fails the Check Run at stage `policy` before guest execution.

**GitHub identity binding.** App JWTs authenticate App-level installation
lookups (`GET /repos/{owner}/{repo}/installation`), and one-hour installation
tokens handle repository reads and Checks endpoints (Metadata read + Checks
read/write only). Before Check Run creation, during recovery reattachment, and
before deferred Check Run completion, the service reads `GET /repos/{owner}/{repo}`
uncached to confirm the immutable repository ID and full name match the delivery
and verifies installation authority. Check outputs carry only fixed workload
metadata, allowlisted stages, and fixed public diagnostics — never tokens,
private keys, exception text, or raw Atlas diagnostics.

**Bounded HTTP client.** The GitHub REST client disables redirects and enforces a
1 MiB response ceiling both on `Content-Length` and while streaming unknown-length
responses, returning status `0` as a transport failure rather than parsing an
oversized payload or treating an oversized `404` as absence.

**Status of 2026-11-18 campaign residuals.** The
[2026-11-18 campaign report](../results/final-report-2026-11-18.md) listed `F7`,
`F9`, and `F12` as open residuals. In the current codebase:

- `F9` (recovery skipping identity/installation re-authorization) is **fixed**:
  `Invoke-AtlasJobExecution` rechecks repository ID, name, installation
  authority, and Check Run identity before reattaching, verified by unit
  regression.
- `F7` (unbounded Check Run report retries) is **fixed**: automatic retries are
  capped by `jobs.max_report_attempts` (`1`–`60`, default `60`) before
  transitioning to `REPORT_ABANDONED`.
- `F12` (unvalidated request-size limits) is **fixed**: `webhook.max_head_bytes`
  (`4,096`–`1,048,576`) and `webhook.max_body_bytes` (`1,024`–`16,777,216`) are
  range-validated at startup, and unsupported `webhook.allowed_events` keys are
  rejected.
- `F6` (unbounded historical journal growth) and `F13` (single-connection
  webhook ingress) remain **open** operations and availability risks.

## Boundaries and concurrency guarantees

- **Account boundary:** Tested local runs share one Windows account between
  service and adapter. `atlas.service_sid` extends the adapter pipe ACL and
  checks the service SID at startup, but actual split-account execution and
  file ACLs are untested. The cleartext receiver rejects non-loopback bind
  addresses.
- **Journal durability and locking:** A single-service exclusive journal lease
  prevents concurrent services from sharing a journal. Journal appends serialize
  on a per-path named mutex, flush before returning, re-terminate a complete
  record missing its final newline, and discard an incomplete trailing fragment.
  Replay refuses discontinuous/illegal transitions, identity changes, dropped
  deliveries, and altered Check Run IDs. Process-kill tests do not establish
  power-loss durability.
- **Acceptance and queue backpressure:** A full queue answers HTTP `503` before
  any job or journal record is created. If queue insertion fails after writing
  `VALIDATED`, the service returns `503` and exits so startup reconciliation
  recovers the single durable record.
- **Precheck failures and uncertain POSTs:** Failures before Check Run creation
  persist as `REPORTING_FAILED` so recovery publishes a terminal failure without
  re-running the guest. Non-idempotent Check Run `POST` writes a `CHECK_CREATING`
  marker first; restart performs up to five SHA-scoped lookups by `external_id`
  instead of blindly re-posting. Because GitHub neither guarantees `external_id`
  uniqueness nor instant search visibility, a crash immediately after remote
  creation can still leave an orphaned remote Check Run requiring operator
  inspection before using `retry-report` with `confirm_no_remote_check = $true`.
- **Bounded control and runspace supervision:** The control pipe rejects unknown
  and terminal job IDs and clears cancellation flags on worker exit. If a
  worker or control runspace exits, the listener stops cleanly rather than
  continuing to queue webhooks into a dead pool. Background Check reporting
  uses one API attempt per call with a 5-second timeout, though the synchronous
  manager loop is still subject to PowerShell call delays.

## Adversarial audit matrix

| Audit question | Current answer and evidence limit |
|---|---|
| Can a malicious PR influence a host command or select a workload? | No PR event is subscribed; `check_suite.requested` maps only to `atlas-ci-v1`, re-verified by the adapter. Policy tests reject steering fields. |
| Can a malicious PR access host files or compromise the host? | Repo files are never fetched or executed; the fixed `memory` guest has no host filesystem interface. Shared-account compromise remains outside this boundary. |
| Can replay or crash create duplicate executions or Check Runs? | Journaled deliveries, logical keys, pre-POST `CHECK_CREATING` markers, and SHA lookups cover tested crash/replay paths. Remote search lag can still orphan a run; power-loss durability is untested. |
| Can worker or supervisor loss leave an ambiguous job? | Mid-guest worker and supervisor death drills in `github_pipeline` conclude failure (`FAILED` / `SUPERVISOR_LOST`). Other crash timings and host reboots remain untested. |
| Can secrets or repo details appear in logs or Check output? | Logger redacts secret-named fields and omits raw exception text; Check outputs use fixed public strings. Production deployment logs still require operational review. |
| Can an attacker saturate the receiver or storage? | Per-service queues, read timeouts, and body limits are enforced. Because HTTP ingress accepts one connection at a time (`F13`) and the journal grows unboundedly (`F6`), a rate-limiting TLS reverse proxy and GH-7 storage migration are required before public use. |

## Required before public or multi-repository deployment

1. Run and verify service and adapter under distinct least-privilege Windows
   identities with audited file ACLs (`atlas.service_sid`).
2. Place webhook ingress behind a reviewed TLS reverse proxy enforcing rate and
   connection limits ([deployment runbook](github-deployment.md)).
3. Implement transactional storage and bounded identity retention per the
   [GH-7 migration design](github-storage.md).
4. Harden remote Check Run recovery against GitHub pagination and search lag,
   and complete an independent security review + current-source real-GitHub
   pilot.
