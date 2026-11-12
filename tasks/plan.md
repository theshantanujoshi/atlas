# Seven-day Atlas production-readiness plan

## Outcome and scope

Target a **controlled production release of the current local Windows/WHP
workload**: built-in deterministic 16-bit guests, one vCPU per VM, bounded
console output, and a trusted local operator on an approved Windows x64 host.
The release must be explicitly marked **no-go** if its gates fail. Seven days
is a time box for reaching an evidence-based decision, not a promise that the
prototype will become a general-purpose or multi-tenant hypervisor.

The [problem statement](../problem_statement.md) calls for architecture, guest
lifecycle, CPU/memory/I/O, isolation, management, repeatable tests, fair
performance measurements, and documented limitations. The
[skill usage guide](../skill_usage.md) calls for source-grounded decisions,
incremental work, security review, and verification before completion. The
current [architecture](../architecture.md), [acceptance audit](../docs/results/acceptance-audit.md),
and [limitations](../docs/limitations.md) show a passing prototype on one
Windows/AMD target, with no persistence, remote API, arbitrary image loader,
storage/network device, independent security assessment, or sustained soak.

**Release boundary:** no arbitrary or third-party guest code, no untrusted
tenants, no remote management endpoint, and no claim of production isolation
until a separate security program validates those uses. These are exclusions
from this release, not features silently deferred inside it. The output of day
7 is either a signed, reproducible release with an operating runbook and
evidence bundle for this restricted use, or a no-go report with blockers.

## Decisions and dependencies

- Preserve the process-per-VM architecture and WHP backend. A worker runs with
  the operator account's permissions; Windows jobs provide lifetime ownership,
  not a security sandbox.
- Keep the existing built-in payload and port `0xE9` scope. New guest devices,
  loaders, APIs, and platform support require separate design and validation.
- Freeze a release candidate by the end of day 4. Days 5–6 collect evidence on
  that exact build; fixes restart the affected gate and update the candidate.
- Day 1 defines the approved Windows host matrix, intended operator, release
  owner, and numerical availability/performance thresholds. No threshold is
  invented from the prototype benchmark after observing the release run.
- Work on CI/release packaging may proceed alongside security review once the
  release contract is frozen. Guest exit and IPC hardening must finish before
  fuzzing/soak; all evidence must refer to the frozen candidate.

## Day-by-day plan

| Day | Work and dependency | Deliverable | Exit check |
| --- | --- | --- | --- |
| **1 — Define the release** | Name the supported operator, host build/CPU/WHP matrix, workload and data classification, deployment model, SLO/latency/memory targets, incident owner, and rollback authority. Review the existing threat boundaries and register blockers. | Versioned release contract, risk register, and go/no-go checklist. | Owner signs the restricted scope and measurable gates; unsupported uses are listed. |
| **2 — Harden boundaries** | Review `src/backend.cpp`, `src/wire.cpp`, `src/worker_transport.cpp`, `src/worker_vm.cpp`, and `src/vm.cpp` for guest exits, integer bounds, inherited handles, worker job ownership, cancellation, and cleanup. Add focused tests for any findings. | Reviewed fixes with regression tests; independent security-review findings tracked by severity. | No open critical/high finding in the release scope; real WHP and process failure tests pass. |
| **3 — Operate and recover** | Add structured supervisor/worker diagnostics with VM identity and failure stage; keep guest output and sensitive host data bounded. Define startup health, abnormal-worker detection, shutdown, safe restart, and operator recovery steps. Test forced worker and supervisor death. | Health/diagnostic evidence and an operator runbook. | An operator can distinguish unsupported WHP, guest failure, worker failure, and cleanup failure and restore service using the runbook. |
| **4 — Reproducible release candidate** | Pin and record compiler, SDK, CMake, Windows, and WHP prerequisites. Build Release from a clean checkout in Windows CI; run policy tests there and real-WHP tests on an eligible runner. Package binaries, docs, version/commit ID, checksums, and provenance. | Immutable candidate artifact and CI evidence. | Clean build is reproducible; the complete current CTest suite runs on actual WHP with zero skipped hardware cases; artifact identity is recorded. |
| **5 — Adversarial and compatibility testing** | Fuzz the bounded wire parser and supported guest exit paths under a harness; run malformed/truncated/oversized IPC and hostile built-in payload cases. Repeat isolation/lifecycle tests on the release host and a second approved Windows/CPU configuration. | Reproducible fuzz corpus/crash triage and two-host results. | No unrepaired crash, hang, cross-VM data change, or malformed-input acceptance; both hosts execute real guests and pass release tests. |
| **6 — Soak and capacity** | On the frozen candidate, run at least 24 hours of repeated create/configure/start/stop/delete, 1/2/4/8 simultaneous VMs, fault/cancel paths, and host restart/recovery drills. Capture private bytes, handles, guest commitment, failures, and latency; rerun the comparable CPU/startup/console benchmark. | Raw soak/benchmark data, trend analysis, and recovery drill log. | Zero unhandled crashes or orphan workers; no unexplained sustained resource growth; all predeclared performance/resource thresholds pass. |
| **7 — Gate and rollout** | Independently review security findings, test/soak data, artifact identity, docs, and operating ownership. Rehearse install/rollback on the approved host, then make a recorded go/no-go decision. If go, roll out to one controlled host with monitoring and a rollback window. | Signed decision record, release notes, evidence bundle, staged rollout or blocker report. | Every gate below is evidenced on the exact release artifact; rollback restores the previous state in rehearsal. |

## Release gates

All are mandatory for this restricted release:

1. **Scope:** an owner approves the exact workload, host matrix, permissions,
   operator, and exclusions. A general-purpose or multi-tenant request is a
   no-go for this plan.
2. **Security:** independent review has no unresolved critical/high findings;
   guest exit, IPC, worker lifetime, and cleanup tests pass. Fuzz crashes and
   hangs are fixed and rerun, not waived without a documented owner decision.
3. **Correctness:** clean Release build; full CTest suite runs with real WHP on
   each approved host; isolation, cancellation, worker death, and supervisor
   death scenarios pass. Unsupported hardware does not count as a pass.
4. **Reliability:** at least 24 hours of release-candidate soak meets the
   day-1 error, resource-growth, and recovery thresholds; no orphan worker or
   unexplained process/handle growth remains.
5. **Performance:** the day-1 thresholds for startup, CPU, memory, console,
   and eight-VM capacity pass on the release candidate. Report raw samples,
   environment, and native-baseline differences, as in the prototype report.
6. **Delivery:** artifact identity, clean-build instructions, checksums,
   monitoring/diagnostics, incident owner, support limits, and install/rollback
   rehearsal are recorded. Promotion is authorized by the release owner.

If any gate fails, day 7 produces a no-go and prioritized remediation list;
the date does not override the gate. A code change after the candidate freeze
invalidates affected review, test, fuzz, soak, and benchmark evidence.

## Task tracking and verification

The implementable checklist is in [tasks/todo.md](todo.md). Each task records
acceptance criteria, verification, dependencies, and likely files. The baseline
verification command, run in Developer PowerShell on an eligible Windows x64
host, is `ctest --test-dir build -C Release --output-on-failure` after a clean
Release build. CI, fuzz, soak, and rollout checks are planned work; this plan
does not claim they have been run.
