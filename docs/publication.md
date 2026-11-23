# Publication readiness

Assessment updated: 2026-11-23 (baseline assessment 2026-11-14; acceptlist decisions recorded 2026-11-18). **Status: not published. Owner decision required.**
No repository visibility change, public documentation site, public App
registration, deployment or Developer Program submission has been performed.

This document separates what can be prepared locally from what only the owner
can authorize or execute. The [readiness checklist](integrations/github-program-and-actions.md#1-developer-program-readiness)
remains the authority on integration status; this page covers publication of the
repository and its documentation.

## Routes

| Route | What becomes public | Main consequence | Status |
|---|---|---|---|
| A. Make this repository public | Source, tests, documentation, evidence, issues and history | All relative links keep working; the full release evidence becomes public, including host identifiers | Owner decision; not recommended until the findings below are resolved |
| B. Publish a separate documentation site | A curated document set and its assets | The repository stays private; internal evidence and code links must be excluded or rewritten | Owner decision; a link-rewriting export is not implemented |
| C. Publish only a short landing page | A public description, support contact and status | Smallest exposure; does not satisfy a request for full public documentation | Owner decision |

Repository visibility is not a GitHub Developer Program criterion and is not
required to register a public GitHub App, deploy an HTTPS ingress, or apply to
the program. See [Repository visibility is not a prerequisite](integrations/github-program-and-actions.md#repository-visibility-is-not-a-prerequisite).

## Findings that block an unqualified publication

The publication scanner reports content that needs an owner decision before any
route that exposes the repository:

```powershell
pwsh -NoProfile -File tools/Test-PublicationContent.ps1
```

Findings the owner has accepted live in
[`tools/publication-accepted-findings.txt`](../tools/publication-accepted-findings.txt),
one `path|kind|masked-value` entry per line. A finding that is not listed
fails the scan, and an entry that no longer matches any finding fails it as
stale, so the ledger cannot drift from the tree; `-NoAcceptList` audits the
raw findings. The scanner runs as the CTest gate `publication_content`
(label `policy;documentation`), so an unaccepted or stale finding fails the
build rather than only a manual review.

All **19** reported findings (covered by **17** acceptlist entries) are
**owner-accepted** (decisions recorded 2026-11-18); run
`tools/Test-PublicationContent.ps1` for the current scanned file count:

- **Host identifier (15 findings).** The approved host name appears in dated
  evidence under `docs/results/`, in `tasks/todo.md`, and in supporting
  JSON/XML records, including the attempt-3 outcome record's quotation of the
  Windows event log. The evidence policy says dated records are never edited, so
  publishing them unchanged would disclose the host name. The scanner masks the
  value in its output; do not copy it into a public document.
  **Owner decision (2026-11-18): keep the host names as they are**; accepted
  for any future publication route.
- **Personal contact address (resolved 2026-11-18).** The finding was a real
  personal email address on `publication/landing.md`'s support line. The owner
  decided to delete that unpublished draft, so the address is no longer present
  anywhere in the scanned tree. No replacement contact is recorded; a future
  publication would add the owner-supplied address at that time.
- **Synthetic identifiers (4 findings).** Two test cases in
  `tests/integration/atlasgithub.unit.ps1` use a made-up Windows SID, and two
  more assert rejection of a URL carrying `user:secret@` userinfo, which the
  pattern reads as an address. None is a real account or contact; they are
  reported for review and accepted as synthetic.
- **No credentials found.** The scanner found no private key, GitHub token or
  AWS key in the scanned text. It ignores GitHub noreply attribution
  addresses. This is a pattern scan, not a proof that history or binary
  artifacts are clean.

The scanner does not inspect ZIP contents, git history, issue/PR text, package
metadata or compiled binaries. `docs/results/day-5-t7-guest-raw.zip` and
`docs/results/project-debug-guest-exits-1e7aa13.zip` must be inspected separately
before publication.

Two further review items are not pattern findings:

- Personal names appear in the release ledger, the release contract's host row,
  evidence records and commit attribution. Publishing the repository exposes
  them; the owner should decide whether that is acceptable.
  **Owner decision (2026-11-18): keep them.** The host identifier findings
  (15) stay as they are - dated evidence is never edited - and Devaansh
  Pathak's name is preserved as a contributor credit. Accepted by the owner
  for any future publication route.
- `.agents/`, `docs/archive/` and `tasks/` contain internal agent guidance,
  plans and the task ledger. They are not public-facing documentation and should
  be excluded from a curated export or reviewed before a repository visibility
  change.

The private pilot's App ID and installation ID are identifiers, not credentials,
but they should be reviewed with the rest of the integration evidence before a
publication decision.

## Route A: make the repository public

This is a GitHub settings change that only the owner can perform. It exposes the
full history, including anything ever committed, even if later removed. Forks,
caches and search indexes may retain content after a visibility change.

Before changing visibility:

1. Resolve or explicitly accept every scanner finding. **All 19 current
   findings are owner-accepted (2026-11-18):** the 15 host-identifier findings
   stay by the evidence policy, the 4 synthetic identifiers are not real
   accounts, and the personal contact address finding was resolved by deleting
   the landing draft. If the host identifier
   may not be published, do not choose this route without an owner exception to
   the evidence policy or a plan to exclude those records.
2. Review history for credentials and personal data:
   `git log -p --all` and, if available, a secret scanner over the full history.
   Rotate anything found, then decide whether history rewriting is warranted.
3. Run the full documentation link check:
   `pwsh -NoProfile -File tools/check-doc-links.ps1`.
4. Confirm the claims in the README, release status, limitations and integration
   docs match the evidence. Public visibility does not promote a development
   integration to production.
5. Enable repository security settings: secret scanning and push protection,
   Dependabot alerts, branch protection, and a private vulnerability-reporting
   channel.
6. Change visibility, then verify the repository, links and rendered Markdown
   from a signed-out browser.

## Route B: publish a separate documentation site

This route keeps the repository private. It requires a curated export:

- include the public-facing understanding, usage, development and integration
  documents;
- exclude dated evidence, internal task ledgers, archived plans and the
  supervisor skill material;
- rewrite links to source files, tests, tools and excluded documents so they do
  not point at private paths;
- publish the support contact and privacy material as ordinary public pages;
- host on a static site or documentation service under owner-controlled
  credentials, with TLS.

The export and link-rewriting tool does not exist. Do not copy the current
`docs/` tree to a public host unchanged: it links to private paths and includes
dated evidence.

## Route C: publish a short landing page

A single public page can describe what Atlas is, that the GitHub integration is
in development, how to request support, and where the source is (without
publishing it). This is enough for a public App homepage or program application
when the owner does not want to publish the documentation set. It does not
satisfy a request for public technical documentation.

**No draft exists (owner decision, 2026-11-18).** The Route C draft that lived
in `publication/landing.md` was deleted: it was never published or reachable by
anyone, and under the current keep-work-local direction neither a public App
registration nor a Developer Program application is pending. The personal
contact address it carried is therefore no longer in the tree. If Route C is
ever taken, write the page fresh, run it past the pre-publication checks below,
and add the owner-supplied support address at publication time.

## Pre-publication checks

| Check | Command | Expected |
|---|---|---|
| Publication content | `pwsh -NoProfile -File tools/Test-PublicationContent.ps1` (CTest `publication_content`) | Exit 0: every finding absent or listed in `tools/publication-accepted-findings.txt`, with no stale or malformed entries |
| Documentation links | `pwsh -NoProfile -File tools/check-doc-links.ps1` | All relative links and anchors resolve |
| Claims review | Read the README, [limitations](limitations.md), [project status](project-status.md) and [readiness](integrations/github-program-and-actions.md#1-developer-program-readiness) | No production, Marketplace, approval, code-quality or isolation claim beyond the evidence |
| Secrets review | History and binary-artifact review | No credential or personal data; anything found is rotated first |
| License review | [License](../license) and third-party notices | Publication is permitted under the project's terms |

## Rollback

- Route A: changing the repository back to private does not recall forks, clones,
  caches, search results or API responses. Treat publication as irreversible.
- Route B: unpublish the site, revoke its deployment credentials and remove DNS.
  Search caches may persist.
- Route C: unpublish the page and revoke its hosting credentials.

## Not authorized by this document

This page does not authorize a visibility change, a documentation deployment, an
App registration, a public webhook endpoint, a Developer Program application or a
Marketplace listing. Each is an owner action. The integration remains a
development implementation with a private pilot and no public deployment.
