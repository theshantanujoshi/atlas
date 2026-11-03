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
1. **Creation:** `WHvCreateVirtualProcessor(partition, 0, 0)` creates vCPU 0 after `WHvSetPartitionProperty(ProcessorCount = 1)` and `WHvSetupPartition`.
2. **Initial State:** 16-bit real mode (CR0 = `0x10`, so protection and paging are disabled; EFER = 0). `Backend::load` sets registers with `WHvSetVirtualProcessorRegisters`:
   - General-purpose registers 0, except `Rsp = 0x3FFE` (inside the stack page at `0x3000`)
   - `Rip = 0x1000` (code entry point)
   - `Rflags = 0x0002` (reserved bit set, interrupts disabled)
   - All segment registers: base 0, selector 0, limit `0xFFFF`; attributes `0x9B` (CS), `0x93` (data/stack), `0x82` (LDTR), `0x8B` (TR). IDTR limit `0x3FF`, GDTR limit `0xFFFF`.
3. **Execution Loop:** `Backend::run` calls `WHvRunVirtualProcessor` synchronously while no host stop is requested. The deadline is not checked in this loop: a watchdog thread in `Vm` enforces `deadline_ms` by calling `WHvCancelRunVirtualProcessor` repeatedly. Exits are classified by reason first:
   - `WHvRunVpExitReasonX64Halt`: guest executed `HLT`; success only if `Rax` and the console output match the payload's expectation.
   - `WHvRunVpExitReasonX64IoPortAccess`: single-byte `OUT` to port `0xE9`; append the byte and advance `Rip` by `VpContext.InstructionLength` (16-bit wrap). Any other I/O form fails the run.
   - `WHvRunVpExitReasonMemoryAccess`: unmapped GPA or permission violation; fails the run with the GPA and access type.
   - `WHvRunVpExitReasonCanceled`: host cancellation (stop or deadline).
   - Any other exit fails the run (`Unsupported guest exit`), or counts as cancellation if a host stop is pending.
4. **Teardown:** `Backend::close` deletes vCPU 0 with `WHvDeleteVirtualProcessor`, then unmaps the GPA ranges and deletes the partition.

## Key Source Files
- [src/backend.cpp](../../../src/backend.cpp): `Backend::Backend` (partition and vCPU creation), `Backend::load` (initial registers), `Backend::run` (exit loop), `Backend::cancel`, `Backend::close`.
- [src/vm.cpp](../../../src/vm.cpp): VM states (`created`, `ready`, `running`, `stopping`, `stopped`, `failed`), the run thread and the deadline watchdog.
- [tests/hardware_tests.cpp](../../../tests/hardware_tests.cpp): Exercises real WHP vCPU lifecycle and exits.
- [ARCHITECTURE.md](../../../ARCHITECTURE.md): Lifecycle, run loop and cancellation design.

## Operational Verification Procedures

1. **Verify vCPU Creation and Teardown:**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_setup|whp_lifecycle)$' --output-on-failure
   ```
2. **Verify Guest Exits and HLT Outcomes:**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_smoke|whp_io)$' --output-on-failure
   ```
3. **Verify Deadline Expiry and Cancellation:**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_lifecycle|workers)$' --output-on-failure
   ```
