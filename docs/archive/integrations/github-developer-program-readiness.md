# GitHub Developer Program readiness

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-program-and-actions.md#1-developer-program-readiness). Preserved here as historical record.

Assessment date: 2026-11-14. **Decision: READY WITH CONDITIONS for registration.** The owner supplied a support address on 2026-11-14, so GitHub's two published criteria are met: a development integration using the GitHub API and a support contact. Conditions are owner authorization for registration, a decision on public documentation and branding, and an application description that claims only what the evidence supports. Repository visibility is not a GitHub-published criterion. The [program criteria](https://docs.github.com/en/integrations/concepts/github-developer-program) permit development integrations; GitHub decides whether an application qualifies. This checklist is an engineering assessment, not a GitHub decision.

Owner direction on 2026-11-13: a private pilot was authorized and executed. The owner subsequently merged the integration documentation and code in [PR #28](https://github.com/theshantanujoshi/atlas/pull/28) on 2026-11-13. No public App registration, Marketplace listing or Developer Program application is authorized. The private App and repository can be removed after review. Further work remains local unless the owner directs otherwise.

| Item | Status | Evidence or gap |
|---|---|---|
| GitHub API integration exists | PASS | App token and Checks REST client under `integration/github/` |
| Integration works in development | PASS | Current 36-case local pipeline; the 2026-11-13 private pilot verified the earlier App/Checks path, before the repository-ID and journal-ownership checks were added |
| Support email exists | PASS | Owner supplied a support address on 2026-11-14. It is held for the Developer Program registration form and is not reproduced in this repository to avoid publishing a personal address. |
| App architecture documented | PASS | [Architecture](../../integrations/github.md) and [App guide](github-app.md) |
| Permissions documented | PASS | [Permission matrix](github-app-permissions.md) |
| Authentication documented | PASS | [App guide](github-app.md) |
| Webhooks implemented and tested | PASS | Real `check_suite.requested` accepted; duplicate, tampered, non-requested and installation-mismatch cases passed in the private pilot. Current repository-ID mismatch checks passed locally against a mock |
| Checks implemented and tested | PASS | Real Check Run create, in-progress and completion; `success` and `cancelled` conclusions |
| Security and privacy documented | PASS | [Security review](../../integrations/github-security.md); no repo contents fetched |
| Failure and recovery documented | PASS | [Architecture](../../integrations/github.md#11-failure-handling-and-resource-controls); orphan Check Run risk open |
| User installation flow documented | PASS | [App guide](github-app.md); UI path still owner-operated |
| Demo workflow exists | NOT APPLICABLE | This is an App Checks integration, not an Actions workflow |
| Public documentation exists | REQUIRES HUMAN ACTION | The owner merged the integration documents into the canonical repository in [PR #28](https://github.com/theshantanujoshi/atlas/pull/28), merge commit `268f73b`. The repository is private as of 2026-11-14, so the documents are not publicly readable; publication remains owner-controlled and does not by itself approve a public App. This is an engineering/readiness condition, not a GitHub-published membership criterion. [Publication readiness](../../) records the routes and the host-identifier finding that blocks an unqualified publication |
| GitHub branding reviewed | REQUIRES HUMAN ACTION | Review before public marketing |
| Marketplace requirements reviewed | PASS | [Separate listing rules](https://docs.github.com/en/apps/github-marketplace/creating-apps-for-github-marketplace/requirements-for-listing-an-app); listing not planned |
| App registration and private pilot | PASS (private pilot) | Private App ID `5739497`, installation ID `181481232`, one private repository; credentials outside the repository |
| Public App registration | REQUIRES HUMAN ACTION | [Registration packet](github-app-registration.md); no public App is registered. The current tree acknowledges a signed `ping` with `202`, so a new App webhook can show a successful delivery |
| Public deployment and TLS ingress | REQUIRES HUMAN ACTION | [Deployment runbook](../../integrations/github-deployment.md); no public host, DNS record, certificate or reviewed proxy exists |
| Real GitHub compatibility | PASS for historical pilot scope | Token exchange, installation lookup, Checks lifecycle, duplicate/tampered/installation-mismatch/cancellation were observed on GitHub.com; the later immutable repository-ID lookup and report recheck have only local mock evidence. Public deployment, TLS ingress review, fork PRs and load remain unverified |
| Developer Program registration | REQUIRES HUMAN ACTION | [Application packet](github-developer-program-application.md); the owner authorizes and submits, and the support contact and sanitized evidence are prepared |

## Repository visibility is not a prerequisite

The workstreams are independent:

| Workstream | Requires a public repository? | What is actually required |
|---|---|---|
| Public documentation | No, not necessarily | Docs can be published on a separate documentation site or in a separate public repository. If the docs must live in this repository and be publicly readable, then this repository or that documentation surface must be public. Public docs are not a GitHub-published Developer Program criterion. |
| Public GitHub App registration | No | GitHub Apps can be public or private. A public App can be registered while the source repository stays private. The App's webhook URL must be publicly reachable for installations outside the owner's account, and its landing page, support contact and privacy material should be public. |
| Public deployment and TLS ingress | No | A public host, domain, TLS certificate and reviewed reverse proxy are required. The source repository can stay private. |
| GitHub Developer Program registration | No | The published criteria are a development or production integration using the GitHub API and a support email. A private repository does not disqualify a development integration. |
| GitHub Marketplace listing | No source-repository requirement; separate public-listing requirements | The listing must be publicly available in Marketplace and provide a privacy policy, support link or email, a pricing plan, a logo and screenshots. Marketplace is a separate owner decision and is not planned. |

Making the repository public is a separate security and publication decision. It exposes the full history, documentation and evidence, and changes the project's threat model. It is not required for App registration, public deployment or Developer Program registration.

## Pilot evidence

The pilot targeted a private, in-repository commit. A `check_suite.requested` delivery produced one Check Run on its SHA; a duplicate and a non-requested action produced none; a forged signature was rejected; a repository outside the installation was rejected before execution; and cancellation concluded the Check Run as `cancelled`. The App JWT installation lookup and installation token exchange were verified against GitHub.com. The sanitized record is in the [validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13).

The cancellation case used a controlled policy variant with the approved `benchmark` payload under the same `atlas-ci-v1` identifier and policy version `v1`; the production pilot policy remains `memory`. The first cancellation attempt is preserved as a failure, and the clean rerun is the acceptance evidence.

Readiness is **READY WITH CONDITIONS**. GitHub's published criteria are met: the development integration is supported by the private pilot and local suites, and the owner supplied a support address. The conditions are owner authorization to register, a decision on whether the documentation and branding will be public, and an accurate application that does not claim public deployment, a public App, Marketplace acceptance or GitHub approval. Preparation is in the [registration packet](github-app-registration.md), [deployment runbook](../../integrations/github-deployment.md), [application packet](github-developer-program-application.md) and [publication readiness](../../). Public deployment, a reviewed TLS ingress, fork pull requests, load testing and the GH-7 hardening items remain outside this pilot and are not prerequisites for a development-integration application.
