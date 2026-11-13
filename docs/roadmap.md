# Roadmap and future work

**Status: Planned. Nothing on this page is implemented.** This page records
directions that have been proposed for Atlas. It is not a commitment, a schedule
or a release plan, and it must not be read as a description of current
capabilities. For what Atlas does today, see the [README](../readme.md),
[architecture](../architecture.md) and [limitations](limitations.md). Every item
below would need its own design review, functional, isolation and performance
evidence, and an owner decision under the [release contract](release-contract.md)
before it could be described as supported.

## Platform and runtime

These milestones are carried forward from [limitations](limitations.md):

- A reviewed device protocol, followed by real storage and network backends.
  Each would need a bounded request format, device-specific validation, a
  per-VM namespace, an explicit access policy, cancellation semantics and its
  own isolation tests.
- An explicit guest loader and boot contract. Atlas currently runs only the
  built-in payloads in [`src/payload.cpp`](../src/payload.cpp).
- Qualification on additional Windows builds and CPUs. Each host needs its own
  row in the contract's host matrix.
- Longer and more varied workloads, sustained resource measurements, and
  broader guest-exit and worker-protocol fuzzing.
- A security review of any new device or host service.
- Possibly concurrent worker startup.

## GitHub integration

**Status: Development implementation, locally tested; not qualified against the real GitHub
service.** The implementation is in `integration/github/`, with unit and pipeline
cases registered in CTest as `github_unit` and
`github_pipeline`. No GitHub App, webhook URL, installation credential or test
repository is provisioned, so the integration's behaviour against the real
service is **unverified**. See [the architecture
document](integrations/github.md) and [the
proposal](integrations/github-proposal.md).

Atlas still cannot run GitHub Actions workflows, arbitrary repository code or
container images inside guest VMs, and this integration does not change that.
The [runner analysis](integrations/github-actions-runner-analysis.md) explains
why it must not.

### Intent

Report the outcome of a fixed Atlas guest workload against the commit SHA in a
requested check suite. The guest does not read or test that commit's files.

### Components

```mermaid
flowchart LR
    GitHub[GitHub check suite] -->|webhook| Service[GitHub-facing service]
    Service -->|named pipe| Adapter[Atlas-facing adapter on a qualified WHP host]
    Adapter -->|"hybrid_vmm.exe"| Atlas[Atlas supervisor and workers]
    Atlas -->|JSON snapshots and diagnostics| Adapter
    Adapter -->|named pipe| Service
    Service -->|Checks API| GitHub
```

| Component | Role |
|---|---|
| GitHub App | Receives requested check-suite webhooks with least-privilege permissions: Metadata read, Checks read and write |
| Webhook processing | Verifies webhook signatures over the raw body, filters suite actions, deduplicates deliveries, and queues work; never executes repository code |
| GitHub-facing service | Holds the App credential, resolves the workload identifier against the policy table, runs the job manager, journals the state and reports the Check Run |
| Atlas-facing adapter | Holds no GitHub credential; re-resolves the workload identifier against its own copy of the policy table and drives `hybrid_vmm.exe` through its documented [CLI](cli.md) |
| Approved workloads | Only built-in payloads approved by the release contract (currently `smoke`, `memory`, `benchmark`, `console-burst`); one is exposed, `atlas-ci-v1` |
| Result reporting | Converts snapshots into a Checks API check run with a conclusion and a bounded summary |

### Constraints any design must respect

- Guest code remains the built-in payloads. Pull-request content selects at most
  which approved workload runs; it is never loaded into a guest.
- The adapter must run as a trusted local operator in the sense of the
  [security model](security-model.md); webhook input is untrusted.
- A check run reports the observed outcome only. Like CI today, it would not by
  itself satisfy a release gate.
- The design must say what happens when no qualified host is available. The
  current CI shows that a missing self-hosted runner leaves work queued.

### Open questions

- Hosting of the webhook endpoint, and the secret and key management for the App.
- Mapping from repository events to approved workloads.
- Rate limiting and queueing across a small number of WHP hosts.
- Retention of raw output alongside check runs.
