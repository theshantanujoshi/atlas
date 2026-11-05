# Days 6–9 stress audit — 2026-11-05

## Results

| Day | Full run | Evidence and qualification |
| --- | --- | --- |
| 6 — concurrency | **Pass on rerun; first run failed** | First 30-sample run: eight-VM CPU median 2.530 (limit 2.5), p95 3.458 (limit 3.5), batch-wall p95 338.881 ms (limit 250 ms). Rerun: median 2.322, p95 3.329, batch-wall p95 240.213 ms. Eight overlapping VMs completed without deadlock. Noisy-neighbor target took 126.536 ms solo and 141.713 ms with seven neighbors (1.12x; limit 3.5x). |
| 7 — console I/O | **Pass** | 120 console bursts each returned 4,096 exact `*` bytes; eight-VM fan-out returned 32,768 exact bytes; 33 negative guest-exit cases passed. |
| 8 — recovery | **Pass** | Recovery smoke, six tabletop scenarios, automated restart drill, and worker fault, terminal-reply, and recovery-timeout modes passed. |
| 9 — diagnostics and policy | **Pass within harness scope** | Ten batches emitted 20 valid diagnostic lines; all 18 malformed CLI commands were rejected; 50 policy test iterations passed. |

Day 10 quick validation against the frozen candidate SHA-256 `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861` completed. It does not establish 24-hour soak acceptance or full post-soak performance gates.

## Evidence and limits

Raw local evidence is under `build/stress-evidence/day-6-2026-11-05/`, `day-6-2026-11-05-rerun/`, `day-7-2026-11-05/`, `day-8-2026-11-05/`, `day-9-2026-11-05-verified/`, and `day-10-2026-11-05-quick/`. These directories are ignored by Git. The Day 6 script now runs all stages before reporting a benchmark gate failure, and verifies that noisy-neighbor targets halt cleanly. Day 7 checks the expected inspect count. Day 9 preserves adversarial CLI streams and requires a rejection for every malformed command.

Day 6's first-run failure shows performance variability; the rerun passing does not erase it. Day 9's 20 ordinary startup/shutdown diagnostics validate format but do not constitute a high-volume diagnostic flood. The 512-character check uses PowerShell string length, not UTF-8 byte length; the generated lines here are ASCII. The noisy-neighbor comparison uses one solo and one pressured target run, so it is a bounded functional check rather than a statistical performance estimate.
