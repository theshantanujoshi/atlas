# Atlas GitHub integration — architecture and trust model

**Status as of 2026-11-21.** Implemented with local test coverage. The latest
recorded full suite is in the [2026-11-18 campaign report](../results/final-report-2026-11-18.md);
it is mock GitHub evidence, not current real-GitHub validation. A private pilot
ran on 2026-11-13 against earlier code. Public deployment and a repeat pilot
remain unqualified. Every section below is labelled
**implemented**, **tested**, **prototyped**, **planned** or **not supported**.
A label describes what the repository actually contains, not what is intended.

**Product direction.** This GitHub App integration is the intended product path
for Atlas, backed by its constrained WHP guest runtime. The VMM is the execution
engine; the App turns an approved guest run into a commit-bound Check Run. It
does not build or test the commit's source. The current implementation and
private pilot remain development evidence, not public or production
qualification.

**Scope.** A GitHub App that receives `check_suite.requested` events, validates them,
resolves a *known* Atlas workload from a strict policy table, executes it through
the existing Atlas supervisor, and reports a GitHub Check Run. Nothing in this
design lets GitHub-originated input become a host command, an executable path, a
guest image, a command line, or a filesystem path.

**Relationship to the rest of Atlas.** This is an additive component. It does not
change the WHP backend, the worker transport, the VM lifecycle, the wire
protocol, the release contract, or the existing test suite. It consumes Atlas
through its documented CLI contract ([CLI reference](../cli.md)).

**Where the code is.**

| Path | What it is |
|---|---|
| `integration/github/atlasgithub.service.ps1` | The GitHub-facing service: webhook ingress, job management, Check Run reporting, the control pipe |
| `integration/github/atlasgithub.atlasadapter.ps1` | The Atlas-facing adapter: named-pipe server, policy re-validation, supervisor child process |
| `integration/github/atlasgithub.common.psm1` | Configuration, bounded redacted logging, signature verification, App authentication, the retrying REST client |
| `integration/github/atlasgithub.policy.psm1` | The workload policy engine and its validator |
| `integration/github/atlasgithub.jobs.psm1` | The job model, the state machine, the durable journal, and legacy ledger migration |
| `integration/github/atlasgithub.webhook.psm1` | The webhook receiver: request head, body, signature, event allowlist |
| `integration/github/atlasgithub.checks.psm1` | The Checks API client and the repository-installation cross-check |
| `integration/github/atlasgithub.atlas.psm1` | The named-pipe transport and the supervisor driver |
| `integration/github/atlasgithub.service.psm1` | The job manager, the worker pool, the result mapping, the control pipe |
| `integration/github/config/workloads.json` | The policy table: the only definition of what a GitHub event may run |
| `integration/github/config/service.example.json` | A configuration with placeholders |
| `tests/integration/atlasgithub.unit.ps1` | The unit suite: 135 cases in the current local run, with mock API and fake pipe, no supervisor |
| `tests/integration/atlasgithub.pipeline.ps1` | The pipeline suite: 38 cases, a real service, a real pipe, a real WHP guest |

## 1. The design rule

> A requested GitHub check suite triggers a fixed Atlas workload.

Concretely, a `check_suite.requested` webhook triggers `atlas-ci-v1`. The
policy table maps that ID to a known payload, RAM size, deadline and result
expectation. Everything else — which guest runs, how much memory it gets, how
long it may run, what counts as success — is decided by Atlas, in Atlas's own
files, and is not reachable from the network.

```
GitHub event
   │  HTTPS webhook, HMAC-SHA256 signed
   ▼
GitHub service  ── validates signature, event, delivery, repository, SHA
   │            ── resolves workload ID against the policy table
   │            ── creates an idempotent job, enqueues, answers 202 immediately
   │
   ══ local trust boundary ══ named pipe, per-instance secret, current-user ACL
   ▼
Atlas adapter    ── re-validates the workload ID against its own policy copy
   │            ── drives the Atlas supervisor CLI
   ▼
Atlas supervisor → Atlas worker → constrained guest
   │
   ▼
structured result → back through the pipe → GitHub service → GitHub Check Run
```

