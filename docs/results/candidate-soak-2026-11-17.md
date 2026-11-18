# Candidate soak handoff — 2026-11-17

> **Status superseded (2026-11-18).** This is a launch record and its Status
> section below is historical. The run ended after **18 h 55 min 29 s** when
> the host lost AC power and Windows shut the machine down; it wrote no
> `result.json` and closed no gate. See the
> [attempt 3 outcome record](candidate-soak-attempt3-outcome-2026-11-18.md).
> The PR #35 section below is also historical: the `whp-hardware` check
> passed on 2026-11-18 after the run ended and PR #35 was merged the same
> day. The original text is retained unchanged beneath this notice.

## A 1440-minute run is in progress (third attempt)

This record documents the **start** of a 24-hour soak. It is not a result.
Nothing here claims gate 4.1, 4.5 or REM-3 as passed.

| Field | Value |
|---|---|
| Harness | `tools/run-soak.ps1` |
| Started (UTC) | 2026-11-17T05:59:58Z (11:29:58 IST) |
| Planned end (UTC) | 2026-11-18T05:59:58Z (11:29:58 IST), if uninterrupted |
| Run ID | `44c3d727f3a74cbc8c9b5212f7bb150b` |
| Duration | 1440 minutes |
| Executable | `D:\hypervisor\build\soak-candidate-2026-11-17\hybrid_vmm.exe` |
| Executable SHA-256 | `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7` |
| Evidence directory | `D:\hypervisor\build\soak-evidence-2026-11-17` |
| Harness process | managed background shell PID 17732 |
| Watchdog process | managed background shell PID 34276, logging to `D:\hypervisor\build\soak-2026-11-17-watchdog2.log` |
| Launch log | `D:\hypervisor\build\soak-2026-11-17-launch.log` |
| Harness stdout/stderr | captured by the background shell session (see launch log for prior attempts) |

The evidence directory sits under `build/`, which `.gitignore` excludes, so a
24-hour run adds no generated files to the working tree. The curated files
worth retaining from this run are `plan.json`, and later `result.json` and
`soak-summary.json`.

## Two earlier attempts were killed by turn-scoped process-tree teardown

Both prior attempts on this candidate died **silently, without an exception**,
and both were diagnosed before the third attempt was launched.

| Attempt | Run ID | Started (UTC) | Died (IST) | Lifetime | Evidence |
|---|---|---|---|---|---|
| 1 | `8437b47eecde4303bd20e552a03bbda6` | 2026-11-17T04:48:39Z | 10:29:21 | 10 m 42 s | `build/soak-evidence-2026-11-17-attempt1` (16 batches, 522 samples) |
| 2 | `b664c90046264c44b1da94fd885519ef` | 2026-11-17T05:08:16Z | ~10:49:45 | 11 m 29 s | `build/soak-evidence-2026-11-17-attempt2` (16 batches, 531 samples) |

Attempt 1 was healthy to the end: 16 passing lifecycle batches across four
cycles, zero `harness_failure` events, every guest `stopped`/`none`. Attempt 2
matched it — same 16 batches, 0 failures — and additionally took its observing
watchdog down with it, which logged no `TARGET EXITED` line even though that is
the first thing it does on finding the target gone.

Common evidence for both deaths:

- **No `result.json` and no `harness_failure` record.** The harness writes the
  failure event as the first statement of its `catch` block, so the absence of
  both means the process never raised a PowerShell exception — it was
  terminated.
- **No host power event and no crash report.** Windows System and Application
  logs hold nothing relevant in either window (no System Event 1074, no
  kernel-power event); Windows Error Reporting holds no `pwsh` report.
- **No orphaned processes.** Zero `hybrid_vmm.exe` processes survived either
  death — the supervisor and its eight workers were reaped by their
  kill-on-close job.

### Root cause: the agent shell tears down its turn's process tree

Both attempts (and, for attempt 2, its watchdog) were spawned with
`Start-Process` **from a foreground shell-tool command inside this agent
session**. The deaths coincide with turn boundaries: attempt 1 died at
10:29:21 IST when the operator interrupted the session with a new message, and
attempt 2 died in the 10:49:31–10:50:22 window immediately when that turn
ended. `-WindowStyle Hidden` does not help: the child processes remain in the
shell session's process tree, and the session ends that tree when the turn
closes. The apparent "cycle 4 plateau" correlation of both deaths is a
coincidence — plateaus occupy ~180 s of every ~185 s cycle, so any death in
the first quarter-hour lands in a plateau, and both turns happened to last
about eleven minutes.

