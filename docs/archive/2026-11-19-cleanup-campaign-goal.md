# Cleanup and GitHub integration hardening brief (2026-11-19)

> **Status note (archived 2026-11-23):** Historical campaign brief originally committed at the repository root in PR #39 (`7e99ff1`). Preserved for provenance; see [project status](../project-status.md) and the [documentation index](../readme.md) for current state.

I want you to take Atlas through a final repository cleanup, documentation truth pass, and GitHub integration hardening pass.

This is not a cosmetic cleanup. I want the repository to feel like a serious, finished engineering project where every file has a reason to exist, every document describes reality, and the GitHub integration has no obvious unfinished or weak security boundaries.

Start by inspecting the entire repository and the current git state.

First, clean the repository aggressively but safely.

Find and classify every miscellaneous, temporary, generated, stale, duplicated, abandoned, agent created, debugging, benchmark, log, scratch, patch, transcript, planning, or otherwise unnecessary file.

Look for things such as agent instructions that are obsolete, temporary agent artifacts, generated outputs, local test results that do not belong in the repository, abandoned experiments, duplicate documentation, stale reports, old plans, temporary scripts, IDE files, build artifacts, caches, binaries, crash dumps, debug output, copied files, and anything else that does not belong in a clean source repository.

Do not delete something merely because it looks unusual. Determine whether it is required by the build, tests, CI, documentation, release process, GitHub integration, or project workflow before removing it.

The final repository should contain only things that are intentionally part of Atlas.

Then perform a complete documentation cleanup.

Read every important document and compare its claims against the actual implementation and current test evidence.

Remove stale claims, contradictory statements, obsolete architecture descriptions, outdated TODOs, duplicated explanations, unsupported performance claims, historical information that is presented as current state, and anything that makes Atlas harder to understand.

Make the documentation describe what Atlas actually is today.

Be especially precise about:

what Atlas is
what Atlas is not
its architecture
its trust boundaries
its VM and worker model
its lifecycle and failure model
its supported workloads
its resource and isolation guarantees
its recovery behavior
its security model
its testing and qualification status
its limitations
its GitHub integration
its deployment assumptions
its release status
what has actually been tested
what has not been tested
what still requires human or environmental validation

Do not make the documentation sound more mature than the evidence supports.

Then perform a dedicated GitHub integration hardening pass.

Treat the GitHub integration as security sensitive infrastructure rather than ordinary application code.

Audit the entire integration from GitHub webhook reception through authentication, installation lookup, authorization, event validation, job creation, workload selection, Atlas execution, result collection, Check Run reporting, retries, persistence, crash recovery, cancellation, timeout handling, duplicate deliveries, replay behavior, malformed requests, service restarts, worker failures, supervisor failures, GitHub API failures, and partial failures.

Verify that GitHub input can never become arbitrary Atlas execution.

Verify that repository identity, installation identity, commit identity, workload identity, and policy identity are validated and remain bound together throughout the job lifecycle.

Audit GitHub App permissions and webhook subscriptions for least privilege.

Audit webhook signature validation, delivery identifiers, replay protection, request size limits, event and action validation, HTTPS assumptions, authentication, authorization, token handling, private key handling, secret exposure, logging, diagnostics, and error responses.

Audit GitHub API behavior for rate limits, retries, timeouts, transient failures, conflicting updates, stale updates, duplicate operations, and permanent failures.

Make sure infrastructure failures can never accidentally become successful GitHub Checks.

Make sure a Check Run always refers to the correct commit and repository.

Make sure failed reporting cannot silently turn a successful Atlas execution into an apparently missing or successful result.

Make sure sensitive Atlas, host, worker, guest, authentication, or internal diagnostics never leak into GitHub output.

Audit cancellation, worker loss, supervisor loss, service restart, crash recovery, and orphaned job or Check Run scenarios.

Add or improve tests for every meaningful weakness you find.

Then inspect the GitHub documentation and integration proposal and make them match the hardened implementation exactly.

After the cleanup and hardening work, run the strongest practical validation available.

Run the complete test suite, GitHub integration tests, real WHP tests, relevant fault injection, malformed input tests, concurrency tests, build and release validation, documentation/link validation, and repository hygiene checks.

Search again for stale TODOs, temporary artifacts, unsupported claims, dead code, dead configuration, unused files, duplicated documentation, security-sensitive leftovers, and inconsistencies.

Then perform a second independent review of the entire repository as if you were reviewing Atlas before a public release.

Ask yourself:

if someone cloned this repository today, would they immediately understand what Atlas is

would every important document agree with the implementation

would every test and release claim be defensible

is there anything here that looks like unfinished agent work

is there anything here that should never have been committed

is there any security boundary in the GitHub integration that I have not challenged

is there any failure mode where Atlas could report success incorrectly

is there any place where GitHub controlled input could escape the intended workload policy

is there any stale or misleading information left anywhere

is there anything obviously missing that prevents this repository from looking and behaving like a finished Atlas project

Fix everything you can legitimately fix.

Do not invent functionality simply to make a checklist look complete.

Do not weaken security, isolation, validation, or failure handling.

Do not remove useful evidence merely to make the repository look cleaner.

Do not fabricate evidence.

Do not claim the GitHub integration is production ready if external infrastructure or real GitHub validation has not actually been performed.

Do not commit, push, publish, deploy, register external services, rotate credentials, or perform irreversible host operations without my explicit approval.

The final result should be a clean, intentional, understandable, internally consistent Atlas repository with hardened GitHub integration and documentation that tells the truth.

At the end, give me a concise final report containing:

what was removed

what was retained and why

what documentation was corrected

what GitHub security weaknesses were found

what GitHub hardening was implemented

what tests were added or changed

what validation was actually performed

what risks remain

what is still environmentally blocked

what still requires my explicit decision

The final standard is simple

nothing unnecessary

nothing misleading

nothing stale

nothing secretly unfinished

nothing insecure that can reasonably be hardened

nothing claimed without evidence

Atlas should look like a deliberate engineering project, not a repository that an agent has been working inside.