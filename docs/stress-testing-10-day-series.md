# Atlas — 10-Day Stress Testing Series

> **Status.** The campaign is implemented and runnable: every script in
> [`tools/stress/`](../tools/stress/) exists, and
> `pwsh -NoProfile -File tools/stress/run-stress-suite.ps1 -All -Quick` passes
> all ten stages on the current tree. **The 24-hour endurance soak in Day 10 has
> not been run.** `day10-full-soak.ps1` refuses a full soak without the frozen
> candidate and prints "24-hour acceptance remains untested" in quick mode. The
> formal 24-hour soak qualification was not completed, so that gate is not
> independently demonstrated. See the
> [final audit](results/final-release-audit-2026-11-12.md) and the
> [soak report](results/day-6-t9-soak-report.md) for what was and was not
> demonstrated.

> **Operational Stress Testing Blueprint & Automated Test Suite**  
> A progressive, 10-day stress-testing campaign specifically designed for the Atlas
> Virtual Machine Monitor (VMM) architecture on the Windows Hypervisor Platform (WHP).
> Each day systematically stresses a distinct layer of the virtualization stack,
> transitioning from low-level WHP partition management and CPU/memory fault injection
> up to full-system 8-VM concurrent saturation and 24-hour endurance soak testing.

---

## Architecture Context & Test Environment

Atlas implements a supervised process-per-VM hybrid virtualization model:

```text
Operator / Automation Script
      │  CLI commands via stdin or --script
      ▼
hybrid_vmm.exe (Supervisor Mode: admission, VM registry, pipes, diagnostics)
      ├─ Anonymous Pipe Pair ─► hybrid_vmm.exe --worker (Worker 1) ─► WHP Partition, 1 vCPU, 3 GPA Pages
      ├─ Anonymous Pipe Pair ─► hybrid_vmm.exe --worker (Worker 2) ─► WHP Partition, 1 vCPU, 3 GPA Pages
      └─ ... Up to 8 concurrent worker processes (each isolated in a Windows Job Object)
```

### Architectural & Operational Constraints Enforced