The GitHub service never opens the Atlas supervisor's stdin, and the Atlas
adapter never holds a GitHub credential. The tested pilot ran both processes
under the same Windows account, so those code boundaries were not an OS
security boundary. The configuration now accepts a specific service account
SID for the adapter pipe ACL, and the service refuses to run unless its own
user SID matches. A distinct-account deployment and its file ACLs have not
been validated. Do not deploy it as a hostile multi-tenant service.

## 2. Processes

**Implemented.**

| Process | Role | Credentials it holds | Credentials it must never hold |
|---|---|---|---|
| `atlasgithub.service.ps1` | Webhook ingress, GitHub App auth, policy, job manager, durable journal, Check Run reporting, control pipe | App private key (path only), webhook secret, installation token | Atlas supervisor handle, guest memory, worker pipe |
| `atlasgithub.atlasadapter.ps1` | Local Atlas adapter: named-pipe server, policy re-validation, supervisor child process | Pipe instance secret, supervisor path | App private key, webhook secret, installation token |

The adapter is a separate process so the normal request path stays narrow. Its
named pipe accepts only defined verbs and a workload ID. The process separation
does not confine an attacker who has taken over the shared Windows account.

## 3. Transport to Atlas

**Implemented.** **Named pipe**, not HTTP. `\\.\pipe\<pipe_name>`, created by the
Atlas adapter with an ACL granting the current user (and SYSTEM) only. Every
request opens a fresh connection, sends one request line, and reads one response
line; the connection is closed immediately. There is no listener on any TCP port
toward Atlas, so the Atlas side is unreachable from the network by construction.

The pipe requires a per-instance shared secret, carried in the first field of
every request envelope and compared with a constant-time comparison. The ACL
restricts other accounts; the secret is not a boundary against code running as
the same account, which can inspect that account's environment and files.

The handle is created non-inheritable, so the Atlas supervisor the adapter
starts cannot inherit the pipe handle.

**No HTTP between the two adapters**, and therefore no new TLS, port, or
firewall requirement inside the trust boundary.

**Tested.** The pipe's access-control list, the constant-time secret check, the
size-bounded request read, the request deadline, and the transport envelope are
covered by the unit suite. The suite also proves that a refused request raises
an exception rather than returning a value a caller might mistake for success.

**Two facts about the transport that a reader must know.** The transport
envelope and the verb reply are different things: the envelope says whether the
adapter handled the request at all, and the reply says what the verb returned.
The client returns the reply and throws when the envelope reports a refusal, so
every caller sees one shape. And a request line is read with a size cap and a
deadline, so a client that connects and then says nothing cannot wedge the
adapter.

## 4. Webhook ingress

**Implemented.** GitHub must reach the receiver over the internet, so TLS
termination is a deployment responsibility. The receiver implements the minimum
HTTP/1.1 needed for GitHub's webhook POST, and is intended to sit behind a
TLS-terminating reverse proxy:

- reads at most 64 KiB of request head, then at most 1 MiB of body;
- accepts only `Content-Length` bodies (no chunked transfer encoding);
- requires `POST`, `X-GitHub-Event`, `X-GitHub-Delivery`, `X-Hub-Signature-256`;
- computes HMAC-SHA256 over the **raw** body bytes and compares in constant time;
- answers `202` only after a workload job is durable and queued (or for a duplicate/ignored event), `400` for invalid input, `409` for a conflicting logical job identity, and `503` when capacity or local persistence is unavailable; a capacity rejection is not journalled;
- never executes a workload inside the request.

