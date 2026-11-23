# Project status

**Status as of 2026-11-23: NO-GO.** Atlas is an unreleased Windows x64 WHP
prototype and has not been deployed. The Day 7 restricted-release decision
remains **NO-GO**; the [current gate matrix](release-gate-current.md) and
[release contract](release-contract.md) define the remaining conditions.

The newest retained repository-wide qualification report is the
[2026-11-18 campaign report](results/final-report-2026-11-18.md). Current
workspace validation executes a Release build and the complete **32/32** CTest
suite (`15` `policy`, `17` `hardware` on Host A), including `github_unit`
(`135` cases) and `github_pipeline` (`38` cases). These are local engineering
results — not a new go decision, Host B qualification, or current-source
real-GitHub qualification. Dated records under [`docs/results/`](results/README.md)
remain bound to their named source commits, executables, and hosts.

## Intended product and current implementation

Atlas is being developed toward a GitHub App integration backed by a constrained
Windows WHP guest runtime. GitHub requests a check suite; the service selects a
fixed, allowlisted Atlas workload (`atlas-ci-v1`), runs it on an approved
Windows host, and reports a Check Run bound to the requested commit. The VMM is
the execution engine for this product direction, not a separate production
hypervisor offering.

The current development implementation accepts signed `check_suite.requested`
deliveries and runs the built-in `memory` payload under `atlas-ci-v1`. It does
not fetch, build, or test the commit's source, execute GitHub Actions, or run
repository-controlled code. Local mock tests and the 2026-11-13 private pilot
do not qualify a public or production deployment; see the
[GitHub integration guide](integrations/github.md) and
[security assessment](integrations/github-security.md).

## Runtime today

Atlas is a small user-mode VMM on Windows Hypervisor Platform (`hybrid_vmm.exe`).
The supervisor manages local VM lifecycle and launches one worker process
(`--worker`) per VM inside a kill-on-close Windows Job Object. Each worker owns
one WHP partition with one vCPU and three mapped 4 KiB guest pages, executing
built-in 16-bit real-mode programs with a bounded port `0xE9` scalar console
and no general guest loader.

## Release blockers

- **24-hour soak (REM-3):** Not completed. The longest attempt lasted
  18 h 55 min 29 s and ended on host power loss without analyzer output. On
  2026-11-18 the release owner deferred another local attempt.
- **Host restart and Host B (REM-2):** The host-restart drill has not run, and
  approved Host B (Row B) remains unqualified.
- **Current-artifact delivery and reviews:** Current-artifact performance,
  clean-checkout packaging/install/rollback rehearsal, and independent
  security/evidence reviews remain open.
- **Public GitHub integration:** Public TLS ingress, split-account execution,
  GH-7 storage migration, and current-source real-GitHub validation remain
  open.

See the [task ledger](../tasks/todo.md) for recorded owner decisions and the
[release evidence index](results/README.md) for dated qualification records.
