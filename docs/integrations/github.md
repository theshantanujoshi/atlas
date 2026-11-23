# Atlas GitHub integration — architecture and trust model

**Status as of 2026-11-23.** Implemented with local mock coverage (`github_unit`:
135 cases; `github_pipeline`: 38 cases). The latest retained repository-wide
qualification report is the
[2026-11-18 campaign report](../results/final-report-2026-11-18.md); it covers an
earlier source snapshot against a mock GitHub API. A private real-GitHub pilot
ran on 2026-11-13 against earlier code. Public deployment and a repeat pilot
remain unqualified. Every section below distinguishes **implemented**,
**tested**, **planned**, and **not supported** based on current code.

**Product direction.** This GitHub App integration is the intended product path
for Atlas, backed by its constrained WHP guest runtime. The VMM is the execution
engine; the App turns an approved guest run into a commit-bound Check Run. It
does not fetch, build, or test the commit's source. The current implementation
and historical private pilot remain development evidence, not public or
production qualification.

**Scope.** A GitHub App that receives `check_suite.requested` events, validates
them, resolves a *known* Atlas workload from a strict policy table, executes it
through the existing Atlas supervisor, and reports a GitHub Check Run. Nothing
in this design lets GitHub-originated input become a host command, an executable
path, a guest image, a command line, or a filesystem path.

**Relationship to core Atlas.** This is an additive component. It does not
change the WHP backend, the worker transport, the VM lifecycle, the wire
protocol, the release contract, or the existing core test suite. It consumes
Atlas through its documented CLI contract ([CLI reference](../cli.md)).

## Module inventory

| Path | What it is |
|---|---|
| `integration/github/atlasgithub.service.ps1` | GitHub-facing service: webhook ingress, job management, Check Run reporting, control pipe |
| `integration/github/atlasgithub.atlasadapter.ps1` | Atlas-facing adapter: named-pipe server, policy re-validation, supervisor child process |
| `integration/github/atlasgithub.common.psm1` | Configuration validation, bounded redacted logging, HMAC/JWT crypto, retrying REST client |
| `integration/github/atlasgithub.policy.psm1` | Workload policy engine and validator |
| `integration/github/atlasgithub.jobs.psm1` | Job model, 16-state machine, durable journal, legacy ledger migration |
| `integration/github/atlasgithub.webhook.psm1` | HTTP/1.1 webhook receiver: request head, body, signature, fixed event allowlist |
| `integration/github/atlasgithub.checks.psm1` | Checks API client and repository-installation cross-check |
| `integration/github/atlasgithub.atlas.psm1` | Named-pipe transport and supervisor CLI driver |
| `integration/github/atlasgithub.service.psm1` | Job manager, worker runspace pool, result formatting, control pipe server |
| `integration/github/config/workloads.json` | Policy table: the only definition of what a GitHub event may run |
| `integration/github/config/service.example.json` | Sample configuration using environment variable names (no embedded secrets) |
| `tests/integration/atlasgithub.unit.ps1` | Unit suite (`github_unit`): 135 cases with mock API and fake pipe, no supervisor |
| `tests/integration/atlasgithub.pipeline.ps1` | Pipeline suite (`github_pipeline`): 38 live cases with real service, named pipe, supervisor, and WHP guest against a local mock API |

## 1. Design rule and data flow

> A requested GitHub check suite triggers a fixed Atlas workload.

Concretely, a `check_suite.requested` webhook triggers `atlas-ci-v1`. The policy
table maps that ID to a known payload, RAM size, deadline, outer timeout, and
result expectation. Everything else — which guest runs, how much memory it gets,
how long it may run, and what counts as success — is fixed in Atlas's local
files and is unreachable from the network.

