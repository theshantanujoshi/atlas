# Evidence deletion and recovery — 2026-11-17

This record documents an overnight loss of untracked campaign evidence, what
was recovered from it, what — if anything — remains unrecoverable, and how the
standing status of the release-qualification campaign changed. It exists so
that no other document in this tree silently cites evidence that no longer
exists, or repeats a loss claim that later turned out to be wrong.

## What happened

Two separate events touched the working tree.

**1. Untracked evidence removed — 2026-11-16 22:04–22:06 IST.** The removal
command is recoverable verbatim from the opencode session database (session
`ses_e1b2…`, message row 4516, timestamped **2026-11-16 22:06:25 IST**). It
built an explicit keep-list of 31 paths, then removed every untracked
non-ignored file under `docs/results/` that was not on that list, then deleted
the directories left empty:

```powershell
$u = git ls-files --others --exclude-standard | Where-Object { $_ -like 'docs/results/*' }
$remove = $u | Where-Object { -not $keepSet.Contains($_) }
foreach ($f in $remove) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
Get-ChildItem docs/results -Directory | Where-Object { -not (Get-ChildItem … -File) } | Remove-Item -Recurse -Force
```

The window is bounded by two own observations of `git status`: 41 untracked
entries at **22:04:03 IST** (files still present) and 34 at **22:06 IST**,
shortly after the command ran. One minute earlier, at 22:05:29, an archive of
`docs/results` had been written to
`…\AppData\Local\Temp\opencode\atlas-evidence-archive-2026-11-16` — the
removal was an archive-then-clean operation, not a destroy operation.

**2. Tracked files rewritten — 2026-11-17 00:27:29 IST.** All surviving
tracked files in `docs/results/` carry that identical mtime. This is a later,
separate event from the untracked removal and is not attributed here beyond
its timestamp.

None of the deleted files had ever been committed: `git log --all` has no
record of them, the Recycle Bin is empty, and opencode's per-project snapshot
repositories contain neither their names nor their content. Git could not
recover them.

## The archive

The pre-deletion archive was found at 2026-11-17 10:58 IST and copied to a
durable location, because `Temp` is not a safe home for release evidence:

| Field | Value |
|---|---|
| Original | `…\AppData\Local\Temp\opencode\atlas-evidence-archive-2026-11-16` (mtime 2026-11-16 22:05:29 IST) |
| Preserved copy | `build/atlas-evidence-archive-2026-11-16/` (`.gitignore`-excluded) |
| Contents | **2,045 files, 34,119,678 bytes** — byte-for-byte copy verified after transfer |

It holds the whole pre-deletion `docs/results/` (36 loose files plus four
evidence directories), not only the files the cleanup removed.

## What was recovered, and from where

### From the archive (raw files, independently verifiable)

| Artifact | State |
|---|---|
| `docs/results/candidate-soak-2026-11-16/` | Restored to the archive — **668 files**, `events.jsonl`, `resource-samples.jsonl`, per-cycle stdout/stderr |
| `docs/results/candidate-ctest-2026-11-16-phase25.log` | Restored — full Release CTest log (3,961 bytes), 31/31 |
| `docs/results/candidate-benchmark-2026-11-16/`, `-retry/`, `candidate-benchmark-2026-11-15/` | Restored with their CSVs |
| `docs/results/candidate-soak-2026-11-15/` | Restored — 366 files (only 3 were kept by the cleanup) |
| `docs/results/candidate-soak-backend-rip-2026-11-15/` | Restored — 964 files (only `plan.json` was kept) |
| `candidate-soak-backend-rip-2026-11-15-partial-analysis.txt` | Restored (2,769 bytes) |
| `candidate-soak-backend-rip-stdout/stderr-2026-11-15.log` | Restored (both 0 bytes, as they were) |
| `candidate-ctest-2026-11-15-31.log`, `candidate-ctest-2026-11-15.log` | Restored |
| `candidate-release-matrix-2026-11-15.md` | Restored |
| `final-report-2026-11-16.md` | Present in the archive — SHA-256 `b3b5933235c1c8ac…`, **matches the session-database restore byte for byte** |
| `release-contract-matrix-2026-11-16.md` | Present in the archive at its original SHA-256 `c09d1dd3e14f61cd…`, confirming the session-database restore was exact before the four link corrections below |
| `goal.md` | Present in the archive — SHA-256 matches the current file |

### From the opencode session database

`objective.md` is the one significant artifact that is in **neither** the tree
nor the archive. It was reconstructed from a full-file `read` result stored in
the session database: 1,492 lines, zero gaps, UTF-8 without BOM, line endings
normalised to the repository's CRLF convention (27,208 bytes).

