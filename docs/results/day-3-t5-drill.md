# Day 3 recovery drill record

**Date:** 2026-10-27 local (2026-10-26 UTC). **Host:** reference host A, actual
WHP, as used by the Release CTest run. **Collector:** automated test harness
run by this agent. **Executable SHA-256:**
`d6d2ab3e3568aa8ca044bfcbd9799f53b7e420235b37ec49cb23941267863598`.
The executable was built from T4 commit `0e33c83`; T5 adds scripts/docs/tests,
not a changed executable. This is not frozen-candidate evidence for Day 6/7.

## Commands and results

| Command | Result |
|---|---|
| `cmake --build build --config Release` | Passed, Release binaries built after adding the drill CTest entry. |
| `ctest --test-dir build -C Release -R '^recovery_drill$' -V` | Passed 1/1; raw output removed from the current tree at the owner's request. |
| `ctest --test-dir build -C Release -R '^recovery_timeout$' -V` | Passed 1/1; a silent worker hit the five-second bound, then a fresh real-WHP `smoke` guest succeeded 107 ms after detection. Raw output removed from the current tree. |
| `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable build/Release/hybrid_vmm.exe` | Passed; supported smoke guest returned RAX 42 and output byte `2a`, elapsed 210 ms. |
| `ctest --test-dir build -C Release --output-on-failure` | Initial run passed 15/15; after adding `recovery_timeout`, passed 16/16 with zero failed or skipped. Local raw output removed from the current tree; the linked CI run below remains available. |

After commit `22867f4` was pushed, [GitHub Actions run 40464152973](https://github.com/theshantanujoshi/atlas/actions/runs/40464152973)
completed successfully. Its self-hosted real WHP job ran `recovery_timeout`
and the full Release suite: **16/16 passed, 0 failed**. The hosted build/policy
job also succeeded. The labeled WHP runner was offline when the job queued;
the already registered runner was restarted, came online, and executed the job.

The drill killed only test-owned processes. It checked that both workers exited
after supervisor death, started a fresh supervisor, completed a supported smoke
guest, and checked no new worker remained. The second scenario killed one
test-owned worker while the supervisor lived, verified its snapshot was
`failed` at stage `worker`, removed it, and completed a new supported smoke
guest in the same supervisor. The observed CLI exit was 1 because it correctly
retains the earlier failure.

| Scenario | UTC detection | UTC smoke verified | Elapsed | Contract limit | Result |
|---|---|---|---:|---:|---|
| Forced supervisor death/restart | 2026-10-26 22:09:58.086 | 2026-10-26 22:09:58.334 | 244 ms | 10 min | Passed |
| Forced worker death/recovery | 2026-10-26 22:09:58.547 | 2026-10-26 22:09:58.719 | 172 ms | 10 min | Passed |
| Control timeout/recovery | 2026-10-26 22:25:35.137 | 2026-10-26 22:25:35.244 | 107 ms after timeout detection | 10 min | Passed |

## Evidence limits

- The [tabletop worksheet](../recovery-tabletop.md) is prepared, but no
  unfamiliar operator has run it. T5 acceptance remains unproven.
- An actual Windows host reboot was not performed. It would interrupt the
  owner's device and requires a scheduled owner operation.
- No previously approved artifact or installation path exists for a real
  rollback rehearsal. The 15-minute rollback gate remains untested until T6/T12.
- These are local process drills on one host, not the frozen-candidate 24-hour
  soak or second-host qualification.
- The added control-timeout test executable SHA-256 was
  `fade883ca60325119f1059b0e0c76b2aa8516a1298706e09674635e207af510e`;
  the `hybrid_vmm.exe` SHA-256 remained the one recorded above. This test was
  run from the current worktree before the T5 update commit, not a frozen
  release candidate.
- The seven Day 3 T5 `.log` files were removed from the current Git tree and
  local workspace at the owner's request on 2026-10-28. The measurements in
  this record are historical summaries; the linked CI run is separate retained
  evidence.