Every test in this series strictly complies with Atlas's core system rules:
1. **VM Count Budget:** Exactly 1 to 8 concurrent VMs per supervisor session (`validate_budget()`). Creating a 9th VM is rejected with `"VM admission exceeds the count or committed-memory budget"`. High-count tests must batch operations in groups of $\le 8$ and issue explicit `delete` commands to recycle slots.
2. **Memory Specification:** RAM is configured in **KiB** (not bytes). Valid range: 64 KiB to 16,384 KiB (16 MiB), strictly page-aligned. Total aggregate committed RAM budget across all VMs is 128 MiB.
3. **CLI Grammar:** The `create` command accepts: `create <NAME> [<PAYLOAD>] [<RAM_KIB>] [<DEADLINE_MS>]`. The CLI accepts at most 4 configuration arguments (max 5 tokens total). Passing extraneous tokens triggers `"Too many command arguments"`.
4. **Execution Outcomes & Failure Stages:** Results are strictly categorized into `Outcome` (`halted`, `canceled`, `failed`) and `FailureStage` (`none`, `initialize`, `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown`, `cleanup`).
5. **Process Containment:** Every worker process is assigned to a dedicated Windows Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` before thread resumption, guaranteeing zero orphan processes on supervisor crash or exit.

---

## Automated Stress Suite Structure

The testing suite is fully implemented as runnable scripts in [`tools/stress/`](../tools/stress/):

| Script | Day Target | Subsystem Stressed | Industry Analogs |
|---|---|---|---|
| [`common.ps1`](../tools/stress/common.ps1) | All | Core test runner utilities, binary discovery, script runner, orphan process assertion | — |
| [`day01-whp-backend.ps1`](../tools/stress/day01-whp-backend.ps1) | Day 1 | WHP Backend & Partition Churn | kvm-unit-tests, userfaultfd |
| [`day02-vcpu-loop.ps1`](../tools/stress/day02-vcpu-loop.ps1) | Day 2 | vCPU Execution Loop & Exit Storm | stress-ng (`--cpu`), Prime95 |
| [`day03-memory-gpa.ps1`](../tools/stress/day03-memory-gpa.ps1) | Day 3 | Guest Memory (GPA) Mapping & Footprint | HyperMirage, mmtests |
| [`day04-ipc-wire.ps1`](../tools/stress/day04-ipc-wire.ps1) | Day 4 | Anonymous Pipe IPC & Wire Protocol | BenchmarkDotNet, AFL++ IPC fuzzing |
| [`day05-worker-lifecycle.ps1`](../tools/stress/day05-worker-lifecycle.ps1) | Day 5 | Worker Process Lifecycle & Job Containment | OpenStack Rally, chaos-mesh |
| [`day06-concurrency-capacity.ps1`](../tools/stress/day06-concurrency-capacity.ps1) | Day 6 | 8-VM Concurrency & Scheduling Pressure | sysbench, MMTests |
| [`day07-console-io.ps1`](../tools/stress/day07-console-io.ps1) | Day 7 | Console I/O Dispatch & Exit Fuzzing | fio, iperf3, syzkaller |
| [`day08-fault-recovery.ps1`](../tools/stress/day08-fault-recovery.ps1) | Day 8 | Fault Injection & Operational Recovery | Chaos Engineering, Tabletop drills |
| [`day09-diagnostics-policy.ps1`](../tools/stress/day09-diagnostics-policy.ps1) | Day 9 | Diagnostics Flood & CLI Grammar Fuzzing | libFuzzer, JSON Schema conformance |
| [`day10-full-soak.ps1`](../tools/stress/day10-full-soak.ps1) | Day 10 | 24-Hour Endurance Soak & Regression | Production soak contracts, perfmon |
| [`run-stress-suite.ps1`](../tools/stress/run-stress-suite.ps1) | Master | Unified multi-day controller and report generator | CTest, CI/CD orchestration |

---

## Quick Start & Execution Guide

### Prerequisites
- Windows 10/11 x64 with Windows Hypervisor Platform enabled:
  ```powershell
  Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All
  ```
- PowerShell 7 (`pwsh.exe`) or Windows PowerShell 5.1 (`powershell.exe`).
- Built binaries in `build\Release\` (`hybrid_vmm.exe`, `hybrid_benchmark.exe`, `hardware_tests.exe`, `worker_tests.exe`, etc.).

### Running Tests

```powershell
# 1. Run all 10 days in quick validation mode (completes in ~3-4 minutes)
pwsh -NoProfile -File tools\stress\run-stress-suite.ps1 -All -Quick

# 2. Run a specific day with full stress workload
pwsh -NoProfile -File tools\stress\run-stress-suite.ps1 -Day 2

# 3. Run multiple specific days
pwsh -NoProfile -File tools\stress\run-stress-suite.ps1 -Day 1, 4, 6