```text
GitHub event
   │  HTTPS webhook, HMAC-SHA256 signed (via TLS reverse proxy)
   ▼
GitHub service  ── validates signature, event, delivery, repository, SHA
   │            ── resolves workload ID against the policy table
   │            ── writes durable job + delivery record, enqueues, answers 202
   │
   ══ local trust boundary ══ named pipe, per-instance secret, account ACL
   ▼
Atlas adapter   ── re-validates the workload ID against its own policy copy
   │            ── drives the Atlas supervisor CLI
   ▼
Atlas supervisor → Atlas worker → constrained WHP guest
   │
   ▼
structured result → back through the pipe → GitHub service → GitHub Check Run
```

The GitHub service never opens the Atlas supervisor's stdin, and the Atlas
adapter never holds a GitHub credential. The tested pilot ran both processes
under the same Windows account, so process separation was not an OS security
boundary there. Configuration supports `atlas.service_sid` for the adapter pipe
ACL and service startup verification; an actual split-account deployment and its
file ACLs remain unqualified.

## 2. Processes and credentials

**Implemented.**

| Process | Role | Credentials it holds | Credentials it must never hold |
|---|---|---|---|
| `atlasgithub.service.ps1` | Webhook ingress, App auth, policy, job manager, durable journal, Check Run reporting, control pipe | App private key (path via env var), webhook secret, installation token | Atlas supervisor handle, guest memory, worker pipe |
| `atlasgithub.atlasadapter.ps1` | Local named-pipe server, policy re-validation, supervisor child process | Pipe instance secret, supervisor path | App private key, webhook secret, installation token |

## 3. Transport to Atlas

**Implemented.** The adapter serves a local Windows named pipe (`\\.\pipe\<pipe_name>`)
with an ACL granting the adapter account, `SYSTEM`, and (when configured)
`atlas.service_sid`. There is no TCP listener toward Atlas.

- Every request opens a fresh connection, sends one JSON line (capped at 65,536
  bytes with a 15-second read timeout), and receives one JSON reply.
- The adapter exposes six verbs: `submit`, `cancel`, `inspect`, `result`,
  `delete`, and `health`.
- Every envelope carries a shared secret compared in constant time; handles are
  non-inheritable so `hybrid_vmm.exe` never inherits the pipe.
- The transport envelope (`ok` / `error`) is separate from the verb reply; a
  refused envelope raises an exception in the client rather than returning a
  silent value.

**Tested.** Pipe ACL construction, constant-time secret verification, request
size and deadline bounds, and envelope-refusal exceptions are verified in
`github_unit`.

## 4. Webhook ingress

**Implemented.** The HTTP/1.1 receiver binds strictly to loopback (`127.0.0.1` /
`::1`) and relies on a reviewed TLS reverse proxy in front of it:

- Accepts only `POST` with `X-GitHub-Event`, `X-GitHub-Delivery`, and
  `X-Hub-Signature-256`; requires `Content-Length` (chunked transfer encoding is
  rejected).
- Reads at most `webhook.max_head_bytes` (65,536 by default, bounded 4 KiB–1 MiB)
  and `webhook.max_body_bytes` (1,048,576 by default, bounded 1 KiB–16 MiB)
  with 10-second head and body read timeouts.
- Verifies HMAC-SHA256 over the raw body bytes in constant time.
- Admits only the fixed allowlist (`check_suite`, `installation`,
  `installation_repositories`, `ping`). Only `check_suite.requested` creates
  work; a signed `ping` or non-requested suite action returns `202` with no job;
  an invalid request returns `400`; a conflicting logical job identity returns
  `409`; a full queue or local persistence failure returns `503` without
  journaling the delivery.
- Processes one HTTP connection at a time (`F13` residual; proxy rate and
  connection limits are mandatory for public exposure).

**Tested.** Tampered signatures, wrong secrets, malformed headers, disallowed
events, `.`/`..` repository path components, oversized bodies, duplicate
deliveries, conflicts, and signed `ping` are covered in `github_unit` and
`github_pipeline`.

## 5. GitHub App permissions and events

