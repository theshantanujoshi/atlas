# Atlas restricted release contract — approved Day 1 scope, version 0.1

**Status:** Day 1 version 0.1 approved by release owner Shantanu Joshi in this task conversation; recorded 2026-10-25 04:33 UTC. Shantanu Joshi subsequently accepted all named operating and review roles. On 2026-10-29, Shantanu nominated Devaansh's laptop as the proposed row B; its exact Windows/CPU/WHP configuration and qualification evidence are pending, so it is not yet an approved test or deployment row. A second host must be approved and tested before the Day 7 go decision; without it the decision is no-go. This Day 1 approval is not authorization to deploy. The approved thresholds must not be changed after observing release-candidate results without a new version and fresh affected evidence.

> **Revision 0.2 — 2026-11-12: row B added as an approved but unqualified row.**
> The release owner approved host B ("Second host is Devaansh's laptop"), so the
> approved host matrix now contains **row A and row B**. Row B is approved as a
> *host-matrix row*; it is **not yet qualified**, and no host B test result is
> claimed. Its exact configuration is recorded in the
> [host B intake](day-5-t8-host-b-intake.md), and the qualification procedure is
> in [the host B qualification guide](host-b-qualification.md). Every other
> clause of version 0.1 stands unchanged, including the thresholds, the
> prohibited uses, and the rule that no hardware skip counts as success. The
> Day 7 release decision is unaffected and remains NO-GO.

## Decision and ownership

| Role | Named person and acknowledgement |
| --- | --- |
| Release owner and final go/no-go authority | Shantanu Joshi — approved version 0.1 scope and gates; final release decision remains a Day 7 gate |
| Deployment operator and installation owner | Shantanu Joshi — assigned in task conversation |
| Incident and recovery owner | Shantanu Joshi — assigned in task conversation |
| Rollback authority and operator | Shantanu Joshi — assigned in task conversation |
| Independent security reviewer | Shantanu Joshi — assigned in task conversation; independent of implementation by this agent |
| Independent evidence reviewer | Shantanu Joshi — assigned in task conversation; Day 7 review must be performed separately from evidence collection |

The release owner's review against [the problem statement](../problem_statement.md), [limitations](limitations.md), and [architecture](../architecture.md) is recorded below. The deployment operator must have access to the approved local host and be able to stop the CLI, terminate its worker job tree, and restore the prior installation. If any role is unassigned at the Day 7 decision, the release is no-go.

## Supported use and host matrix

The intended operator is a trusted local Windows operator running `hybrid_vmm.exe` interactively or with `--script`. The operator and all worker processes use the same Windows account. Jobs own worker lifetime; they do not sandbox that account. Deployment is one controlled host at a time, with a locally installed, checksum-verified release artifact and no network-facing service. VM configurations and guest results are ephemeral. Input and output must be synthetic or otherwise approved as nonsensitive; do not put credentials, personal data, or production customer data in VM names, scripts, output, or diagnostics.

Only the following positive workloads are approved for the staged service: `smoke`, `memory`, `benchmark`, and `console-burst`. `loop` and the `io-*`, `wrong-result`, `write-code`, `execute-data`, and `unmapped-*` payloads are fault and cancellation test fixtures; they are permitted only in controlled verification drills and may not be treated as successful business workloads. No external bytecode or guest images are accepted.

| Matrix row | Windows / CPU / WHP | Status and proof required |
| --- | --- | --- |
| A, reference host | Windows 11 x64 build 26300; AMD Ryzen 5 5600H, 6 cores/12 logical processors; WHP installed and `WHvCreatePartition`/vCPU setup plus actual guest execution succeed | Prototype evidence exists in [host metadata](results/benchmark-metadata.json) and [functional results](results/functional-results.md). Release status still requires all Day 2–7 gates on the frozen artifact. Physical versus nested status is unknown and must be recorded rather than assumed. |
| B, compatibility host | **Devaansh's laptop**, Lenovo Yoga Slim 7 14IMH9 (83CV): Windows 11 Pro x64, version 26H2, OS build **26300.9818**; Intel Core Ultra 9 185H, 16 cores / 22 logical processors; 32 GiB RAM; Windows Hypervisor Platform enabled, Hyper-V disabled. Approved as a host-matrix row on 2026-11-12; **not yet qualified**. | Approved, pending qualification. The exact configuration is recorded in the [host B intake](day-5-t8-host-b-intake.md) and the procedure in the [host B qualification guide](host-b-qualification.md): the real-WHP full Release CTest plus lifecycle, isolation and failure checks on the candidate, executed by a validated instrument that fails on any skip or missing prerequisite. No hardware skip counts as success. If no row B qualifies, the release is no-go. |

