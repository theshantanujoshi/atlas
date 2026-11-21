# GitHub integration security and residual risk

**Status as of 2026-11-21:** Code and local tests exist. The private real-GitHub
pilot completed on 2026-11-13 against earlier code; current source has no repeat
real-GitHub validation. Public deployment, reviewed TLS ingress, split-account
operation and GH-7 journal retention remain unverified. Atlas's [base security
model](../security-model.md) and [release contract](../release-contract.md)
remain authoritative.

GitHub webhook bodies, repository metadata and commit identities are untrusted until the raw-body HMAC is verified. The service accepts only `check_suite.requested`, a full SHA and a well-formed repository identity. The event selects the fixed `atlas-ci-v1` policy entry. No event field becomes an executable path, command, guest program, RAM size or deadline. The Atlas adapter resolves the workload again from its local policy table. The service queues work and responds before execution. See [GitHub webhook validation](https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries) and [best practices](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks).
The repository-name parser also rejects `.` and `..` as entire path components before inserting the name into a GitHub REST path. A signed webhook unit regression found that the previous character-only pattern accepted those components; the corrected parser and the local pipeline passed on 2026-11-14.

The signed payload, journal-backed delivery index and logical job key limit duplicate execution. A replay with the same GitHub delivery ID is acknowledged without a second job. A new delivery for the same repository, SHA, workload and policy version attaches to the existing job only when its installation ID, repository name, event and policy fingerprint match the durable job. A conflicting identity receives HTTP 409 without a new journal delivery or Check Run. This also means a `rerequested` suite is deliberately ignored; no rerun mechanism is implemented.

Each new job journals a SHA-256 fingerprint of the policy file used at acceptance. Before guest execution, the worker compares its loaded policy fingerprint with the job and the adapter's health reply. A mismatch, including a file change that retains the same `policy_version`, fails the Check Run at stage `policy` without guest execution. Pending legacy jobs without a fingerprint fail closed. Operators must increase `policy_version` when changing policy semantics: the fingerprint detects drift but is not part of the deduplication key, so a same-version replacement does not create a fresh job for a previously seen SHA.

The App JWT is used for App-level calls, including the repository-installation lookup. Installation tokens are used to read current repository metadata and perform Checks operations. Before creating a Check Run and before each completed Check Run report, the service compares GitHub's immutable repository ID and current full name with the signed delivery; it does not cache this identity result. A mismatch before execution rejects the job; a mismatch during reporting retains the durable result in `REPORTING_FAILED` and sends no PATCH. GitHub's name-based API still leaves a race between each lookup and the following Checks call. The App permission set is [Metadata read and Checks write](github-app-permissions.md); a private pilot App with exactly that set was registered and installed on one private repository. No public App is registered. Logs are bounded and omit raw exception text; no repo contents are fetched. Check output contains fixed workload metadata, an allowlisted failure stage and a fixed public diagnostic. Raw adapter and guest error text is not published.

The REST client disables redirects and reads response bodies as a stream with a
one-megabyte byte limit. It rejects an over-limit `Content-Length` before
reading the body and stops after the first byte beyond the limit when no length
is declared. An oversized response is returned with status zero as a transport
failure, never as a parsed GitHub result or a usable `404` absence.

The 2026-11-18 campaign report lists F9 (recovery skipping identity and
installation re-authorization), F7 (unbounded reporting retries) and F12
(unvalidated request-size limits) as residuals. Review of the current source
found those statements stale: `Invoke-AtlasJobExecution` rechecks repository
ID, repository name, installation authority and Check Run identity before
reattaching, request-size settings are range-validated, and report attempts are
bounded to 60. A regression now verifies recovery refuses an installation ID
that no longer owns the repository, before touching the guest. This local test
does not replace real GitHub or deployment validation. F6 (unbounded historical
journal growth) and F13 (single-connection webhook ingress) remain open
availability and operations risks; see the deployment runbook and GH-7 storage
proposal.

## Boundaries and limits

The tested service and adapter share a Windows account. Their pipe ACL and shared secret constrain ordinary calls from other accounts, but a full compromise of the service under that account can read same-account process memory, files and environment variables. A configured service SID now extends the adapter pipe ACL to one named Windows identity, and the service verifies its own user SID at startup. The local unit suite tests ACL construction and SID checks; an actual split-account launch and file ACL review have not been performed. Process separation in the pilot is therefore a protocol organization measure, not a proven privilege boundary. The cleartext receiver refuses non-loopback bind addresses; an HTTPS proxy remains a deployment responsibility. The operator's account and host remain trusted. This integration is not a multi-tenant or public-PR sandbox.

The fixed built-in `memory` guest does not read the commit. A green Check Run proves that the host executed that built-in guest when it handled the suite for a SHA. It does not prove that the SHA's source builds or behaves correctly. Public branch-protection use as a code-quality gate would be misleading. GitHub [does not create base-repository suites for fork branch pushes](https://docs.github.com/en/rest/guides/using-the-rest-api-to-interact-with-checks), so fork PR coverage is absent.