**Private pilot App registered; no public App.** The App uses the minimum
permissions needed for `check_suite.requested`:

| Permission | Level | Why and exact API operations |
|---|---|---|
| Metadata | Read (automatic) | `GET /repos/{owner}/{repo}` (installation token) to verify immutable repository ID and full name against the signed webhook |
| Checks | Read and write | Automatic `check_suite` subscription; `GET /repos/{owner}/{repo}/commits/{sha}/check-runs`, `POST /repos/{owner}/{repo}/check-runs`, `PATCH /repos/{owner}/{repo}/check-runs/{id}`, and read Check Run by ID |

No Contents, Pull requests, Actions, Administration, Secrets, or organization
permissions are requested. App-level installation lookup
(`GET /repos/{owner}/{repo}/installation`) uses an App JWT. Fork branch pushes
do not generate base-repository `check_suite` events in GitHub, so fork pull
requests are outside this integration's scope.

**Repository authorization cross-check.** Before creating a Check Run and again
before each deferred Check Run completion, the service reads `GET /repos/{owner}/{repo}`
uncached to confirm the immutable repository ID and current full name, and
verifies installation ownership via `GET /repos/{owner}/{repo}/installation`
(cached for `jobs.installation_cache_seconds`, default 60 s). Mismatches fail
closed without running a guest or patching a Check Run.

## 6. Authentication and secret rotation

**Implemented.**

1. **App JWT:** RS256 token signed with the App private key (read from the path
   named by `github.private_key_path_env`, never embedded or logged), used for
   App-level installation lookups and minting installation tokens.
2. **Installation token:** One-hour bearer token cached in process memory across
   the worker pool and refreshed before expiry; never persisted.

**Zero-downtime secret rotation.** Both `webhook` and `atlas` support an
optional `previous_secret_env`. To rotate either secret without dropping valid
requests:

1. Set the primary variable to the old value and leave `previous_secret_env`
   empty; restart both ends (or the service for webhook secrets).
2. Set the primary variable to the new secret and `previous_secret_env` to the
   old secret; restart. Both values verify during the transition window.
3. Clear `previous_secret_env` and restart.

## 7. Workload policy

**Implemented.** `integration/github/config/workloads.json` is the sole workload
catalog. Only Atlas's four approved positive payloads (`smoke`, `memory`,
`benchmark`, `console-burst`) are eligible; fault and cancellation fixtures are
forbidden.

| Workload ID | Atlas payload | RAM | Guest deadline | Outer job timeout | Expected result |
|---|---|---|---|---|---|
| `atlas-ci-v1` | `memory` | 1 MiB (`1024` KiB) | `2000` ms | `30000` ms | `halted`, `rax = 1`, `failure_stage: none` |

`Import-AtlasPolicy` validates IDs, positive payloads, page-aligned RAM
(64–16,384 KiB), deadline (1–60,000 ms), `job_timeout_ms` (strictly greater than
`deadline_ms`, ≤ 120,000 ms), `seed == 0`, `max_console_bytes ≤ 65,536`, and
computes a SHA-256 fingerprint of the file. Both service and adapter enforce the
table; any runtime fingerprint drift fails the Check Run at stage `policy` before
guest execution.

## 8. Job model and state machine

**Implemented.** Each job passes through explicit transitions tracked in
`integration/github/atlasgithub.jobs.psm1` (16 total states; `COMPLETED` and
`REPORT_ABANDONED` can transition to `REPORTING_FAILED` for deferred/manual
reporting, while `REJECTED`, `FAILED`, `TIMED_OUT`, `CANCELLED`, `WORKER_LOST`,
and `SUPERVISOR_LOST` are strictly terminal):

```text
RECEIVED ──▶ VALIDATED ──▶ QUEUED ──▶ CHECK_CREATING ──▶ STARTING ──▶ RUNNING ──▶ COLLECTING_RESULT ──▶ COMPLETED
    │            │            │          │            │              │                      │
    └────────────┴────────────┴──────────┴────────────┴──────────────┴──────────────────────┴──▶ terminal failure /
                                                                                                 REPORTING_FAILED ◀──▶ REPORT_ABANDONED
```

