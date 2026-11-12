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

## Proposed GitHub integration

**Status: Proposal only.** No GitHub App, webhook handler, Checks API client or
host adapter exists in this repository. Atlas cannot run GitHub Actions
workflows, arbitrary repository code or container images inside guest VMs, and
this proposal does not change that.

### Intent

Report the outcome of approved Atlas guest workloads on a pull request, so that a
reviewer sees a GitHub check backed by real WHP execution on a qualified host.

### Proposed components

```mermaid
flowchart LR
    GitHub[GitHub pull request] -->|webhook| App[GitHub App endpoint]
    App --> Adapter[Host-side Atlas adapter on a qualified WHP host]
    Adapter -->|"hybrid_vmm.exe --script"| Atlas[Atlas supervisor and workers]
    Atlas -->|JSON snapshots and diagnostics| Adapter
    Adapter -->|Checks API| GitHub
```

| Component | Proposed role |
|---|---|
| GitHub App | Receives pull-request webhooks with least-privilege permissions (for example checks write, pull requests read) |
| Webhook processing | Verifies webhook signatures, filters events, and queues work; never executes code taken from the pull request |
| Host-side Atlas adapter | Runs on a qualified WHP host, drives `hybrid_vmm.exe` through its documented [CLI](cli.md), and keeps the stdout and stderr streams |
| Approved workloads | Only built-in payloads approved by the release contract (currently `smoke`, `memory`, `benchmark`, `console-burst`) |
| Result reporting | Converts snapshots into a Checks API check run with a conclusion, summary and links to retained output |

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