The queue and concurrency are bounded per service; Atlas's own guest RAM and deadline limits remain. Distinct-journal service instances or same-account processes can still exhaust the host. A service now holds an exclusive file lease for its journal from before replay until shutdown; a second service using that journal fails startup, and a crash releases the lease. A running service checks pending reports every ten seconds and uses per-job exponential backoff capped at fifteen minutes after failed retries. Each attempt is journalled; the delay schedule resets on process restart. This reduces outage write pressure but does not bound total journal size. Journal appends serialize writers and flush before returning. Before the next append, a complete JSON record missing only its final newline is re-terminated; an incomplete trailing fragment is discarded. Replay validates the complete unterminated record and refuses malformed complete records, changed job identity, removed delivery IDs, discontinuous or illegal state transitions, and a changed or removed Check Run ID. A legacy first-record snapshot without transition fields is still accepted; every later record for that job must name its prior state. A failed journal append leaves the live job object unchanged. A workload delivery and its job are accepted in one durable journal record; restart recovers a `VALIDATED` job left by a crash. Historical separate delivery ledgers are read for migration, but new workload delivery acceptance does not write one. Each Check Run carries the Atlas job ID as `external_id`; before creating one, the service searches GitHub's runs for the immutable SHA and reuses a single queued match. An unavailable, ambiguous or saturated lookup fails closed. A durable `CHECK_CREATING` marker is written before the non-idempotent POST, which is sent only once. On restart, an uncertain create gets up to five full lookups at one-second intervals; no visible remote run then fails locally without a second POST. GitHub does not promise `external_id` uniqueness or immediate search visibility, so a crash after remote creation but before the ID is journalled can still leave an orphan. This remains a public-deployment reliability risk. Process-crash tests do not prove power-loss durability.

The journal's file lock alone did not protect a shared job snapshot. A 2026-11-14 concurrent-delivery regression reproduced a later journal record that dropped an earlier accepted delivery. State transitions, delivery additions and report-retry increments now serialize per job across snapshot, append and live update. The regression and full Release suite pass; crash and power-loss durability remain separate open questions.

A durable `VALIDATED` record is now inserted into the live job and delivery indexes immediately. If queue rejection, queue transition or enqueueing fails afterward, ingress returns `503` and exits so startup reconciliation can resume that job. Previously, the handler could stay live without indexing the accepted record; a redelivery could write a second initial record for the same job and make journal replay fail. A test-owned service copy injects a failure at the queue transition and verifies the `VALIDATED` record, service exit, restart completion and exactly one Check Run. This is process-failure evidence, not power-loss durability.

The process-wide cancellation and token-cache object also had a first-use race: two runspaces could each publish a different object to the AppDomain slot. A synchronized 16-runspace test reproduced divergent objects before the fix. Initialization now serializes the read and publication, and the local Release suite passes. This does not establish safety across separate service processes; the journal lease is the single-process guard for one journal.

The job manager performs background Check reporting inline. Repeated REST retries could previously keep it from checking worker-runspace completion for several minutes during a GitHub outage. Reporting now makes one attempt per required API call with a five-second request timeout, then relies on the durable pending result and the manager's backoff schedule for later attempts. The local mock outage still recovers; the unit suite verifies that token minting, repository metadata and Check completion honor a one-attempt budget. The manager is still synchronous, so a slow call, local disk stall or PowerShell timeout overrun can delay supervision; this is not a strict end-to-end watchdog guarantee.

The local control pipe previously accepted arbitrary unknown cancellation IDs into a process-wide dictionary with no expiry or capacity limit. It now requires a known, nonterminal job and removes that job's flag when the worker exits, coordinating both steps on the job lock. This bounds cancellation entries by accepted active jobs. The local pipeline verifies an accepted-job cancellation and rejects unknown and terminal IDs; the control pipe is still a trusted local interface, not a public API.

## Adversarial audit result

Configuration limits `max_concurrent` to 8, `max_queue` to 64 and report
attempts to 60. Startup
refuses a recovered backlog larger than `max_queue + max_concurrent` before
enqueuing it, and a reconciliation error stops startup instead of accepting
new webhooks with stale jobs. The journal still loads every historical job into
memory; retention or a transactional store remains a public-deployment task.
The [storage migration design](github-storage.md) preserves job and delivery
identities while retiring detailed records; it has not been implemented.
Startup reconciliation now deletes a recovered terminal guest before recording
its result. A rejected or unreachable delete produces an infrastructure failure
instead of an apparent success; the unit suite covers the rejected-delete case.
Supervisor command serialization now refuses a lock wait that times out, and a
timed-out waiter cannot release another caller's lock. A unit regression holds
the lock while exercising that path.
An unexpected job-worker exception now records a durable failure. If a Check
Run exists, the worker attempts guest cleanup and reports an infrastructure
result; if policy loading fails before Check creation, it records `FAILED`.
The unit suite covers the policy-load failure and the pipeline covers service
and adapter policy drift. A journal failure during this fallback can still
leave work pending until operator recovery; the worker logs and stops instead
of silently returning. The manager now stops when any worker runspace exits,
and the listener polls manager and control runspace completion even without an
incoming webhook. This prevents an apparently live ingress from indefinitely
accepting jobs into a dead worker pool. The unit suite forces worker-runspace
exit and observes manager failure. Pipeline drills now force a worker exit and
a control pipe exit in isolated copies of the integration tree; both make the
ingress process exit without a new webhook. The control pipe uses a cancellable
connection wait, so a failed ingress does not leave that runspace blocking
process shutdown. Worker error-stream text is no longer copied into structured
logs.

