<!--
Keep this template short. The full rules live in CONTRIBUTING.md and
OPERATING_PROTOCOL.md; this file only collects the facts a reviewer needs.
-->

## What this changes

<!-- One or two sentences: the problem, and the approach taken. -->

## Type

- [ ] Bug fix
- [ ] Feature
- [ ] Documentation
- [ ] Test or tooling
- [ ] Release or evidence

## Verification

<!-- Exact commands and their real results. Paste the outcome, not a claim. -->

```
<command>
<result>
```

- [ ] The full Release CTest suite passes on a WHP host, **or** the description
      says exactly which tests were not run and why.
- [ ] Any new or changed command in the documentation was executed, and its
      output is what the documentation shows.
- [ ] `pwsh -NoProfile -File tools/check-doc-links.ps1` reports no broken link.

## Checklist

- [ ] Documentation that describes the changed behaviour is updated.
- [ ] Relative Markdown links resolve.
- [ ] No build output, scratch files or credentials are committed.
- [ ] Files under `docs/results/` are unchanged, apart from new dated records.
- [ ] Task status in `tasks/todo.md` is changed only with the release owner's
      decision.
- [ ] Guest output is not written into host diagnostics.
- [ ] Guest-controlled values and worker replies are validated and fail closed.

## Risk and rollback

<!--
What breaks if this is wrong, and how to undo it. Say "not applicable" if
there is genuinely no risk.
-->

## Evidence

<!--
Link any dated evidence you added under docs/results/, or write "none — this
change does not affect release evidence".
-->
