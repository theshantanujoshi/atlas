# Current restricted release gate matrix — updated 2026-11-21

**Formal decision: NO-GO.** Atlas remains an unreleased, undeployed prototype.
This engineering status is not a release-owner decision. The release contract
revision 0.2 remains the authority for required evidence and supported hosts.

The [2026-11-18 campaign report](results/final-report-2026-11-18.md) is the
latest retained qualification record. This checkout adds a fresh local
installation-reauthorization check for GitHub recovery and bounds reporting
attempts to 60. The real GitHub pilot predates these changes. None of the
validation in this checkout qualifies public deployment or changes the NO-GO
decision.

| Gate | Current evidence | Assessment |
|---|---|---|
| 1. Scope and ownership | Contract revision 0.2 names row A and row B. Row B is approved as a matrix row but has not been tested. | **Open.** Row B qualification is mandatory. |
| 2. Security | Release tests exercise guest boundaries, malformed wire input, worker lifetime, GitHub policy, identity binding, report handling and journal recovery. The integration remains a same-account development service. | **Open.** Independent security review is unsigned; deployment boundaries are unqualified. |
| 3. Correctness | Current workspace Release build passed; 32/32 Release CTest cases passed on host A, including real-WHP and GitHub pipeline tests. The focused GitHub unit suite passed 135/135 cases. | **Open.** Host B has no full-suite evidence. Current validation is local workspace evidence, not release qualification. |
| 4. Reliability | The latest soak attempt lasted 18 h 55 min 29 s, with 1,488 passing batches and no `result.json`; see the [outcome record](results/candidate-soak-attempt3-outcome-2026-11-18.md). | **Fail.** No continuous 24-hour run or analyzer verdict exists. The release owner deferred another local attempt on 2026-11-18. Host restart was not tested. |
| 5. Performance | The campaign report retains host-A measurements for startup, CPU, memory/capacity and console. | **Partial.** No host-B measurement or current artifact performance qualification is claimed. |
| 6. Delivery and rollback | A prior host-A rollback rehearsal took 70.3 seconds. PR CI created and verified a candidate package. | **Open.** No current-artifact install/rollback rehearsal or owner-authorized clean-checkout package exists. |
| 7. Evidence integrity | Dated logs and reports identify their tested source, executable, host and scope. | **Open.** Current qualification evidence is incomplete and independent evidence review remains unsigned. |

## GitHub integration

The service accepts signed `check_suite.requested` deliveries and selects the
fixed `atlas-ci-v1` workload. It does not check out or test commit contents.
The current code rechecks repository ID/name, installation authority and Check
Run identity during recovery and before reporting. A current unit regression
primes a valid installation cache entry, changes the repository's installation,
and verifies that recovery refuses the stale grant before using the guest.

The private pilot ran on 2026-11-13 against earlier code. Local tests use a mock
GitHub API; they do not qualify a public TLS ingress, real GitHub behavior after
later hardening, or service operation under separate identities. Historical
journal growth remains unbounded, and webhook ingress handles one connection at
a time. See the [security assessment](integrations/github-security.md) and
[deployment runbook](integrations/github-deployment.md).

## What remains environmentally or operationally blocked

- A continuous 24-hour soak and host-restart drill need an environment that can
  sustain the contract's run and a separately authorized restart exercise.
- Row B qualification requires access to the named second host.
- Public TLS ingress, split-account service/adapter operation and current-source
  real GitHub validation require external infrastructure and owner credentials.
- Independent security and evidence review require human reviewers.

The release owner must decide whether to re-open the soak gate on another
reliable host, revise the contract, authorize any external GitHub deployment,
and make a new release decision. Missing evidence remains a NO-GO.