- **`REPORTING_FAILED` and `REPORT_ABANDONED`:** When a durable Atlas result
  cannot be published to GitHub, the job stays in `REPORTING_FAILED` and the
  manager retries every 10 seconds with per-job exponential backoff up to 15
  minutes (one API attempt per call, 5-second request timeout). After
  `jobs.max_report_attempts` (default and maximum: 60), the job transitions to
  `REPORT_ABANDONED` with its durable result preserved; automatic retries stop,
  and an operator can re-queue a pass via the local `retry-report` control verb.
  No retry or abandonment path ever concludes a Check Run as `success`.
- **Uncertain Check Run POST:** Before `POST /check-runs`, the service writes
  `CHECK_CREATING` with a `check_create_attempted` marker. On restart, recovery
  performs up to five full Check Run lookups (1 second apart) matching `external_id`
  on the commit SHA instead of blindly posting a duplicate Check Run.
- **Failure stages:** Atlas failures retain their Atlas stage (`initialize`,
  `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown`,
  `cleanup`). Integration stages are `github_auth`, `github_api`,
  `github_authorization`, `atlas_adapter`, `guest_result`, `policy`, and
  historical `queue` (full queues now answer HTTP 503 prior to job creation).

## 9. Idempotency and durability

**Implemented.**

- **Delivery replay:** Webhook `X-GitHub-Delivery` IDs are stored inside the
  job journal record (legacy delivery ledgers are migrated read-only at
  startup). Redeliveries return `202` and create no work.
- **Logical job key:** SHA-256 prefix (32 hex chars) of
  `repository_id | commit_sha | workload_id | policy_version`. Matching suite
  deliveries attach only if installation ID, repository full name, event, and
  policy fingerprint match; mismatches return HTTP `409`. Bump `policy_version`
  for any semantic policy change.
- **Adapter idempotency:** Adapter `submit` reattaches to an existing VM of the
  same name only when owner, policy fingerprint, payload, RAM, and deadline match;
  mismatches fail closed.
- **Journal lease and locking:** One service holds an exclusive file lock beside
  its journal; writers serialize on a per-path named mutex and discard an
  incomplete trailing line before appending.

## 10. Configuration and operations

Configuration (`integration/github/config/service.example.json`) stores only
paths, bounds, and environment-variable names:

| Setting | Purpose and validated bounds |
|---|---|
| `instance_id` | Lowercase identifier (`[a-z0-9][a-z0-9-]{0,31}`) |
| `webhook.listen_address`, `webhook.listen_port` | Must be loopback (`127.0.0.1` / `::1`) and TCP port `1`–`65535` |
| `webhook.max_head_bytes`, `webhook.max_body_bytes` | Header limit `4,096`–`1,048,576` B; body limit `1,024`–`16,777,216` B |
| `webhook.secret_env`, `webhook.previous_secret_env` | Env var names for webhook HMAC secret and optional rotation secret |
| `github.api_base_url`, `github.api_version` | HTTPS GitHub API endpoint and `YYYY-MM-DD` API version (`2022-11-28`) |
| `github.app_id_env`, `github.private_key_path_env` | Env var names for App ID and PEM key file path |
| `github.check_name`, `github.user_agent` | Check Run display name (1–100 chars) and HTTP User-Agent (1–128 chars) |
| `atlas.pipe_name`, `atlas.control_pipe_name` | Local adapter and control pipe names (1–128 chars) |
| `atlas.service_sid` | Optional Windows user/service SID (`S-1-5-21-...` or `S-1-5-80-...`) for split-account pipe ACLs |
| `atlas.secret_env`, `atlas.previous_secret_env` | Env var names for pipe secret and optional rotation secret |
| `atlas.supervisor_path`, `atlas.vm_name_prefix` | Path to `hybrid_vmm.exe` and 1–7 char lowercase VM name prefix |
| `policy.path` | Path to `workloads.json` (resolved under `IntegrationRoot`) |
| `jobs.journal_path` | Path to append-only JSONL job journal |
| `jobs.max_concurrent`, `jobs.max_queue` | Concurrent workers (`1`–`8`, default `4`) and queue depth (`1`–`64`, default `16`) |
| `jobs.installation_cache_seconds` | Installation lookup cache TTL (`0`–`3,600` s, default `60`) |
| `jobs.max_report_attempts` | Automatic reporting retry cap before `REPORT_ABANDONED` (`1`–`60`, default `60`) |

