# GitHub Developer Program and Atlas

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-program-and-actions.md). Preserved here as historical record.

Research date: 2026-11-12. The [GitHub Developer Program page](https://docs.github.com/en/integrations/concepts/github-developer-program) is the primary source. [Primary-source research](github-primary-source-research.md) records supporting API and webhook sources.

## GitHub-documented facts

GitHub says individual developers and companies may join when they have an integration **in production or development** that uses the GitHub API, and an email address where GitHub users can request support. Registration is through the form linked from the program page. The page suggests GitHub branding and publicity material; it does not make these a substitute for the integration and support requirements.

The page does not promise an approved GitHub App, Marketplace listing, elevated API limits, a review outcome, a deployment, or a support service level. App creation, App permissions, API limits and Marketplace publication have [separate documentation](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app) and [separate listing requirements](https://docs.github.com/en/apps/github-marketplace/creating-apps-for-github-marketplace/requirements-for-listing-an-app).

## Atlas-specific assessment

Atlas has a development integration that calls GitHub App installation-token and Checks REST endpoints. Its local tests use a mock, and a private real-GitHub pilot ran on 2026-11-13. A private App was registered and installed on one private repository; the pilot's sanitized evidence is in the [validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13). Later repository-identity checks have local mock evidence only. This is development work that may meet the program's API-integration criterion, subject to GitHub's registration decision. It is not proof of acceptance.

Atlas has a support address supplied by the owner on 2026-11-14; it is held for the registration form and is not reproduced here. The owner also controls App registration, credentials, hosting, publication and the Developer Program application.

## Engineering recommendation and preparation

Use the owner-supplied support address, an accurate public description, the [App configuration](github-app.md), [permissions](github-app-permissions.md), [security limits](../../integrations/github-security.md), and [pilot evidence](github-developer-program-readiness.md). The [application packet](github-developer-program-application.md) holds the draft answers, evidence index and claims to avoid. A private-repository pilot ran on 2026-11-13 and passed its acceptance cases; the sanitized record is in the [validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13). Describe the check as a fixed Atlas host workload; it does not build or test the commit's files. The support email is no longer the blocking item; owner authorization for registration and the public-documentation/branding decision remain.

The owner can then follow the registration link on the [program page](https://docs.github.com/en/integrations/concepts/github-developer-program). Registration, any GitHub response, Marketplace publication and production activation remain human-owned. No application or approval is claimed here.
