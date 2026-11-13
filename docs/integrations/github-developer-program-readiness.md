# GitHub Developer Program readiness

Assessment date: 2026-11-13. **Decision: NOT READY for registration** because no support email is recorded. The private GitHub pilot has now passed its acceptance cases, which supports the program's API-integration criterion, but the support-email requirement is unmet. The [program criteria](https://docs.github.com/en/integrations/concepts/github-developer-program) permit development integrations; GitHub decides whether an application qualifies. This checklist is an engineering assessment, not a GitHub decision.

Owner direction on 2026-11-13: a private pilot was authorized and executed. No public registration, Marketplace listing or Developer Program application is authorized. The private App and repository can be removed after review.

| Item | Status | Evidence or gap |
|---|---|---|
| GitHub API integration exists | PASS | App token and Checks REST client under `integration/github/` |
| Integration works in development | PASS | Current 27-case local pipeline; the 2026-11-13 private pilot verified the earlier App/Checks path, before the repository-ID and journal-ownership checks were added |
| Support email exists | REQUIRES HUMAN ACTION | None recorded for the integration |
| App architecture documented | PASS | [Architecture](github.md) and [App guide](github-app.md) |
| Permissions documented | PASS | [Permission matrix](github-app-permissions.md) |
| Authentication documented | PASS | [App guide](github-app.md) |
| Webhooks implemented and tested | PASS | Real `check_suite.requested` accepted; duplicate, tampered, non-requested and installation-mismatch cases passed in the private pilot. Current repository-ID mismatch checks passed locally against a mock |
| Checks implemented and tested | PASS | Real Check Run create, in-progress and completion; `success` and `cancelled` conclusions |
| Security and privacy documented | PASS | [Security review](github-security.md); no repo contents fetched |
| Failure and recovery documented | PASS | [Architecture](github.md#11-failure-handling); orphan Check Run risk open |
| User installation flow documented | PASS | [App guide](github-app.md); UI path still owner-operated |
| Demo workflow exists | NOT APPLICABLE | This is an App Checks integration, not an Actions workflow |
| Public documentation exists | NOT IMPLEMENTED | Integration documents exist locally but are uncommitted and unpublished; publication is owner-controlled |
| GitHub branding reviewed | REQUIRES HUMAN ACTION | Review before public marketing |
| Marketplace requirements reviewed | PASS | [Separate listing rules](https://docs.github.com/en/apps/github-marketplace/creating-apps-for-github-marketplace/requirements-for-listing-an-app); listing not planned |
| App registration and private pilot | PASS (private pilot) | Private App ID `5739497`, installation ID `181481232`, one private repository; credentials outside the repository |
| Real GitHub compatibility | PASS for historical pilot scope | Token exchange, installation lookup, Checks lifecycle, duplicate/tampered/installation-mismatch/cancellation were observed on GitHub.com; the later immutable repository-ID lookup and report recheck have only local mock evidence. Public deployment, TLS ingress review, fork PRs and load remain unverified |
| Developer Program registration | REQUIRES HUMAN ACTION | Owner submits after support contact and accurate evidence are prepared |

## Pilot evidence

The pilot targeted a private, in-repository commit. A `check_suite.requested` delivery produced one Check Run on its SHA; a duplicate and a non-requested action produced none; a forged signature was rejected; a repository outside the installation was rejected before execution; and cancellation concluded the Check Run as `cancelled`. The App JWT installation lookup and installation token exchange were verified against GitHub.com. The sanitized record is in the [validation map](github-validation.md#real-github-private-pilot-2026-11-13).

The cancellation case used a controlled policy variant with the approved `benchmark` payload under the same `atlas-ci-v1` identifier and policy version `v1`; the production pilot policy remains `memory`. The first cancellation attempt is preserved as a failure, and the clean rerun is the acceptance evidence.

Readiness remains **NOT READY** until a support email is recorded. Public deployment, a reviewed TLS ingress, fork pull requests, load testing and the GH-7 hardening items are outside this pilot. No Marketplace listing, Developer Program acceptance or production status is claimed.
