# GitHub VM name collision from configuration — 2026-11-15

The GitHub service derives an Atlas VM name from `atlas.vm_name_prefix` and
the first 24 characters of the job ID. The configuration loader accepted any
prefix, while `Get-AtlasVmName` truncated the final name to 32 characters. A
32-character prefix erased the entire job ID. Distinct concurrent jobs would
then use the same VM name, allowing the adapter's idempotent `submit` path to
attach a later job to the earlier job's guest.

## Reproduction and repair

- The regression set `vm_name_prefix` to 32 `a` characters. Before the fix,
  `Get-AtlasGitHubConfig` accepted it and the unit suite failed with `a prefix
  that truncates away every job key was accepted`.
- Configuration now requires a one-to-seven-character prefix using valid
  lowercase VM-name characters. The name generator independently enforces
  the same bound and no longer truncates the combined name.
- Adversarial variants reject eight characters, whitespace, path-like text,
  and an empty prefix. The seven-character boundary retains distinct 24-digit
  job ID portions within Atlas's 32-character name limit.
- Final verification passed: GitHub unit suite 115/115 and live named-pipe
  pipeline 37/37.

This is a PowerShell integration repair; the frozen C++ executable in the
active 24-hour soak is unchanged. Independent security review remains open.