**Running locally:**

```powershell
pwsh -NoProfile -File integration/github/atlasgithub.atlasadapter.ps1 `
    -Config integration/github/config/service.json -IntegrationRoot integration/github
pwsh -NoProfile -File integration/github/atlasgithub.service.ps1 `
    -Config integration/github/config/service.json -IntegrationRoot integration/github
```

**Local control pipe verbs (`atlas.control_pipe_name`):** Accepts authenticated
JSON envelopes `{"secret": "<pipe secret>", "request": {...}}` restricted to the
current user and `SYSTEM`:

- `{"op": "cancel", "job_id": "<32-hex>"}`: requests cancellation of an active,
  nonterminal job (`CANCELLED`).
- `{"op": "status", "job_id": "<32-hex>"}`: queries a job's recorded state.
- `{"op": "retry-report", "job_id": "<32-hex>", "confirm_no_remote_check": false}`:
  re-queues a `REPORT_ABANDONED` or `REPORTING_FAILED` job for one reporting pass
  (set `confirm_no_remote_check: true` only after operator confirmation that no
  remote Check Run exists when an uncertain create marker is present).

## 11. Failure handling and resource controls

| Condition | Behaviour |
|---|---|
| Worker or supervisor loss | Worker loss fails the job at the Atlas stage; supervisor loss reconciles to `SUPERVISOR_LOST` and completes the Check Run as `failure` |
| Guest deadline or outer job timeout | Transitions to `TIMED_OUT`, cancels guest, and concludes Check Run as `timed_out` |
| Control-pipe cancellation | Stops guest, verifies terminal state, records `CANCELLED`, concludes Check Run as `cancelled` |
| GitHub API outage / rate limit | Retries bounded; durable result retained in `REPORTING_FAILED` then `REPORT_ABANDONED`; never concludes `success` |
| Service restart | Replays journal, checks recovery backlog `<= max_queue + max_concurrent`, reconciles nonterminal jobs |
| Runspace crash | Webhook listener detects stopped worker or control runspaces and exits cleanly so a supervisor can restart it |

All integration ceilings stay at or below Atlas's own limits (`max_concurrent <= 8`,
`max_console_bytes <= 65,536`, `deadline_ms <= 60,000`, `job_timeout_ms <= 120,000`).

## 12. Known limitations

- **Local mock evidence vs real GitHub:** Current changes have local mock unit
  and pipeline tests; the private pilot (2026-11-13) predates repository-ID
  rechecks, REST byte bounding, and `REPORT_ABANDONED` hardening.
- **Not commit-dependent:** The built-in `memory` guest does not read or build
  repository code. Do not use it as a code-quality gate.
- **No fork PR coverage:** `check_suite` events are not created on the base
  repository for fork branch pushes.
- **Shared Windows account:** Pilot processes shared one Windows token;
  split-account deployment and file ACLs remain unverified.
- **Single-threaded HTTP ingress & unbounded journal:** Covered in
  [GitHub integration security](github-security.md) and the
  [GH-7 storage migration proposal](github-storage.md).
- **No Actions runner or custom Action:** Evaluated and rejected in
  [Developer Program and Actions assessment](github-program-and-actions.md).
