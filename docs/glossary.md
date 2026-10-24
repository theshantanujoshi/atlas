# Project glossary

These terms describe the approved architecture; they do not imply implementation
or verified runtime behavior. See [ADR 0001](adr/0001-whp.md) for layer ownership
and [the architecture](architecture-design.md) for proposed interfaces.

| Term | Meaning in this project |
|---|---|
| Hypervisor | Microsoft's existing privileged virtualization implementation beneath WHP |
| VMM | The project-owned user-mode virtual-machine monitor, responsible for lifecycle, memory policy and host-side device behavior |
| Hybrid boundary | The split between that existing privileged implementation and project-owned host OS management/services; no stacking of two independent hypervisors is implied |
| WHP | Windows Hypervisor Platform: the OS API through which the VMM configures and runs partitions |
| VM | A managed instance with a name, configuration, lifecycle state, partition resources and execution result |
| Partition | A WHP virtualization container, identified by an opaque handle; the design uses one per VM |
| vCPU | A virtual processor with guest register state; the initial scope has one per partition |
| Execution worker | The per-VM host thread that owns guest register changes and synchronous run/resume calls |
| Guest | Untrusted code and its architectural state within a partition; initial payloads are freestanding x86 programs |
| Payload | A built-in deterministic guest program with declared bytes, memory layout and expected result, rather than an arbitrary host file |
| Guest physical address (GPA) | An address in a partition's guest physical space; it is not a host pointer |
| Backing allocation | Host process memory explicitly mapped into one partition at a GPA range |
| Mapping permission | The allowed read/write/execute access on a GPA mapping; enforcement belongs to the underlying hypervisor |
| Guest virtual address | An address translated according to guest architectural state; initial guest paging is disabled |
| Entry | Transition into guest execution initiated through the WHP run interface |
| Exit | Return from the synchronous WHP run call with a reason and context, such as port I/O, memory access, halt or cancellation |
| Console device | The planned bounded host handler for scalar byte output on port 0xE9 |
| Host bridge | The WHP function ABI and its handles, inputs, outputs and error contracts |
| Normal completion | An expected terminal halt accompanied by the expected guest result/output; halt alone is insufficient |
| Cancellation | Host-requested interruption of a run call, followed by worker termination/join before resource cleanup; not guest power-off |
| Isolation scenario | A specific executed test of mapping/access separation with recorded results and limits |
| Trusted computing base | Windows, WHP, Microsoft's hypervisor, the VMM and the host operator for this prototype's stated assumptions |
| Baseline | Equivalent native work used for comparison, with workload counts, timing boundaries and code-generation differences disclosed |
| Preflight | An environment/API feasibility check; the existing probe creates no executing guest and is not the prototype acceptance test |
| Unsupported | A target cannot provide a required capability; it is a distinct outcome, not a passing hardware test |

WHP's own object and address terminology is documented in Microsoft's
[API overview](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform)
and [GPA mapping contract](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvmapgparange).
