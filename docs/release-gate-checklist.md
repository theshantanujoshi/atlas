# Atlas restricted release go/no-go checklist — version 0.1

**Status:** Completed on Day 7 (2026-10-31) against frozen candidate `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`. `Fail` on any mandatory row mandates **no-go**. The formal release decision is **NO-GO**; see the [decision record](results/day-7-t11-release-decision.md).

**Current engineering update (2026-11-17):** The corrected source was merged in
[PR #31](https://github.com/theshantanujoshi/atlas/pull/31), whose
[CI run](https://github.com/theshantanujoshi/atlas/actions/runs/43927960683)
passed 31/31 real-WHP tests and package verification on host A. The
[current gate matrix](release-gate-current.md) remains
**NO-GO** because the 24-hour soak and reboot drill, current quiet-host
benchmark, host B qualification, current-artifact install/rollback drill and
independent evidence review are open. The dated tables below are preserved as
records of earlier candidates.

This checklist preserves dated candidate decisions. For present gate status,
use [the current gate matrix](release-gate-current.md); a historical `Pass` in
the tables below does not qualify later source edits or a different artifact.

| Gate | Required evidence and decision check | Result / evidence |
| --- | --- | --- |
| 1. Scope and ownership | Signed contract version; named release, deployment, incident and rollback owners; two exact approved host rows; trusted local operator, approved payloads/data, exclusions acknowledged | **Fail** — [Release contract v0.1](release-contract.md) approved Row A only. [Host B intake](day-5-t8-host-b-intake.md) collected but unapproved via contract revision. |
| 2. Security | Independent findings register with zero open critical/high issues; guest exit, IPC, worker lifetime and cleanup regressions; fuzz corpus and zero unresolved crash/hang/invalid-input success | **Pass** — [Day 2 boundary review](day-2-boundary-review.md); regressions in suite; [T7 fuzz report](results/day-5-t7-fuzz-report.md) with 50,000 wire frames and 33 guest mutations with 0 crashes/hangs. |
| 3. Correctness | Clean Release build and full CTest log, including all real-WHP cases, for each approved host; no skip; isolation, cancellation, worker and supervisor death pass | **Fail** — Host A passed 23/23 Release tests on real WHP; [T6 candidate CI](https://github.com/theshantanujoshi/atlas/actions/runs/40582976310) passed 18/18; Host B CTest on frozen candidate unexecuted. |
| 4. Reliability | ≥24-hour frozen-artifact soak; raw minute-level resource/handle series; failure tally; zero orphan/false success/unexplained failure; growth and recovery limits in contract pass | **Fail** — [T9 soak report](results/day-6-t9-soak-report.md) and [raw evidence](results/day-6-t9-host-a-2026-10-31/). 4 lifecycle batches (0 orphans) and recovery drills (236/206 ms) passed; 24-hour duration, host reboot, and 60-minute median plateau comparison unmet. |
| 5. Performance and capacity | Raw 30-sample data, metadata and summary on each host; all startup, CPU/native, memory, eight-VM overlap/wall, and console limits in contract pass | **Fail** — [Host A benchmark report](results/day-6-t10-host-a-benchmark-report.md) and [raw CSV](results/day-6-t10-host-a-2026-10-31/benchmark-samples.csv). 8-VM CPU group wall p95 was 296.21 ms (> 250 ms); 8-VM full lifecycle p95 was 809.33 ms (> 500 ms). Host B unmeasured. |
| 6. Delivery and rollback | Candidate commit and SHA-256, pinned toolchain and package manifest; reviewed diagnostics/runbook; timed install/rollback drill within contract limit | **Fail** — [T6 candidate](results/day-4-t6-candidate.md) verified against manifest; [runbook](recovery-runbook.md) reviewed; timed install/rollback rehearsal not executed. |
| 7. Evidence integrity | Independent reviewer confirms every log and measurement names the frozen artifact and host; changes after freeze have rerun affected gates | **Pass** — Candidate SHA-256 `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861` verified in all logs, summaries, and sidecars in `docs/results/`. |

## Decision record

| Field | Value |
| --- | --- |
| Candidate commit / artifact SHA-256 | Commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493` / ZIP `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e` / `hybrid_vmm.exe` `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861` |
| Release decision, date/time, owner signature | **NO-GO** — Shantanu Joshi, 2026-10-31 |
| Independent evidence reviewer, date/time | Shantanu Joshi, 2026-10-31 |
| If no-go: failed rows and remediation owner | Gates 1, 3, 4, 5, 6 failed. Remediations tracked in [Day 7 decision](results/day-7-t11-release-decision.md): REM-1 (Performance), REM-2 (Host B qualification), REM-3 (24h soak & reboot), REM-4 (Rollback drill). |
| If go: staged host, observation window and rollback operator | N/A — Release is NO-GO; rollout (T12) is blocked and cancelled. |

## Update — 2026-11-12, current candidate `eb4e72a`

The rows above are the dated Day 7 record against frozen candidate `4cd75c8` and
are not rewritten. This section records fresh evidence produced against the
current candidate, and the state of each remediation.

| Gate | Day 7 result | 2026-11-12 evidence | State now |
| --- | --- | --- | --- |
| 1. Scope and ownership | **Fail** — row A only | The contract now contains **row A and row B** as approved rows (revision 0.2, 2026-11-12). Row B is approved but **not yet qualified** | **Open** — row B qualification pending |
| 2. Security | **Pass** | Unchanged; the current tree adds four confirmed P2 fixes with regression tests and a `security.md` | **Pass** |
| 3. Correctness | **Fail** — host B CTest unexecuted | Host A: clean Release build, 24/24 CTest on real WHP, 0 failures, 0 skips; candidate verified with 14 payload files. Host B: the qualification instrument is prepared and validated on host A, but the run on host B has not happened | **Open** — host B run pending |
| 4. Reliability | **Fail** — 24 h soak, host restart | 24-hour soak **in progress** against the current candidate; host-restart drill armed; see [the soak record](results/rem3-soak-2026-11-12.md) | **Open** — in progress |
| 5. Performance and capacity | **Fail** — two 8-VM p95 gates | **All nine performance gates pass** on the current candidate: 8-VM CPU group wall p95 193.90 ms (≤250), 8-VM full lifecycle p95 490.83 ms (≤500), ratios, startup, console and memory all within the signed limits; see [the benchmark record](results/rem1-benchmark-2026-11-12.md) | **Pass** on host A; host B still unmeasured |
| 6. Delivery and rollback | **Fail** — no rollback rehearsal | Rollback rehearsal **passes**: previous approved artifact identified, hash-verified and restored, verified service **70.3 s** after detection against the 15-minute limit; see [the rollback record](results/rem4-rollback-2026-11-12.md) | **Pass** on host A |
| 7. Evidence integrity | **Pass** | The current candidate is bound to commit `eb4e72a…`, archive SHA-256 `74aae445…` and executable SHA-256 `f7294c43…`; every new bundle carries a `sha256sums.txt` | **Pass** |

**The release decision remains NO-GO.** REM-1 and REM-4 are closed with fresh
evidence; REM-3 is in progress; REM-2 needs a second approved host and a
contract revision that only the release owner can make. A formal go decision is
the release owner's and has not been made.

The calendar is never a waiver. Record exceptions as a new contract version and repeat affected evidence before re-evaluation.

## Update — 2026-11-15, uncommitted halt-RIP candidate

The 2026-11-12 table above is a dated assessment of an earlier executable.
The [current candidate matrix](release-gate-current.md)
tracks the later uncommitted executable SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
Host A's full Release suite passed 31/31, but the current 24-hour soak is
still running. A quiet-host benchmark, host-restart drill, host-B
qualification, current-artifact package and rollback evidence, and independent
owner review remain open. The formal decision stays **NO-GO**.

**2026-11-16 correction:** The current-hash soak attempts were interrupted by
host power-offs, and no qualifying final result is retained. The matrix above
now records that failure of evidence. The 24-hour and host-restart gates remain
open; the 2026-11-15 running-state sentence is historical.

**2026-11-17 update:** Two 1440-minute attempts on the frozen executable
`926bfd7f…` started today at 04:48:39Z and 05:08:16Z were killed after about
eleven minutes each by the agent session's turn-scoped process teardown; a
third attempt started at 2026-11-17T05:59:58Z as a managed background command
and is in progress; see its [launch record](results/candidate-soak-2026-11-17.md).
Gate 4 stays **Fail**
until it completes: a launch is not a duration measurement, and no host-restart
drill has been armed or performed. The earlier "in progress" and "armed"
wording in the dated table above refers to the 2026-11-12 attempt and is not
the current state.

**2026-11-18 update:** That third attempt **ended after 18 h 55 min 29 s**
(2026-11-17T05:59:58Z to 2026-11-18T00:55:27Z) when the host lost AC power and
Windows shut down; it wrote no `result.json`, so it closed no gate. See the
[outcome record](results/candidate-soak-attempt3-outcome-2026-11-18.md). The
attempt set the longest run on this candidate (1,488 batches, 0 harness
failures) but is 5 h 4 min 31 s short of the 1440-minute requirement, and the
in-progress wording above is now historical. **The release owner then decided
not to re-attempt the 24-hour soak locally** - the host's power supply has cut
short every attempt - so gate 4 stays **Fail** and REM-3 is *owner-deferred*,
not in progress. Closing gate 4 would require an environment that can hold a
continuous 24-hour window (or an explicit contract change), not another
attempt here. Separately, PR #35 was merged on 2026-11-18 after its
`whp-hardware` check passed on this host; that is correctness evidence for the
merge, not reliability evidence for gate 4.
