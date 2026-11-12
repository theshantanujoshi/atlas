# Owner decisions of 2026-11-12 — licensing and documentation drift

> **Status note (added 2026-11-12, later the same day).** The outstanding
> package-payload item under Decision 1 has been closed: the MIT `LICENSE` file
> was added to the release package, the verifier's required payload set and its
> regression tests, and the archive now carries the copyright notice. The text
> below is left as it was written, because this is a dated record of the
> decisions.

**Status.** Two owner decisions taken after the clean-tree verification of
2026-11-12, and the changes made to implement them. This record supersedes, in
part, the open owner-decision list in the
[documentation audit](documentation-audit-2026-11-12.md). It changes no release
qualification task and closes no release gate.

## Decision 1 — the project is licensed under the MIT License

**Decision.** Atlas is released under the MIT License. A root
[`LICENSE`](../../LICENSE) file was added with the canonical MIT text and the
copyright line `Copyright (c) 2026 Shantanu Joshi`.

**Grounding of the copyright holder.** The holder is not assumed. The
repository's own records identify the same party three ways:

- every commit by the maintainer is authored by `Shantanu Joshi
  <82927665+theshantanujoshi@users.noreply.github.com>`;
- the [release contract](../release-contract.md) names Shantanu Joshi as the
  release owner and final go/no-go authority, with the designated signature
  name **Shantanu Joshi**;
- the [go/no-go checklist](../release-gate-checklist.md) records the decision
  signed in that name.

**Scope of the grant.** The MIT grant covers the repository's source, tests,
documentation and tooling, including the work in the commit history that other
contributors authored. Naming the project owner as the copyright holder is the
conventional way a maintainer licenses a repository that has received
contributions; no separate attribution was recorded for those commits and none
is invented here.

**What the licence does not do.** It does not change what the software is. The
[limitations](../limitations.md), the [security model](../security-model.md) and
the release contract's exclusions continue to apply: Atlas is a prototype, is
not certified for production isolation, and the software is provided without
warranty. The README's License section now states the terms and points at the
same exclusions.

**Effect on the release gates.** None. The release decision remains NO-GO, the
24-hour soak qualification remains incomplete, and REM-1 to REM-4 remain open.
The MIT grant makes the code reusable; it does not make the project released or
qualified.

### Outstanding, and deliberately not changed here

The release package does not carry the licence notice.
[`tools/package-release.ps1`](../../tools/package-release.ps1) builds a fixed
thirteen-path payload — two executables, nine documents and two verification
records — and the MIT notice is not among them. A redistributed archive would
therefore ship the binaries without the copyright notice that MIT requires to
accompany copies of the software.

Adding it is not a one-line change. The packager's payload list, the verifier's
required payload set, the verifier's own regression tests and the
"thirteen-path" wording in the release documentation would all have to move
together, and the result is a different release artifact with its own evidence.
It is therefore recorded as an owner decision in the
[task ledger](../../tasks/todo.md) rather than changed silently.

## Decision 2 — the stale commit count in the project status page

**Finding.** `docs/project-status.md` stated that "Twenty-four later commits on
`main` change `src/` or `include/`" after the frozen candidate `4cd75c8`. The
actual count at the time of the verification was twenty-nine, and it had
already been twenty-five before the 2026-11-12 audit work. The sentence
asserted nothing about a release gate, a qualification or the release decision,
but it did not match Git history.

**Correction.** The sentence no longer states a count:

> Later commits on `main` change `src/` or `include/`, among them
> reply-validation, cleanup, deadline and stop-race fixes and the `outcome`
> field in CLI snapshots (`642992b`). The count is deliberately not restated
> here, because it changes with every source change; `git log --oneline
> 4cd75c8..main -- src/ include/` gives the current number.

The count was a narrative convenience that could only ever be wrong after the
next source change, so the correction removes the number and states the
command that produces the current one. The substance of the sentence is
unchanged: later commits do change `src/` and `include/`, the frozen
candidate's evidence still applies only to the candidate, and a release from
current source still needs a new candidate and new evidence.

**Verification.** `git log --oneline 4cd75c8..main -- src/ include/` runs as
documented, and the documentation link check still resolves every relative
link and anchor in the repository.

## What these decisions do not change

- The release decision stays **NO-GO**, and the Day 7 record is untouched.
- The 24-hour soak qualification is still not complete; that gate is still not
  independently demonstrated.
- REM-1 (performance), REM-2 (second host), REM-3 (24-hour soak and host
  restart) and REM-4 (rollback rehearsal) stay open.
- The repository stays **private** until the owner decides otherwise; that
  remains an open item in the task ledger.
- The remaining owner decisions — code of conduct, code owners, a security
  contact address, a release, a homepage and a social preview — stay open.
