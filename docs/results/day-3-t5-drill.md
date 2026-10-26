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
| `ctest --test-dir build -C Release -R '^recovery_drill$' -V` | Passed 1/1; [raw output](day-3-t5-recovery-drill.log). |
| `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable build/Release/hybrid_vmm.exe` | Passed; supported smoke guest returned RAX 42 and output byte `2a`, elapsed 210 ms. |
| `ctest --test-dir build -C Release --output-on-failure` | Passed 15/15, zero failed or skipped; [raw output](day-3-t5-ctest.log). |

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

## Evidence limits

- The [tabletop worksheet](../recovery-tabletop.md) is prepared, but no
  unfamiliar operator has run it. T5 acceptance remains unproven.
- An actual Windows host reboot was not performed. It would interrupt the
  owner's device and requires a scheduled owner operation.
- No previously approved artifact or installation path exists for a real
  rollback rehearsal. The 15-minute rollback gate remains untested until T6/T12.
- These are local process drills on one host, not the frozen-candidate 24-hour
  soak or second-host qualification.
