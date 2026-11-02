---
name: hypervisor-security-review
description: >-
  Audit trust boundaries, privilege transitions, guest physical address (GPA) validation,
  input fuzzing, handle leakage, and denial-of-service attack surfaces in Atlas.
---

# Hypervisor Security Review and Hardening

Use this skill when auditing attack surfaces, evaluating privilege boundaries, triaging fuzzing results, verifying memory isolation, and reviewing hypervisor security guarantees. The current trust model is documented in [docs/security-model.md](../../../docs/security-model.md).

## Threat Model and Security Boundaries

1. **Host-Guest Boundary:**
   - Atlas runs only the built-in deterministic 16-bit real-mode programs in `src/payload.cpp`. Arbitrary guest code loading is not implemented and is excluded by the release contract.
   - Privilege separation: Atlas is an ordinary user-mode process. The Windows hypervisor runs the guest in hardware virtualization non-root mode and enforces second-level address translation; Atlas configures it only through the WHP API.
   - Trust assumption: guest execution is treated as untrusted. Every unexpected exit fails the run; Atlas relies on the hypervisor, not its own code, to keep guest accesses inside the mapped pages.
2. **IPC Attack Surface:**
   - Binary wire frames (no JSON on the worker pipes): magic `0x31505648`, protocol version 3, command 1–6, length-checked text fields, no trailing bytes, request bodies ≤ 4,096 bytes and reply bodies ≤ 262,144 bytes.
   - The supervisor also validates reply semantics (state continuations, terminal-result invariants, exact match of a successful halt). Any violation, timeout or worker exit marks the VM `failed` and terminates the worker; it never produces a success result.
3. **Handle Inheritance & Host Leakage:**
   - `STARTUPINFOEX` with `PROC_THREAD_ATTRIBUTE_HANDLE_LIST` restricts inheritance to the worker's standard input, output and error. The job handle and the supervisor's pipe ends are not inherited.
   - Each worker runs in its own job with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. The job controls lifetime only; the worker has the operator's full token.
4. **Memory Isolation:**
   - Each VM has its own worker process, partition and backing allocation; the hypervisor maintains separate second-level translation per partition.
   - Tested, not proven: concurrent VMs writing GPA `0x2000` keep distinct data (`whp_isolation`, `workers`). Atlas makes no claim about hypervisor defects or side channels.

## Key Source Files
- [src/wire.cpp](../../../src/wire.cpp): Frame validation and length and integer bounds.
- [src/worker_vm.cpp](../../../src/worker_vm.cpp): Supervisor-side reply validation and fail-closed handling.
- [src/backend.cpp](../../../src/backend.cpp): GPA mapping permissions and exit dispatch.
- [src/config.cpp](../../../src/config.cpp): Name, payload, RAM, deadline and admission validation.
- [tests/wire_fuzz.cpp](../../../tests/wire_fuzz.cpp): Deterministic wire mutation campaign.
- [tools/fuzz-guest-exits.ps1](../../../tools/fuzz-guest-exits.ps1): Negative guest payload campaign.

## Security Audit Checklist

1. **Input Validation:**
   - [ ] Are all buffer lengths checked before copying?
   - [ ] Are integer bounds validated against overflow before memory allocation?
   - [ ] Are VM names restricted to 1–32 characters of letters, digits, `_`, `.` and `-`, starting with a letter or digit?
2. **Resource Exhaustion:**
   - [ ] Is guest execution bounded by `deadline_ms` (1–60,000 ms) and the supervisor's execution bound?
   - [ ] Is port `0xE9` console output capped at 65,536 bytes per run?
   - [ ] Is admission capped at 8 VM reservations and 128 MiB of configured RAM?
3. **Failure State Invariance:**
   - [ ] Does a failed guest run always produce `outcome: failed` and `state: failed`?
   - [ ] Do host diagnostics on stderr exclude guest output?

## Verification Procedures

1. **Run Parser and Wire Fuzzing:**
   ```powershell
   ctest --test-dir build -C Release -R '^(wire|wire_fuzz)$' --output-on-failure
   ```
2. **Run Negative Guest Payload Campaign (writes to a new directory):**
   ```powershell
   pwsh -NoProfile -File tools/fuzz-guest-exits.ps1 -Executable build/Release/hybrid_vmm.exe -OutputDirectory build/guest-exit-fuzz
   ```
3. **Verify Cross-VM Memory Isolation:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_isolation$' --output-on-failure
   ```
