---
name: hypervisor-security-review
description: >-
  Audit trust boundaries, privilege transitions, guest physical address (GPA) validation,
  input fuzzing, handle leakage, and denial-of-service attack surfaces in Atlas.
---

# Hypervisor Security Review and Hardening

Use this skill when auditing attack surfaces, evaluating privilege boundaries, triaging fuzzing results, verifying memory isolation, and reviewing hypervisor security guarantees.

## Threat Model and Security Boundaries

1. **Host-Guest Boundary:**
   - The hypervisor runs built-in deterministic 16-bit real-mode x86 code. Arbitrary third-party guest code loading is excluded by the release contract.
   - Privilege separation: Host runs at CPL 0 / VMX root operation (via Windows Hypervisor); guest runs in VMX non-root operation (Ring 3 or Ring 0 segmented mode constrained by WHP EPT/NPT).
   - Trust Assumption: Guest execution must be treated as untrusted. Malicious guest code must never escape to the worker process or host OS.
2. **IPC Attack Surface:**
   - Anonymous pipe parser: Wire frames must strictly adhere to protocol version 3 and length bounds (≤ 4 KiB requests, ≤ 256 KiB replies).
   - JSON parsing: Validated for depth and string size limits; malformed JSON must result in immediate command rejection with explicit error snapshots, never crashes.
3. **Handle Inheritance & Host Leakage:**
   - `STARTUPINFOEX` with explicit handle inherit lists prevents worker processes from inheriting unrelated host handles (file descriptors, sockets, job handles).
   - Worker processes run in separate processes owned by job objects; closing the job terminates the worker.
4. **Memory Isolation:**
   - Each VM partition has its own isolated EPT/NPT translation table created by WHP.
   - Cross-VM memory access is impossible: writes by VM A to GPA `0x2000` must never alter VM B's memory at GPA `0x2000`.

## Key Source Files
- [src/wire.cpp](file:///D:/hypervisor/src/wire.cpp): Frame validation, integer overflow protections.
- [src/backend.cpp](file:///D:/hypervisor/src/backend.cpp): GPA bounds checking, exit dispatch validation.
- [tests/wire_fuzz.cpp](file:///D:/hypervisor/tests/wire_fuzz.cpp): Fuzzing harness for wire frame validation.
- [tools/fuzz-guest-exits.ps1](file:///D:/hypervisor/tools/fuzz-guest-exits.ps1): Automated adversarial guest mutations harness.

## Security Audit Checklist

1. **Input Validation:**
   - [ ] Are all buffer lengths checked before copying?
   - [ ] Are integer bounds validated against overflow before memory allocation?
   - [ ] Are VM names restricted to alphanumeric strings (≤ 32 characters)?
2. **Resource Exhaustion:**
   - [ ] Is guest execution bounded by strict `deadline_ms`?
   - [ ] Is port `0xE9` console output capped at 65,536 bytes?
   - [ ] Is total concurrent VM allocation capped at 8 reservations?
3. **Failure State Invariance:**
   - [ ] Does a failed guest run always produce `outcome: failed` or `state: failed`?
   - [ ] Are failure diagnostics sanitized so guest memory is not leaked onto host stderr?

## Verification Procedures

1. **Run Parser and Wire Fuzzing:**
   ```powershell
   ctest --test-dir build -C Release -R '^wire_fuzz$' --output-on-failure
   ```
2. **Run Negative Guest Mutation Campaign:**
   ```powershell
   pwsh -NoProfile -File tools/fuzz-guest-exits.ps1 -Executable build/Release/hybrid_vmm.exe
   ```
3. **Verify Cross-VM Memory Isolation:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_isolation$' --output-on-failure
   ```
