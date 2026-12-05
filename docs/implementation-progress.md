# Implementation progress

> **Status note (added 2026-11-03).** Historical progress log from the initial implementation. Headings such as "in progress" and "current" describe that time, and the `build/*.log` files it cites were not committed. The current implementation is described in the [architecture](../architecture.md).

Plan: [2026-10-24 WHP VMM plan](archive/plans/2026-10-24-whp-vmm.md).
Design: `docs/architecture-design.md` (owner approved 2026-10-24).

## Setup

- Git was initialized on `feature/whp-vmm` before implementation.
- The Windows sandbox then failed to update the ACL on the new `.git` directory.
  The owner repaired ownership/permissions. A fresh workspace read and Git status
  now succeed. The previous environment blocker is resolved.
- Ruling: execute the plan natively in this workspace. There was no pre-existing
  branch or implementation to isolate, and no concurrent implementation stream.
  Cost: no separate linked worktree is used.
- Ruling: maintain a tracked PowerShell-compatible progress ledger instead of
  the skills' Bash helper scripts. Cost: task status is updated manually.
- Preflight: Config/range policy feeds Backend, Vm, CLI and benchmark; Payload
  feeds Backend and tests; Vm owns Backend. No conflicting signatures found.

## Task 1 — in progress

Fresh PATH checks find no native compiler or CMake. Visual Studio discovery
previously returned no installations. Windows Kits/10 has Catalogs and Redist
but no SDK headers. Sandboxed curl attempts to registry.npmjs.org and
api.github.com still fail to connect. Toolchain discovery continues.

## Current verified progress

- `tools/probe-whp.ps1` now performs a read-only capability query by default,
  with an explicit `-ProbePartition` mode and `-WhatIf` support.
- PowerShell syntax parsing, capability-only mode and WhatIf mode ran. WhatIf
  reports `partition_probe: not-run` and performs no partition API operations.
- Two actual partition probes succeeded: capability query, create partition,
  set processor count, setup partition, create vCPU, delete vCPU, delete partition
  all returned S_OK. The latest raw report is `docs/results/whp-preflight.json`.
- This is target feasibility evidence, not a C++ backend or guest execution test.
- Prepared `cmakelists.txt`, configuration declarations and 34 policy cases in
  `tests/policy_tests.cpp`. `src/config.cpp` deliberately has no definitions:
  first compile/link failure must be observed before implementing policy logic.
- `cmake -S . -B build -A x64` cannot launch because CMake is not installed.
  No compiled RED/GREEN cycle has run and no task is marked complete.
- Ruling: minimum guest RAM is 64 KiB; deadline range is 1..60000 ms with a
  2000 ms default; names start with ASCII alphanumeric and are at most 32
  characters. These fill routine validation choices within the approved design.
  Cost if wrong: these limits would need adjustment before exposing the CLI.

## Requested tool installation

The owner explicitly requested CLI installation of required tools. Attempted:

