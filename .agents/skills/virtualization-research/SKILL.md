---
name: virtualization-research
description: >-
  Investigate processor virtualization extensions (Intel VT-x, AMD-V),
  the Windows Hypervisor Platform (WHP) API (WinHvPlatform.h, WinHvEmulation.h),
  and host OS virtualization capabilities before making hypervisor design decisions.
---

# Virtualization Research and Platform Capability Verification

Use this skill to research, probe, and verify low-level CPU virtualization features, hypervisor capabilities, and Windows Hypervisor Platform (WHP) interfaces before designing or modifying hypervisor components.

## Key Technical References

1. **Windows Hypervisor Platform (WHP):**
   - Header: `<WinHvPlatform.h>` and `<WinHvEmulation.h>` in the Windows SDK (10.0.26100.0+).
   - Library: `WinHvPlatform.lib`.
   - Primary APIs: `WHvGetCapability`, `WHvCreatePartition`, `WHvSetPartitionProperty`, `WHvSetupPartition`, `WHvDeletePartition`.
2. **Processor Manuals:**
   - Intel 64 and IA-32 Architectures Software Developer's Manual (Volume 3C: System Programming Guide, Part 3 - VMX).
   - AMD64 Architecture Programmer's Manual (Volume 2: System Programming - SVM).
3. **Atlas Implementation Seams:**
   - [include/backend.hpp](file:///D:/hypervisor/include/backend.hpp): Defines `WhpApi` seam interface.
   - [src/backend.cpp](file:///D:/hypervisor/src/backend.cpp): Real WHP implementation and mockable API dispatch.
   - [tools/probe-whp.ps1](file:///D:/hypervisor/tools/probe-whp.ps1): Scripted host capability and partition probe.

## Investigation Procedures

### 1. Host Capability and Hypervisor Probing
Always verify whether the hypervisor is present and functional before attempting partition creation:
```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
```
- Inspect returned capability values:
  - `WHvCapabilityCodeHypervisorPresent`
  - `WHvCapabilityCodeExtendedVmExits`
  - `WHvCapabilityCodeExceptionExitBitmap`

### 2. Validating Platform Constraints
When researching architectural decisions:
- **Processor count per partition:** Atlas supports exactly 1 vCPU per partition. Multi-vCPU requires APIC virtualization and inter-processor interrupt routing, which are out of scope.
- **Nested virtualization vs. Bare Metal:** Confirm whether the host is running on physical hardware or nested inside a Hyper-V parent. Query `Win32_ComputerSystem` or `WHvGetCapability`.
- **WHP Feature Enablement:** Confirm `HypervisorPlatform` is enabled via Windows optional features (`Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform`).

### 3. Exit Code Mapping Verification
When investigating new exit reasons or unexpected guest halts:
- Check `WHV_RUN_VP_EXIT_REASON` enum in `WinHvPlatform.h`.
- Verify Atlas's handling of `WHvRunVpExitReasonX64Halt`, `WHvRunVpExitReasonX64IoPortAccess`, `WHvRunVpExitReasonMemoryAccess`, `WHvRunVpExitReasonCanceled`, and `WHvRunVpExitReasonUnrecoverableException`.
- Never convert an unhandled exit code into a silent success state.
