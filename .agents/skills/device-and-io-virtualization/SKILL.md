---
name: device-and-io-virtualization
description: >-
  Define, audit, and test virtual device models, I/O dispatch paths, port interception,
  and console buffering under the Windows Hypervisor Platform.
---

# Virtual Device and I/O Virtualization

Use this skill when implementing, auditing, or debugging I/O port interception, virtual device emulation, output buffering, and defensive I/O handling.

## Atlas I/O Architecture

Atlas implements a bounded, minimal device model with zero legacy PC emulated hardware (no PIC, PIT, UART, IDE, or floppy devices):

1. **Port `0xE9` (Debug Console):**
   - The x86 instruction `OUT 0xE9, AL` triggers `WHvRunVpExitReasonX64IoPortAccess`.
   - The exit context provides:
     - `PortNumber`: Verified to equal `0xE9`.
     - `AccessSize`: Must be 1 byte (`sizeof(uint8_t)`). Multi-byte I/O (`OUT DX, AX`) is rejected as an invalid device access.
     - `IsWrite`: Must be `TRUE`. Reading port `0xE9` (`IN AL, 0xE9`) is rejected.
     - `Rax`: Lowest byte (`AL`) extracted as the emitted character.
2. **Buffer Limits and Denial of Service (DoS) Prevention:**
   - Console output is buffered in memory up to a hard cap of **65,536 bytes (64 KiB)** per VM run.
   - If a guest emits more than 65,536 bytes, the I/O handler truncates or halts further output to prevent host memory exhaustion.
3. **Instruction Advancement:**
   - After handling the I/O access, the vCPU instruction pointer `Rip` must be advanced by `exitContext.VpContext.InstructionLength` before re-entering the guest.
4. **Invalid Port Handling:**
   - Any I/O access to a port other than `0xE9` causes the run loop to terminate with an unhandled I/O fault, setting `failure_stage: run`.

## Key Source Files
- [src/backend.cpp](file:///D:/hypervisor/src/backend.cpp): `Backend::handle_io_port_access()`, I/O dispatch loop.
- [include/backend.hpp](file:///D:/hypervisor/include/backend.hpp): `BackendOutput` structure and port constants.
- [tests/hardware_tests.cpp](file:///D:/hypervisor/tests/hardware_tests.cpp): Validates valid port `0xE9` scalar emission, multi-byte rejection, and invalid port trapping.

## Verification Procedures

1. **Verify Scalar Port 0xE9 I/O:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_io$' --output-on-failure
   ```
2. **Verify Negative I/O Trapping (Invalid Port, Read Direction, Multi-Byte):**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_io|worker_faults)$' --output-on-failure
   ```
3. **Verify Console Burst and Output Buffer Capping:**
   ```powershell
   ctest --test-dir build -C Release -R '^benchmark_acceptance$' --output-on-failure
   ```
