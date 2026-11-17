# Evidence deletion and recovery — 2026-11-17

This record documents an overnight loss of untracked campaign evidence, what
was recovered from it, what is permanently gone, and how the standing status of
the release-qualification campaign changed. It exists so that no other document
in this tree silently cites evidence that no longer exists.

## What happened

A repository cleanup ran while the opencode server was stopped. Tracked files
were rewritten at **2026-11-17 00:27:29 IST** (all surviving tracked files
carry that mtime), and **untracked, non-ignored files were removed**. At
10:09 IST the working tree was clean except `goal.md`. None of the deleted
files had ever been committed: `git log --all` has no record of them, the
Recycle Bin is empty, and opencode's per-project snapshot repositories contain
neither their names nor their content. They are not recoverable from git.

Deleted (untracked at the time):

| Artifact | What it was |
|---|---|
| `objective.md` | The campaign task specification (1,492 lines) |
| `docs/results/final-report-2026-11-16.md` | The 24-section release report (34,316 bytes) |
| `docs/results/release-contract-matrix-2026-11-16.md` | Phase 20 evidence matrix (8,014 bytes) |
| `docs/results/candidate-soak-2026-11-16/` | 668 raw files from the interrupted soak of 2026-11-16 |
| `docs/results/candidate-ctest-2026-11-16-phase25.log` | Full Release CTest 31/31 log of 2026-11-16 |
| `docs/results/candidate-benchmark-2026-11-16/` | Failed benchmark attempt (p95 632.83 ms, saturated host) |
| `docs/results/candidate-benchmark-2026-11-16-retry/` | Passing benchmark retry (CSV sha `5b83b4b3…c347d8`) |

`build/` is git-ignored and was untouched; the frozen candidate binary
(`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`),
the soak tools and all previously committed evidence survive intact.

## What was recovered, and how

Three files were reconstructed from the opencode session database
(`…\.local\share\opencode\opencode.db`), which stores every tool call this
campaign made:

| File | Source in database | Result |
|---|---|---|
| `final-report-2026-11-16.md` | `write` tool input, message row 4154 | Restored byte-exact — 34,316 bytes, SHA-256 `b3b5933235c1c8ac…` |
| `release-contract-matrix-2026-11-16.md` | `write` tool input, message row 4138 | Restored — 8,014 bytes, SHA-256 `c09d1dd3e14f61cd…`; four links corrected (below) |
| `objective.md` | Full-file `read` result (lines 1–1492) | Restored — 1,492 lines, zero gaps, CRLF, UTF-8 without BOM |

The two `docs/results` files match their pre-deletion sizes exactly. The
`objective.md` reconstruction is content-exact to every line the session read;
its line endings were normalised to the repository's CRLF convention.

### Deviation in the restored matrix

Four links in the restored matrix pointed at files listed above as deleted.
They now point at this record instead, with the deletion stated inline
(matrix lines 15, 18, 22 and 33: the phase-25 CTest log and the retry
benchmark directory). Every other byte of the matrix is the original. The
restored `final-report-2026-11-16.md` is unmodified.

### Status supersession

The restored final report was written while the 2026-11-16 soak was 55 minutes
old. Its sections 15, 18 and 23 describe that run as "in progress". That run
was later killed by a user-initiated device shutdown at approximately
**2026-11-16 12:12:13 UTC (17:42 IST)** after **4 h 12 min, 83 cycles, about
332 lifecycle batches, 0 failures, 0 harness failures and about 11,700 resource
samples**, with no `result.json` written. Those counts come from the session
record of the live evidence files; because the raw files are gone they are **not
independently verifiable** and must not be cited as raw evidence. This record,
not the report's section 15/18/23 text, carries the current soak status.

## What is unrecoverable

- The **668 raw files** of the 2026-11-16 soak (events, per-cycle stdout,
  resource series). The run never reached 24 hours, so no gate was lost that a
  future continuous run will not have to establish again — but the measured
  4 h 12 min window itself can no longer be re-examined.
- The **phase-25 CTest log** (31/31). The suite itself is re-runnable and has
  passed 31/31; the dated file is gone.
- Both **benchmark directories**, including the passing retry CSV and its
  recorded sha. The benchmark is re-runnable; the dated artifacts are gone.

Nothing else in `docs/results/` was deleted; all previously committed evidence
remains in the tree.

## Current status (as of 2026-11-17 10:45 IST)

- **REM-3 (24-hour soak): OPEN.** Four attempts on frozen candidate
  `926bfd7f…`: 6.11 h (host power-off, 2026-11-16 04:18 IST), 4 h 12 min
  (device shutdown, 2026-11-16 17:42 IST), 10 min 42 s (died abruptly
  2026-11-17 10:29:21 IST, evidence kept as `build/soak-evidence-2026-11-17-attempt1`),
  and a run started **2026-11-17 10:38:15 IST** with an observe-only watchdog
  (`build/soak-2026-11-17-watchdog.log`). Evidence for the live run is under
  `build/soak-evidence-2026-11-17/`, which `.gitignore` excludes. No duration
  is claimed while it runs.
- **Gate 4.5 (host-restart drill): NOT RUN.**
- **Row B (second host): UNQUALIFIED** — contract-mandatory no-go gate.
- The verdict drivers in `final-report-2026-11-16.md` therefore stand unchanged:
  **NO-GO** until one continuous 24-hour run, a measured host-restart drill and
  row B qualification exist, independent of engineering-correctness status.
