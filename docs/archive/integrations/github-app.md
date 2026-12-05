# Atlas GitHub App development configuration

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github.md#5-github-app-permissions-and-events). Preserved here as historical record.

**Status:** Development implementation with a completed private real-GitHub pilot on 2026-11-13. No public App registration, credentials or public webhook deployment is included in the repository.

The pilot receives `check_suite.requested` for commits in an installed repository and reports a fixed Atlas `memory` guest result on that SHA. GitHub's [Checks guide](https://docs.github.com/en/rest/guides/using-the-rest-api-to-interact-with-checks) describes automatic suite creation; [webhook guidance](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks) requires signature verification and a prompt response. Fork pull requests are not covered by the selected suite event. The guest does not inspect commit contents.

## Owner-controlled registration

Create a GitHub App with a support contact, the [documented permission pair](github-app-permissions.md), the automatically subscribed `check_suite` event, an HTTPS webhook URL and an independent webhook secret. Install it on one private test repository. Keep the App private key outside the repository and configure only its path through the named environment variable. Record the App ID and installation ID without publishing credentials. GitHub's [App registration guide](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app) owns the exact UI flow. For a public App, the [registration packet](github-app-registration.md) lists every field, the visibility trade-off, credential handling and rollback; the [deployment runbook](../../integrations/github-deployment.md) covers the host and TLS proxy.

The checked-in [`service.example.json`](../../../integration/github/config/service.example.json) lists required configuration. Start the adapter and service using the commands in the [architecture and operations guide](../../integrations/github.md#10-configuration-and-operations). Terminate TLS at a reviewed reverse proxy; the PowerShell receiver is HTTP/1.1 and is not an internet-facing TLS server. The webhook must use the validated `/webhook` route at the proxy. Keep the listener on loopback behind that proxy.

## Authentication and failure

The service signs an RS256 App JWT from the configured private key. That JWT authenticates the installation lookup and mints a one-hour installation access token. The installation token creates and updates Check Runs. Tokens are cached in process memory and refreshed before the assumed expiry; the key, webhook secret and pipe secret are never placed in source. Credential failure fails the job before Atlas execution. [JWT rules](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-json-web-token-jwt-for-a-github-app), [installation token rules](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app).

## Pilot acceptance

Observe a signed `check_suite.requested` delivery, one Check Run against its immutable SHA, the installation cross-check, a completed result, a duplicate delivery, a tampered signature, and a non-requested suite action. Retain sanitized API status and job-state evidence. Verify no secret appears in the journal or logs. The private pilot on 2026-11-13 succeeded for this scope; the sanitized record is in the [validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13). Public deployment remains unverified.

The [private development pilot](github-development.md) gives the full acceptance matrix and stop conditions.