# 4. Run an individual day's script directly with custom evidence directory
pwsh -NoProfile -File tools\stress\day01-whp-backend.ps1 -EvidenceDirectory build\custom-evidence\day-1
```

---

## Day 1 — WHP Backend Baseline & API Fault Injection

**Objective:** Validate that the WHP backend (`src/backend.cpp`) cleanly handles every underlying hypervisor API failure code, establishment of partition creation/destruction latency baselines, and verify zero kernel resource leakage.

### Subsystem Under Test
- WHP partition handle management (`WHvCreatePartition`, `WHvSetupPartition`, `WHvDeletePartition`).
- vCPU initialization (`WHvCreateVirtualProcessor`, `WHvDeleteVirtualProcessor`).
- Page mapping/unmapping (`WHvMapGpaRange`, `WHvUnmapGpaRange`).
- Function-pointer fault injection via `hybrid::WhpApi`.

### Test Battery

#### 1.1 Injected API Failure Sweep
Executes `hardware_tests.exe` across all core scenarios:
```powershell
.\build\Release\hardware_tests.exe setup
.\build\Release\hardware_tests.exe smoke
.\build\Release\hardware_tests.exe io
.\build\Release\hardware_tests.exe lifecycle
.\build\Release\hardware_tests.exe isolation
```
- **Injected Faults:** `WHvCreatePartition` failure on 1st/2nd call, `WHvSetPartitionProperty` failure, `WHvSetupPartition` failure, `WHvCreateVirtualProcessor` failure, `WHvMapGpaRange` failure at each GPA slot (0x1000, 0x2000, 0x3000), `VirtualAlloc` failures.
- **Pass Criteria:** Every injected failure throws a clean `hybrid::ApiError`, triggers corresponding `FailureStage` diagnostic, and returns exact matched count of unmapped ranges and deleted partitions (zero resource leakage).

#### 1.2 Rapid Partition Lifecycle Churn
Executes 200 partition create-configure-start-wait-delete cycles across 25 batches of 8 VMs to stress the Windows hypervisor control plane:
```powershell
# Sample batch script executed via hybrid_vmm.exe --script
create b0v0 smoke 1024 5000
configure b0v0
start b0v0
wait b0v0
delete b0v0
... (up to 8 VMs)
quit
```
- **Pass Criteria:** All 200 VM lifecycles complete with exit code 0; mean lifecycle time $\le 200$ ms per VM; zero orphan worker processes.

---

## Day 2 — vCPU Execution Loop Stress

**Objective:** Stress the vCPU run/exit loop (`Backend::run`) under high exit frequencies, measure instruction translation overhead, and verify state preservation during concurrent host cancellation.

### Subsystem Under Test
- vCPU run loop (`WHvRunVirtualProcessor`).
- VM exit dispatcher (Halt, I/O Port `0xE9`, Memory Access, Host Cancellation).
- Watchdog cancellation timer (`WHvCancelRunVirtualProcessor` polling every 2 ms).

### Test Battery

#### 2.1 Console-Burst Exit Storm
Executes 100 consecutive runs of the `console-burst` guest payload (in batches of 8):
- Each guest execution loops 4,096 times emitting a single byte to port `0xE9`, generating 4,096 VM-exits per run (total 409,600 VM exits across the test).
- Captures `execution_ms` for each run.
- **Pass Criteria:** 100% of runs report `outcome: halted`, `rax: 42`, exactly 4,096 bytes of uncorrupted output (`output_hex` length 8,192). Execution time p95 $\le 40.0$ ms (Release Contract Gate).

#### 2.2 CPU-Intensive Exit Endurance
Runs `hybrid_benchmark.exe` for 30 samples with 3 warmups:
- Executes 100,000,000 iterations of the linear congruential generator `eax = eax * 1664525 + 1013904223`.
- Compares guest useful execution time against the native host baseline.
- **Pass Criteria:** 1-VM CPU ratio (guest / native): median $\le 2.5$, p95 $\le 3.0$.

#### 2.3 Race Condition Verification
Executes `hardware_tests.exe lifecycle` and `worker_tests.exe terminal-replies`:
- Delivers an EPT violation or halt exit at the exact instant a host cancellation (`stop`) is signaled.
- **Pass Criteria:** The guest's own exit reason is preserved and never overwritten by the host stop attribution.

---

## Day 3 — Guest Memory (GPA) Mapping Stress

**Objective:** Exhaustively validate the second-level address translation (SLAT/EPT) subsystem, page boundary permissions, memory overcommit bounds, and out-of-bounds GPA access trapping.

### Subsystem Under Test
- Guest memory backing (`VirtualAlloc` with `PAGE_READWRITE`).
- GPA-to-HVA mapping tables:
  - Code page: `0x1000`–`0x1FFF` (Read + Execute)
  - Data page: `0x2000`–`0x2FFF` (Read + Write)
  - Stack page: `0x3000`–`0x3FFF` (Read + Write)
- Unmapped GPA space: `0x0000`–`0x0FFF` and $\ge \text{0x4000}$.

### Test Battery

#### 3.1 Dynamic Memory Size Churn
Runs memory read/modify/write workloads across 6 distinct RAM allocations: 64 KiB, 512 KiB, 1,024 KiB, 4,096 KiB, 8,192 KiB, and 16,384 KiB (16 MiB).
- **Pass Criteria:** Every VM executes the `memory` payload, increments the seed at GPA `0x2000`, halts with `rax == seed + 1`, and unmaps cleanly.

#### 3.2 8-Worker Aggregate Memory Footprint
Spawns 8 ready worker processes simultaneously and queries their live private memory via `GetProcessMemoryInfo` before execution:
- **Pass Criteria:** Aggregate private bytes of all 8 ready workers $\le 24.0$ MiB (25,165,824 bytes).

#### 3.3 GPA Permission & Boundary Violation Traps
Executes all 4 negative memory payloads:
- `write-code`: Attempts to write to GPA `0x1000` (code page is RX only).
- `execute-data`: Attempts to execute instructions at GPA `0x2000` (data page is RW only).
- `unmapped-read`: Attempts to read unmapped GPA `0x4000`.
- `unmapped-write`: Attempts to write unmapped GPA `0x4000`.
- **Pass Criteria:** All 4 configurations are trapped by the hypervisor with `WHvRunVpExitReasonMemoryAccess`, setting `state: failed`, `failure_stage: run`, and diagnostic `"Guest memory access outside permitted GPA mappings"`.

---

## Day 4 — IPC & Wire Protocol Torture

**Objective:** Torture the inter-process communication bridge between supervisor and worker processes, validate wire protocol parsing robustness under mutated payloads, and measure anonymous pipe throughput.

### Subsystem Under Test
- Binary wire protocol v3 (`src/wire.cpp`): 16-byte fixed header (`0x31505648`, version 3, command ID, body size) + body payload.
- Asynchronous anonymous pipes (`CreatePipe` with 64 KiB buffers).
- Non-blocking pipe polling with 5-second deadline per exchange.

### Test Battery

#### 4.1 Wire Protocol Mutation Fuzzing
Executes `wire_fuzz.exe` with 30,000 randomized mutations per corpus seed:
- Bit flips, byte overwrites, insertions, truncations, and boundary size injections across headers, configs, and replies.
- **Pass Criteria:** Zero buffer overflows, zero unhandled exceptions, 100% of malformed frames cleanly rejected.

#### 4.2 Anonymous Pipe Throughput Saturation
Spawns 8 concurrent VMs simultaneously executing `console-burst`, streaming 32,768 bytes through 8 pipe pairs in parallel:
- **Pass Criteria:** Zero pipe deadlocks, zero dropped bytes, all 8 workers join cleanly within 5 seconds.

#### 4.3 Codec Round-Trip Repeatability
Runs `wire_tests.exe` 50 consecutive times in a loop verifying deterministic serialization and deserialization across all commands and snapshot states.

---

## Day 5 — Worker Process Lifecycle & Supervision Stress

**Objective:** Test the process-per-VM supervision boundary, Windows Job Object lifetime binding, orphan worker elimination, and supervisor death recovery.

### Subsystem Under Test
- Worker process creation (`CreateProcess` with `CREATE_SUSPENDED`, `CREATE_NO_WINDOW`, `EXTENDED_STARTUPINFO_PRESENT`).
- Handle inheritance restrictions (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`).
- Job Object containment (`PROC_THREAD_ATTRIBUTE_JOB_LIST` with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`).
- Pre-resume job verification (`QueryInformationJobObject`).

### Test Battery

#### 5.1 Worker Launch & Containment Integrity
Runs `worker_launch_tests.exe` for 30 iterations:
- Tests job assignment verification before thread resumption, pipe inheritance limits, clean termination, and forced pre-resume aborts.
- **Pass Criteria:** 30/30 runs pass; zero child processes escape containment.

#### 5.2 Supervisor Death & Job Object Kill-On-Close Drill
Executes [`tests/supervisor-death.ps1`](../tests/supervisor-death.ps1):
- Spawns supervisor running two continuous guest loops (`loop` payload).
- Forcibly kills the supervisor process (`TerminateProcess`).
- **Pass Criteria:** Both worker processes terminate within 5.0 seconds automatically via the Windows Job Object; zero orphan processes remain.

#### 5.3 High-Frequency Lifecycle Churn
Executes 160 complete VM lifecycles across 20 batches of 8 VMs:
- **Pass Criteria:** Mean lifecycle latency $\le 180$ ms; host handle count returns to baseline $\pm 5$.

---

## Day 6 — Concurrent VM Capacity & Scheduling Pressure

**Objective:** Evaluate hypervisor scheduler behavior, CPU oversubscription, and multi-tenant resource isolation at the maximum 8-VM capacity limit.

### Subsystem Under Test
- 8 concurrent WHP partitions and vCPUs running on host logical cores.
- Thread scheduling fairness and context switching latency.
- Cross-VM isolation under asymmetric workload pressure.

### Test Battery

#### 6.1 8-VM Concurrency Benchmark Suite
Runs `hybrid_benchmark.exe --samples 30 --warmups 3` across 1, 2, 4, and 8 VM configurations:
- **Pass Criteria (Release Contract Performance Gates):**
  - 8-VM CPU ratio (guest / native): median $\le 2.5$, p95 $\le 3.5$.
  - 8-VM CPU batch wall time: p95 $\le 250.0$ ms.
  - 8-VM worker process start latency: p95 $\le 60.0$ ms.
  - 8-VM full create-through-cleanup batch wall time: p95 $\le 500.0$ ms.

#### 6.2 Overlapping Guest Execution Under Contention
Launches 8 long-running `loop` VMs simultaneously, verifies all 8 transition to `state: running` and report active PIDs, then issues concurrent `stop` requests:
- **Pass Criteria:** All 8 VMs stop cleanly with `outcome: canceled` within 500 ms; zero thread deadlocks.

#### 6.3 Noisy-Neighbor Latency Impact
Measures the execution time of a target `benchmark` VM in isolation, then re-measures it while 7 sibling VMs simultaneously hammer the CPU with 100M-iteration workloads:
- **Pass Criteria:** Target VM execution latency degradation under 7-neighbor contention is $\le 3.5\times$ baseline.

---

## Day 7 — Console Device & I/O Dispatch Stress

**Objective:** Saturate the bounded console device (`port 0xE9`), test I/O port interception speed, and verify rejection of invalid port access.

### Subsystem Under Test
- I/O port exit interception (`WHvRunVpExitReasonX64IoPortAccess`).
- Port validation rules: port must be `0xE9`, 1-byte width, write-only (`OUT`), non-string, non-REP, 16-bit real mode.
- Console buffer management (65,536-byte max output quota per run).

### Test Battery

#### 7.1 Console Burst Endurance
Executes 120 runs of the `console-burst` payload in batches of 8 (491,520 total I/O port exits):
- **Pass Criteria:** Every run emits exactly 4,096 asterisks (`*`, `0x2A`), matching `output_hex` length 8,192; zero corrupted bytes.

#### 7.2 Concurrent 8-VM Console Fan-Out
Runs 8 VMs emitting console bursts simultaneously, streaming 32,768 bytes to the supervisor:
- **Pass Criteria:** Zero cross-VM output interleaving; each VM receives its distinct, intact output buffer.

#### 7.3 Guest Exit & Port Fuzzing
Executes [`tools/fuzz-guest-exits.ps1`](../tools/fuzz-guest-exits.ps1) across all 11 negative payloads and 3 RAM sizes (33 test configurations):
- Tests `io-input` (`IN 0xE9`), `io-width` (16-bit `OUT 0xE9`), `io-port` (`OUT 0x80`), `io-string` (`OUTSB`), `io-rep` (`REP OUTSB`), and `io-quota` (exceeding 64 KiB buffer).
- **Pass Criteria:** All 33 configurations fail safely with expected diagnostics (`"Unsupported guest port I/O"`, `"Guest output or exit quota exceeded"`). Zero hypervisor panics.

---

## Day 8 — Fault Injection & Recovery Drill

**Objective:** Validate failure recovery procedures across all 9 `FailureStage` categories and verify the hypervisor returns to clean operating state within 10 minutes.

### Subsystem Under Test
- `FailureStage` state machine: `initialize`, `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown`, `cleanup`.
- Operator recovery runbook procedures ([`docs/recovery-runbook.md`](recovery-runbook.md)).

### Test Battery

#### 8.1 Recovery Smoke Check
Executes [`tools/recovery-smoke.ps1`](../tools/recovery-smoke.ps1):
- Spawns a clean `smoke` VM, runs to completion, validates output, and confirms supervisor health.
- **Pass Criteria:** Exits 0 within 5 seconds.

#### 8.2 Recovery Tabletop Verification
Executes [`tests/recovery-tabletop-tests.ps1`](../tests/recovery-tabletop-tests.ps1):
- Evaluates all 6 recovery runbook scenarios: Unsupported WHP, Failed guest, Unresponsive worker, Supervisor death, Host restart, and Rollback.
- **Pass Criteria:** All 6 runbook scenarios verified; output records generated.

#### 8.3 Automated Recovery Drill
Executes [`tests/recovery-drill.ps1`](../tests/recovery-drill.ps1):
- Tests supervisor restart after forced termination, worker recovery after pipe timeout, and cleanup of ephemeral failed reservations.
- **Pass Criteria:** Return to supported smoke service within 10 minutes (contract gate); zero residual processes.

#### 8.4 Worker Fault Injection Matrix
Executes `worker_tests.exe` across all fault modes:
- `worker_tests.exe faults`: Injects broken pipes, malformed worker replies, and early child termination.
- `worker_tests.exe recovery-timeout`: Simulates 5-second worker control timeout and verifies smoke recovery.
- **Pass Criteria:** All injected faults transition VM to `state: failed`, record exact failure stage, and allow subsequent VMs to run cleanly.

---

## Day 9 — Diagnostics, CLI & Policy Stress

**Objective:** Validate diagnostic stream integrity under high-throughput emission, test supervisor CLI robustness against malformed/adversarial inputs, and verify policy constraints.

### Subsystem Under Test
- Diagnostic emission (`src/diagnostics.cpp`): Mutex-protected JSON lines written to `stderr`, strictly bounded to 512 bytes per event.
- CLI parser (`src/main.cpp`): Tokenizer, line buffer management (4,096-byte limit), BOM stripping, unsigned integer parsing.
- Configuration policy engine (`src/config.cpp`).

### Test Battery

#### 9.1 Diagnostic Stream Flood & Schema Conformance
Spawns 8 concurrent VMs generating hundreds of rapid state-change events:
- Captures all `stderr` output lines.
- **Pass Criteria:** 100% of captured lines are strictly valid JSON (RFC 8259); line length $\le 512$ bytes; contains required fields: `event`, `vm`, `stage`, `outcome`, `message`.

#### 9.2 Adversarial CLI Grammar Fuzzing
Feeds malformed and hostile inputs to the CLI parser:
- Command lines exceeding 4,096 bytes.
- UTF-8 byte order mark (BOM) injected mid-stream.
- Unrecognized command tokens, missing arguments, extraneous arguments.
- Out-of-bounds RAM values (0, 32 KiB, 18446744073709551616).
- Negative deadline values, deadlines $> 60,000$ ms.
- Duplicate VM creation names.
- Attempting to start an unconfigured or non-existent VM.
- **Pass Criteria:** Supervisor rejects all invalid lines with error diagnostics; never crashes or segfaults; exits with code 1.

#### 9.3 Policy Engine Verification Loop
Executes `policy_tests.exe` for 50 iterations:
- Validates name length (1..32 chars), character set (alphanumeric, `_`, `.`, `-`), page alignment, and admission budgets.
- **Pass Criteria:** 50/50 runs pass with 35 assertions each (1,750 total assertions).

---

## Day 10 — Full-System 24-Hour Endurance Soak

**Objective:** The culmination of the stress series: a continuous 24-hour endurance test cycling across 1, 2, 4, and 8 VMs, injecting periodic faults and cancel drills, monitoring memory and handle drift, followed by post-soak regression testing.

### Subsystem Under Test
- Complete hypervisor stack under prolonged thermal and resource plateau conditions.
- Windows kernel handle and memory reclamation over time.
- Post-soak vCPU performance stability.

### Test Battery

#### 10.1 Multi-Workload Endurance Soak Loop
Executes [`tools/run-soak.ps1`](../tools/run-soak.ps1) (or [`tools/stress/day10-full-soak.ps1`](../tools/stress/day10-full-soak.ps1)):
- **Cycle Configuration:** In each cycle, runs lifecycle batches of 1, 2, 4, and 8 concurrent VMs using `smoke`, `memory`, `benchmark`, and `console-burst`.
- **Fault Drills:** Injects deadline timeouts (`loop` with 20 ms deadline) and host cancellation drills (`loop` stopped via host).
- **Plateau Resource Monitoring:** Retains 8 ready loop workers for 45-second plateau periods, recording private memory bytes and handle counts every 30 seconds.
- **Duration:** 1,440 minutes (24 hours). Quick validation mode executes 2 complete cycles.

#### 10.2 Soak Acceptance Evaluation
Analyzes telemetry via [`tools/analyze-soak.ps1`](../tools/analyze-soak.ps1) and [`tests/soak-acceptance.ps1`](../tests/soak-acceptance.ps1):
- **Pass Criteria (Release Contract Gate 4):**
  - **Zero crashes:** Zero unexpected terminations across all workloads.
  - **Zero orphan processes:** Every worker is terminated; verified with `Get-Process`.
  - **Memory Growth Gate:** Private bytes growth over the plateau $\le +8.0$ MiB.
  - **Handle Drift Gate:** Process handle count growth $\le +8$ handles.
  - **Drill Success:** All fault and cancel drills pass.

#### 10.3 Post-Soak Performance Regression Verification
Re-runs `hybrid_benchmark.exe --samples 30 --warmups 3` immediately following the 24-hour soak:
- **Pass Criteria:** All performance gates (1-VM and 8-VM CPU ratios, 8-VM batch wall time, console execution time) pass without statistically significant degradation ($< 10\%$ delta from Day 1 baseline).

---

## 10-Day Campaign Summary & Test Matrix

```mermaid
flowchart TD
    D1["Day 1: WHP Backend Baseline<br/>• API Fault Injection<br/>• 200 Partition Churn"] --> D2["Day 2: vCPU Execution Loop<br/>• 409,600 VM Exits Storm<br/>• CPU 100M-Step Recurrence"]
    D2 --> D3["Day 3: GPA Memory Mapping<br/>• 64 KiB–16 MiB Churn<br/>• 8-Worker Footprint <= 24 MiB<br/>• EPT Violation Traps"]
    D3 --> D4["Day 4: IPC & Wire Protocol<br/>• 30,000 Fuzz Mutations<br/>• 32 KiB Pipe Saturation<br/>• Frame Codec Loop"]
    D4 --> D5["Day 5: Worker Lifecycle<br/>• Job Object Containment<br/>• Supervisor Death Recovery<br/>• 160 VM Lifecycles"]
    D5 --> D6["Day 6: Concurrency Capacity<br/>• 8-VM Performance Gates<br/>• Overlapping CPU Loops<br/>• Noisy Neighbor Isolation"]
    D6 --> D7["Day 7: Console I/O Dispatch<br/>• 120 Console Bursts<br/>• 8-VM Parallel Fan-Out<br/>• 33 Negative Exit Cases"]
    D7 --> D8["Day 8: Fault & Recovery<br/>• Smoke Recovery<br/>• 6 Runbook Tabletop Drills<br/>• Worker Fault Matrix"]
    D8 --> D9["Day 9: Diagnostics & Policy<br/>• 512B JSON Flood Check<br/>• Adversarial CLI Fuzzing<br/>• 50 Policy Iterations"]
    D9 --> D10["Day 10: 24-Hour Soak<br/>• 1/2/4/8 VM Endurance<br/>• Drift <= 8 MiB / 8 Handles<br/>• Post-Soak Regression"]
```

| Day | Target Subsystem | Primary Executables & Tools | Workload Volume | Key Contract Gate |
|---|---|---|---|---|
| **1** | WHP Backend | `hardware_tests.exe`, `hybrid_vmm.exe` | 200 partition cycles | Zero handle/partition leaks |
| **2** | vCPU Loop | `hybrid_vmm.exe`, `hybrid_benchmark.exe` | 409,600 exits; 100M LCG | Console p95 $\le 40$ ms; CPU ratio $\le 3.0$ |
| **3** | Memory / GPA | `hybrid_vmm.exe`, `hardware_tests.exe` | 48 map cycles across 6 RAM tiers | 8 workers private bytes $\le 24.0$ MiB |
| **4** | IPC / Wire | `wire_fuzz.exe`, `wire_tests.exe`, `hybrid_vmm.exe` | 30,000 fuzz cases; 32 KiB pipe bursts | Zero frame drops or pipe deadlocks |
| **5** | Worker Lifecycle | `worker_launch_tests.exe`, `supervisor-death.ps1` | 160 VM lifecycles | Zero orphan workers within 5.0s |
| **6** | 8-VM Concurrency | `hybrid_benchmark.exe`, `hybrid_vmm.exe` | 30 samples at 8 VMs; noisy neighbor | 8-VM batch wall p95 $\le 250$ ms |
| **7** | Console I/O | `fuzz-guest-exits.ps1`, `hybrid_vmm.exe` | 120 bursts; 33 negative exit cases | 100% correct output; invalid port exits trapped |
| **8** | Fault Recovery | `recovery-smoke.ps1`, `recovery-drill.ps1`, `worker_tests.exe` | 6 tabletop drills; 3 fault scenarios | Return to smoke service $\le 10$ minutes |
| **9** | Diagnostics / CLI | `hybrid_vmm.exe`, `policy_tests.exe` | 19 adversarial CLI cases; 50 policy runs | 100% RFC 8259 valid JSON $\le 512$ bytes |
| **10** | Endurance Soak | `run-soak.ps1` / `day10-full-soak.ps1` | 24 hours continuous execution | Growth $\le +8$ MiB private / $\le +8$ handles |

---

## Evidence & Result Archiving

All stress-test evidence files are strictly directed to build output directories:
- Standard evidence root: `build\stress-evidence\day-N\`
- Raw standard output JSON lines: `<label>.stdout.jsonl`
- Diagnostic output: `<label>.stderr.txt`
- Benchmark samples CSV: `cpu-samples.csv`, `8vm-benchmark.csv`
- In accordance with repository standards, dated qualification evidence under `docs/results/` is never modified or overwritten by automated stress test scripts.
