---
name: host-hypervisor-bridge
description: >-
  Specify, audit, test, and harden inter-process communication (IPC), anonymous pipes,
  process-per-VM supervision, and Windows Job Object lifetime management in Atlas.
---

# Host-Hypervisor Bridge and IPC Architecture

Use this skill when developing, testing, or auditing communication protocols between the supervisor process and worker processes, process lifecycle ownership, and Windows job isolation.

## Supervisor-Worker Process Architecture

Atlas employs a process-per-VM design because a second live WHP partition mapping failed inside one host process on the reference host:
1. **Supervisor Process (`hybrid_vmm.exe`, or `hybrid_benchmark.exe` for measurement):**
   - `hybrid_vmm.exe` alone owns the local CLI/script command interface and the VM admission registry (at most 8 VM reservations, 128 MiB of configured RAM). `hybrid_benchmark.exe` creates `WorkerVm` instances directly, without the CLI or admission registry.
   - Launches each worker as `hybrid_vmm.exe --worker` from its own directory.
   - Enforces a 5-second bound on every control exchange, and fails a VM still running `deadline_ms` + 5 s after start.
2. **Worker Process (`hybrid_vmm.exe --worker`):**
   - Runs under the operator account (same token as the supervisor).
   - Owns exactly one `Vm` instance, one WHP partition, and one vCPU.
   - Communicates only via anonymous pipes on its standard input and output.
3. **Windows Job Objects & Lifetime Guarantees:**
   - Workers are created suspended and assigned to their own Job Object at creation via `PROC_THREAD_ATTRIBUTE_JOB_LIST`.
   - The job is configured with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`; the limit and job membership are verified before `ResumeThread`.
   - `PROC_THREAD_ATTRIBUTE_HANDLE_LIST` limits inheritance to the worker's three standard handles.
   - If the supervisor terminates (cleanly or abnormally), Windows terminates its workers.
4. **Wire Framing Protocol:**
   - Transport: anonymous pipes (65,536-byte buffers), one synchronous request/reply at a time.
   - Frame header (16 bytes, little-endian): magic `0x31505648`, protocol version 3, command (1–6), body length.
   - Maximum request body: **4,096 bytes**. Maximum reply body: **262,144 bytes (256 KiB)**.
   - Worker pipes carry binary frames only. JSON appears on the supervisor's own stdout (snapshots) and stderr (diagnostics).

## Key Source Files
- [src/wire.cpp](../../../src/wire.cpp): Frame, configuration and reply encoding and validation.
- [src/worker_transport.cpp](../../../src/worker_transport.cpp): Process launch, pipes, handle-inheritance restriction, job assignment, deadline-aware frame reads, termination.
- [src/worker_vm.cpp](../../../src/worker_vm.cpp): Supervisor-side exchange, reply validation and fail-closed handling.
- [src/worker_server.cpp](../../../src/worker_server.cpp): Worker-side command dispatch loop.
- [tests/worker_launch_tests.cpp](../../../tests/worker_launch_tests.cpp): `PROC_THREAD_ATTRIBUTE_JOB_LIST`, pre-resume verification and launch failure handling.
- [tests/supervisor-death.ps1](../../../tests/supervisor-death.ps1): Workers terminate when the supervisor is killed.
- [docs/wire-protocol.md](../../../docs/wire-protocol.md): Full message format and validation rules.

## Verification Procedures

1. **Verify Wire Frame Parsing and Validation:**
   ```powershell
   ctest --test-dir build -C Release -R '^(wire|wire_fuzz)$' --output-on-failure
   ```
2. **Verify Worker Launch and Lifetime Management:**
   ```powershell
   ctest --test-dir build -C Release -R '^(worker_launch|workers|worker_faults|worker_terminal_replies)$' --output-on-failure
   ```
3. **Verify Abrupt Supervisor Death and No-Orphan Guarantee:**
   ```powershell
   ctest --test-dir build -C Release -R '^supervisor_death$' --output-on-failure
   ```
