# Candidate soak outcome, attempt 3 — 2026-11-18

This record closes the run that [the 2026-11-17 handoff](candidate-soak-2026-11-17.md)
announced. That document is a **start** record and its Status section is now
historical; this document carries the outcome.

**The run ended after 18 h 55 min 29 s of a requested 1440 minutes, when the
host lost AC power and Windows shut the machine down. It wrote no
`result.json`, so no analyzer verdict exists and gate 4.1 is not closed.**

Nothing here claims gate 4.1, 4.2, 4.3, 4.4, 4.5, 4.6 or REM-3 as passed.

## Run identity (from `plan.json`)

| Field | Value |
|---|---|
| Harness | `tools/run-soak.ps1`, 1440 minutes requested |
| Run ID | `44c3d727f3a74cbc8c9b5212f7bb150b` |
| Started (UTC) | 2026-11-17T05:59:58.7597956+00:00 (11:29:58 IST) |
| Planned end (UTC) | 2026-11-18T05:59:58Z (11:29:58 IST) |
| Actual end | 2026-11-18T00:55:27.9209839+00:00 (06:25:27 IST) |
| Evidence window | **18 h 55 min 29 s** — 5 h 4 min 31 s short of the deadline |
| Executable | `D:\hypervisor\build\soak-candidate-2026-11-17\hybrid_vmm.exe` |
| Executable SHA-256 | `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7` |
| Evidence directory | `D:\hypervisor\build\soak-evidence-2026-11-17` |
| Harness process | managed background shell PID 17732 |
| Watchdog process | PID 34276, logging to `D:\hypervisor\build\soak-2026-11-17-watchdog2.log` |
| Launch log | `D:\hypervisor\build\soak-2026-11-17-launch.log` |
| `plan.json` `evidence_status` | `incomplete` |

## What the raw evidence shows

Measured directly from `build/soak-evidence-2026-11-17` on 2026-11-18, not
recalled from a session transcript.

| Artifact | Measured |
|---|---|
| Directory total | **2,980 files, 49,353,309 bytes** |
| `events.jsonl` | **1,488 entries, all `outcome: passed`**, 197,040 bytes |
| Cycles | **372 distinct cycles**, each with exactly one batch at 1, 2, 4 and 8 VMs (372 apiece) |
| `harness_failure` occurrences | **0** |
| `resource-samples.jsonl` | **53,496 samples**, 8,750,312 bytes |
| Sample window | first `2026-11-17T05:59:59.2035859+00:00`, last `2026-11-18T00:55:27.9209839+00:00` |
| `resource-supervisor.events.jsonl` | **22,276 lines**, 9,656,174 bytes, last write 06:24:57 IST |
| Per-cycle logs | 2,976 `cycle-*` stdout/stderr files |
| `result.json` | **absent** |
| `soak-summary.json` | **absent** |

The absence of `result.json` is the harness's own record that the run did not
complete. It cannot be manufactured after the fact, and no duration is claimed
from it. The 18 h 55 min 29 s above is the measured span of the evidence
(start timestamp to last sample), not a completion record.

## How it ended — Windows System log

All times IST. Each row is an event read from the host's System log.

| Time | Event | What it says |
|---|---|---|
| 04:56:09 | Kernel-Power **105** | Power source change, `IsOnline=False`, reported capacity 53,622 of 53,622 — **AC lost** |
| 06:25:18 | Kernel-Power **524** | **"Critical Battery Trigger Met"** |
| 06:25:27.9 | evidence | last `resource-samples.jsonl` write — the harness was still alive 10 s after the trigger |
| 06:25:42 | watchdog | the next expected heartbeat is **absent**; the last recorded heartbeat is 06:24:42 |
| 06:25:51 | User32 **1074** | `winlogon.exe` initiated a power off of `LAPTOP-2O63UI8T` |
| 06:25:52 | **6006** | the Event log service stopped |
| 06:25:57 | Kernel-Power **109** | shutdown transition, `Power Action Shutdown Off` |
| 06:32:35 | **6009** / **6005** | host booted |
| 06:32:48 | User32 **1074** | a second power off, 13 s into that boot |
| 06:32:54 | Kernel-Power **109** | second shutdown |
| 07:01:25 | — | current boot (`LastBootUpTime`); the host is now on AC, charging, 62 % |

The watchdog logged **no `TARGET EXITED`** line. That is the expected result of
a host shutdown rather than a harness exit: the observe-only watchdog was itself
killed by the power-off before it could observe anything, and it is designed
never to restart the run. Its last heartbeat, 06:24:42 IST, is 69 s before the
power-off.

**Cause: host power, not the candidate, not the harness, not the agent.** This
is the same class of termination as the 2026-11-16 attempts (Event 1074 power
offs), and unlike the two turn-teardown deaths of 2026-11-17 it left the
`run=…` process tree intact right up to the shutdown.

## Power history during the run — the actual precondition

The System log records **13 Kernel-Power Event 105 power-source changes inside
the run window**:

| Window (IST) | Transitions |
|---|---|
| 12:34:39 → 17:13:12 (11-17) | **12** AC↔DC changes over 5 h 39 m, alternating `IsOnline` false/true |
| 17:13:12 (11-17) → 04:56:09 (11-18) | stable on AC for **11 h 42 m 57 s** |
| 04:56:09 → 06:25:51 (11-18) | **AC lost, never restored** — 1 h 29 m 09 s on battery until shutdown |

