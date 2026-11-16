# GitHub policy outer timeout admission gap — 2026-11-15

`Import-AtlasPolicy` checked Atlas's guest deadline but accepted a missing,
zero, negative, or shorter `job_timeout_ms`. The job worker uses that field as
its outer deadline. An accepted zero value immediately marks a started job
timed out, and an outer deadline shorter than the guest deadline cannot honor
the approved guest runtime.

## Reproduction and repair

- A regression changed the reviewed workload's outer timeout to zero. Before
  the fix, the unit suite failed with `the policy accepted an invalid outer
  timeout of 0 ms`.
- The policy loader now requires a numeric outer timeout greater than the
  guest deadline and no more than 120,000 ms. The cap is Atlas's 60,000 ms
  maximum guest deadline plus at most 60 seconds for outer control. Tests also
  reject a missing value, a negative value, equality with the guest deadline,
  and a value above the cap.
- The live pipeline initially failed at adapter startup because its benchmark
  fixture used a 60,000 ms guest deadline with the old 30,000 ms outer timeout.
  The fixture now uses 90,000 ms, preserving its intended 30-second margin.
- After the fixture correction, the GitHub unit suite passed 116/116 and the
  live named-pipe pipeline passed 37/37.
- The example service configuration's unused `job_timeout_margin_seconds` and
  `poll_interval_ms` keys were removed. The unit suite passed 116/116 again,
  and a focused live Check Run pipeline case passed after that cleanup.

The policy loader and pipeline fixture are PowerShell integration changes. The
frozen C++ executable under the active 24-hour soak is unchanged. Independent
security review remains pending.
