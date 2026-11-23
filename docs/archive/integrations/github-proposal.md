# Atlas GitHub App: product scope and pilot

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github.md). Preserved here as historical record.

**Date:** 2026-11-12  
**Status as of 2026-11-21:** Development implementation with local mock tests; a private real-GitHub pilot completed on 2026-11-13 against earlier code. Current-source real GitHub validation and public deployment remain unqualified.
**Recommendation:** Review the private-pilot evidence and complete deployment hardening before public use. No production or Developer Program approval is claimed.

## What Atlas offers

**Product direction.** Atlas is being developed as a GitHub App integration
backed by a constrained Windows WHP guest runtime. The integration is the
intended product path; the VMM is its execution engine. The current service and
adapter are a development implementation, and the limited private pilot is
historical evidence rather than production qualification.

Atlas is a Windows x64 C++20 hybrid VMM using Windows Hypervisor Platform. It runs fixed, constrained x86 guest payloads under a local supervisor and worker lifecycle. It is not a general-purpose hypervisor, VM hosting platform, arbitrary command service, or GitHub Actions runner. The [release contract](../../) excludes remote management, untrusted operators and production isolation claims.

The proposed App receives GitHub's `check_suite.requested` webhook for an installed repository. A service validates its signature, repository and installation, records a durable job, and asks a local Atlas adapter to run the allowlisted `atlas-ci-v1` workload. The adapter drives the existing supervisor, which runs the built-in `memory` guest. The service reports a Check Run on the suite's immutable commit SHA.

```text
GitHub check_suite.requested → signed webhook → Atlas service → fixed workload policy
  → local adapter → Atlas supervisor → Atlas worker → built-in guest
  → bounded result → GitHub Check Run
```

GitHub input never directly reaches a worker pipe, WHP state, guest memory or a host command. The App requests only automatic Metadata read and Checks read/write. [Permissions and exact API calls](github-app-permissions.md) document that scope. An App JWT authenticates App-level installation lookup and token minting; an installation token authenticates Checks operations. [Official Checks guidance](https://docs.github.com/en/rest/guides/using-the-rest-api-to-interact-with-checks) supports the suite event model.

## Concrete value and limits

The check gives the Atlas owner a commit-associated record that a configured Windows WHP host successfully ran the fixed guest workload at that time. It can catch a broken Atlas installation or host execution path. The workload does **not** build, load or test the commit's files, so a green check is not evidence that the commit's code works. The App does not cover fork pull requests through the selected suite event. It must not be presented as a required source-code qualification gate.

The design deliberately omits a custom Action and a self-hosted runner. An Action adds little to the direct Check Run flow; a general-purpose runner would run untrusted workflow code with host access. See [Actions adapter assessment](github-actions.md) and [runner feasibility](github-actions-runner-analysis.md).

## Security and operation

The webhook handler bounds the request, verifies `X-Hub-Signature-256` over the raw body, admits only the requested suite action, validates the SHA, deduplicates delivery IDs and enqueues without running a VM in the HTTP request. The policy table fixes the payload, RAM, deadline and expected result. Job states and results are journalled. Infrastructure failures must produce failure conclusions; secrets must stay out of logs and Check output. [Security assessment](../../integrations/github-security.md) records the controls and residual risks.

The service and adapter currently share a Windows account. Their named pipe limits the normal call protocol but does not provide privilege isolation against a compromised service. The receiver needs a reviewed HTTPS reverse proxy and is not itself a public TLS server. Job and delivery acceptance now share one durable journal record, but a crash during the non-idempotent GitHub Check Run creation can leave a remote run requiring manual reconciliation. These limits block public or multi-tenant deployment.

## Evidence and remaining work

The repository contains the service, adapter, policy, local mock and unit/pipeline suites. The pipeline uses a real WHP guest and a mock GitHub API. A [private GitHub pilot](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13) verified webhook delivery, App JWT installation lookup, installation-token exchange, Check Run creation/completion and controlled negative cases. The [readiness checklist](github-developer-program-readiness.md) distinguishes that pilot from the owner's registration decision, reviewed public HTTPS ingress and production hardening. Keep sanitized evidence and an explicit owner decision before activation.

GitHub's [Developer Program](https://docs.github.com/en/integrations/concepts/github-developer-program) permits an integration in development that uses the API and requires a support email. The owner supplied a support address on 2026-11-14 and controls any registration. Membership does not itself confer Marketplace publication, deployment or App approval. [Program assessment](github-developer-program.md) records the distinction.
