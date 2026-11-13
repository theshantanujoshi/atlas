# GitHub integration validation map

This maps the requested development scenarios to executable evidence. `github_unit` uses pure logic and a local HTTP mock. `github_pipeline` starts the actual service, named pipe, supervisor, worker and WHP guest, but replaces the GitHub API with a mock. The Atlas CTests exercise the underlying VM lifecycle. A separate private pilot on 2026-11-13 exercised the real GitHub API; its sanitized record is below. The local suites remain the regression evidence.

On 2026-11-13, after the policy-fingerprint, unexpected-worker-failure, runspace-supervision, repository-identity, bounded Check Run visibility, exclusive journal-ownership, optional service-SID and journal-replay changes, the focused unit suite passed 99/99, the 27-case pipeline passed, and the complete Release CTest passed 26/26 with zero failures and skips. The offline journal preflight utility is included in the unit evidence. The full run used Windows process inventory access for the pipeline's worker-cleanup assertions. An earlier sandboxed full run passed 25/26; its pipeline stopped at a worker-cleanup assertion because `Get-CimInstance Win32_Process` returned `Access denied`. The documentation link check resolves 813 relative links and anchors across 101 Markdown documents. These results do not change the frozen Atlas release candidate or its qualification decision.

An earlier full-suite run failed 25/26 when the former two-request fake-pipe terminal-guest recovery unit reported a different cleanup stage. Its root cause was not established. The test now calls the terminal-recovery helper directly and uses a one-request fake pipe for delete; the revised unit passed 20 consecutive CTest repetitions. This reduces the test's scheduling dependencies but does not prove every recovery timing.

| Scenario | Evidence | Scope |
|---|---|---|
| Valid signed event, repository, SHA, workload and Check Run | Pipeline: `a signed webhook produces a completed check run` | Full local pipeline |
| Invalid signature | Unit signature cases; pipeline invalid signature | Full local pipeline |
| Malformed payload or installation ID | Unit malformed JSON and installation ID cases | Parser only |
| Oversized body and malformed HTTP framing | Unit body size, chunked, missing/repeated header cases | Reader only |
| Unauthorized repository or unknown installation | Pipeline installation cross-check with mock response | Full local pipeline, mock authority |
| Repository name resolves to another immutable ID | Pipeline mock returns a different repository ID for the signed full name; job is rejected before Check creation | Full local pipeline against mock |
| Repository ID changes while a Check Run report is pending | Pipeline holds a durable result during a mock PATCH outage, changes the repository ID, confirms no PATCH on retry, then restores the ID and completes the same result | Full local pipeline against mock |
| Unknown workload, command or path-shaped request | Unit policy resolution and steering-field cases | Policy boundary only |
| Policy content changes under the same version | Unit fingerprints distinct contents and refuses fingerprint changes in journal replay; pipeline changes the policy after acceptance and separately changes the adapter policy | Full local pipeline against mock; no guest starts on either mismatch |
| Duplicate delivery and replay | Pipeline duplicate delivery and redelivery after service restart; unit rebuilds the index from the job journal | Full local pipeline for same delivery ID; no separate ledger written |
| Crash after remote Check Run creation, before ID journalled | Pipeline seeds a queued remote run with the same SHA and `external_id`; unit lookup errors and duplicate matches | Full local pipeline against mock; GitHub search consistency untested |
| Crash after intent to create, remote result not visible | Pipeline starts with a `CHECK_CREATING` journal entry and verifies no second POST; unit hides a created run for two lookups, then recovers it on the third without another POST | Full local pipeline and mock lookup; an unseen remote run may still be orphaned |
| Secret leakage | Unit Check output and structured logger; pipeline journal review | Local outputs only |
| Worker failure and cleanup | Atlas `worker_faults`, `worker_launch`, `supervisor_death`; unit missing worker-policy failure before and after Check creation | Layered evidence, no GitHub pipeline worker-kill case |
| Worker or control runspace stops | Unit starts a manager with a worker that exits during module import; two pipeline drills use test-owned integration copies to force worker and control exits and verify the ingress process exits without a new webhook | Local processes only; production service supervision remains a deployment concern |
| Supervisor or adapter loss | Pipeline kills its test-owned supervisor before a new workload and verifies an infrastructure failure Check conclusion; it also tests adapter loss; Atlas `supervisor_death` covers the core lifecycle | Pipeline pre-run supervisor and adapter loss; no mid-guest kill through the GitHub boundary |
| Adapter pipe startup failure | Pipeline starts a second adapter with an empty pipe name, observes startup rejection after supervisor creation, and finds no extra Atlas supervisor process afterward | Local process cleanup |
| Supervisor command lock timeout | Unit holds the serialization lock, checks that the timed-out waiter is refused and cannot release the holder's lock | Adapter command boundary only |
| Timeout | Atlas `recovery_timeout`; unit timeout result mapping | Layered evidence |
| Service restart and stale job recovery | Pipeline starts with a pre-existing RUNNING entry and kills/restarts a live service with a pending Check update; fake-pipe unit verifies reattachment keeps its Check Run ID and original deadline | Startup recovery and live reporting restart; no live restart during guest execution |
| Recovery admission bound | Unit rejects more than `max_queue + max_concurrent` recovered jobs; configuration rejects over 8 workers or 64 queued jobs | Admission logic only; no oversized live startup drill |
| Recovered terminal guest cleanup | Unit simulates a terminal guest whose delete is rejected and verifies an infrastructure result is retained for Check reporting | Fake pipe; no live restart during terminal cleanup |
| Concurrent journal writes and torn tail | Unit writes 320 records from eight runspaces, forces append failures, injects a partial final line and corrupt complete records; replay rejects changed job identity and removed delivery IDs | Journal writer/replay; no power-loss test |
| Corrupt journal transition or Check Run identity | Unit appends discontinuous, illegal, mismatched and terminal-reviving transitions and changed or removed Check Run IDs; replay refuses each | Journal replay and offline preflight; no on-disk tamper authentication |
| Concurrent service on one journal | Unit proves the exclusive lease rejects a second owner and permits reacquisition after release; pipeline starts a second service on a different port against the live journal and observes startup refusal | Same-journal coordination only; separate journals remain independent |
| Offline storage migration preflight | Unit checks current-job and legacy-only delivery counts, canonical digests, empty journal and refusal while the journal lease is held | Read-only utility; no database migration or power-loss test |
| Separate service identity preparation | Unit rejects a well-known broad SID, checks the exact pipe ACL entries and refuses a service identity mismatch; default single-account pipeline passes | ACL and identity logic only; two-account launch and file ACLs untested |
| GitHub API failure and Check update failure | Pipeline mock 503 on Check PATCH | Full local pipeline |
| Network interruption and retry | Unit connection failure and HTTP retry cases | REST client only |
| Report retry while service stays up | Pipeline outage then mock recovery, same service completes Check | Full local pipeline |

