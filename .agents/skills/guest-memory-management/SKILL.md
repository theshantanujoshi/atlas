---
name: guest-memory-management
description: >-
  Manage and audit guest physical address (GPA) mapping, host virtual address (HVA) backing,
  page alignment, permissions (read/write/execute), isolation boundaries, and memory cleanup in WHP.
---

# Guest Memory Management and Address Translation

Use this skill when designing, inspecting, modifying, or testing guest physical address (GPA) layouts, page allocations, memory protection flags, and mapping lifecycle under the Windows Hypervisor Platform.

## Atlas Memory Model

Atlas maps guest physical memory in page-aligned 4 KiB chunks using `WHvMapGpaRange`. The host backing for a GPA is the allocation base plus the same offset:

| Segment | GPA Range | Map Flags | Guest Purpose |
|:---|:---|:---|:---|
| **Code** | `0x1000`–`0x1FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagExecute` | Built-in program instructions (at most 4,096 bytes) |
| **Data** | `0x2000`–`0x2FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagWrite` | Seed and final data word at `0x2000` |
| **Stack** | `0x3000`–`0x3FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagWrite` | Stack memory (`Rsp = 0x3FFE`) |

### Constraints & Security Properties
1. **Unmapped Addresses:** All GPAs outside `0x1000`–`0x3FFF` are unmapped, even though the whole configured RAM size (64 KiB–16 MiB, page-aligned) is committed on the host. An access to an unmapped GPA causes `WHvRunVpExitReasonMemoryAccess`; the VM becomes `failed` with `failure_stage: run`.
2. **Execution Protection:** Code memory is read and execute only; a write to `0x1000`–`0x1FFF` causes a memory-access exit. Data and stack pages are not executable.
3. **Host Backing:** One `VirtualAlloc(nullptr, ram_bytes, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE)` allocation per VM, inside that VM's worker process. `Backend::load` zeroes it before each run.
4. **Clean Unmapping & Teardown (`Backend::close`):**
   - Delete the vCPU, call `WHvUnmapGpaRange` for every mapped range in reverse order, then delete the partition.
   - Release the backing with `VirtualFree(..., 0, MEM_RELEASE)` only after the partition was deleted. If partition deletion fails, the memory is kept so a surviving partition can never reference freed memory; a later `close` retries.

## Key Source Files
- [src/backend.cpp](../../../src/backend.cpp): `Backend::Backend` (allocation and mapping), `Backend::load`, `Backend::read_u32`/`write_u32`, `Backend::Impl::close` (unmapping and release).
- [include/hybrid/backend.hpp](../../../include/hybrid/backend.hpp): `Backend` and the injectable `WhpApi` table.
- [include/hybrid/config.hpp](../../../include/hybrid/config.hpp): `validate_config` (RAM size) and `validate_range` (GPA range checks).
- [tests/hardware_tests.cpp](../../../tests/hardware_tests.cpp): Real WHP mapping, unmapped and permission faults, and cross-VM isolation.

## Verification Procedures

1. **Verify Mapping, Unmapping and Cleanup Failure Paths:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_setup$' --output-on-failure
   ```
2. **Verify Memory Faults and Permissions:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_isolation$' --output-on-failure
   ```
3. **Verify Cross-VM Memory Isolation (distinct data at identical GPAs):**
   ```powershell
   ctest --test-dir build -C Release -R '^(whp_isolation|workers)$' --output-on-failure
   ```
