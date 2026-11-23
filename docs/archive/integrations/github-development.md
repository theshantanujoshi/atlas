# GitHub App private development pilot

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13). Preserved here as historical record.

**Status:** Executed on 2026-11-13 against GitHub.com. All acceptance
observations in the table below passed for one private repository. The App and
repository are private and can be removed after owner review. This pilot does
not qualify an Atlas release.

## Scope and preflight

Use one private repository and an in-repository commit SHA. The selected event
is `check_suite.requested`; fork pull requests are outside this pilot. The
fixed `atlas-ci-v1` workload runs Atlas's built-in `memory` guest and does not
fetch, build or test the commit's files. A successful Check Run must be
described as Atlas host validation, not source validation.

Before exposing an endpoint, retain the current local evidence: the Release
CTest suite, [validation map](../../integrations/github-validation.md), [security assessment](../../integrations/github-security.md)
and [permission matrix](github-app-permissions.md). Choose a support email and
private pilot repository. Record the exact App owner, installed repository,
host, approved ingress and operator in a private pilot record. Do not place
secrets or private repository contents in that record.

## Owner configuration

1. Register a private GitHub App following [GitHub's registration guide](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app).
   Request only Metadata read (automatic) and Checks write. Use the
   automatically subscribed `check_suite` event. Set an HTTPS webhook URL
   ending in `/webhook`, an independent webhook secret, and a support contact.
2. Install the App on the one pilot repository. Keep the private key and
   webhook secret outside the repository. Configure the environment variables
   named in [`service.example.json`](../../../integration/github/config/service.example.json)
   through the operator's secret mechanism. The JSON file stores names and
   paths, never secret values. Restrict access to the private key, journal and
   any historical ledger to the pilot operator account.
3. Terminate TLS at a reviewed ingress that forwards the raw request body and
   GitHub signature header unchanged to the loopback listener. Bound request
   size at or below the service's configured limit. Do not publish the local
   service port or integration pipe. The receiver itself accepts loopback HTTP
   only; see the [App guide](github-app.md).
4. Start the Atlas adapter, then the service, using the commands in
   [operations](../../integrations/github.md#10-configuration-and-operations). Verify the adapter pipe is available
   before sending a delivery. Keep the pilot isolated from production Atlas
   release processes.

## Acceptance observations

| Case | Required observation |
|---|---|
| Valid requested suite | GitHub delivery is accepted promptly; the job holds the exact 40-character SHA; one Check Run is created, moves through queued and in progress, then completes with the fixed guest result. |
| Installation authority | The App JWT lookup reports the same installation ID as the signed delivery; the installation token can perform the Checks calls. |
| Redelivery | Redeliver the same GitHub delivery ID. Atlas acknowledges it and neither starts another guest nor creates another Check Run. |
| Non-requested suite action | An action outside `requested` creates no job or Check Run. |
| Invalid signature | In a controlled staging request, change the body without changing its signature. The receiver rejects it and creates no job. Never use a production credential in a test fixture. |
| Repository mismatch | In a controlled staging request, sign a payload naming a repository outside the installation. Atlas rejects it before guest execution. |
| Check output | The Check Run names Atlas host validation, reports the fixed workload and immutable SHA, and contains no token, private key, webhook secret, host path or raw guest diagnostic. |
| Recovery | Interrupt the service after a result is durable but before a Check update succeeds. Restart it and verify the same Check Run ID receives the terminal result. |

Record delivery ID, installation and repository numeric IDs, commit SHA, job
ID, Check Run ID, state transitions, HTTP statuses, timestamps and sanitized
logs. Verify the Check Run through GitHub's UI or API. Preserve failed cases as
failures; do not turn an infrastructure failure into a successful workload.
The [Checks REST reference](https://docs.github.com/en/rest/checks/runs?apiVersion=2022-11-28)
documents Check Run creation and listing. A local mock response does not count
as evidence for any row in this table.

## Pilot record (sanitized)

The pilot used private App ID `5739497`, installation ID `181481232`, and
repository `theshantanujoshi/atlas-gh5-pilot` (repository ID `1456171913`). The
App had only Metadata read and Checks write, subscribed only to `check_suite`,
and used an ephemeral HTTPS tunnel to the loopback receiver. Credentials stayed
outside the repository.

The acceptance cases passed: valid requested suite (Check Run `131709598760`,
conclusion `success`), installation authority (token scoped to the one
repository), duplicate delivery (one Check Run), tampered delivery (HTTP 400,
no Check Run), non-requested action (no job), repository outside the
installation (rejected before execution), and cancellation (Check Run
`131722356596`, conclusion `cancelled`). The full sanitized record, including
delivery IDs, commit SHAs, job IDs and state transitions, is in the
[validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13).

The cancellation case used a controlled policy variant with the approved
`benchmark` payload under the same `atlas-ci-v1` identifier and policy version
`v1`, because the production `memory` payload halts before a stop can arrive.
The production pilot policy was restored to `memory` afterward. The first
cancellation attempt is preserved as a failure; see the validation map.

## Stop conditions and disposition

Stop the pilot on signature bypass, repository mismatch acceptance, a duplicate
guest, a duplicate Check Run, a secret in output, unbounded resource use, or an
unexplained worker or supervisor loss. Preserve the journal, any historical ledger and
sanitized diagnostics for review. The owner controls App suspension, key
rotation, endpoint shutdown and any GitHub configuration change.

Real GitHub compatibility for the tested pilot scope is **verified**. Public
deployment, a reviewed TLS ingress, fork pull requests, concurrent load and the
GH-7 hardening items remain open. Record the result in the
[readiness checklist](github-developer-program-readiness.md). Developer
Program registration remains a separate owner action; this pilot does not
promise GitHub acceptance or Marketplace eligibility.
