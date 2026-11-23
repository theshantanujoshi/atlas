# GitHub Developer Program readiness and Actions evaluation

**Status as of 2026-11-23:** Owner-gated / assessment document. No GitHub
Developer Program application, public GitHub App registration, Marketplace
listing, or GitHub Actions integration has been submitted or published.

---

## 1. Developer Program readiness

Based on GitHub's
[Developer Program criteria](https://docs.github.com/en/integrations/concepts/github-developer-program)
(checked 2026-11-12 and 2026-11-14), membership requires: (1) an integration in
production **or development** using the GitHub API, and (2) a support email
address. Membership does not grant Marketplace listing, App approval, higher API
limits, or production endorsement.

**Readiness assessment: READY WITH CONDITIONS for owner registration.** The
owner supplied a support address on 2026-11-14 (held outside this repository to
avoid publishing a personal email). Registration requires owner authorization,
public URL/branding decisions, and claims bounded strictly to observed evidence.

| Criterion / Check | Status | Evidence or remaining owner action |
|---|---|---|
| GitHub API integration in development | **Pass** | App JWT, installation token exchange, and Checks client in `integration/github/`; `135`-case `github_unit` and `38`-case `github_pipeline` pass locally against mock API; private real-GitHub pilot ran 2026-11-13 |
| Support contact | **Pass** | Owner-supplied support address held outside the repo |
| Architecture, permissions, security, recovery docs | **Pass** | [Architecture](github.md), [security](github-security.md), [validation/pilot](github-validation.md) |
| Private pilot | **Pass (historical)** | App `5739497`, installation `181481232` on one private repository (pre-hardening build) |
| Public documentation & branding | **Requires owner action** | Repository is private; [publication readiness](../publication.md) details routes A/B/C |
| Public App & TLS ingress | **Requires owner action** | Worksheet and proxy guidance in [deployment runbook](github-deployment.md); no public host exists |
| Program application submission | **Requires owner action** | Owner submits via GitHub's Developer Program form using sanitized answers below |

### Repository visibility is not a prerequisite

GitHub's Developer Program, public GitHub App registration, and public webhook
deployment do **not** require making the source repository public. Public
documentation (on a separate site or via a public repository), a public App
homepage/support page, and TLS webhook ingress are independent owner decisions;
see [publication readiness](../publication.md).

### Application packet (owner draft answers)

- **Owner inputs required at submission:** applicant name, GitHub account
  (`theshantanujoshi`), contact/support email (supplied 2026-11-14 outside repo),
  optional public URL, individual/company designation.
- **What the integration does:** Atlas is a Windows x64 WHP virtual-machine
  monitor prototype. Its GitHub App receives `check_suite.requested`, runs a
  fixed, allowlisted Atlas guest workload (`atlas-ci-v1`) on an owner-controlled
  host, and reports a commit-bound Check Run. It does not fetch, build, or test
  the repository's source files.
- **GitHub APIs and permissions:** RS256 App JWT (`GET /repos/{owner}/{repo}/installation`,
  installation token minting), one-hour installation token (`GET /repos/{owner}/{repo}`,
  Checks REST endpoints `2022-11-28`), signed `check_suite`, `installation`,
  and `installation_repositories` webhooks. Requests only automatic Metadata
  read and Checks read/write.
- **Current status:** Development implementation with mock local suites (`135`
  unit, `38` pipeline) and a historical private-repository pilot (2026-11-13);
  no public App, public TLS endpoint, production deployment, or Marketplace
  listing exists.
- **Claims to avoid:** Never describe the integration as production, generally
  available, GitHub-approved, a CI/source-code runner, a code-quality gate,
  supporting fork PRs, or sandboxed beyond the
  [security model](../security-model.md).

---

## 2. Actions integration models

Atlas evaluated three architectures for connecting GitHub events to WHP
execution:

| Model | Summary | Decision | Why |
|---|---|---|---|
| **Model A: Custom Action** | Workflow step reads the Check Run (`GITHUB_TOKEN` `checks: read`, Shape 1) or calls an Atlas HTTP endpoint (Shape 2) | **Not implemented / not required** | Shape 2 exposes an Atlas job API and credential to untrusted Actions runners (rejected). Shape 1 duplicates Check Run status already visible to branch protection while adding a SHA-pinned workflow dependency and extra failure surface. |
| **Model B: Actions self-hosted runner** | Register Atlas host as a GitHub Actions runner executing workflow jobs | **Explicitly rejected** | GitHub's [secure use guidance](https://docs.github.com/en/actions/reference/security/secure-use) warns self-hosted runners can be persistently compromised by untrusted workflow code and should almost never run on public repositories. Running arbitrary workflow code on the WHP host violates the [release contract](../release-contract.md) operator model and exposes host/secrets. |
| **Model C: GitHub App + Checks** | Receive `check_suite.requested`, run fixed allowlisted guest locally, post Check Run | **Implemented (development)** | Keeps untrusted code, workflow steps, and repository secrets off the Atlas host while preserving operator control over allowed workloads. |

**Separate repository CI boundary:** `.github/workflows/windows-release.yml`
uses a persistent self-hosted Windows WHP runner (`[self-hosted, Windows, X64, whp]`)
exclusively for Atlas's own `whp-hardware` CI job (skipped for fork PRs). Because
checked-out PR code still executes as host code during build/tests, keep that
CI runner strictly isolated from any GitHub App service account, private keys,
journals, and production artifacts, and restrict PR approval/runner groups.

---

## 3. Primary-source GitHub reference notes

Checked against GitHub documentation on **2026-11-12** and re-verified on
**2026-11-14** (API version `2022-11-28`):

- `GET /repos/{owner}/{repo}/installation` requires an **App JWT** (`Bearer`),
  not an installation token (verified in unit/mock tests and the 2026-11-13 pilot).
- `pull_request` subscriptions require `Pull requests: read`, and `push` requires
  `Contents: read`; using automatic `check_suite.requested` avoids both extra
  permissions while deliberately excluding fork branch pushes.
- Webhook signatures require constant-time HMAC-SHA256 verification over raw
  body bytes, prompt 2xx responses (target < 10 s), and idempotent handling of
  `X-GitHub-Delivery` across redeliveries.
- Installation tokens expire after 1 hour and may vary in format/length; clients
  must not assume a fixed 40-character token string.
- GitHub Developer Program membership and Marketplace listings are separate
  processes with independent requirements.
