---
name: vcpu-lifecycle
description: >-
  Define, inspect, test, and debug virtual CPU (vCPU) creation, initial register state,
  execution entry/exit loops, scheduling, deadlines, and termination on the Windows Hypervisor Platform.
---

# vCPU Lifecycle Management and Execution Control

Use this skill when implementing, reviewing, or debugging virtual processor creation, register configuration, VM-exit dispatching, execution deadlines, and processor destruction.

## vCPU Lifecycle Architecture

In Atlas, each virtual machine (`Vm`) maps directly to one worker process and one vCPU:
1. **Creation:** `WHvCreateVirtualProcessor(partition, 0, 0)` initializes vCPU 0.
2. **Initial State:** 16-bit real-mode style execution in segmented 64-bit mode. Registers set via `WHvSetVirtualProcessorRegisters`:
   - `Rip = 0x1000` (code entry point)
   - `Rsp = 0x3FF0` (stack pointer inside the 4 KiB stack page at `0x3000`)
   - `Rflags = 0x0002` (reserved bit set)
   - `Cs, Ds, Es, Ss` base and limit registers configured with flat 4 KiB segment permissions.
3. **Execution Loop:** Synchronous execution via `WHvRunVirtualProcessor(partition, 0, &exitContext, sizeof(exitContext))`:
   - Checks host stop flag and elapsed execution time against the VM's `deadline_ms`.
   - Handles exit context:
     - `WHvRunVpExitReasonX64Halt`: Guest executed `HLT`. Inspect `Rax` for guest exit status.
     - `WHvRunVpExitReasonX64IoPortAccess`: Handle port `0xE9` scalar byte output; advance `Rip` by `exitContext.VpContext.InstructionLength`.
     - `WHvRunVpExitReasonCanceled`: Host signaled cancellation via `WHvCancelRunVirtualProcessor`.
     - `WHvRunVpExitReasonMemoryAccess`: Unmapped GPA fault or permission violation.
4. **Teardown:** `WHvDeleteVirtualProcessor(partition, 0)` destroys the virtual processor before partition destruction.

## Key Source Files
- [src/backend.cpp](file:///D:/hypervisor/src/backend.cpp): `Backend::create_vcpu()`, `Backend::setup_initial_registers()`, `Backend::run()`, `Backend::cancel_run()`.
- [src/vm.cpp](file:///D:/hypervisor/src/vm.cpp): Manages VM state transitions (`created` -> `ready` -> `running` -> `stopped` / `failed`).
- [tests/hardware_tests.cpp](file:///D:/hypervisor/tests/hardware_tests.cpp): Exercises real WHP vCPU lifecycle and exits.

## Operational Verification Procedures

1. **Verify vCPU Creation and Teardown:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_lifecycle$' --output-on-failure
   ```
2. **Verify Guest Exits and HLT Outcomes:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_smoke$' --output-on-failure
   ```
3. **Verify Deadline Expiry and Cancellation:**
   ```powershell
   ctest --test-dir build -C Release -R '^worker_faults$' --output-on-failure
   ```