This supersedes attempt 1's initial "external termination, no cause claimed"
diagnosis: the cause is identified as the launch context, not the harness, the
candidate, or the host.

**Consequence for launch method:** a soak started from a foreground command
inside this agent does not survive the turn. The third attempt was launched as
a managed **background shell command**, which is designed to outlive turns;
its survival past the next turn boundary is the confirmation test for this
diagnosis. A soak started from the operator's own terminal or a scheduled task
is outside the agent's process tree entirely and does not have this problem.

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

Cycle 1 of the third attempt completed all four lifecycle batches (1, 2, 4 and
8 simultaneous VMs) within seconds of launch. Every guest returned
`state=stopped`, `failure_stage=none` and an empty diagnostic, each `create`
event's worker PID was gone after cleanup, and the persistent resource
supervisor plus eight loop workers began sampling at the contracted 30-second
interval. At first verification the run showed 4 batches, 54 samples and zero
`harness_failure` events.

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

Three attempts on this executable have now been cut short: two by the
launch-context teardown described above and, before those, the 2026-11-15 and
2026-11-16 attempts by host power-offs (one after 6.11 hours, System Event
1074 at 2026-11-16 04:18 IST; one after about 4 h 12 m). None produced a
`result.json`. The host's AC and DC idle-sleep settings are both
`0x00000000` (never) and hibernation is unavailable, so automatic sleep is not
a risk; a manual power-off, a reboot, or another session teardown still is.

Only PowerShell 7.6.0-**preview**.4 is installed on this host — there is no
stable 7.x — so the harness runs on a preview build, as every prior soak did.
That is a residual risk to a 24-hour run and is recorded rather than assumed
away.

To avoid disturbing the run, the real-WHP GitHub pipeline suite and the full
Release CTest suite are deliberately **deferred until after it finishes**.
Both exercise real WHP guests and timing-sensitive cancellation cases, and the
testing guide states those cases assume a quiet host; running them
concurrently could fail the soak's script timeouts and would invalidate the
24-hour evidence. The GitHub unit suite (134 cases, mock-only, no WHP) was run
during the window instead.

## The PR #35 hardware check is queued, and the runner stays off by owner decision

PR #35 (this branch into `main`, opened 2026-11-16T20:06:05Z) has two checks:
`Build and host-only tests` **passed** on 2026-11-17, which establishes that
the current source compiles, and `Real WHP hardware tests` — the full Release
CTest on real WHP plus packaging, with a 30-minute timeout — is **queued**
waiting for the self-hosted runner installed at `C:\actions-runner-atlas`
(manual run mode, no service).

That runner was deliberately **not** started during this soak. Starting it
would run 17 real-WHP tests, including a harness self-test that launches its
own one-cycle soak, against a host already running up to eight soak VMs — the
exact quiet-host contention described above, with the ability to invalidate
this 24-hour window or redden the check for load reasons rather than code
reasons. On 2026-11-17 the release owner chose to keep the runner offline
until this run finishes. The queued job then starts as soon as the runner
comes up, or can be re-run with `gh run rerun` if the queue expires first.
No hardware-check result for PR #35 is claimed while it waits.

## Status

> **Superseded 2026-11-18.** The run ended after 18 h 55 min 29 s (evidence
> 2026-11-17T05:59:58Z → 2026-11-18T00:55:27Z) when Kernel-Power Event 524
> "Critical Battery Trigger Met" at 06:25:18 IST was followed by a host
> power-off at 06:25:51. No `result.json` was written and no gate is closed.
> See the [attempt 3 outcome record](candidate-soak-attempt3-outcome-2026-11-18.md).
> The paragraph below is the status as written at launch and is kept as written.

**Running (third attempt).** No duration, no drill and no gate is claimed. See
the [current release gate matrix](../release-gate-current.md) for the standing
assessment and the [handoff record](candidate-soak-2026-11-15.md) for the
earlier 135-minute run that remains the only completed soak result retained in
this checkout.