The fixed policy blocks direct webhook-to-host command, path and guest-image steering. Local tests cover signature tampering, invalid workload IDs, duplicate delivery, installation mismatch and mock API outages. The private pilot covered real webhook delivery, signature rejection, duplicate redelivery, repository mismatch and the Checks lifecycle. Neither establishes resistance to a compromised service account, public network exposure, malicious traffic saturation, arbitrary guest code, or adversarial real-GitHub behavior beyond the pilot cases. Worker and supervisor cleanup remains subject to Atlas's own lifecycle evidence. An adapter failure after Check Run creation now attempts VM cleanup and reports an infrastructure conclusion; unconfirmed cleanup also reports failure, and the worker's final state may remain unknown if the adapter cannot be reached.

| Audit question | Current answer and evidence limit |
|---|---|
| Can a malicious PR influence a host command? | No PR event is subscribed to, and the suite event maps to a fixed built-in workload. Policy tests reject command fields. |
| Can a malicious PR select an arbitrary workload? | No. The service selects `atlas-ci-v1`; the adapter re-resolves the identifier against its local policy. |
| Can a malicious PR access host files? | The fixed guest has no host filesystem interface. A compromise of the shared Windows account remains outside this protection. |
| Can GitHub input escape policy? | No demonstrated path; signed payload fields do not become Atlas configuration. Job, worker and adapter policy fingerprints must agree before guest execution. The local tests are not a formal proof. |
| Can replay create duplicate execution? | The journal-backed delivery index and logical job key suppress the tested duplicate, including a redelivery after service restart. An incomplete final record is discarded; a complete JSON record missing only its newline is replayed and validated. Power-loss durability remains untested. |
| Can duplicates create conflicting Check Runs? | The tested duplicate creates one Check Run. A queued run with the same job ID can be recovered after a lost journal write. A durable pre-POST marker prevents an uncertain create from being posted again; a remote run may still be orphaned if it is not visible during recovery. |
| Can a worker crash orphan resources? | Atlas Job Object tests cover worker lifetime. The GitHub pipeline now kills its test-owned worker while the benchmark guest reports `running`, then verifies a failed Check Run and VM deletion. Other crash timings remain untested through this boundary. |
| Can supervisor death leave an ambiguous job? | The pipeline kills its test-owned supervisor before a job and while a benchmark guest reports `running`. In the mid-guest drill, the worker exits, the job reaches `SUPERVISOR_LOST`, and GitHub mock receives a failure Check conclusion. Other timings and host reboot remain untested. |
| Can GitHub API failure corrupt Atlas state? | Mock 503 tests leave a durable result and retry reporting. Persistence crash atomicity remains unresolved. |
| Can secrets appear in logs? | Structured logging redacts credential-named fields and now omits raw exception messages. The unit test covers representative token text; deployment logs need review. |
| Can diagnostics leak repository secrets? | Repository contents are never fetched. Check output uses fixed public diagnostics and an allowlisted stage; local host diagnostics are not published. |
| Can this become remote host execution? | The adapter admits fixed workload IDs and no arbitrary command verb. Shared-account compromise remains a separate host risk. |
| Can an attacker reach WHP directly? | The network endpoint reaches the service only; WHP calls remain inside the Atlas worker. A compromised host account can inspect Atlas processes. |
| Can an attacker reach worker IPC directly? | The worker pipes remain private to the Atlas supervisor. The integration's named pipe terminates at the adapter, not the worker. |
| Can an attacker force unbounded resource use? | Per-service queue, concurrency, guest memory, output and deadlines are bounded. Distinct-journal instances and repeated valid unique commits can still consume host resources. |
| Can a malicious public PR compromise the host? | Its source is never checked out or run by this integration. Public exposure of the service has not been security qualified. |

Before a public or multi-repository deployment: launch and verify service and adapter under distinct least-privilege identities with separate file ACLs, replace the sequential HTTP ingress with a reviewed deployment boundary, add journal retention or a transactional store with the same acceptance semantics, harden remote Check Run recovery against GitHub search visibility and pagination limits, and run an independent security review. These remain open integration risks outside the current release contract.
