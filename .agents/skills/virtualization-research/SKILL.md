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
   - Header: `<WinHvPlatform.h>` in the Windows SDK (10.0.26100.0 is the recorded toolchain). Atlas does not use the `<WinHvEmulation.h>` instruction emulator.
   - Library: `WinHvPlatform.lib`.
   - APIs used by Atlas: `WHvGetCapability`, `WHvCreatePartition`, `WHvSetPartitionProperty`, `WHvSetupPartition`, `WHvCreateVirtualProcessor`, `WHvMapGpaRange`, `WHvUnmapGpaRange`, `WHvSetVirtualProcessorRegisters`, `WHvGetVirtualProcessorRegisters`, `WHvRunVirtualProcessor`, `WHvCancelRunVirtualProcessor`, `WHvDeleteVirtualProcessor`, `WHvDeletePartition`.
2. **Processor Manuals:**
   - Intel 64 and IA-32 Architectures Software Developer's Manual (Volume 3C: System Programming Guide, Part 3 - VMX).
   - AMD64 Architecture Programmer's Manual (Volume 2: System Programming - SVM).
3. **Atlas Implementation Seams:**
   - [include/hybrid/backend.hpp](../../../include/hybrid/backend.hpp): Defines the injectable `WhpApi` table.
   - [src/backend.cpp](../../../src/backend.cpp): Real WHP implementation.
   - [tools/probe-whp.ps1](../../../tools/probe-whp.ps1): Scripted host capability and partition probe.

## Investigation Procedures

### 1. Host Capability and Hypervisor Probing
Always verify whether the hypervisor is present and functional before attempting partition creation:
```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
```
- The probe queries only `WHvCapabilityCodeHypervisorPresent` and then, with `-ProbePartition`, creates and deletes an empty partition and vCPU. It executes no guest.
- Other capabilities (for example extended VM exits or exception exit bitmaps) are not queried by Atlas; query them separately if a design depends on them.

### 2. Validating Platform Constraints
When researching architectural decisions:
- **Processor count per partition:** Atlas supports exactly 1 vCPU per partition. Multi-vCPU would require interrupt-controller virtualization and inter-processor interrupt handling, which are out of scope.
- **One partition per process:** a second live partition mapping in one process failed on the reference host (`0xc0370008`); Atlas therefore uses one worker process per VM. See [docs/architecture-process-amendment.md](../../../docs/architecture-process-amendment.md).
- **Nested virtualization vs. bare metal:** Atlas does not determine this; record it as unknown unless established separately.
- **WHP feature enablement:** Confirm `HypervisorPlatform` is enabled (for example `Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform` from an elevated session, or `Win32_OptionalFeature`). Do not infer readiness from the WMI SLAT flag.

### 3. Exit Code Mapping Verification
When investigating new exit reasons or unexpected guest halts:
- Check the `WHV_RUN_VP_EXIT_REASON` enum in `WinHvPlatformDefs.h`.
- Atlas handles `WHvRunVpExitReasonX64Halt`, `WHvRunVpExitReasonX64IoPortAccess`, `WHvRunVpExitReasonMemoryAccess` and `WHvRunVpExitReasonCanceled`. Every other reason, including `WHvRunVpExitReasonUnrecoverableException`, fails the run as `Unsupported guest exit`, except while a host stop is pending, when the run is recorded as `canceled`. Halt, I/O and memory exits are classified first, so they keep the guest's own result even when a stop races them.
- Never convert an unhandled exit code into a silent success state.
