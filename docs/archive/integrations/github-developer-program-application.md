# GitHub Developer Program application packet

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-program-and-actions.md#application-packet-owner-draft-answers). Preserved here as historical record.

Assessment date: 2026-11-14. **Status: ready with conditions; not submitted.**
The owner submits the application. This page is a draft and evidence index, not a
GitHub decision.

The [program page](https://docs.github.com/en/integrations/concepts/github-developer-program)
states two membership criteria:

1. an integration in production or development that uses the GitHub API;
2. an email address where GitHub users can contact you for support.

The [readiness checklist](github-developer-program-readiness.md) records the
evidence. The owner supplied a support address on 2026-11-14; it is held for the
form and is not written into this repository. GitHub decides whether an
application qualifies. Membership does not itself grant a Marketplace listing,
App approval, higher API limits or a production endorsement.

## Owner inputs

| Input | Value |
|---|---|
| Applicant name | Owner supplies |
| GitHub username or organization | `theshantanujoshi` (confirm at submission) |
| Contact email | Owner supplies |
| Support email | Supplied on 2026-11-14; held for the form |
| Public URL | Optional; none is currently published |
| Company or individual | Owner supplies |

## Draft answers

Use the form's actual questions; the wording below is a source for copy-paste
and may need shortening.

**What does your integration do?**

> Atlas is a Windows x64 virtual-machine monitor on the Windows Hypervisor
> Platform. Its GitHub App receives a requested check suite, runs a fixed,
> constrained Atlas guest workload on a host it controls, and reports one Check
> Run for the commit SHA. The check does not build or test the repository's
> files; it demonstrates that the host executed the fixed Atlas workload.

**Which GitHub APIs and features does it use?**

> GitHub App authentication with an RS256 App JWT; the App-level repository
> installation lookup; a short-lived installation access token; repository
> metadata reads for an immutable repository-ID check; the Checks REST API to
> list, create, read and complete Check Runs; and signed `check_suite`,
> `installation` and `installation_repositories` webhook deliveries. The App
> requests only Metadata read and Checks read/write. It does not request
> Contents, Pull requests, Actions, Administration, Secrets or organization
> permissions, and it does not fetch repository contents.

**What is the integration's status?**

> Development. A private GitHub App pilot ran on 2026-11-13 against one private
> repository. It verified App JWT installation lookup, installation-token
> exchange, signed `check_suite.requested` delivery, duplicate and tampered
> deliveries, an installation mismatch, the Check Run lifecycle and
> cancellation. The current repository also has local unit and live-pipeline
> suites against a mock GitHub API. There is no public App, public webhook
> endpoint, production deployment or Marketplace listing.

**How can users get support?**

> By email at the support address supplied in this application. The integration
> is in private development; there is no public installation flow yet.

**Anything else GitHub should know?**

> The integration is deliberately narrow. A check suite selects a fixed
> workload from a local policy table; no webhook field selects a command, path,
> guest image, memory size or deadline. Fork pull requests are outside the
> selected event scope. A green Check Run is not a code-quality result and must
> not be used as a branch-protection gate for source correctness. The host,
> App credentials and deployment remain owner-controlled.

## Evidence index

| Claim | Evidence | Limit |
|---|---|---|
| Development integration uses the GitHub API | [App guide](github-app.md), [permissions](github-app-permissions.md), [architecture](../../integrations/github.md) | Code and local tests; no public deployment |
| Real GitHub API use | Private pilot, 2026-11-13, sanitized in the [validation map](../../integrations/github-validation.md#real-github-private-pilot-2026-11-13) | One private repository; historical scope |
| Current local behavior | Live pipeline and 134-case unit suite in the [testing guide](../../) | Mock GitHub API; live pipeline uses a real WHP guest when run |
| Support contact exists | Readiness checklist, PASS row | Address held outside the repository |
| Security limits | [Security assessment](../../integrations/github-security.md) | Residual risks remain; no production isolation claim |
| Program criteria research | [Primary-source research](github-primary-source-research.md) | GitHub documentation checked on 2026-11-12 and 2026-11-14 |

Do not attach private keys, tokens, webhook secrets, installation tokens, raw
webhook bodies, host names, personal email addresses or unredacted logs.

## Claims to avoid

- "Production", "generally available" or "publicly deployed".
- "Approved", "certified", "Marketplace app" or "GitHub partner".
- "Builds and tests your code", "CI runner" or "code-quality gate".
- "Isolated" or "sandboxed" beyond the project's [security model](../../).
- "Supports fork pull requests" or "supports all repositories and events".
- Any service-level agreement, uptime figure or support response time.
- Higher API rate limits or benefits not stated on the program page.

## Submission checklist

1. Confirm the two published criteria still match the current program page.
2. Confirm the support address is monitored and can receive external mail.
3. Confirm the applicant identity and GitHub account.
4. Read the draft answers and remove anything the evidence does not support.
5. Submit through the form linked from the program page.
6. Record the submission date, confirmation, any request for more information,
   and the decision in a dated note. Do not record credentials.
7. If GitHub asks for a public URL, decide whether to publish a landing page
   or documentation first; no draft exists, so writing one would be a new
   owner-approved step. See [publication readiness](../../).

## After submission

A successful application does not register an App, deploy the integration,
publish a Marketplace listing or change the release status. Those remain
separate owner actions tracked in the [readiness checklist](github-developer-program-readiness.md).