```powershell
winget.exe install --id Microsoft.VisualStudio.2022.BuildTools --exact --source winget --accept-package-agreements --accept-source-agreements --override "--wait --passive --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

The default sandbox cannot launch the WindowsApps winget alias (`The file cannot
be accessed by the system`). An elevated retry was rejected before execution
because the session's granular policy disables sandbox approval. No tools were
installed. The command must run from the owner's normal terminal with appropriate
installation rights. Source edits and local WHP probes remain available.

Real guest execution, isolation and benchmarks remain pending.

## Subsequent revalidation

Fresh toolchain discovery still reports no installed Visual Studio product,
compiler, CMake or SDK headers. No setup/winget/Build Tools installer process was
found, so this is not a verified wait on a live install. Added the approved
platform ADR and project glossary and corrected the requirements ledger's stale
approval/environment statements. These satisfy architecture-documentation work;
they do not complete the implementation or its hardware evidence.

## Toolchain installation and Task 1 completion

The owner enabled full access and network access. Winget session 90409 installed
Visual Studio Build Tools 2022 17.14.42 successfully (exit 0). Verified MSVC
19.44.35229 / toolset 14.44.35207, CMake 3.31.6-msvc6, SDK 10.0.26100.0,
`WinHvPlatform.h` and the x64 `WinHvPlatform.lib`. The earlier installation
permission blocker is resolved; no further installation approval is needed.

Task 1: complete. CMake configured Windows x64. The first Release build failed
with LNK2019 for the three missing validation functions (recorded in
`build/policy-initial-red.log`). Implemented configuration, admission and range
validation; Release build and the full current CTest suite pass (1 policy
executable, 34 cases, 0 failures). No guest-execution evidence is implied.

Baseline documentation/probe commit: `f671647`. Next: Task 2, owned WHP resources
and real hardware setup/cleanup tests.

Task 2: complete. The first backend build failed on missing backend definitions
(`build/backend-initial-red.log`). Implemented owned partition/vCPU, committed
backing RAM, three nonoverlapping GPA pages (code RX, data/stack RW), bounded
host memory access, original HRESULT diagnostics and idempotent explicit cleanup.
Destructor rollback preserves the original exception and reports cleanup errors.
Backing RAM is retained if a surviving partition might still reference it.

The full Release CTest suite passes (policy and real whp_setup). Hardware tests
run ten actual create/map/inspect/delete cycles and inject failures at partition
creation, allocation, properties, setup, vCPU creation and each mapping. They
also verify that cleanup errors are visible and successful partition deletion
allows safe backing-memory release. Injection cases are cleanup evidence, not
guest-isolation evidence. Next: Task 3, real guest execution and console exits.

Task 3: complete. The initial guest build failed for missing payload/load/run
definitions (`build/guest-initial-red.log`). Implemented explicit real-mode state,
built-in payloads, real WHP entry/exits, bounded byte console, expected-result
verification and diagnostics. The smoke guest actually computes 40+2, outputs
`*`, and halts with RAX=42. The added invalid-I/O test first failed because its
payloads were absent; after implementation the full Release suite passes 4/4.
Input, width, port, string and REP rejection, the exact output quota and wrong
halt result are covered. See `docs/guest-execution.md` and the functional report.
Cancellation is exposed but manager deadlines and races remain Task 4.

Task 4: complete. The first lifecycle build failed on missing Vm methods
(`build/lifecycle-initial-red.log`). Implemented synchronized state snapshots,
serialized management, per-VM worker/watchdog, fresh-backend restart, normal
completion cleanup, repeated cancellation across run-entry races and a resource
lock excluding cancellation from teardown. Deadline expiry is a failed outcome;
explicit host stop is canceled/stopped. Invalid transitions preserve diagnostics.

Full Release CTest passes 5/5 entries. Actual hardware lifecycle cases cover
restart, infinite guest stop, 20 ms deadline, 50 immediate stop/halt races,
repeated stop and destruction with an executing guest. Resource samples around
these cycles: handles 70 -> 70; private bytes 1,032,192 -> 1,019,904. Tolerances
are +8 handles and +8 MiB after warmup, not a claim of zero leaks for all workloads.
Next: Task 5, command-line VM management and resource budgets.

Task 5: complete. The initial CLI stub failed the actual scripted lifecycle case
(exit 2 instead of 0). Implemented local interactive/script management, JSON
events, strict bounded input and numeric parsing, configuration/admission budgets,
sticky failure status and cleanup on quit/EOF. The final Release CTest suite
passes 6/6 entries, including malformed input, duplicate/unknown names, count/RAM
limits, fresh restart, real deadline failure and EOF/quit stopping live loops.
Added regression cases for missing first-output timing and long comment lines;
each failed before its fix. CLI/README document current implemented behavior.
Next: Task 6, real memory permission and concurrent-VM isolation scenarios.

## Task 6 — in progress: platform constraint discovered

Added actual guest write-code, execute-data, unmapped-read/write and own-RAM
payloads plus isolation/concurrent-VM scenarios. The new test first failed for
missing payloads. After implementation, four memory permission scenarios pass,
but creating the second live partition mapping fails with 0xc0370008
(`ERROR_VID_PARTITION_ALREADY_EXISTS`, from the installed SDK). The full current
suite has six passing entries and one failing whp_isolation entry.

Systematic investigation reproduced the same failure through two CLI configure
commands even after the first guest was loaded. Hyperlight's primary-source
surrogate documentation/process-manager code describes the WHP process
constraint. The original single-process assumption was incorrect. No change to
memory permissions or VM count is used to hide this limitation.

Proposed a one-worker-process-per-VM amendment in
`docs/architecture-process-amendment.md`, retaining real concurrent VM scope.
This changes the host IPC/process boundary and requires the architecture review
specified by skill_usage.md before implementation. The last passing committed
increment is `5ee8cc2`; Task 6 sources currently contain the visible regression.

## Approved process amendment and Task 6 completion

The owner approved `docs/architecture-process-amendment.md`. One owned worker
process now holds each WHP partition; the supervisor manages workers through
versioned, bounded pipe frames. Workers are assigned to kill-on-close jobs
before resume. The CLI uses this proxy for every VM. The original two-ready-VM
reproduction now succeeds with distinct worker PIDs and guest data at identical
GPAs. Real 1/2/4/8-worker isolation and memory permission cases pass.

The process failure suite exercises bad replies, early/abrupt exits, a stalled
control transaction, invalid launch paths and malformed requests received by
the real worker. A test-owned supervisor was killed without its process tree;
both live workers exited through their owned jobs. The first failed Windows
process launch raised the test process's handle baseline by 43 once; 20 further
failed launches held steady after that warmup. Repeated normal create/shutdown
also stayed within a two-handle tolerance. Full Release CTest: 11/11 passed on
2026-10-24, including the real WHP and supervisor death cases. This proves the
tested scenarios, not a general production isolation guarantee.

Task 6 and the approved process amendment are complete. Next: Task 7,
repeatable native/guest benchmarks and raw results; then Task 8 audit.

## Task 7 — measured, performance review pending

The first benchmark payload assertion failed on a missing workload, then the
real guest kernel matched four fixed 100,000-step checksums and two console
markers. A wire-visible work interval was added, with a protocol version bump.
The CSV schema test first failed before the benchmark executable existed, then
again when fresh-process startup rows were absent. The completed benchmark
passes the schema test and retains 930 raw rows: 30 samples after three warmups
for CPU and cold startup at 1/2/4/8 VMs plus supported console throughput.
`tools/summarize-benchmark.py` validates all rows/checksums and emits the
tracked median/p95 summary. Environment/executable hashes and a bounded,
explicitly unreviewed performance proposal are in `docs/results/`.

Next: Task 8 full-suite verification, code/security review and source-by-source
acceptance audit. Owner review of the concrete performance criteria is the
remaining acceptability gate; measurements alone do not approve a threshold.

## Task 8 review corrections and final verification in progress

A fresh independent read-only review found four evidence/cleanup issues. The
isolation victim now stays in a real guest loop during the attacker fault, and
eight actual guest loops must all be observed running before cancellation.
Deadline failure retains preceding backend/cleanup diagnostics. The CPU
benchmark now uses a longer 100-million-step workload, prepares every stopped
partition before starting a batch, and rejects any sample where all guests
cannot be observed running together. Failed preliminary overlap runs are
retained separately. Fresh-process startup samples now include process
shutdown, job/pipe handle release and full group lifecycle wall time; a
failed shutdown invalidates a sample. The reviewer rechecked these fixes and
found two remaining details (deadline test exact-match assertion and shutdown
result validation), both corrected before the recorded 2026-10-24 full Release
12/12 run.

The final 30-sample run completed after the last benchmark code change. Its
930 raw rows validate; re-running the summarizer produced an identical summary,
and both executable SHA-256 hashes match the metadata. Fresh CMake configure,
full Release build and CTest passed 12/12, including actual WHP isolation and
supervisor death. The raw CTest log contains twelve `Test Passed` entries.
The requirement-by-requirement audit is `docs/results/acceptance-audit.md`.
At that checkpoint, the only remaining gate was owner review of the proposed
workload-specific performance criteria before describing overhead as acceptable.

## Owner performance review and acceptance closure

The owner approved the workload-specific thresholds in
`docs/results/benchmark-report.md` after receiving the complete 930-row
benchmark and acceptance audit. The saved summary passes all eight numeric
checks: one-VM CPU ratio median/p95, eight-VM ratio median/p95, eight-worker
full lifecycle and process-start p95, ready aggregate worker private memory,
and supported-console execution p95. The approved claim is limited to the
recorded Windows host, built-in workloads and console device. The final
requirement audit now records every gate as met within that scope.
