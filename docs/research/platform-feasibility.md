# Platform feasibility research

> **Status note (added 2026-11-03).** Historical research note. The platform decision is recorded in [ADR 0001](../adr/0001-whp.md); the one-partition-per-process constraint found later is recorded in the [process amendment](../architecture-process-amendment.md) and [ADR 0002](../adr/0002-worker-processes.md).

Research date: 2026-10-24. Status: provisional recommendation for architecture review; no implementation or local guest execution has been verified.

## Question and scope

Which platform can demonstrate the hybrid boundary in `problem_statement.md`: hardware-assisted guest execution and isolation combined with host OS management and device services?

The main unresolved requirement is ownership of the privileged layer. Building a user-mode virtual-machine monitor (VMM) on an existing hypervisor demonstrates that boundary, but does not constitute implementing a new bare-metal hypervisor. If original privileged virtualization code is required by the project assessment, the first two options below cannot alone satisfy it. This decision needs explicit review before implementation.

## Alternatives

| Approach | Project-owned work | Existing platform responsibilities | Assessment |
|---|---|---|---|
| Windows Hypervisor Platform (WHP) | Host VMM, configuration, lifecycle, guest payloads, exit handling, basic virtual devices, tests and measurements | Windows hypervisor and its scheduling, hardware virtualization and partition machinery | Recommended provisionally for the current Windows workspace. Hypervisor presence was reported locally; partition setup and guest execution remain unverified. |
| Linux KVM | Host VMM and test payloads using the KVM userspace ABI | Linux KVM and the host kernel | Strong alternative when a Linux target with usable `/dev/kvm` is available. Requires selecting a different runtime platform. |
| Custom privileged hypervisor | Hardware initialization, guest state, entry/exit, memory translation, interrupts, host bridge and management | Only the selected boot/host environment and hardware | Appropriate if original privileged code is mandatory. Needs a dedicated hardware-specific design and recovery/testing environment. |

These assessments are engineering judgments based on the interfaces below, not measured implementation results.

## WHP findings

Microsoft classifies Hyper-V as Type-1. WHP exposes C APIs to a third-party virtualization stack. Consequently, a project VMM using WHP can combine a pre-existing Type-1 layer with host-side services; it must identify that reuse clearly. [Hyper-V overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/overview?pivots=windows), [WHP API overview](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform).

WHP exposes partition creation, configuration, setup and deletion; the Windows SDK supplies its headers. Guest physical memory is backed by allocations in the VMM process. The hypervisor supplies the vCPU scheduler. These interfaces leave lifecycle policy and device behavior to the project VMM. [WHP API overview](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/hypervisor-platform).

`WHvMapGpaRange` maps page-aligned process memory into a partition's guest physical address space with read, write and execute access flags. Mapping overlapping GPA pages replaces their previous mappings. The proposed VMM should reject accidental overlap and arithmetic overflow before calling the API. The documented x64 API floor is Windows 10 version 1803; that alone does not establish local hardware or feature readiness. [WHvMapGpaRange](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvmapgparange).

`WHvSetVirtualProcessorRegisters` initializes specified guest registers. A minimal x86 guest needs a deliberately consistent execution mode, segment state, instruction pointer and flags; the API does not turn an arbitrary byte buffer into a bootable guest. [WHvSetVirtualProcessorRegisters](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvsetvirtualprocessorregisters).

`WHvRunVirtualProcessor` executes guest code synchronously and returns an exit context. Documented x64 reasons include port I/O, memory access, halt, invalid state and unrecoverable exceptions. A host loop must interpret these reasons and either handle the event, resume, or report failure. [WHvRunVirtualProcessor](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvrunvirtualprocessor).

`WHvCancelRunVirtualProcessor` permits another thread to interrupt a blocked run call. Cancellation returns control; it is not an orderly guest shutdown protocol. Proposed teardown must stop scheduling, request cancellation, join execution threads and only then release VM resources. The ordering is project policy that needs race testing. [WHvCancelRunVirtualProcessor](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcancelrunvirtualprocessor).

`WHvGetCapability` exposes hypervisor presence, processor and optional feature information. Capability checks should gate use of optional exits and features; DLL existence alone is weak evidence. [WHvGetCapability](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvgetcapability).

Microsoft's Hyper-V hardware guidance identifies SLAT, VM monitor extensions, firmware-enabled virtualization and DEP among prerequisites. That page describes the Hyper-V product and does not establish the edition matrix for every WHP consumer. Record the actual OS build and probe results instead of inferring readiness from edition or processor marketing names. [Hyper-V requirements](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/host-hardware-requirements).

## KVM findings

KVM's userspace ABI opens `/dev/kvm`, creates a VM through `KVM_CREATE_VM`, then a vCPU through `KVM_CREATE_VCPU`. `KVM_SET_USER_MEMORY_REGION` registers guest memory. `KVM_RUN` executes the vCPU and reports through a shared `kvm_run` mapping. Userspace handles port I/O and MMIO exits. These provide an analogous host/VMM-to-kernel boundary. [KVM API](https://docs.kernel.org/virt/kvm/api.html).

Stopping requires a designed signal/kick protocol: `immediate_exit` is checked when entering `KVM_RUN`, so writing it alone does not asynchronously interrupt an already running call. Certain I/O operations complete only upon re-entry into `KVM_RUN`. The eventual backend must respect those semantics rather than mechanically translating WHP behavior. A Linux target needs appropriate device access and runtime capability checks; presence of WSL on Windows does not prove KVM availability. [KVM API, execution and `kvm_run`](https://docs.kernel.org/virt/kvm/api.html).

## Custom privileged implementation findings

Intel documents distinct VMX root and non-root operation, VM entries/exits and VMM control of guest resources. Its current manual index identifies Volume 3C as the virtualization reference. An Intel implementation should pin the manual revision and sections used for VMX capability checks, VMCS controls, entry-state constraints and EPT; AMD requires its own authoritative SVM references and design. [Intel VMX description](https://www.intel.com/content/dam/www/public/us/en/documents/manuals/64-ia-32-architectures-software-developer-vol-3c-part-3-manual.pdf), [current Intel manual index](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html).

Engineering inference: this alternative creates significantly more platform and recovery work than either public API path. A bare-metal component still needs a specified means of retaining or running the host services that make the architecture hybrid. Calling privileged VMX instructions from an ordinary Windows application is not a substitute for that design. Do not assume coexistence with an already active hypervisor or nested virtualization support.

## Provisional recommendation

Propose an x64 Windows VMM using WHP, subject to project-owner acceptance that the privileged layer is reused. Own the VM lifecycle, guest memory policy, guest initialization, exit dispatch, bounded host device services, diagnostics and evidence. Keep the existing Windows hypervisor explicitly inside the trusted computing base. Avoid inventing a kernel driver merely to label the project hybrid.

First guest proposal: a small deterministic freestanding x86 payload, one vCPU, bounded RAM, a restricted byte-output port and a terminal halt. It should compute a known result in guest execution and expose that result for verification. No firmware, disk boot or general-purpose OS compatibility is implied. The first device is a test console; storage and networking require separate documented designs and remain future work until implemented. This is a proposed initial milestone, not the complete project scope.

Proposed trust policy: guest code and I/O operands are untrusted. Accept only supported port widths and operations; bound all output and offsets. Never interpret guest-provided integers as host pointers. Use distinct backing allocations for separate partitions, never expose management buffers to a guest, and document that the VMM can read ordinary guest RAM. This is not confidential computing or protection against a malicious host administrator. Separate processes per VM could strengthen the host-side boundary, but are an architecture choice requiring review.

## Local capability evidence still missing

The session's [environment evidence ledger](../project-status.md) records Windows `10.0.26300` x64 and an existing WHP DLL. A PowerShell P/Invoke call to `WHvGetCapability(0, buffer, 4096, out written)` returned HRESULT 0, four output bytes and BOOL True: WHP reports a hypervisor present. This is stronger evidence than DLL presence, but does not prove partition setup or guest execution.

CIM queries returned `Access denied`, WSL status returned `E_ACCESSDENIED`, no native compiler tools were found on PATH, and the Python launcher failed with `No pyvenv.cfg file`. The Python failure was superseded by the successful PowerShell capability query. CPU model, edition, firmware/nesting details and available toolchains remain incompletely established; denied queries are not evidence that virtualization is unsupported. No partition creation, guest execution, compiler build or benchmark has been recorded.

Before committing to this platform, record:

1. OS architecture, edition/build, physical or nested target, CPU model and available RAM.
2. A usable native x64 compiler, linker and Windows SDK with `WinHvPlatform.h` and import library.
3. Additional required WHP capabilities beyond the already successful hypervisor-presence query.
4. Whether partition setup and vCPU creation actually succeed under the intended account.
5. An actual guest execution result on the selected target.

An unavailable feature should produce an explicit unsupported result with diagnostics. A mock backend can validate host policy but cannot satisfy hardware execution or isolation acceptance criteria. Host feature changes, reboot and firmware changes are not part of this research.

## Evidence required for project acceptance

The following is a proposed evidence checklist to carry into the reviewed specification, not a claim that any item currently passes.

| Requirement | Direct evidence needed |
|---|---|
| Coherent architecture | Reviewed component and trust-boundary diagram, ownership table, lifecycle and bridge contract; explicit disclosure of reused privileged layer. |
| Initialization | Target metadata and successful real capability, partition and vCPU API results. |
| Lifecycle | Repeatable create/configure/start/inspect/stop/destroy scenarios, including failure cleanup and an executing guest canceled by the host. |
| CPU execution | Known guest arithmetic result, register state and actual exit reason; no simulated result accepted. |
| Memory path | Documented GPA map and permissions; guest reads/writes to its RAM; unmapped and disallowed accesses cause expected exits. |
| Guest separation | Two live partitions with distinct data at identical GPAs; targeted guest attempts to cross permitted boundaries leave the other guest and protected host sentinels unchanged. Scope conclusions to tested cases. |
| Host bridge and I/O | Real guest output enters the bounded host handler; malformed/unsupported requests fail deterministically; guest operands cannot select host addresses or arbitrary files. |
| Reliability | Repeated startup/shutdown, timeout, unsupported-host and fault scenarios with process/resource observations and raw results. |
| Measurements | Recorded creation, startup, execution, shutdown, memory and supported I/O measurements; environment, workload hash, repetitions and raw samples. |
| Fair baseline | Equivalent native arithmetic kernel and operation count for CPU comparisons; separate setup time from steady work; explain unavoidable differences. If comparing VMMs, require the same payload and equivalent configuration. |
| Scale | Multiple VM runs within stated RAM/CPU limits with measured resource use; identify the tested ceiling rather than inferring production scalability. |
| Delivery | Reproducible build/setup instructions, automated test commands, source, raw measurement outputs, limitations and unresolved risks. |

No performance threshold has been set by the brief. Choose and review workload-specific thresholds before accepting an overhead result as acceptable. Console throughput is not storage or network throughput. No benchmark comparison should imply that this project reimplements or improves Hyper-V's privileged isolation machinery.

## Decision required

Confirm whether using an existing privileged hypervisor meets the intended project contribution. If yes, review the Windows/WHP proposal and validate the target before implementation. If no, select Intel VMX or AMD SVM and the intended boot/host model, then produce a dedicated privileged-layer design. KVM remains an alternative when Linux is preferred; changing the target should be recorded rather than hidden behind a simulated backend.
