# Day 3 T5 practical verification refresh

**Date:** 2026-10-27 UTC. **Host:** approved reference host A, Windows
10.0.26300 x64 with actual WHP. **Source commit:**
`b85e62d5f741051a5eb67862136b4f64f16ed8b7`. The worktree has only
tabletop script/documentation edits relative to this commit. **Executable:**
`build/Release/hybrid_vmm.exe`, SHA-256
`0d7e4242fd546138578b69a40609ab784b560da3969f83257ff299457c96d2a1`.

| Check | Observed result | Historical log SHA-256 |
|---|---|---|
| Current Release build | Completed successfully; all current targets built | Build output in task session |
| Complete current Release CTest | 18/18 passed, zero failures; includes `recovery_drill` and `recovery_timeout` | CTest output in task session; not a separate retained raw log |
| `ctest --test-dir build -C Release -R '^recovery_drill$' -V` | 1/1 passed. Test-owned supervisor death/restart recovered in 252 ms; test-owned worker death recovered in 191 ms, both below the 10-minute contract gate. | `9b9a9d4648cf3ae5b81de389dd77db047f4918b91d8d13e06156b34eb84457c6` |
| `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` | Exit 0, partition/vCPU creation and cleanup operations all returned `0x00000000` | `eb8391d58515e8eb79584571ef1852349ac1f66834ff97b78cbb7b4605708648` |
| `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable build/Release/hybrid_vmm.exe` | Exit 0, supported smoke succeeded in 335 ms | `c6326132cd8d488d5c633401c630f748f947b8defb274ffba464fcd91fb9be94` |

The drill verifies owned processes started by the test harness and the supported
smoke result on this host. It does not qualify a human operator, prove a host
reboot, perform an artifact rollback, or replace the release-candidate soak.
T5 remains open until an unfamiliar human operator completes the timed tabletop
and its answers are reviewed and accepted.

At the owner's request on 2026-10-28, the seven Day 3 T5 `.log` files were
removed from the current Git tree and local workspace. The measurements and
historical digests above remain as a summary, but the raw files are no longer
available in this checkout. This reduces the direct evidence available from
this record.
