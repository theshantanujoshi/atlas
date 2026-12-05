# Problem Statement

> This is the original project brief, preserved as written. How Atlas scoped and
> answered it is summarised in [How Atlas scopes this problem](#how-atlas-scopes-this-problem),
> added on 2026-11-03.

## Project Title

**Design and Development of a Hybrid Type-1 and Type-2 Hypervisor Architecture**

## 1. Background

Hypervisors enable multiple virtual machines (VMs) to share the resources of a physical computer while maintaining logical separation between virtual environments. They are commonly classified into two categories:

- **Type-1 (bare-metal) hypervisors** run directly on physical hardware. They provide direct control over hardware resources and are commonly used where performance, isolation, and resource management are important.
- **Type-2 (hosted) hypervisors** run as applications or services on top of a host operating system. They can take advantage of the host OS's drivers, services, and device compatibility, making them convenient for desktop, development, and testing environments.

Each approach involves trade-offs. A Type-1 design can require substantial hardware support, driver development, and platform-specific engineering. A Type-2 design can benefit from the host operating system but may introduce additional layers and overhead. A virtualization platform that could combine selected strengths of both approaches may offer a useful balance of performance, flexibility, and manageability.

## 2. Problem Statement

The project will investigate how to design and prototype a **hybrid hypervisor architecture** that combines selected hardware-level virtualization capabilities associated with Type-1 hypervisors with selected host-operating-system services and usability characteristics associated with Type-2 hypervisors.

The central engineering problem is to define a safe and efficient boundary between the hypervisor's privileged virtualization components and the host-side components responsible for management, device integration, and user interaction. The design must determine which responsibilities should execute at the hardware-virtualization layer and which can be delegated to host operating-system services without compromising virtual-machine isolation or introducing unacceptable performance overhead.

The prototype will explore virtual-machine lifecycle management, virtual CPU execution, memory virtualization, resource allocation, device or I/O access, and communication between privileged and host-side components. It will also establish a testing and measurement approach to evaluate correctness, isolation, resource use, and performance.

The project does **not** assume that a Type-1 hypervisor can simply be stacked with a Type-2 hypervisor. Instead, it will investigate a clearly defined hybrid architecture and validate whether its components can work together effectively on the selected hardware and host platform.

## 3. Aim

To design, implement, and evaluate a modular hybrid virtualization prototype that combines hardware-assisted virtualization with selected host operating system capabilities, while maintaining clear security boundaries and measurable performance.

## 4. Objectives

1. **Research existing architectures:** Study Type-1 and Type-2 hypervisors, hardware-assisted virtualization, and relevant host operating-system interfaces.
2. **Define the architecture:** Identify component responsibilities, privilege boundaries, communication paths, and trust boundaries.
3. **Establish a minimum viable prototype:** Select a realistic scope and implement a minimal virtual-machine lifecycle.
4. **Explore CPU virtualization:** Investigate virtual CPU creation, execution, scheduling, and transitions between guest and host/hypervisor contexts.
5. **Explore memory virtualization:** Investigate guest memory allocation, address translation, mapping, and isolation.
6. **Explore device and I/O handling:** Define how virtual machines access storage, networking, and other devices, including the role of host-side services.
7. **Implement management capabilities:** Provide a way to create, configure, start, stop, and inspect virtual machines.
8. **Test correctness and isolation:** Verify that guest workloads behave as expected and that one guest cannot access another guest's protected resources.
9. **Measure performance:** Evaluate startup time, CPU overhead, memory use, I/O performance, and scalability where the prototype supports meaningful measurement.
10. **Document limitations:** Record unsupported hardware, security assumptions, design trade-offs, and areas for future development.

## 5. Key Engineering Questions

- Which components must run with elevated privilege, and which can safely run in the host operating system?
- How will the system use hardware virtualization extensions available on the target processor?
- How will guest CPU state and execution transitions be managed?
- How will guest memory be mapped and isolated?
- How will guest I/O requests be serviced?
- How will the privileged virtualization layer communicate securely with host-side management components?
- What measurable criteria will determine whether the hybrid design offers a useful balance of performance and usability?

## 6. Scope

The initial project should focus on a small, testable prototype rather than attempting to reproduce the feature set of a production hypervisor.

### In scope

- A documented architecture and component model.
- A selected host OS and hardware platform.
- A minimal virtual-machine creation and execution path.
- Initial CPU and memory virtualization experiments.
- A defined host-to-hypervisor communication mechanism.
- Basic VM lifecycle management.
- Automated tests and performance measurements for implemented features.

### Out of scope for the initial prototype

- Production-grade support for every processor and device.
- Full compatibility with commercial hypervisor APIs.
- Live migration, high availability, and enterprise orchestration.
- Complete emulation of a large catalogue of hardware devices.
- Claims of production-level security without a dedicated security review and extensive testing.

The final scope should be adjusted after feasibility research, especially once the target operating system, processor architecture, and available virtualization interfaces have been selected.

## 7. Success Criteria

The prototype will be considered successful when it can demonstrate:

- A documented and technically coherent hybrid architecture.
- Successful initialization of the virtualization components on the target platform.
- Creation, startup, execution, and shutdown of at least one guest VM.
- A working and documented CPU and memory virtualization path within the chosen prototype scope.
- Enforced separation of guest memory and protected host resources within the tested scenarios.
- A defined and functioning communication path between privileged and host-side components, if both are part of the selected design.
- Repeatable functional tests and recorded performance measurements.
- A comparison against an appropriate baseline, where a fair comparison is technically possible.

## 8. Evaluation Metrics

| Area | Example measurement |
|---|---|
| VM lifecycle | VM creation and startup time; successful shutdown |
| CPU | Guest workload throughput; virtualization overhead |
| Memory | Guest memory allocation; host memory overhead; isolation tests |
| I/O | Throughput and latency for supported virtual devices |
| Scalability | Resource use and performance as VM count increases |
| Reliability | Test pass rate; crashes; recovery behavior |
| Security | Results of guest-isolation and privilege-boundary tests |

Metrics should only be reported for features actually implemented. Comparisons must use equivalent workloads and clearly state the test environment.

## 9. Research Question

**Can a hybrid hypervisor architecture combine hardware-assisted virtualization with selected host operating-system services in a way that provides practical VM management and device integration while preserving guest isolation and keeping performance overhead measurable and acceptable?**

## 10. Expected Deliverables

- Architecture and design documentation.
- A working proof-of-concept implementation.
- Build and setup instructions.
- Functional and isolation test cases.
- Performance measurement results and baseline comparisons.
- A record of limitations, risks, and future improvements.

## How Atlas scopes this problem

*Added 2026-11-03. This section summarises decisions recorded elsewhere; it does
not change the brief above.*

**Selected platform.** Atlas targets Windows x64 and uses the Windows Hypervisor
Platform. The existing Microsoft hypervisor is the privileged, Type-1-like layer;
Atlas is the host-side, Type-2-like layer that owns VM lifecycle, guest memory
policy, exit handling, devices and management. The choice and the alternatives
considered are recorded in [ADR 0001](docs/adr/0001-whp.md) and the
[platform feasibility note](docs/research/platform-feasibility.md).

**Engineering problem as implemented.** The boundary the brief asks about is
placed at the WHP API. Atlas puts each VM in its own worker process, supervised
by a separate process over a validated private protocol, so that a failing VM
affects only itself; see the [architecture](architecture.md) and
[ADR 0002](docs/adr/0002-worker-processes.md).

**Objectives addressed.** VM lifecycle management, single-vCPU real-mode
execution, guest physical memory mapping with per-page permissions, a single
bounded console device, a local management CLI, functional, isolation and fault
tests, and benchmarks against a native baseline. Current scope and qualification
evidence are summarized in the [project status](docs/project-status.md) and the
[latest campaign report](docs/results/final-report-2026-11-18.md).

**Non-goals.** A new privileged hypervisor, operating-system boot, arbitrary guest
images, storage or network devices, multiple vCPUs, persistence, snapshots, live
migration, remote or multi-user management, and claims of production security.

**Assumptions.** A trusted local operator; Windows, WHP and the Microsoft
hypervisor as trusted dependencies; built-in guest programs only. See the
[security model](docs/security-model.md).

**Current limitations.** Storage and networking (objective 6) are designed as
future host services but not implemented; I/O measurement covers only the
console. Results are qualified on one host. See [limitations](docs/limitations.md),
[project status](docs/project-status.md) and the [roadmap](docs/roadmap.md).

**Product direction (updated 2026-11-23).** Atlas is being developed toward a
GitHub App integration that runs a fixed, allowlisted Atlas guest workload on an
approved Windows WHP host when a check suite is requested, then reports a
commit-bound Check Run. The existing VMM is the constrained execution engine
for that integration. The check measures Atlas host/workload execution; it does
not test the commit's source code. The integration is implemented for
development and has a limited private-pilot record, but public deployment and
production qualification remain open. See the [integration design](docs/integrations/github.md),
[current status](docs/project-status.md) and [release gates](docs/release-gate-current.md).