The service never blocks on a workload: the handler validates, creates the job,
enqueues it and returns. Execution happens on the worker pool's own runspaces.
The listener processes one HTTP connection at a time with a 10-second head and
10-second body read limit. A slow-connection flood can still delay legitimate
deliveries; a reviewed reverse proxy with connection and rate limits is required
for public ingress. GitHub delivery redelivery after a non-2xx response is an
operator action to verify; this service does not presume automatic retries.

An accepted workload that fails before Check Run creation keeps a durable
failure result in `REPORTING_FAILED`. Recovery attempts to create or locate its
Check Run and publish a terminal failure without re-executing the guest. Before
a non-idempotent Check Run POST, it journals a create-attempt marker. If the POST
outcome is uncertain, it searches GitHub and does not blindly create a second
run. After bounded reporting retries, `REPORT_ABANDONED` retains the result and
requires an operator retry through the authenticated local `retry-report`
control verb. Clearing an uncertain create marker requires independent operator
confirmation that no remote run exists. A 202 therefore means durable local
acceptance, not a guarantee that GitHub has already received a terminal result.

**Tested.** A tampered body, the wrong secret, a missing or malformed
signature header, an event outside the allowlist, a body larger than the
configured limit, and a delivery that arrives twice are all covered by the unit
and pipeline suites. A signed `ping`, which GitHub sends when an App webhook is
created or updated, is acknowledged with `202` and creates no work; an unsigned
ping is refused.

**Not supported.** The receiver does not implement HTTP/2, TLS itself, or a
`GET` endpoint. It is not a general-purpose webhook server and is not exposed
directly to the internet.

## 5. GitHub App

**Private pilot App registered; no public App.** A public registration worksheet,
including the exact fields and credential handling, is in the
[registration packet](github-app-registration.md). The pilot uses exactly two
repository permissions:

| Permission | Why it is needed |
|---|---|
| Metadata: read | Automatically granted with every GitHub App; repository identity |
| Checks: read and write | Receive `check_suite` and create/update Check Runs |

Nothing else is requested. Administration, Actions write, Secrets, Members,
Organization administration and workflow modification are deliberately absent, and
the App cannot create workflows, read secrets, or write to the repository.

The App uses the automatically subscribed `check_suite` event. Only action
`requested` enqueues work. `installation` and `installation_repositories` are
acknowledged but never create workloads; other suite actions are ignored. The
integration does not subscribe to `pull_request` or `push`, which would require
additional read permissions. GitHub does not create a base-repository suite for
fork branch pushes, so fork pull requests are outside this pilot.

**Implemented — repository authorization cross-check.** A webhook payload is a
claim. Before any Check Run or guest work, the service reads
`GET /repos/{owner}/{repo}` with the installation token and compares the current
repository ID and full name with the signed delivery. This identity check is
not cached and is repeated before a deferred Check Run completion. It then asks GitHub which installation covers that repository
(`GET /repos/{owner}/{repo}/installation`) and requires the delivery's
installation ID to match. That second answer is cached for a configurable
window, 60 seconds by default. A mismatch rejects the job; an unavailable
GitHub answer fails the job. Neither runs a guest.

**Tested.** The pipeline suite runs a matching repository that completes, a
repository name resolving to another ID that is rejected, and an installation
that does not cover the repository that is rejected.

## 6. Authentication

**Implemented.** Two identities, kept apart:

1. **App identity.** A short-lived RS256 JSON Web Token, signed with the App's
   private key, used to mint installation tokens and look up a repository's App
   installation.
2. **Installation identity.** An installation access token, valid for one hour,
   used as the bearer credential for the Checks API.

Rules the implementation holds to:

- the private key is read from a path in the configuration, never embedded;
- the private key is never written to a log, never passed to the Atlas adapter,
  and never present in a job record;
- installation tokens are held in memory only, refreshed when they expire, and
  never persisted;
- token minting failures are explicit errors, not silent retries;
- the token cache is process-wide, so the worker pool mints one token between
  its workers rather than one each.

