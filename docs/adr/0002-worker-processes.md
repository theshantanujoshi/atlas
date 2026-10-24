# ADR 0002: Own one WHP worker process per VM

## Status

Accepted by the project owner on 2026-10-24 as the
[process architecture amendment](../architecture-process-amendment.md). This
supersedes ADR 0001's original shared-VMM-process assumption while retaining
its Windows/WHP platform choice.

## Context

The first real guests, lifecycle and CLI worked with one mapped partition.
The second live partition's `WHvMapGpaRange` returned
`0xc0370008` (`ERROR_VID_PARTITION_ALREADY_EXISTS`) on this target. The
[failure trace](../results/multiple-partitions-reproduction.jsonl) and
Hyperlight's cited surrogate-process design supported treating this as a WHP
process constraint. Serializing guests would have defeated the approved
concurrent-VM and isolation experiments.

## Decision

The local CLI supervisor owns a registry of `WorkerVm` proxies. Each proxy
owns a suspended-launched child assigned to its own kill-on-close Windows job
before resume. Only the required anonymous-pipe ends and stderr handle are
inherited. The child owns one local `Vm`, one WHP partition/vCPU and private
backing RAM. A versioned field-wise pipe protocol carries bounded
configuration, lifecycle commands and snapshots. The supervisor detects
worker death, malformed replies and five-second control timeout as failed
states. Waiting polls inspection so another thread can stop a running guest.

## Consequences

- Eight simultaneously running guest loops and distinct data at identical GPAs
  work on the target. A supervisor-only death test shows its live workers exit
  through their jobs.
- Process creation, IPC and cleanup cost are measurable and material. They are
  separated from WHP setup and guest execution in the benchmark report.
- Workers still run as the operator account. The process boundary reduces
  accidental address-space sharing but does not create an untrusted-host
  security sandbox.
- Protocol framing, startup rollback and worker lifetime become application
  responsibilities; tests cover their documented failure cases.

## Validation

The Release CTest suite includes real two-worker, 1/2/4/8-worker, permission,
protocol-fault, child-death and supervisor-death cases. See the
[functional report](../results/functional-results.md) and
[benchmark report](../results/benchmark-report.md). These are scoped results,
not production security certification.
