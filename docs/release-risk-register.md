# Atlas restricted release risk register — accepted Day 1, version 0.1

**Status:** Day 1 version 0.1 accepted by Shantanu Joshi in this task conversation; recorded 2026-10-25 04:33 UTC. Shantanu Joshi subsequently accepted all named operating and review roles. The approved host matrix has row A only; finding and qualifying a second host is an open release risk and mandatory Day 5/7 gate. This register accompanies the [release contract](release-contract.md). Severity is the impact if the risk materializes in the proposed restricted use; a mitigation is not evidence that the risk is closed. The Day 7 owner records disposition and evidence for every row.

| ID | Risk and existing evidence | Severity | Mitigation and measurable close condition | Accountable role / status |
| --- | --- | --- | --- | --- |
| R1 | Guest exit, GPA, quota, cancellation, or teardown defects may turn a guest fault into host instability. Existing tests cover named cases, not arbitrary inputs. | High | Independent Day 2 boundary review; regression per finding; real-WHP focused cases and full Release CTest pass; zero open critical/high findings and unresolved fuzz crash/hang. | Security reviewer and release owner / Open |
| R2 | Malformed worker IPC, inherited handles, stalled controls, or child death may produce false success or leave workers alive. Current bounded protocol and job tests cover named faults. | High | Day 2 IPC/lifetime review and regressions; `wire`, `workers`, `worker_faults`, `supervisor_death` and full Release CTest pass; soak finds zero false success/orphans. | Security reviewer and incident owner / Open |
| R3 | Workers have the local operator account's permissions. A malicious operator, arbitrary guest loader, or other tenant is outside tested isolation. | Critical outside scope | Enforce contract exclusions operationally: trusted local operator, approved built-ins, no remote endpoint or third-party code; any request to expand scope is no-go until a separate security design and review. Check packaged CLI/build for no enabled loader or listener. | Release owner / Open boundary acceptance |
| R4 | WHP availability and behavior may vary by Windows build, CPU, or nested configuration. Only row A has real-guest evidence; WMI SLAT disagrees with actual execution. No second machine is yet nominated. | High | Shantanu Joshi supplies row B specifications on Day 5; before T8, the owner approves it in a contract revision. Exact host metadata and real-WHP full Release CTest plus lifecycle/isolation/failure tests pass on both rows, with zero hardware skips. If no second host qualifies, Day 7 is no-go. | Release owner and test operator / Open |
| R5 | Process/handle/private-memory growth over long operation is unknown. Earlier resource checks are short. | High | Frozen candidate completes ≥24-hour 1/2/4/8-VM soak with per-minute series and same-plateau first/last-hour comparison within contract limits; zero orphans or unexplained upward trend. | Test operator and evidence reviewer / Open |
| R6 | Previous benchmark was on one host and criteria were reviewed after that measurement. Different scheduler/clock loads may miss release limits. | Medium | Apply signed Day 1 thresholds unchanged to 30 new measured samples after three warmups per configuration on each approved host; retain raw rows and failed samples; all CPU/startup/memory/console/capacity gates pass. | Evidence reviewer and release owner / Open |
| R7 | Failure diagnostics and recovery are insufficient for an unfamiliar operator; failed VMs require delete/recreate and have no persistence. | High | Day 3 structured diagnostics and runbook identify stage/outcome; timed worker, supervisor, host restart, and rollback drills meet 10/15-minute limits with recorded operator, timestamps, and result. | Incident and rollback owners / Open |
| R8 | Candidate identity may drift after testing; untracked toolchain or files can break reproducibility. | High | Freeze commit and checksummed package; clean Windows Release build and full CTest on real WHP; record compiler/SDK/CMake versions; link all Day 5–6 evidence to exact artifact; rerun affected gates after code change. | Release owner and build operator / Open |
| R9 | Guest or host output could contain sensitive data despite bounded lengths. The release has no data protection program for production data. | High | Allow only synthetic or approved nonsensitive data; verify diagnostics do not copy guest output; restrict artifact/log access to named operators; any sensitive-data requirement is no-go pending separate review. | Incident owner and release owner / Open |
| R10 | Fault injection/fuzz corpus or second-host evidence may be incomplete at Day 7. A green prototype suite alone cannot establish release readiness. | High | Preserve fuzz corpus and triage, two-host full logs, independent evidence review, and signed go/no-go checklist. Any missing mandatory evidence produces no-go. | Evidence reviewer and release owner / Open |

## Decision and later gates

**T5 evidence note (2026-10-27; owner reviewed, finding Open):** R7 also
includes a worker-ownership observability gap exposed by the human six-card
response: CLI snapshots show worker PIDs, but Atlas exposes no operator
job-membership query, durable VM registry, or post-death pipe/transaction
inventory. A process list alone may be inconclusive for orphan-free recovery
or reconciliation after supervisor death. Keep admission closed and escalate
when authoritative ownership/cleanup evidence is unavailable. Closing this
aspect of R7 requires an approved evidence method or an explicitly accepted
limitation, plus a reviewed operator drill; this note does not change the
Day 1 approved thresholds or claim the risk is closed. See the
[T5 response record](recovery-tabletop-worksheet.md#human-six-card-response-received-2026-10-27).

**R7 review sign-off:** Shantanu Joshi instructed that all current T5 reviews
be signed in his name at 2026-10-27 08:20 UTC. This acknowledges the
ownership/reconciliation finding as **Open**; it does not accept missing
operational proof or waive the recovery gates.

1. Day 1 approves row A as the sole current supported host. Host B is an unselected second Windows x64 machine, not a person. Shantanu Joshi will provide its specifications on Day 5; it must be approved by contract revision before T8. If that cannot be done, the Day 7 decision is no-go.
2. Record any revised threshold before the candidate's measurements and bump the version; do not backdate approval.
3. Shantanu Joshi holds deployment, incident, rollback, security-review, and evidence-review roles by instruction in this task conversation. At Day 7, record who collected each evidence item and how the evidence review was conducted independently of its production.

## Owner acceptance record

The release owner acknowledges the listed open risks and the no-go conditions. Acceptance of this register does not waive an unmet release gate or authorize expanded uses.

| Field | Owner entry |
| --- | --- |
| Release owner name and role | Shantanu Joshi — designated signatory |
| Review date/time | Recorded 2026-10-25 04:33 UTC |
| Contract and register versions reviewed | 0.1 / 0.1 |
| Risk treatment accepted / changes requested | Version 0.1 accepted; all roles assigned to Shantanu Joshi; row A approved and second-host risk R4 remains open |
| Signature or attributable approval record | Shantanu Joshi — user replied “Yes!” to the explicit approval question in this task conversation |
