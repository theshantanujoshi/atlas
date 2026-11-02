---
name: host-hypervisor-bridge
description: >-
  Specify, audit, test, and harden inter-process communication (IPC), anonymous pipes,
  process-per-VM supervision, and Windows Job Object lifetime management in Atlas.
---

# Host-Hypervisor Bridge and IPC Architecture

Use this skill when developing, testing, or auditing communication protocols between the supervisor process and worker processes, process lifecycle ownership, and Windows job isolation.

## Supervisor-Worker Process Architecture

Atlas employs a process-per-VM design to prevent WHP multi-partition contention within a single host process:
1. **Supervisor Process (`hybrid_vmm.exe`):**
   - Owns the local CLI/script command interface and VM admission registry (at most 8 concurrent VMs).
   - Launches worker processes with internal `--worker` CLI flags.
   - Enforces 5-second control transaction deadlines on all IPC requests.
2. **Worker Process (`hybrid_vmm.exe --worker ...`):**
   - Runs in isolated user-mode process space under the operator account.
   - Owns exactly one `Vm` instance, one WHP partition, and one vCPU.
   - Communicates strictly via anonymous pipes (`stdin`/`stdout`).
3. **Windows Job Objects & Lifetime Guarantees:**
   - Worker processes are spawned assigned to individual Windows Job Objects via `PROC_THREAD_ATTRIBUTE_JOB_LIST` at creation.
   - Configured with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`.
   - If the supervisor terminates (cleanly or abnormally), Windows automatically terminates all child workers, eliminating orphan hypervisor processes.
4. **Wire Framing Protocol:**
   - Transport: Anonymous pipes with bounded synchronous I/O.
   - Frame Header: Magic bytes, protocol version (v3), payload length.
   - Maximum Request Size: **4,096 bytes**.
   - Maximum Reply Size: **262,144 bytes (256 KiB)**.
   - Bounded JSON snapshots on stdout; bounded structured JSON diagnostics on stderr.

## Key Source Files
- [src/wire.cpp](file:///D:/hypervisor/src/wire.cpp): Frame serialization, deserialization, length and version validation.
- [src/worker_transport.cpp](file:///D:/hypervisor/src/worker_transport.cpp): Process spawning, pipe creation, handle inheritance mitigation, job object attachment.
- [src/worker_server.cpp](file:///D:/hypervisor/src/worker_server.cpp): Worker-side command dispatch loop.
- [tests/worker_launch_tests.cpp](file:///D:/hypervisor/tests/worker_launch_tests.cpp): Unit tests for `PROC_THREAD_ATTRIBUTE_JOB_LIST` and process launch failure handling.
- [tests/supervisor-death.ps1](file:///D:/hypervisor/tests/supervisor-death.ps1): Validates zero worker orphan accumulation upon abrupt supervisor kill.

## Verification Procedures

1. **Verify Wire Frame Parsing and Validation:**
   ```powershell
   ctest --test-dir build -C Release -R '^(wire|wire_fuzz)$' --output-on-failure
   ```
2. **Verify Worker Launch and Lifetime Management:**
   ```powershell
   ctest --test-dir build -C Release -R '^(worker_launch|workers|worker_faults)$' --output-on-failure
   ```
3. **Verify Abrupt Supervisor Death and No-Orphan Guarantee:**
   ```powershell
   ctest --test-dir build -C Release -R '^supervisor_death$' --output-on-failure
   ```