No other Windows build, CPU, or WHP configuration is approved by this contract. A changed build or CPU needs a new matrix row and its own evidence. Row A's physical-versus-nested state is unknown, so this contract makes no claim about either mode as a supported class. The WMI SLAT flag alone is not a readiness check: it reported false on row A while actual WHP execution passed.

Per VM: one worker, WHP partition, and vCPU; 64 KiB–16 MiB page-aligned committed guest RAM; execution deadline 1–60,000 ms. Per supervisor: at most eight reservations and 128 MiB total guest RAM. Only three guest pages are mapped: code `0x1000` read/execute, data `0x2000` read/write, and stack `0x3000` read/write. The sole device is scalar byte output on port `0xE9`, capped at 65,536 bytes per run. Supported management is local create/configure/start/stop/inspect/list/wait/delete/quit through the CLI. The five-second control transaction bound is distinct from the guest deadline.

**Prohibited release uses:** arbitrary or third-party guest code, untrusted tenants or operators, remote management, a shared multi-user service, OS guests, storage/network or device passthrough, confidential workloads, secure-boot/confidential-computing claims, persistence, high availability, and production isolation or security certification claims. A request for one of these uses is outside this release and requires separate design, review, and validation. Windows/WHP, its privileged hypervisor, and trusted host code are dependencies, not boundaries validated against a hostile operator.

## Predeclared measurable gates

These limits are proposed before the release-candidate run. The earlier [prototype benchmark](results/benchmark-report.md) informs feasibility but cannot satisfy a release gate. Record raw samples, environment, exact artifact checksum, failures, and exclusions. A missing sample or unsupported-WHP skip is a failure, not an omitted observation.

| Gate | Acceptance threshold and measurement |
| --- | --- |
| Correctness and security | Clean Release build; every current CTest entry passes on each approved host using real WHP; zero unresolved critical/high release-scope findings; zero unresolved fuzz crash, hang, or invalid-input success. Every guest result has the expected checksum/output. |
| Reliability and errors | At least 24 continuous hours on the frozen artifact, covering repeated lifecycle, fault/cancel, supervisor death and host restart, and 1/2/4/8 simultaneous VMs. Zero unhandled supervisor crashes, orphan workers after completed cleanup, cross-VM data changes, false-success results, or unexplained guest failures. Expected injected failures must be diagnosed and recovered; every unexpected failure counts and is triaged before go. |
| Resource growth | At each 1/2/4/8-VM plateau, sample supervisor and worker private bytes and handle count at least once per minute. Compare first and last 60-minute medians at the same plateau after warmup: no more than +8 MiB private bytes and +8 handles for the supervisor, and no more than +8 MiB and +8 handles per surviving worker. Zero monotonically accumulating orphan workers. Guest commitment stays within 16 MiB per VM/128 MiB aggregate. Any sustained upward trend unexplained by workload is no-go even inside the numeric tolerance. |
| Recovery | For forced worker failure, control timeout, supervisor death, and host restart drills, identify the failed VM, stop or remove affected workers, and return the supported `smoke` workload to successful execution within 10 minutes of detection. Rollback rehearsal restores the previous executable and a successful `smoke` run within 15 minutes. Time each drill from recorded detection to verified service. |
| Startup | On each host, 30 measured fresh-start samples after three warmups at 1/2/4/8 VMs. Eight-VM full create-through-cleanup group wall p95 ≤ 500 ms; per-worker process and initial IPC p95 ≤ 60 ms. No failed sample. |
| CPU | For the documented 100,000,000-step paired guest/native recurrence, 30 measured samples after three warmups: one-VM paired ratio median ≤ 2.5 and p95 ≤ 3.0; eight overlapping VMs median ≤ 2.5 and p95 ≤ 3.5. Check all seeds and overlap. Report the native baseline separately; its instruction sequence is not identical to the guest. |
| Memory and capacity | For the standard 1 MiB/VM benchmark at eight ready VMs, maximum aggregate worker private bytes ≤ 24 MiB, with 8 MiB guest commitment reported separately. Eight overlapping CPU guests must all finish with correct results; the eight-VM group wall p95 ≤ 250 ms. No worker startup or guest failure. |
| Console | For the supported 4,096-byte burst, 30 measured samples after three warmups: execution p95 ≤ 40 ms, output exactly 4,096 expected bytes, and zero truncated or failed samples. Report throughput; no disk/network performance claim follows. |
| Delivery | Candidate commit, toolchain, host metadata, artifact SHA-256 and full test/soak/benchmark/fuzz evidence are indexed. Operators have a reviewed runbook and a successful install/rollback rehearsal. Day 7 decision is signed by release owner and independently reviewed. |

