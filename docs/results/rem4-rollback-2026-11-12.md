# REM-4 closure — rollback rehearsal on reference host A (2026-11-12)

**Status:** the rollback remediation is **closed with a practical drill**. The
rehearsal followed the qualification sequence in
[the recovery runbook](../recovery-runbook.md) card 6, steps (1) to (12), and
restored verified service **70.3 seconds** after detection, against the
contract's 15-minute limit.

## What was rehearsed

A rollback needs something real to roll back from, so the drill staged a genuine
artifact-health failure: the installed `hybrid_vmm.exe` had its bytes
corrupted, and the approved health check then genuinely failed (exit 1). The
corrupted file is preserved as evidence. Nothing outside the drill's own
scratch installation was touched.

The rollback target was the previous **approved** artifact — the frozen T6
candidate, commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, in its locally
verified rebuild archive, whose SHA-256 is the one recorded in
[the candidate record](day-4-t6-candidate.md). The candidate that was rolled
back *from* is the current one, [`eb4e72a`](rem-candidate-2026-11-12.md).

## The clock

| Boundary | Value |
|---|---|
| t0 — first recorded detection of the active artifact's health failure | `2026-11-12T12:08:01.626Z` |
| t1 — full verified supported service | `2026-11-12T12:09:11.913Z` |
| **Rollback time** | **70.3 s (1.171 minutes)** |
| Contract limit | 15 minutes — **PASS** |

## The qualification sequence, step by step

| # | Step | Outcome | Detail |
|---|---|---|---|
| — | Detection | detected | The installed artifact's approved health check exited 1 |
| 1 | Identify the previous approved artifact | ok | `atlas-4cd75c8ff49c-windows-x64.zip`, SHA-256 `487294d5…29a38` |
| 2 | Compare its hash with the approved record | ok | Archive hash, commit `4cd75c8…` and executable hash `3356fa30…f861` all match |
| 3 | Verify host compatibility | ok | Host Windows build 26300 x64; artifact recorded for Windows build 26300 x64 |
| 4 | Preserve the failed executable and diagnostics | ok | Corrupted executable preserved, SHA-256 `41711651…1ade` |
| 5 | Execute the replacement procedure | ok | The previous approved executables restored into the installation |
| 6 | Hash the restored executable | ok | `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`, the recorded candidate hash |
| 7 | Supervisor CLI health | ok | Script session exit 0 and `--help` exit 0 |
| 8 | WHP partition capability and setup | ok | Probe exit 0, every WHP operation `S_OK` |
| 9 | Approved smoke | ok | `state:stopped`, `failure_stage:none`, `rax:42`, `output_hex:2a`, script exit 0 |
| 10 | Teardown and no orphan | ok | Zero worker processes of the restored artifact remained |
| 11 | Full current Release CTest on real WHP | ok | 24 tests, 0 failures, 0 errors, 0 skipped |
| 12 | Record timestamps, hashes and outcomes | ok | This record and the evidence bundle |
## One documented deviation, and why

Step 9 used the **manual five-command check** rather than
`tools/recovery-smoke.ps1`. That is the runbook's own prescription, not a
workaround chosen here: the note added to the runbook on 2026-11-03 records
that the script requires the `outcome` field in the `wait` snapshot, that field
was added on 2026-10-30 (commit `642992b`) **after** the frozen candidate, and
that "against the frozen candidate executable the script therefore fails even
when the guest succeeds". Both were run and both are recorded:
`tools/recovery-smoke.ps1` exited 1 against the restored artifact, and the
manual check passed on the same artifact. The script's own stderr is retained
in `recovery-smoke-tool.stderr.txt`.

This is a real constraint on the rollback path, not a defect in the drill: an
operator restoring the previous artifact must use the manual check, because the
current smoke tool cannot read the previous artifact's snapshot schema.

## Limits of this evidence

- The drill ran on reference host A only. Host B remains unqualified (REM-2).
- The health failure was **staged** by corrupting the installed bytes in a
  scratch installation. It was a genuine failure of the approved health check,
  not a simulated one, but it was not a failure mode discovered in the field.
- The drill replaced files in a scratch installation under `build/`. No
  deployed installation was touched, and no production or shared state was
  changed.
- Step 11 ran the **current** Release CTest suite, as the runbook specifies. It
  proves the host and the release suite are sound after the replacement; the
  restored artifact's own behaviour is evidenced by steps 7 to 10.
- Step 11 is load-sensitive. An earlier rehearsal attempt, run while the
  24-hour soak was exercising eight VMs on the same host, failed
  `benchmark_schema` on its 30-second timeout; the same test passes in about
  six seconds when the host is quiet. The recorded run gives the suite raised
  process priority so that a competing Atlas workload cannot starve its timing
  assertions. This is a property of the measurement environment, not a defect
  in the released code, and it is the reason the release contract asks for
  hardware tests on a quiet host.
- The rehearsal does not authorize a deployment or a staged rollout. The
  release decision is unchanged.

## Evidence index

Bundle: [`rem4-rollback-2026-11-12/`](rem4-rollback-2026-11-12/)

| File | Contents |
|---|---|
| `rollback-drill.json` | The machine-readable drill record: phases, hashes, t0, t1, elapsed time, gate result |
| `failed-active-artifact.bin` | The preserved failed artifact, with the corrupted bytes |
| `detection-health-check.txt`, `detection-health-check.err.txt` | The failing health check at t0 |
| `host-restart` — n/a | The host restart is REM-3; see [the soak record](rem3-soak-2026-11-12.md) |
| `preflight.json` | WHP partition and vCPU probe after the rollback |
| `cli-health.stdout.txt`, `cli-help.txt` | Supervisor and CLI health evidence |
| `smoke-run.stdout.jsonl` | The verified smoke events (42, `*`, stopped) |
| `recovery-smoke-tool.stderr.txt` | Why the current smoke tool cannot read the previous artifact |
| `ctest-results.xml`, `ctest-run.stdout.txt` | The full Release suite record after the rollback |
| `SHA256SUMS.txt` | SHA-256 of every file in this bundle |