Two observations follow, and they must not be conflated:

1. **The run survived all 12 earlier power-source transitions with zero failed
   batches.** That is a genuine robustness observation about the candidate
   under this host's flaky supply. It is *not* a contract gate and closes
   nothing.
2. **The supply is not currently reliable enough for a 24-hour run.** The
   machine's AC/DC idle timeouts are both `0x00000000` (never) and
   hibernation is unavailable, so automatic sleep was never a risk — but a
   12-transition day followed by a permanent AC loss at 04:56 is exactly what
   killed this attempt. The battery ran from a reported full charge to the
   critical-battery threshold in 89 minutes under soak load.

The reported capacity values in Event 105 are not monotonic across the day
(readings swing between 16,863 and 53,622 within an hour), so the fuel gauge
is treated as unreliable and only the `IsOnline` flag is relied on. The
shutdown events themselves are not in doubt.

## What this attempt does and does not establish

- **Does not close gate 4.1.** The gate requires one *continuous* ≥ 1440-minute
  run ending in `result.json` plus `soak-summary.json`. This run has neither.
  The longest attempt on this candidate remains **18 h 55 min 29 s**, still
  5 h 4 min 31 s short.
- **Does not close gates 4.2, 4.3, 4.4 or 4.6.** Those are reported by
  `tools/analyze-soak.ps1`, which never ran because there is no result to
  analyze. The raw counts above are a hand measurement, deliberately not
  presented as an analyzer verdict.
- **Does not close gate 4.5.** `run-soak.ps1` performs no host reboot, so even
  a completed run records `missing_required_evidence: ["host-restart"]`. The
  host-restart drill remains a separate, owner-authorized step.
- **Does not affect row B** (second-host qualification), which stays
  environmentally blocked.
- **Does not weaken any prior result.** The 2026-11-15 135-minute completed run
  and every dated artifact under `docs/results/` are unchanged by this record.

## Owner decision (2026-11-18): the 24-hour soak is not being re-attempted

After this attempt the release owner decided to **let go of the 24-hour soak
gate**: the run cannot be accomplished on this host, whose power supply has
now cut short every attempt (12 AC/DC transitions during this run, then a
permanent AC loss that ended it 5 h 4 min short). No attempt 4 will be
launched, and no further soak evidence will be produced locally.

Consequences, stated plainly:

- **Gate 4.1 stays Fail and will not be closed by local evidence.** Nothing
  here or in any later document may be read as satisfying the 1440-minute
  requirement; the longest attempt remains **18 h 55 min 29 s**.
- **Gates 4.2, 4.3, 4.4, 4.5 and 4.6 stay open** for the same reason: no
  analyzer verdict exists for this candidate, and the host-restart drill was
  never performed.
- **REM-3 stays open** in the task ledger, now as *owner-deferred* rather
  than *in progress*. Closing it would need an environment that can hold a
  continuous 24-hour window (or an explicit contract change by the release
  owner), not more attempts here.
- **The formal decision stays NO-GO**, and this record neither weakens nor
  supersedes any earlier result.

The section below is retained as guidance should the owner ever re-open the
gate on different hardware; it is not a plan to run here.

## Consequence for the next attempt

1. **Verify AC first, and keep it verified.** A 24-hour run needs an
   uninterrupted supply; the last run lost it after 11 h 43 m of apparent
   stability, having already flapped 12 times. This is a precondition on the
   host, not on Atlas.
2. **Launch as a managed background shell or from Task Scheduler / the
   operator's own terminal.** The background-shell method is now proven: this
   attempt survived every turn boundary for 18 h 55 min, where two
   foreground `Start-Process` attempts died at 708 s and 698 s.
3. **Keep the quiet-host rule.** The self-hosted runner at
   `C:\actions-runner-atlas` stays offline, and the real-WHP pipeline suite
   plus the full Release CTest stay deferred, until the run finishes - running
   them concurrently could redden the window for load reasons rather than code
   reasons. *(Historical: this applied while the run was live. The run ended
   on 2026-11-18 and the runner was then started - the queued PR #35
   `whp-hardware` job passed in 9 m 18 s and PR #35 was merged the same day,
   with no soak left to disturb.)*
4. **Use a fresh evidence directory.** `run-soak.ps1` refuses an existing one,
   so the next attempt must target a new path rather than reuse
   `build/soak-evidence-2026-11-17`.

## Provenance

- Counts and timestamps above were read from
  `build/soak-evidence-2026-11-17/` on 2026-11-18 between 07:04 and 07:10 IST.
- Power and shutdown events were read from the host System log
  (`Microsoft-Windows-Kernel-Power`, `User32`, event IDs 105/109/524/6005/6006/6009/1074).
- Watchdog state was read from `build/soak-2026-11-17-watchdog2.log`
  (1,136 lines; the first line records an invocation for PID 0 at 11:29:58 and
  the effective watchdog started for PID 17732 at 11:30:32, with heartbeats
  from 11:31:32).
- Standing gate status lives in the
  [current release gate matrix](../release-gate-current.md) and REM-3 of
  [the task ledger](../../tasks/todo.md). The prior evidence-loss and recovery
  narrative is in the [recovery record](evidence-recovery-2026-11-17.md).
