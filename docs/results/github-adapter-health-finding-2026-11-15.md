# GitHub adapter health false positive — 2026-11-15

The Atlas-facing GitHub adapter used the supervisor's `list` command to answer
`health`, but did not check that the response was a `list` event. A supervisor
error event carrying a `vms` field was therefore reported as `ok = true` with
`alive = true`. This could make a failing supervisor appear healthy to the
GitHub-facing service.

## Reproduction and repair

- Added a regression in `tests/integration/atlasgithub.unit.ps1` with a fake
  supervisor returning `{"event":"error","message":"list failed","vms":[]}`.
- Before the fix, `pwsh -NoProfile -File tests/integration/atlasgithub.unit.ps1`
  exited 1 at that case: `the adapter reported healthy after the supervisor
  rejected list`.
- `Invoke-AtlasAdapterVerb` now requires `event` to equal `list` before it
  returns a healthy reply. A different event throws, so the pipe envelope
  rejects the request and the caller sees an unavailable adapter.
- After the fix, the unit suite passed 113/113 cases and the live named-pipe
  integration pipeline passed 37/37 cases. `git diff --check` passed.

The change is in the PowerShell adapter and does not alter the frozen C++
executable under the active 24-hour soak. The release security review is still
pending.
