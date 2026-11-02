---
name: device-and-io-virtualization
description: >-
  Define, audit, and test virtual device models, I/O dispatch paths, port interception,
  and console buffering under the Windows Hypervisor Platform.
---

# Virtual Device and I/O Virtualization

Use this skill when implementing, auditing, or debugging I/O port interception, virtual device emulation, output buffering, and defensive I/O handling.

## Atlas I/O Architecture

Atlas implements a bounded, minimal device model with no legacy PC hardware emulation (no PIC, PIT, UART, IDE, or floppy devices):

1. **Port `0xE9` (Debug Console):**
   - The x86 instruction `OUT 0xE9, AL` triggers `WHvRunVpExitReasonX64IoPortAccess`.
   - `Backend::run` accepts the access only if all of these hold:
     - `PortNumber == 0xE9`;
     - `AccessInfo.IsWrite` is set (`IN AL, 0xE9` is rejected);
     - `AccessInfo.AccessSize == 1` (`OUT DX, AX` and wider forms are rejected);
     - neither `StringOp` nor `RepPrefix` is set (`OUTSB` and `REP OUTSB` are rejected);
     - `VpContext.InstructionLength` is non-zero and the guest is in real mode (CR0.PE clear).
   - The emitted character is the low byte of `Rax` (`AL`).
2. **Output Limits:**
   - Console output is limited to **65,536 bytes (64 KiB)** per run. A guest may write 65,536 bytes; its next `OUT` fails the run with `Guest output or exit quota exceeded` instead of dropping bytes and continuing.
   - The code also has a 100,000 handled-exit ceiling, but every exit that continues a run is a one-byte `OUT`, so the output cap is always reached first.
3. **Instruction Advancement:**
   - After an accepted access, `Rip` is advanced by `VpContext.InstructionLength` (wrapping at 16 bits) before re-entering the guest.
4. **Rejected I/O:**
   - Any rejected access fails the run with `Unsupported guest port I/O` (or `Unsupported I/O instruction state`), setting `failure_stage: run`.

## Key Source Files
- [src/backend.cpp](../../../src/backend.cpp): The I/O branch of `Backend::run`.
- [include/hybrid/backend.hpp](../../../include/hybrid/backend.hpp): `RunResult` (`output`, `exits`, timings).
- [src/payload.cpp](../../../src/payload.cpp): `io-*` fault fixtures and the `console-burst` workload.
- [tests/hardware_tests.cpp](../../../tests/hardware_tests.cpp): Valid port `0xE9` output, rejected I/O forms, and the exact 64 KiB cap.

## Verification Procedures

1. **Verify Scalar Port 0xE9 I/O:**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_smoke|whp_io)$' --output-on-failure
   ```
2. **Verify Negative I/O Trapping and the 64 KiB Output Cap:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_io$' --output-on-failure
   ```
3. **Verify the Console Workload End to End:**
   ```powershell
   ctest --test-dir build -C Release -R '^benchmark_schema$' --output-on-failure
   ```
