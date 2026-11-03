# T10 reference-host benchmark plan

> **Status note (added 2026-11-03).** This plan was executed; results are in the [T10 report](results/day-6-t10-host-a-benchmark-report.md), which records two failed gates. T10 was later checked by owner decision on 2026-11-02; instructions below to leave the checkbox open describe the plan at the time.

## Scope

Collect one new benchmark evidence bundle on reference host A using the frozen
T6 binaries from commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`.
Use the existing benchmark, summarizer, and acceptance script; no VMM code,
candidate bytes, or release thresholds change in this task.

## Steps and checks

1. Verify the downloaded candidate ZIP against its sidecar and the recorded
   commit with `tools/verify-release-package.ps1`. Check both executable hashes
   against the [T6 record](results/day-4-t6-candidate.md).
2. Create a new evidence directory, refusing to overwrite a previous attempt.
   Record UTC time, OS build/revision, CPU, RAM, power/battery state, host load,
   PowerShell/Python versions, collector revision, analysis-script hashes, and
   the candidate manifest. Preserve the archive-verification output.
3. Run `tools/probe-whp.ps1 -ProbePartition`, then the frozen
   `hybrid_benchmark.exe --samples 30 --warmups 3`. Capture stdout CSV, stderr,
   exit code, and UTC start/end times separately. Retain partial output on
   failure; do not append another attempt or silently retry it into the same
   dataset. Keep historical prototype samples unchanged.
4. Validate samples with `tools/summarize-benchmark.py`, then
   `tests/benchmark-acceptance.ps1 -Summary <new-summary> -Samples <new-csv>`.
   Run the existing summarizer regression tests. Check the new dataset's
   reported statistics against raw rows and the fixed release-contract gates.
5. Save a pass/fail report and SHA-256 manifest for the evidence. Update T10's
   progress note; leave its checkbox open because host B measurements and
   independent final review remain outstanding.

## Acceptance and limits

- The bundle identifies the exact frozen archive and executable bytes, with a
  successful partition probe and actual benchmark guest execution.
- A successful dataset has 930 rows: 30 complete measured samples after three
  warmups for CPU/startup at 1/2/4/8 VMs and console at one VM. Every expected
  checksum, output, overlap, and configuration must validate.
- Pass/fail uses the existing startup, CPU/native, memory/capacity, and console
  thresholds in the [release contract](release-contract.md). Failure is a
  useful result and must not be hidden by changing thresholds or dropping rows.
- Interactive host load is recorded. No unrelated applications are terminated,
  no host settings are changed, and no reboot is performed. This is a host A
  measurement, not second-host qualification, soak evidence, or release approval.
- Debug a failed command from its preserved output. Apply regression tests
  before any confirmed analysis-code correction; a candidate-code correction
  would require a new candidate and affected qualification evidence.

## Reversal

Only new evidence, this plan, a report, and the T10 progress entry are added.
They can be reverted together without altering the frozen artifact or prior
measurements. No deployment or external publication is part of this task.