## Real GitHub private pilot (2026-11-13)

A private App, `Atlas WHP Check Pilot 261113` (App ID `5739497`, slug `atlas-whp-check-pilot-261113`), was installed on one private repository, `theshantanujoshi/atlas-gh5-pilot` (repository ID `1456171913`). The installation ID was `181481232`. The App requested only Metadata read and Checks write, subscribed only to `check_suite`, and used an ephemeral HTTPS tunnel to the loopback receiver. Credentials, journal and ledger stayed outside the repository.

| Case | Sanitized observation |
|---|---|
| Valid `check_suite.requested` | Delivery `3327d7c0-df21-11f1-9132-f1ef9fefcf0d` (redelivery of the first attempt) produced job `211050c9f60517887a3e36920cfbdd40` and Check Run `131709598760` for commit `91caba8e3f886670b878440abe70b6f643c61375`. Conclusion `success`; output reported workload `atlas-ci-v1`, execution `halted`, VM `stopped`, guest `matched`, cleanup `released`. The journal recorded `RECEIVED -> VALIDATED -> QUEUED -> CHECK_CREATING -> STARTING -> RUNNING -> COLLECTING_RESULT -> COMPLETED`. |
| Installation authority | The App JWT lookup returned installation ID `181481232`; the minted installation token was scoped to exactly `theshantanujoshi/atlas-gh5-pilot` (`REPO_COUNT=1`) and performed the Checks create and update calls. |
| Duplicate delivery | Redelivering the same delivery returned HTTP 202, the service logged `duplicate_delivery`, and the Check Run count stayed at one. |
| Tampered delivery | A body changed without its signature returned HTTP 400. Commit `63c1163a3921fb511503378b89984d3e4843f02b` had zero Check Runs before and after. |
| Non-requested suite action | A `check_suite.completed` delivery (`3853761537246232576`) returned HTTP 202 and created no journal entry. |
| Repository outside the installation | `theshantanujoshi/atlas` (repository ID `1432403998`, commit `fc4cc76d32244b37f6162d7006f9a1ef2b89c0ec`) was rejected before execution: job `0ccebd2f31d85e0505a14df52292186f` reached `REJECTED` at `github_authorization`, and the pilot App created no Check Run. The three Check Runs present on that commit belong to GitHub Actions. |
| Cancellation | Delivery `d2365250-df27-11f1-840d-c1f40934af24` produced job `6cd14fea13d28f27d97d03216780eeae` and Check Run `131722356596` for commit `71431c4247ae7d337edee9a83d4494d9dc9b0659`. Conclusion `cancelled`; output reported `Result: CANCELLED`, execution `cancelled`, VM `stopped`, guest `cancelled`, cleanup `released`. The journal recorded `... -> RUNNING -> COLLECTING_RESULT -> REPORTING_FAILED -> CANCELLED`; the reporting retry then completed the same Check Run. |

The cancellation case used a controlled policy variant with the approved `benchmark` payload under the same `atlas-ci-v1` identifier and policy version `v1`, because the production `memory` payload halts before a stop can arrive. The production pilot policy was restored to `memory` afterward; the pipeline suite uses the same controlled variant. That historical pilot preceded the policy-fingerprint check. Future semantic policy changes must increase `policy_version` so the logical job key changes as well.

The first real cancellation attempt, commit `2c1cd244533a9bdc6cef3fe65a636238f1c25153` and Check Run `131711015296`, concluded `FAILED` at stage `run` with "The Atlas VM ended in an unexpected state." It is preserved as a failed case; the clean rerun above is the acceptance evidence. That failure exposed the stale pre-cancel snapshot, which was fixed to resolve the adapter's `stop` reply.

The clean run also exposed a reporting-output defect: a deferred completion retry published `Result: REPORTING_FAILED` while the conclusion was `cancelled`. `Format-AtlasCheckOutput` now publishes the durable result state, and a unit regression covers it.

## Evidence limits

The local suite does not drive a live service restart during guest execution or a worker crash through the GitHub boundary. The real pilot covers one private repository, a small set of in-repository commits and an ephemeral HTTPS tunnel; it does not cover a reviewed production TLS ingress, public exposure, fork pull requests, concurrent load, GitHub Enterprise, or the GH-7 hardening items. It does not test commit contents. The immutable repository-ID lookup was added after that pilot and has only local mock evidence; a repeat against real GitHub is **ENVIRONMENTALLY BLOCKED** while the owner keeps further work local. Do not use the local mock results as real-GitHub evidence beyond the pilot record above.
