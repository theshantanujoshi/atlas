# Candidate soak handoff — 2026-11-17

## A 1440-minute run is in progress

This record documents the **start** of a 24-hour soak. It is not a result.
Nothing here claims gate 4.1, 4.5 or REM-3 as passed.

| Field | Value |
|---|---|
| Harness | `tools/run-soak.ps1` |
| Started (UTC) | 2026-11-17T05:08:16Z (10:38:16 IST) |
| Planned end (UTC) | 2026-11-18T05:08:16Z (10:38:16 IST), if uninterrupted |
| Run ID | `b664c90046264c44b1da94fd885519ef` |
| Duration | 1440 minutes |
| Executable | `D:\hypervisor\build\soak-candidate-2026-11-17\hybrid_vmm.exe` |
| Executable SHA-256 | `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7` |
| Evidence directory | `D:\hypervisor\build\soak-evidence-2026-11-17` |
| Harness process | `pwsh` PID 29320 |
| Watchdog process | `pwsh` PID 33616, logging to `D:\hypervisor\build\soak-2026-11-17-watchdog.log` |
| Launch log | `D:\hypervisor\build\soak-2026-11-17-launch.log` |
| Harness stdout/stderr | `D:\hypervisor\build\soak-2026-11-17.stdout.log`, `…-2026-11-17.stderr.log` |

The evidence directory sits under `build/`, which `.gitignore` excludes, so a
24-hour run adds no generated files to the working tree. The curated files
worth retaining from this run are `plan.json`, and later `result.json` and
`soak-summary.json`.

## Attempt 1 was terminated abruptly after 10m42s

The first attempt (run ID `8437b47eecde4303bd20e552a03bbda6`, PID 3432,
started 2026-11-17T04:48:39Z) did **not** complete. It was healthy — 16
lifecycle batches across four cycles, 522 resource samples, zero
`harness_failure` events, every guest `stopped`/`none` — and then the process
simply ceased at 10:29:21 IST (04:59:21 UTC) during cycle 4's plateau.

It was diagnosed before relaunching:

- **No `result.json` and no `harness_failure` record.** The harness writes the
  failure event as the first statement of its `catch` block, so the absence of
  both means the process did not raise a PowerShell exception — it was
  terminated.
- **No host power event.** Windows System and Application event logs hold
  nothing between 10:24 and 10:36 IST: no System Event 1074, no kernel-power
  event, no shutdown. This is *not* the failure mode that ended the 2026-11-15
  and 2026-11-16 attempts.
- **No crash report.** Windows Error Reporting holds no `pwsh` report for the
  window, and the PowerShell operational log is empty. A native crash or
  out-of-memory kill would normally leave one.
- **No orphaned processes.** Zero `hybrid_vmm.exe` processes survived, so the
  supervisor and its eight workers were reaped by their kill-on-close job
  rather than left running.
- **No stale supervisor, logon hook or scheduled task** exists that could be
  reaping a competing soak: both `Run` keys, both Startup folders and every
  `atlas`/`soak` scheduled task were checked and are clear.

The most likely cause is therefore an external `TerminateProcess` on the
harness PID. The precise actor was not identified from the available logs, and
**no cause is claimed**. Buffered `pwsh` stdout/stderr was lost with the
process, which is why both redirect files are empty.

The attempt's raw evidence is preserved at
`D:\hypervisor\build\soak-evidence-2026-11-17-attempt1`.

## The relaunch adds an external watchdog

`D:\hypervisor\build\soak-watchdog.ps1` now observes the harness PID once a
minute. On exit it records the time, whether `result.json` exists, the tail of
`events.jsonl`, the `harness_failure` count, the last resource-sample
timestamp and any surviving `hybrid_vmm.exe` process. It **only observes**: it
never restarts the soak, because a silent relaunch would reset the 24-hour
clock and fabricate a continuity the gate does not have.