The two `docs/results` documents were first reconstructed from the `write`
tool inputs (rows 4154 and 4138) and only afterwards confirmed against the
archive copy.

### Deviation in the restored matrix

Four links in the restored matrix pointed at files that had been removed. They
now point at this record instead, with the deletion stated inline (matrix lines
15, 18, 22 and 33: the phase-25 CTest log and the retry benchmark directory).
Every other byte of the matrix is the original. The restored
`final-report-2026-11-16.md` is unmodified. Both files were committed in
`763b5cb`.

### Status supersession — now verifiable again

The restored final report was written while the 2026-11-16 soak was 55 minutes
old. Its sections 15, 18 and 23 describe that run as "in progress". That run
was later killed by a user-initiated device shutdown at approximately
**2026-11-16 12:12:13 UTC (17:42 IST)**.

Because the raw files were recovered, its counts are no longer a matter of
session-record recollection. Measured directly from
`build/atlas-evidence-archive-2026-11-16/…/candidate-soak-2026-11-16/`:

- **668 files**; `events.jsonl` has **332 entries, all `passed`**, cycles 1–83,
  **0** `harness_failure` occurrences;
- `resource-samples.jsonl` has **11,943 samples**, first
  `2026-11-16T07:59:53Z`, last `2026-11-16T12:12:13Z` — a window of 4 h 12 min;
- **no `result.json` and no `soak-summary.json`** — the run never completed, so
  the official analyzer verdict does not exist and cannot be manufactured.

This record, not the report's section 15/18/23 text, carries the current soak
status.

## What was actually deleted

Relative to the archive, the cleanup removed from the working tree: seven loose
files (`candidate-ctest-2026-11-15-31.log`, `candidate-ctest-2026-11-15.log`,
`candidate-ctest-2026-11-16-phase25.log`, `candidate-release-matrix-2026-11-15.md`,
the backend-rip partial analysis and its two stdout/stderr logs), three
benchmark directories, the entire 668-file 2026-11-16 soak directory, and the
bulk of the two 2026-11-15 soak directories (366→3 files and 964→1 file). All
of it is present in the archive. Previously committed evidence was never
touched.

## Current status (as of 2026-11-17 11:05 IST)

- **REM-3 (24-hour soak): OPEN, and no run is currently active.** Attempts on
  frozen candidate `926bfd7f…`:

  | # | Window (IST) | Duration | Outcome |
  |---|---|---|---|
  | 1 | 2026-11-16 04:18 power-off | 6.11 h | killed by host power-off |
  | 2 | 2026-11-16 13:29 → 17:42 | 4 h 12 min | killed by device shutdown; evidence archived |
  | 3 | 2026-11-17 10:18:39 → 10:29:21 | 10 min 42 s | died abruptly; evidence `build/soak-evidence-2026-11-17-attempt1` |
  | 4 | 2026-11-17 10:38:15 → 10:49:31 | 11 min 16 s | died abruptly; evidence `build/soak-evidence-2026-11-17` |

  Attempts 3 and 4 share a launch mechanism and a failure mode: both were
  started with `Start-Process` from a **foreground** opencode shell tool call,
  and both trees (harness *and* observe-only watchdog) were killed **708 s and
  698 s** after their launch call began, with no Windows event, no opencode log
  entry and no `TARGET EXITED` line from the watchdog, which rules out a
  harness self-exit. By contrast the 2026-11-15 135-minute run and the
  2026-11-16 4 h 12 min run were both launched from shell calls marked
  `background: true` and ran for hours. The reaper appears to be opencode
  reclaiming the process tree of a foreground shell call, not a defect in the
  candidate or the harness. This is a launch-procedure finding only; it says
  nothing about Atlas itself.

  **No duration is claimed for any unfinished run, and no gate is closed by
  these attempts.**
- **Gate 4.5 (host-restart drill): NOT RUN.**
- **Row B (second host): UNQUALIFIED** — contract-mandatory no-go gate.
- The verdict drivers in `final-report-2026-11-16.md` therefore stand
  unchanged: **NO-GO** until one continuous 24-hour run, a measured
  host-restart drill and row B qualification exist, independent of
  engineering-correctness status.

## Standing risk

`objective.md`, `goal.md` and any newly written evidence are untracked until
committed, and an archive-then-clean pass has already removed such files once.
Committing the recovery record, the restored report and matrix (done, `763b5cb`)
protects those three; `objective.md` and `goal.md` remain unprotected.