**Tested.** The unit suite mints an App JWT with a throwaway key pair, verifies
the RS256 header, the issuer and the expiry, and verifies the signature against
the public key. It also proves that a missing key file is refused.

**Secret rotation — implemented.** Both the webhook secret and the pipe secret
can be rotated without a window in which deliveries are rejected. The
configuration names a second environment variable that holds the previous
value; both are accepted while the rotation is in progress, and the previous
value is cleared when the rotation finishes. The procedure is in
[the operations section](#10-operations).

## 7. Workload policy

**Implemented.** `integration/github/config/workloads.json` is the only place a
workload is defined. It maps an ID to a known Atlas configuration:

| Workload ID | Atlas payload | RAM | Deadline | Expected result |
|---|---|---|---|---|
| `atlas-ci-v1` | `memory` | 1 MiB | 2000 ms | `halted`, `rax = 1`, `failure_stage: none` |

Only Atlas's four approved positive payloads are eligible
(`smoke`, `memory`, `benchmark`, `console-burst`). The fault and cancellation
fixtures are excluded, because a check run must report a real workload result,
not a designed failure.

The policy engine rejects, before anything else happens: an unknown workload ID,
an unsupported policy version, a workload that asks for a payload outside the
approved set, a RAM size outside Atlas's own range, a deadline outside Atlas's
own range, and any attempt to carry a command, executable, image, path or
network setting. The Atlas adapter re-checks the same table, so a bug in the
GitHub-facing service cannot widen the policy.

**Tested.** The unit suite proves that a table naming a fault fixture is
refused, that a table with an unaligned RAM size is refused, that an unknown
workload ID is refused, that a path-shaped workload ID is refused, and that a
request carrying a command, an executable path, a guest image or a memory size
is refused.

## 8. Job model and state machine

**Implemented.** A job record carries the identity, the GitHub coordinates, the
policy coordinates, the lifecycle timestamps, the state, the Atlas result, the
failure stage, the Check Run ID, the retry count and the diagnostic reference.

States and their legal transitions:

```
RECEIVED ──▶ VALIDATED ──▶ QUEUED ──▶ CHECK_CREATING ──▶ STARTING ──▶ RUNNING ──▶ COLLECTING_RESULT ──▶ COMPLETED
    │            │            │          │            │              │
    └────────────┴────────────┴──────────┴────────────┴────────────┴──▶ REJECTED | FAILED |
                                                                              TIMED_OUT | CANCELLED
                                                                              WORKER_LOST | SUPERVISOR_LOST
                                                                              REPORTING_FAILED
```

`REPORTING_FAILED` is not an ambiguous state: the Atlas execution has a durable
terminal result, and only the *reporting* of that result to GitHub is pending.
The running service checks pending reports every ten seconds. It retries an
eligible report, records the attempt in the journal, then doubles that job's
delay after another failure up to fifteen minutes. Restart reconciliation
also tries pending reports; the in-memory delay schedule resets on restart.
Both use the same Check Run ID. Repeated API failure leaves the result pending,
never success.
After `jobs.max_report_attempts` attempts (60 by default, bounded 1..60)
the job moves to `REPORT_ABANDONED` with its durable result intact: the service
stops retrying, the journal says plainly that GitHub was
never told, and the Check Run for that commit keeps whatever incomplete state
GitHub already holds - it is never concluded as success. An operator reading
the journal therefore sees the difference between "retrying" (`REPORTING_FAILED`)
and "given up telling GitHub" (`REPORT_ABANDONED`). `REPORT_ABANDONED` is
automatic-retry terminal, not unrecoverable: the authenticated local
`retry-report` control verb may return it to `REPORTING_FAILED` for one more
reporting pass, and no path from either state concludes as success.
Each reporting pass makes at most one attempt per required GitHub API call,
with a five-second request timeout; the background manager remains synchronous
and may spend time in those calls before checking worker runspaces again.

Any transition not in the table is rejected. `CHECK_CREATING` is journalled
before the non-idempotent GitHub POST, and the create-attempt marker is set
with it. On restart, a job with an uncertain create searches GitHub for a
matching run and does not post a second one; the job stays recoverable in
`REPORTING_FAILED` rather than being failed blind, and clearing the marker
requires operator confirmation that no remote run exists. A job in `STARTING`
or `RUNNING` is reconciled against the adapter's
`inspect` verb. There is no ambiguous guest-running state.

**Failure stages.** A job's `failure_stage` names where it failed. A failure
that came from Atlas keeps its Atlas stage — `initialize`, `configure`, `start`,
`run`, `stop`, `worker`, `protocol`, `shutdown` or `cleanup`. A failure that
came from the integration itself uses one of the integration's own stages:

| Integration stage | Meaning |
|---|---|
| `github_auth` | The App credentials are not configured, or no installation token could be minted |
| `github_api` | A GitHub API call failed, or the installation could not be confirmed |
| `github_authorization` | The installation does not cover the repository |
| `atlas_adapter` | The Atlas adapter did not answer, or refused the workload |
| `queue` | Historical only: the queue was full and the job was rejected. Since the capacity change above, a full queue answers 503 before any job exists, so no new journal record carries this stage; it remains in the accepted vocabulary for journals written earlier |
| `guest_result` | The guest finished, but its result did not match the policy's expectation |

**One property that the state machine had to be written to preserve.** A
transition only writes the values the caller supplies. A value that is not
supplied stays as it was, so a later transition cannot clear the Check Run
identifier or the diagnostic reference of an earlier one. This is why the
optional values in the job model are untyped: an unbound typed string parameter
becomes an empty string rather than null, and an empty string would overwrite a
value that must not be cleared.

**Tested.** The unit suite covers the legal path, the refusal of an illegal
transition, the refusal to leave a terminal state, the preservation of the Check
Run identifier across transitions, and the `REPORTING_FAILED` round trip.

Journal writes take a single-writer file share, flush before returning, and
remove an incomplete final line before the next append. A failed write leaves
the live job object unchanged. The unit suite drives 320 concurrent records,
a failed write, a truncated tail, and corrupt complete records. Replay refuses
malformed or conflicting complete records. Replay also refuses changes to a
job's immutable identity or removal of an accepted delivery. Each workload
delivery is part of the same durable journal record as its job; the separate
ledger is read only when migrating older service data.

## 9. Idempotency

**Implemented.** Three independent guarantees:

- **Delivery replay.** The accepted job and its delivery identifier are one
  durable journal record. Startup rebuilds the delivery index from job records
  and also reads a legacy ledger if one exists. A redelivered webhook is
  acknowledged with `202` and creates no new work. There is no second write
  required to make a new workload delivery durable.
- **Logical job identity.** The key is
  `repository_id | commit_sha | workload_id | policy_version`, hashed to 32 hex
  characters. A second requested suite for the same commit attaches to the
  same job only when its installation ID, repository name, event and policy
  fingerprint match the durable job. A conflict receives HTTP 409 and is not
  journalled; it cannot inherit the old Check Run. At most one Atlas execution
  exists per key, and a job is always reported against the SHA it was created
  for. The version must be increased for every semantic policy change so a
  fresh request can have a new logical key.
- **Policy consistency.** Each new job journals a SHA-256 fingerprint of the
  loaded policy file. Before guest execution, the worker checks its loaded
  fingerprint against the accepted job and asks the adapter for its loaded
  fingerprint. A mismatch fails the Check Run at stage `policy` without
  starting a guest. This also catches a same-version file change while the
  processes run. Pending legacy jobs without a fingerprint fail closed at this
  boundary; the fingerprint does not change the logical job key.
- **Atlas-side idempotency.** The adapter's `submit` verb returns the existing
  guest's state when the guest already exists, so a requeued job after a
  restart reattaches to its guest instead of starting a second one. The
  recovered job reuses its Check Run ID and original start time; restart does
  not create another Check Run or extend its deadline.
- **Journal ownership.** The service holds an exclusive file lease next to its
  journal from before replay until shutdown. A second service using that
  journal fails startup even with a different listener port. A process crash
  releases the lease; a subsequent service can recover the journal. Separate
  journals do not coordinate with one another.

**Tested.** The pipeline suite sends the same delivery twice and asserts that
exactly one Check Run is created; the unit suite proves journal-only delivery
replay and refuses conflicting delivery ownership.

If a remote Check Run was created just before a service crash, Atlas searches
the Check Runs for the immutable SHA using the job ID as GitHub's
[`external_id`](https://docs.github.com/en/rest/checks/runs?apiVersion=2022-11-28).
One queued match is reused; an unavailable, ambiguous or saturated lookup
fails the job before the guest starts. GitHub does not enforce uniqueness of
`external_id`, and its search result may lag a successful creation, so this
narrows but does not eliminate the remote creation crash window. The local
pipeline seeds a matching queued run and verifies that no second POST occurs.
The create POST is sent once; it is never retried blindly after a lost response.
The `CHECK_CREATING` marker prevents a restart from treating an uncertain
remote creation as a fresh job. Recovery repeats a complete lookup up to five
times, one second apart, when the marker is present. If GitHub has still not
made a successful creation visible, Atlas fails locally without another POST
and the remote run may be orphaned.

## 10. Operations

**Implemented.**

**Configuration.** `integration/github/config/service.example.json` is the
starting point. The configuration holds only paths and names. Every secret is
read from an environment variable that the configuration names:

| Setting | Meaning |
|---|---|
| `webhook.secret_env` | The environment variable holding the webhook secret |
| `webhook.previous_secret_env` | The environment variable holding the previous webhook secret during a rotation; empty otherwise |
| `atlas.secret_env` | The environment variable holding the pipe secret |
| `atlas.previous_secret_env` | The environment variable holding the previous pipe secret during a rotation; empty otherwise |
| `github.app_id_env` | The environment variable holding the App's numeric ID |
| `github.private_key_path_env` | The environment variable holding the **path** to the App's private key |
| `atlas.pipe_name` | The name of the pipe between the service and the adapter |
| `atlas.control_pipe_name` | The name of the pipe that carries control requests |
| `atlas.service_sid` | Optional user SID for a separately run GitHub service; empty keeps the same-account setup |
| `jobs.max_concurrent` | How many jobs may execute at once |
| `jobs.max_queue` | How many jobs may wait |
| `jobs.installation_cache_seconds` | How long a repository-installation answer is reused |
| `jobs.max_report_attempts` | Maximum reporting attempts before preserving the result as `REPORT_ABANDONED`; default and maximum are 60 |

**Rotating a secret.** The procedure has three steps, and both ends are
restarted at each step:

1. Set the current variable to the old value and leave the previous variable
   empty. Restart both processes.
2. Set the current variable to the new value and the previous variable to the
   old value. Restart both processes. From this moment the old value is still
   accepted, so a delivery signed with either value verifies.
3. Set the previous variable to empty and restart both processes.

**Running it.** The two processes are started separately:

```powershell
pwsh -NoProfile -File integration/github/atlasgithub.atlasadapter.ps1 `
    -Config integration/github/config/service.json -IntegrationRoot integration/github
pwsh -NoProfile -File integration/github/atlasgithub.service.ps1 `
    -Config integration/github/config/service.json -IntegrationRoot integration/github
```

For a public host, the [deployment runbook](github-deployment.md) covers the TLS
reverse proxy, process supervision, verification and rollback.

Use one service per journal. A second process configured with the same journal
exits before accepting webhooks. Keep the journal path stable across restarts.

**Separate Windows identities.** To prepare a distinct-account deployment,
set `atlas.service_sid` to the actual user SID of the GitHub-facing service.
The adapter's pipe ACL then grants the adapter account, SYSTEM and that SID.
The service checks its own SID at startup. Provision the App key and journal
for the service account only, and the policy file and pipe secret for both
accounts. The local tests cover SID validation and ACL construction under one
account; starting the two processes under separate accounts remains an
operator-owned qualification step before public deployment.

**Cancelling a job.** The service serves a local control pipe. A cancellation is
a request over that pipe:

```json
{"secret": "<pipe secret>", "request": {"op": "cancel", "job_id": "<32 hex characters>"}}
```

The control pipe is a Windows named pipe restricted to the current user and
SYSTEM and guarded by the per-instance secret. It is not reachable from the
network. A cancellation is a flag, not a kill: the worker observes it at its
next poll, asks Atlas to stop the guest, and records the job as `CANCELLED`. The
request must name an accepted, nonterminal job. Unknown and terminal job IDs
are rejected, and the worker removes the request when it finishes. The `status`
operation returns the job's recorded state.

**Tested.** The pipeline suite proves that the control pipe accepts a
cancellation with the right secret after webhook acceptance, refuses unknown
and terminal jobs, refuses one with the wrong secret, refuses an unknown
operation, and reports a job's state.

## 11. Failure handling

**Implemented.**

| Condition | Behaviour |
|---|---|
| Worker dies | Atlas reports a failed VM with a failure stage; the job fails with that stage |
| Supervisor dies | The adapter's next `inspect` fails; the job is reconciled to `SUPERVISOR_LOST` and reported as a failure |
| Guest exceeds its deadline | Atlas fails the VM at stage `run`; the job is `TIMED_OUT` |
| Cancellation | `stop` then verify terminal; the job is `CANCELLED` and the check is concluded `cancelled` |
| GitHub API outage | The Atlas result stays durable; a `REPORTING_FAILED` job is retried by the running service and after restart |
| Rate limited | Honour `Retry-After` and the rate-limit headers; bounded retries only |
| Service restart | The journal rebuilds jobs and accepted deliveries, a legacy ledger is read if present, and every non-terminal job is reconciled |
| Recovered guest missing | Atlas records an infrastructure result and completes the existing Check Run as failure, or retries reporting after an API outage |
| Unexpected worker exception | The worker attempts guest cleanup and records an infrastructure result if a Check Run exists; an exception before Check creation becomes a durable `FAILED` job |
| Worker runspace stops | The manager stops, and the webhook listener detects the failed manager and exits instead of accepting more queued work; restart reconciles journalled jobs |
| Control pipe runspace stops | The webhook listener detects the failed control loop and exits; it also cancels the control pipe's wait during shutdown |
| Policy file changed while processes run | The accepted job, worker and adapter fingerprints must agree before guest execution; a mismatch completes the Check Run as failure at stage `policy` |

An infrastructure failure is never reported as a success.

**Tested.** The pipeline suite drives a GitHub outage in two shapes: one that
fails only the reporting calls, which leaves a durable result and a
`REPORTING_FAILED` job that later reports successfully both with and without a
live service restart, and one
that fails every call, which fails the job before any guest runs and creates no Check Run.

## 12. Resource controls

**Implemented.** The integration adds a *lower* ceiling than Atlas's own limits
and never raises them.

| Control | Value | Where enforced |
|---|---|---|
| Concurrent Atlas jobs | `max_concurrent`, 4 by default, at most 8 | Configuration and worker pool |
| Queue capacity | `max_queue`, 16 by default, at most 64 | Configuration and webhook handler; a full queue answers **503 Service Unavailable** *before* any job is created or journalled, so the delivery is not deduplicated and GitHub or an operator may redeliver it once capacity returns - no job and no Check Run exist for the rejected delivery |
| Startup recovery admission | At most `max_queue + max_concurrent` jobs | Startup refuses an oversized recovered backlog before enqueueing it |
| Per-job timeout | Policy `job_timeout_ms`, greater than the guest deadline and at most 120,000 ms | Policy loader and job worker |
| Guest RAM | 1 MiB per workload | Policy table, then Atlas's own validation |
| Guest deadline | 2000 ms per workload | Policy table, then Atlas's own validation |
| Console output | 65,536 bytes | Atlas |
| Atlas admission | 8 VMs, 128 MiB | Atlas |

**The concurrency is real.** The job manager starts `max_concurrent` workers,
each in its own runspace, each taking jobs from one shared queue. Everything
the workers share — the queue, the token cache, the cancellation registry and
the installation cache — is a process-wide concurrent object, and the journal is
a file opened for sharing. Nothing is shared through module state, because a
runspace has its own copy of a module.

The pool uses only the PowerShell SDK that ships with the host. A background
job module would add a dependency that the host is removing.

## 13. Threat model

The [GitHub security assessment](github-security.md) records the boundaries,
local evidence and unresolved risks. The short form:

1. A requested check suite triggers the fixed `atlas-ci-v1` workload. The policy table
   maps it to a fixed Atlas configuration, and the adapter re-checks the same
   table on the far side of the boundary.
2. The App private key never leaves the GitHub-facing process, and the pipe
   carries no GitHub credential. Its request envelope carries a pipe secret.
3. A result can only be reported against the SHA the job was created for.
4. The installation that a delivery names is cross-checked against GitHub's own
   answer before any guest runs.
5. Every log record passes through one redactor, and every message is bounded.

## 14. What this design deliberately does not do

- It does not expose the Atlas supervisor to the network.
- It does not run arbitrary workflow code, and it is **not** a GitHub Actions
  runner. GitHub documents that self-hosted runners do not give the same
  guarantee as ephemeral hosted VMs and can be persistently compromised by
  untrusted workflow code, so a public-repository Actions runner must not be
  built on a persistent Atlas host. See the
  [runner analysis](github-actions-runner-analysis.md).
- It does not add a database. New workload deliveries use one append-only job
  journal; older delivery ledger files are read during migration. The
  [storage migration design](github-storage.md) describes the transactional
  replacement needed before sustained deployment.
- It does not add a third-party dependency. The integration uses PowerShell 7 and
  the .NET base class library, both of which the repository already requires.

## 15. Known limitations of the implementation

- **Limited real GitHub evidence.** A [private pilot](github-validation.md#real-github-private-pilot-2026-11-13)
  exercised App authentication, signed webhook delivery and the Checks
  lifecycle on GitHub.com. The local regression suites still use a mock API.
  Public ingress, fork pull requests, load, GitHub Enterprise and production
  operation remain unverified.
- **Not commit-dependent.** The built-in `memory` guest does not read, build, or
  test repository contents. A green check establishes that the configured
  Atlas host ran its fixed workload when this SHA was requested. It does not
  establish that the commit's code works. Do not require this check as a code
  qualification gate until a separately reviewed commit-dependent design exists.
- **Shared account.** The service and adapter run with the same Windows token.
  Their pipe protocol limits normal calls but cannot contain a full service
  compromise. A public network deployment needs a separate deployment and
  security review.
- **One workload.** Only `atlas-ci-v1` exists, so the event-to-workload mapping
  is trivial. The mapping is a table in the service and the policy table is a
  separate file, so adding a workload is a policy decision rather than a code
  change.
- **The installation cache window.** For up to `installation_cache_seconds`
  after the App is removed from a repository, a delivery for that repository may
  still be accepted. The window is 60 seconds by default and the value is
  configurable.
- **Cancellation is local.** A cancellation arrives over a local named pipe.
  There is no GitHub-driven cancellation, because the Checks API has no
  operation to cancel a check run.
- **The Atlas side is a supervisor CLI.** The adapter drives the supervisor's
  documented command interface. It does not use the worker protocol, and it
  never sees a WHP handle, a job handle or guest memory.
