# Current restricted release gate matrix — updated 2026-11-23

**Formal decision: NO-GO.** Atlas remains an unreleased, undeployed prototype.
This engineering status is not a release-owner decision; the
[release contract revision 0.2](release-contract.md) remains authoritative for
required evidence and supported hosts.

The [2026-11-18 campaign report](results/final-report-2026-11-18.md) is the
latest retained qualification record. Subsequent code and documentation updates
add recovery-path installation re-authorization verification (`135` unit cases),
capped reporting attempts (`60`), and consolidated Diátaxis documentation. The
2026-11-13 real-GitHub pilot predates these changes. Nothing in this workspace
qualifies public deployment or alters the **NO-GO** decision.

| Gate | Current evidence | Assessment |
|---|---|---|
| 1. Scope and ownership | Contract revision 0.2 names Row A and Row B. Row B is approved as a matrix row but has not been tested. | **Open.** Row B qualification is mandatory. |
| 2. Security | CTest exercises guest boundaries, malformed wire input, worker lifetime, GitHub policy, identity binding, report handling, and journal recovery. Integration remains a single-account dev setup. | **Open.** Independent security review is unsigned; deployment boundaries are unqualified. |
| 3. Correctness | Current workspace Release build and **32/32** Release CTests pass on Host A (`15` `policy`, `17` `hardware`), including `github_unit` (`135` cases) and `github_pipeline` (`38` cases). | **Open.** Host B has no full-suite evidence. Workspace runs are engineering evidence, not release qualification. |
| 4. Reliability | Latest soak attempt lasted 18 h 55 min 29 s with 1,488 passing batches and no `result.json` ([outcome record](results/candidate-soak-attempt3-outcome-2026-11-18.md)). | **Fail.** No continuous 24-hour run or analyzer verdict exists; owner deferred local retry on 2026-11-18. Host restart was not tested. |
| 5. Performance | Campaign report retains Host A measurements for startup, CPU, memory/capacity, and console. | **Partial.** No Host B measurement or current-artifact performance qualification exists. |
| 6. Delivery and rollback | A prior Host A rollback rehearsal took 70.3 s (`rem4-rollback-2026-11-12`). CI builds and verifies candidate packages. | **Open.** No current-artifact install/rollback rehearsal or owner-authorized clean-checkout package exists. |
| 7. Evidence integrity | Dated logs and reports identify source commit, executable SHA-256, host, and scope. | **Open.** Qualification evidence is incomplete and independent evidence review remains unsigned. |

## GitHub integration

The service accepts signed `check_suite.requested` deliveries and selects the
fixed `atlas-ci-v1` workload. It does not fetch, build, or test commit
contents. Current code rechecks repository ID/name, installation authority, and
Check Run identity during recovery and before reporting (`F9` fixed), caps
reporting attempts at 60 (`F7` fixed), and validates request head/body size
bounds (`F12` fixed).

The private pilot ran on 2026-11-13 against earlier code. Local suites use a
mock GitHub API and do not qualify public TLS ingress, real-GitHub behavior
after later hardening, or split-account operation. Unbounded historical journal
growth (`F6`) and single-connection webhook ingress (`F13`) remain open; see the
[security assessment](integrations/github-security.md) and
[deployment runbook](integrations/github-deployment.md).

## Environmentally or operationally blocked items

- Continuous 24-hour soak and host-restart drill require an environment with
  stable power and explicit restart authorization.
- Row B qualification requires running the kit on the named second host.
- Public TLS ingress, split-account service/adapter operation, and
  current-source real-GitHub validation require external infrastructure and owner
  credentials.
- Independent security and evidence review require human reviewers.
