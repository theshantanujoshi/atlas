# Implementation progress

Plan: `docs/superpowers/plans/2026-10-24-whp-vmm.md`.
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
- Prepared `CMakeLists.txt`, configuration declarations and 34 policy cases in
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
