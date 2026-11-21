# Project status

**Status as of 2026-11-21: NO-GO.** Atlas is an unreleased Windows x64 WHP
prototype. It has not been deployed. The Day 7 release decision remains
**NO-GO**; the [current gate matrix](release-gate-current.md) and
[release contract](release-contract.md) define the remaining conditions.

The newest retained repository-wide qualification report is the
[2026-11-18 campaign report](results/final-report-2026-11-18.md). This
workspace has since passed a fresh Release build and 32/32 Release CTest cases
on host A, including WHP and GitHub pipeline tests, plus 135/135 GitHub unit
cases. These are engineering results, not a new go decision, host-B evidence,
or real-GitHub qualification. The dated campaign report remains tied to its
named source snapshot.

## Intended product and current implementation

Atlas is being developed toward a GitHub App integration backed by a constrained
Windows WHP guest runtime. GitHub requests a check suite; the service selects a
fixed, allowlisted Atlas workload, runs it on an approved Windows host, and
reports a Check Run bound to the requested commit. The VMM is the execution
engine for this product direction, not a separate production hypervisor
offering.

The current development implementation accepts signed
`check_suite.requested` deliveries and runs the fixed `atlas-ci-v1` policy. It
does not build or test the commit's source, execute GitHub Actions, or run
repository-controlled code. Local mock tests and an earlier private pilot do
not qualify a public or production deployment.

## Runtime today

Atlas is a small user-mode virtual-machine monitor built on Windows Hypervisor
Platform. The supervisor manages local VM lifecycle and starts one worker
process per VM. A worker owns one WHP partition with one vCPU. The built-in
16-bit guests execute real instructions. Only the three documented guest pages
are mapped; the current product has a bounded scalar console device and no
general guest loader.

The GitHub integration described above reports the result of a built-in
`memory` guest. It is a development implementation and has not been qualified
for public deployment.

## Release blockers

- The required continuous 24-hour soak did not complete. The longest attempt
  lasted 18 h 55 min 29 s and ended on host power loss without analyzer output.
  On 2026-11-18 the release owner deferred another local attempt.
- The host-restart drill has not run, and approved host B has not been qualified.
- Current-artifact install/rollback, independent evidence review and a new
  release-owner decision remain open.
- Public TLS ingress, split-account operation and repeat real-GitHub testing
  have not been performed.

See the [task ledger](../tasks/todo.md) for owner decisions and the
[release evidence index](results/README.md) for dated, source-specific results.
Dated reports and raw evidence are retained as provenance; they apply only to
the source, executable, host and time identified in each record.
