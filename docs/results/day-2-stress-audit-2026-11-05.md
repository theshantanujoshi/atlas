# Day 2 stress audit — 2026-11-05

## Result

**FAIL.** The full Day 2 run completed all stages, but console-burst execution p95 was **64.938 ms** against the **40.0 ms** gate. Median was 53.4542 ms. All 100 runs returned a stopped, halted VM with `rax=42`, no failure stage, and exactly 4,096 `*` bytes. The run generated 409,600 console exits.

The 30-sample, three-warmup one-VM CPU ratio passed (median 1.95142535941948, p95 2.18550000157661; limits 2.5 and 3.0). Hardware lifecycle and worker terminal-reply assertions passed. The Day 2 script exited with code 1 at its final console latency gate.

Raw commands, JSONL, benchmark CSV and summary, and test output are in `build/stress-evidence/day-2-verified/` (local, ignored by Git). The script was strengthened before this run to check the complete console output and result state rather than output length alone.

## Interpretation

The console latency gate is unstable on this host. Earlier full runs recorded p95 values of 47.59 ms and 42.83 ms (failures), followed by 25.84 ms (pass); this run reached 64.938 ms. The current evidence does not establish whether host scheduling, power state, or implementation latency caused the spread. No threshold was relaxed and no passing result is claimed for this run.

Per the requested stopping point, testing is paused after Day 2. Days 3–5 were exercised in an earlier session; their earlier results do not override this Day 2 failure. Days 6–10 have not been completed.