A note on tooling: only PowerShell 7.6.0-**preview**.4 is installed on this
host — there is no stable 7.x — so the harness runs on a preview build, as
every prior soak did. That is a residual risk to a 24-hour run and is recorded
rather than assumed away.

## Candidate identity was re-verified against source

The frozen candidate was not assumed to still match the source. At
`fix/github-bounded-api-response` HEAD `f024334`, a full
`cmake --build build --config Release` completed with exit 0 at
2026-11-17 10:17:03 IST and produced `build\Release\hybrid_vmm.exe` with
SHA-256 `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7` —
byte-identical to the frozen copy. That equality is the evidence that the
binary under soak is the binary built from committed source; it also confirms
the build is deterministic across runs.

This mattered because `c6a6def` ("require exact terminal RIP for successful
halts") touched `src/backend.cpp`, `src/vm.cpp`, `src/worker_vm.cpp` and
`include/hybrid/backend.hpp` *after* the candidate was first built on
2026-11-15. The [exact halt-RIP CTest log](candidate-ctest-2026-11-15-exact-rip.log)
shows that change already built and passing at 21:10–21:32 IST on 2026-11-15,
and today's byte-identical rebuild closes the remaining doubt.

## Observed at launch

Cycle 1 of the relaunched run completed all four lifecycle batches (1, 2, 4
and 8 simultaneous VMs) within two seconds of each other. Every guest returned
`state=stopped`, `failure_stage=none` and an empty diagnostic, each `create`
event's worker PID was gone after cleanup, and the persistent resource
supervisor plus eight loop workers began sampling at the contracted 30-second
interval.

## What this run can and cannot establish

- **Can:** gate 4.1 (continuous ≥ 1440 minutes on the frozen candidate), gate
  4.2 (batches at 1/2/4/8 VMs), gate 4.3 (fault/cancel drills), gate 4.4
  (recovery drills) and gate 4.6 (first/last-hour resource growth within
  +8 MiB and +8 handles) — **only if the run reaches its deadline
  uninterrupted** and `result.json` plus `soak-summary.json` are written.
- **Cannot:** gate 4.5. `run-soak.ps1` performs no host reboot, so even a
  fully successful run records `missing_required_evidence: ["host-restart"]`
  and writes harness status `incomplete`. That is the harness's designed
  outcome, not a failure. The host-restart drill stays a separate,
  owner-authorized step, as recorded under REM-3 in
  [the task ledger](../../tasks/todo.md).
- **Cannot:** second-host (REM-2), quiet-host benchmark, or independent
  security review.

The analyzer's own verdict, when written, comes from
`tools/analyze-soak.ps1 -EvidenceDirectory … -AllowPartial`, which reports the
six gates individually rather than collapsing them into one number.

## Known risks to this attempt

Three 24-hour attempts on this executable have now been cut short: two by host
power-offs (one after 6.11 hours, System Event 1074 at 2026-11-16 04:18 IST;
one after about 4h12m) and today's first attempt by an unidentified
termination after 10m42s. None produced a `result.json`. The host's AC and DC
idle-sleep settings are both `0x00000000` (never) and hibernation is
unavailable, so automatic sleep is not a risk; a manual power-off, a reboot, or
another process kill still is.

To avoid disturbing the run, the real-WHP GitHub pipeline suite and the full
Release CTest suite are deliberately **deferred until after it finishes**.
Both exercise real WHP guests and timing-sensitive cancellation cases, and the
testing guide states those cases assume a quiet host; running them
concurrently could fail the soak's script timeouts and would invalidate the
24-hour evidence. The GitHub unit suite (128 cases, mock-only, no WHP) was run
during the window instead.

## Status

**Running.** No duration, no drill and no gate is claimed. See the
[current release gate matrix](../release-gate-current.md) for the standing
assessment and the [handoff record](candidate-soak-2026-11-15.md) for the
earlier 135-minute run that remains the only completed soak result retained in
this checkout.
