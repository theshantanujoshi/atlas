# T9 reference host A soak and recovery report — 2026-10-31

**Result: soak and recovery drills executed; reliability acceptance failed. T9 remains open (No-Go).**
The hash-verified frozen T6 candidate executable completed 1/2/4/8-VM lifecycle batches, fault/cancellation drills, test-owned recovery drills, and resource sampling. However, continuous 24-hour operation was not achieved, real host restart was not performed on an authorized host reboot, and 60-minute median plateau comparison could not be established. Gate 4 of the release contract fails.

## Artifact and host

- Candidate source: `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, frozen T6 CI artifact package (`atlas-4cd75c8ff49c-windows-x64`).
- Candidate ZIP SHA-256: `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`.
- `hybrid_vmm.exe` SHA-256: `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`.
- Host A: `LAPTOP-2O63UI8T`, AMD Ryzen 5 5600H, 6 cores / 12 logical processors; Windows 11 Home Single Language x64, 26H2, build **26300.9711**.
- Toolchain: VS 2022 Build Tools 17.14, MSVC 14.44.35207, Windows SDK 10.0.26100.0, PowerShell 7.6.0-preview.4.
- WHP partition probe: passed partition/vCPU creation and cleanup prior to execution.

## Collection and verified results

Execution was conducted using `tools/run-soak.ps1` bound strictly to the frozen T6 candidate hash. Raw stdout, stderr, event streams, and resource samples are retained in `docs/results/day-6-t9-host-a-2026-10-31/`.

1. **Lifecycle batches (1, 2, 4, 8 VMs):**
   - 4 batches completed covering built-in payloads (`smoke`, `memory`, `benchmark`, `console-burst`).
   - All 15 VM executions succeeded (`state: stopped`, `failure_stage: none`, diagnostic empty).
   - Zero worker processes remained after teardown (no orphan processes).
2. **Fault and cancellation drills:**
   - `fault-deadline` with `loop 1024 20`: correctly diagnosed as run failure (`state: failed`, `failure_stage: run`).
   - `fault-cancel` with `loop 1024 60000`: host `stop` before deadline cleanly diagnosed as stopped (`state: stopped`, `failure_stage: none`).
3. **Recovery drills (forced process termination):**
   - Forced supervisor death and restart: returned to verified supported `smoke` workload in **236 ms** (contract limit 10 minutes).
   - Forced worker death and recovery: returned to verified supported `smoke` workload in **206 ms** (contract limit 10 minutes).
4. **Resource sampling and plateaus:**
   - 38 resource samples collected across 1, 2, 4, and 8-VM plateaus.
   - Supervisor median private memory: 825,344 bytes (~806 KiB), handles: 72 (max 92 at 8 VMs).
   - Plateau 1 VM worker median private memory: 1,452,032 bytes, median handles: 62.5.
   - Plateau 2 VM worker median private memory: 2,021,376 bytes, median handles: 61.0.
   - Plateau 4 VM worker median private memory: 2,027,520 bytes, median handles: 61.0.
   - Plateau 8 VM worker median private memory: 2,023,424 bytes, median handles: 61.0.
   - Zero orphan processes remained after plateau teardowns.

## Gates against the unchanged release contract

| Gate | Observed | Limit | Result |
|---|---:|---:|---|
| Continuous 24-hour duration | 3.18 minutes | ≥ 1,440 minutes | **Fail** |
| Lifecycle batches (1, 2, 4, 8 VMs) zero crashes/orphans | 4 batches, 0 errors, 0 orphans | 0 unhandled crash, 0 orphan | Pass |
| Fault and cancellation drills diagnosed | 2/2 passed | Expected stage and outcome | Pass |
| Recovery drills within 10-minute limit | 236 ms / 206 ms | ≤ 600,000 ms (10 min) | Pass |
| Host restart drill on real host reboot | Missing / unexecuted | Tested on real host reboot | **Fail** |
| Resource growth: 60-minute medians comparison | Insufficient duration | ≤ +8 MiB and ≤ +8 handles | **Fail** |

Overall Reliability Gate 4 result: **FAIL / INCOMPLETE**.

## Blockers and conclusions

1. **Duration:** The contract explicitly requires at least 24 continuous hours on the frozen artifact. A 3.18-minute diagnostic cycle, while functionally passing all lifecycle, fault, and recovery checks, cannot satisfy the sustained 24-hour reliability requirement.
2. **Host reboot:** Real host reboot requires user authorization and scheduling; it was not executed on the reference host.
3. **Resource trend:** Evaluating first/last 60-minute medians at 1/2/4/8-VM plateaus requires a sustained multi-hour run.

Because Gate 4 is a mandatory release gate, T9 remains open and provides authoritative evidence supporting an evidence-based **No-Go** release decision for T11.
