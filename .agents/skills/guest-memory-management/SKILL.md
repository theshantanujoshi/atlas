---
name: guest-memory-management
description: >-
  Manage and audit guest physical address (GPA) mapping, host virtual address (HVA) backing,
  page alignment, permissions (read/write/execute), isolation boundaries, and memory cleanup in WHP.
---

# Guest Memory Management and Address Translation

Use this skill when designing, inspecting, modifying, or testing guest physical address (GPA) layouts, page allocations, memory protection flags, and mapping lifecycle under the Windows Hypervisor Platform.

## Atlas Memory Model

Atlas maps guest physical memory in page-aligned 4 KiB chunks using `WHvMapGpaRange`:

| Segment | GPA Range | Host Protection | Guest Purpose |
|:---|:---|:---|:---|
| **Code** | `0x1000`–`0x1FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagExecute` | Built-in program instructions |
| **Data** | `0x2000`–`0x2FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagWrite` | Read/write scratch space |
| **Stack** | `0x3000`–`0x3FFF` | `WHvMapGpaRangeFlagRead` \| `WHvMapGpaRangeFlagWrite` | Stack memory (`Rsp = 0x3FF0`) |

### Constraints & Security Guarantees
1. **Unmapped Addresses:** All GPAs outside `0x1000`–`0x3FFF` are unmapped. An access to any unmapped GPA triggers `WHvRunVpExitReasonMemoryAccess` and transitions the VM to `failed` state with `failure_stage: run`.
2. **Execution Protection:** Code memory is read-only and executable; writing to `0x1000`–`0x1FFF` triggers a memory access fault.
3. **Host Virtual Address Backing:** Backing memory is allocated via `VirtualAlloc(nullptr, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE)` on the host.
4. **Clean Unmapping & Teardown:**
   - Call `WHvUnmapGpaRange` for all mapped ranges before deleting the WHP partition.
   - Deallocate backing host pages with `VirtualFree(..., 0, MEM_RELEASE)` with retry logic for pending WHP references.

## Key Source Files
- [src/backend.cpp](file:///D:/hypervisor/src/backend.cpp): `Backend::allocate_memory()`, `Backend::map_guest_memory()`, `Backend::unmap_guest_memory()`.
- [include/backend.hpp](file:///D:/hypervisor/include/backend.hpp): Memory configuration structures.
- [tests/hardware_tests.cpp](file:///D:/hypervisor/tests/hardware_tests.cpp): Exercises real WHP mapping, unmapped access faults, and cross-VM isolation.

## Verification Procedures

1. **Verify Mapping and Unmapping:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_lifecycle$' --output-on-failure
   ```
2. **Verify Memory Faults on Unmapped GPA Access:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_io$' --output-on-failure
   ```
3. **Verify Cross-VM Memory Isolation:**
   ```powershell
   ctest --test-dir build -C Release -R '^whp_isolation$' --output-on-failure
   ```