Use the benchmark's metric definitions and nearest-rank p95 calculation. A code change after candidate freeze invalidates affected evidence. A failed or unevidenced gate yields no-go and a remediation record; the calendar does not waive a gate.

## Source reconciliation for owner review

| Source | Requirement or limitation relevant to this decision | Contract treatment |
| --- | --- | --- |
| [Problem statement](../problem_statement.md) | Prototype objectives include lifecycle, CPU/memory, device I/O, management, isolation testing, performance and limitations; production security claims need dedicated review. | Release admits only the implemented one-vCPU WHP lifecycle and `0xE9` console. Storage/network are absent, and the restricted release requires independent security review and a no-go on unresolved critical/high findings. The broader research aim is not a promise of general-purpose virtualization. |
| [Limitations](limitations.md) | One tested Windows/AMD host; local trusted account; process isolation is not a security sandbox; no persistence, loader, remote API, storage or network; short resource tests and one-host benchmark do not prove sustained behavior. | Matrix row A reflects the tested host; row B and 24-hour soak remain gates. Operator/data exclusions preserve the trust boundary. Performance and recovery gates require new frozen-candidate evidence. |
| [Architecture](../architecture.md) | One worker/WHP partition/vCPU per VM, bounded IPC and console, three mapped GPA pages, eight-VM/128 MiB admission, five-second control transaction, failed-state delete/recreate. | Supported topology and limits match the implementation; fault fixtures are separated from positive workloads; deployment, diagnostics and rollback gates cover the operational consequences of ephemeral failed VMs. |

The source documents establish the prototype's current behavior. They do not constitute the release owner's approval of this contract.

## Review and approval record

The release owner confirmed approval of version 0.1 in this task conversation after a question that named all three source documents. The designated signature name is **Shantanu Joshi**. The approved Day 1 matrix is row A only. Adding row B later requires an owner-approved contract revision and the tests named above; no untested machine becomes supported by this signature.

| Review item | Release-owner result / date |
| --- | --- |
| `problem_statement.md`: objectives and scoped production claim | Approved in task conversation; recorded 2026-10-25 04:33 UTC |
| `docs/limitations.md`: platform, security, runtime, measurement limits | Approved in task conversation; recorded 2026-10-25 04:33 UTC |
| `architecture.md`: actual process, WHP and trust boundaries | Approved in task conversation; recorded 2026-10-25 04:33 UTC |
| Approved host matrix and named operating roles | Row A approved; all roles assigned to Shantanu Joshi in task conversation. Row B remains a mandatory later release gate. |
| Numerical gates and prohibited uses | Approved in task conversation; recorded 2026-10-25 04:33 UTC |
| **Approval: name, date/time, decision, version 0.1** | **Shantanu Joshi — approved; user replied “Yes!” to the explicit approval question in this task conversation; recorded 2026-10-25 04:33 UTC** |

Related open risks and their blocking conditions are in the [Day 1 risk register](release-risk-register.md). The [go/no-go checklist](release-gate-checklist.md) records the Day 7 decision against this contract.
