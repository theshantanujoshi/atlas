# Project debugging audit (completed pass)

> **Status note (added 2026-11-12).** The release package payload described
> below as a thirteen-path set now carries fourteen paths: the MIT `LICENSE`
> file was added to the packager, the verifier's required payload set and its
> regression tests on 2026-11-12, so that a redistributed archive carries the
> copyright notice. The findings in this record are left as they were written.
> See [the owner decisions](owner-decisions-2026-11-12.md).

Status: the 2026-10-29 to 2026-10-30 debugging pass is complete. This is not
a release qualification or T5/T8 clearance. The working tree was clean at
`8dfa639` when this pass began; the separately modified
`docs/research/platform-feasibility.md` was not part of the audit commits.

## Method

This pass applied the six requested debugging guides: `diagnosing-bugs`
(mattpocock/skills), `systematic-debugging` (obra/superpowers),
`debugging-and-error-recovery` (addyosmani/agent-skills),
`debugging-strategies` (wshobson/agents), `debug-agent` (millionco/debug-agent),
and `systematic-debugging` (NousResearch/hermes-agent). For each confirmed
defect, the record below identifies a reproducible failure, the observed
cause, the focused correction, and the passing regression. The package
verifier investigation also captured temporary debug-agent runtime evidence
before and after the fix. Focused probes were followed by the full real-WHP
suite and, at completion, both Release and Debug configurations.

## Reproducible baseline

- `cmake --build build --config Release`: passed.
- `ctest --test-dir build -C Release --output-on-failure`: 19/19 passed, including
  the real-WHP hardware and process tests, in 42.91 seconds.
- `ctest --test-dir build -C Release -R '^whp_lifecycle$' --repeat until-fail:20
  --output-on-failure`: 20/20 passed. This exercises the test's 50 stop/halt
  races per invocation; it does not establish absence of all races.
- MSVC `/p:RunCodeAnalysis=true /m:2` completed. Warnings C26110, C26117 and
  C26115 point to `Vm::Impl::execute` around nested scoped locks and its call to
  `notify_timer`. Source inspection found `resource_mutex` and `snapshot_mutex`
  in separate lexical scopes; these warnings are not yet evidence of a runtime
  deadlock. C28160 points to the `VirtualFree` forwarding wrapper in a failure
  fixture, whose arguments are supplied by the production `close` path as
  `(memory, 0, MEM_RELEASE)`. No source change is justified by these warnings
  alone.

## Confirmed finding: duplicate CTest names accepted in a release archive

The frozen T6 archive passed `verify-release-package.ps1` unchanged. A
disposable copy changed one JUnit case name from `wire` to `policy`, kept the
declared and actual count at 18, updated its manifest entry and checksum
sidecar, and also passed the verifier before the fix. A debug-agent runtime
record for this run showed `declared=18`, `actual=18`, `unique=17`, and two
`policy` names. The verifier compared counts but not name uniqueness, so it
could report a package with omitted test coverage as verified.

A new `package_verifier` CTest constructs a minimal valid archive and a
duplicate-name archive. It failed before the fix because the duplicate archive
was accepted. The verifier now rejects blank and duplicate CTest names using
ordinal comparison. In the post-fix run, debug-agent recorded `2/2` distinct
names for the valid fixture and `1/2` for the duplicate; the valid fixture
passed, the duplicate was rejected with a specific diagnostic, and the frozen
T6 archive still verified. Temporary source instrumentation was removed after
the before/after evidence was captured. The complete Release suite passed
20/20 on the real-WHP host in 46.15 seconds.

This fix closes the demonstrated duplicate-name gap. The verifier still relies
on the package creator's separate exact-suite comparison and on the checksum
sidecar's provenance; these are separate trust boundaries, not proved by this
regression.

## Confirmed finding: inconsistent benchmark worker rows accepted

The benchmark emits one `batch_wall_ms` value for every worker in a sample.
The Python summarizer and PowerShell acceptance check both accepted a saved
CSV copy where `cpu_8`, sample 0, worker 1 had `batch_wall_ms=999999` while
worker 0 retained 118.0012 ms. The recomputed summary still reported an
eight-VM p95 of 209.7327 ms, because the summarizer read only worker 0's
batch value; the acceptance check verified the new CSV hash but did not compare
worker rows. No original benchmark evidence was changed.

Focused Python and CTest regressions both failed before the fix and passed
after it. The summarizer and acceptance check now require the shared batch
wall value to agree across workers; startup rows also require matching batch
shutdown values. The unchanged saved CSV still summarizes and passes the
acceptance check. The full Release suite passed 21/21 on the real-WHP host in
49.33 seconds. The Python regression was run with `D:/python.exe`; it is not
part of CTest because Python is not a required build/test dependency.

## Confirmed finding: post-start worker state regression was accepted

The worker protocol checked each reply against its command, but accepted an
`inspect` reply claiming `created` or `ready` after an accepted `start`. A
faulty worker fixture reproduced this: `WorkerVm::wait` threw `Wait requires a
started VM` instead of returning a failed snapshot. The new two-mode
regression failed before the correction and passed afterward. `WorkerVm` now
treats either pre-execution state after a started run as a protocol failure,
terminates its worker, and returns a failed snapshot with the state-regression
diagnostic. A follow-up fixture then showed the same gap before `start`: a
`ready` VM could be reported as `created` by `inspect` without failing closed.
That regression failed against the first correction. Further faulty replies
showed that an unconfigured `start` and a second `configure` while ready could
also be acknowledged as successes. The final check uses the prior snapshot
and command to reject invalid `initialize`, `configure`, `start`, `inspect`,
`stop`, and `shutdown` transitions. The focused regression failed before each
correction and passed afterward. All 21 Release CTests passed on the real-WHP
host; the final full suite took 47.44 seconds.

## Confirmed finding: tabletop EOF manufactured a complete record

With input closed after card 1's diagnosis and action, the recorder returned
exit code 0 and wrote `status: awaiting_review` with six cards. Card 1 lost its
verification answer and cards 2–6 had `null` answers, yet the script had
treated every `Read-Host` EOF as if the operator entered a response. The
initial disposable record is under `build/tabletop-partial-repro/partial.json`;
it is not T5 evidence.

The new `recovery_tabletop` CTest reproduced the false completion before the
fix. The recorder now distinguishes EOF from an intentionally blank answer,
saves a card on reveal and after each answer, and exits nonzero while leaving
`status: incomplete` on EOF. The test confirms the first card's diagnosis and
action survive, no missing verification or completion timestamp is invented,
and an existing record is not overwritten. A second red/green regression showed
that text entered at a card-reveal prompt was silently discarded; the recorder
now rejects that input and leaves the session incomplete. T5 also requires the
session method in the raw record, which the recorder had omitted. A third
red/green check now verifies a required `session_method` field. Six fully
entered cards remain aligned and reach `awaiting_review`. The final complete
Release suite passed 22/22 on the real-WHP host in 48.64 seconds. These fixes
improve the recorder; they do not supply the missing human T5 tabletop or
practical recovery evidence.

## Confirmed finding: non-VM CLI errors carried a false VM identity

A live command script containing `unknown command` left a running VM available
for subsequent `inspect`, `wait`, and `delete`, and exited 1 as documented.
However, stderr emitted `command_failure` with `vm: "command"`, incorrectly
treating the unknown command's second token as a VM identity. A list command
with an extra token had the same problem. This could misroute incident review
to a VM that never existed.

The `diagnostics` CTest now checks that unknown and `list` errors have an empty
`vm` while `inspect missing` retains `vm: "missing"`. It failed before the fix
and passed after the CLI restricted diagnostic VM extraction to VM-targeting
commands. The complete Release suite passed 22/22 on the real-WHP host in
58.55 seconds. The schema now states the intended distinction.

## Worker launch: real post-creation failure path exercised

The prior `worker_launch` test covered normal job-contained launch and
simulated cleanup states, but no actual failure after `CreateProcessW` returned.
The launch path now accepts an internal callback between exact-job verification
and `ResumeThread`, keeping production job checks mandatory. A test callback
retains a duplicate handle to the real suspended child and throws. The catch
path then terminates that child and reports its initial/termination/final
observations. The test requires both `confirmed_terminated=1` in the launch
error and a signaled exact process handle. It passed, as did the complete
Release suite (22/22, real-WHP host, 55.71 seconds). This closes the specific
post-creation test gap; it does not prove recovery from every Win32 cleanup
failure or establish durable post-crash reconciliation.

## Confirmed finding: oversized first line preserved file-start state

A script with a running VM, a 5,000-byte command, and subsequent valid
`inspect`/`stop`/`delete` commands rejected the oversized line but preserved
the VM and completed cleanup. A partial final command at EOF likewise produced
an error, stopped the active VM, and exited 1. These behaviors matched the CLI
contract. The oversized line's `command_failure` diagnostic, however, reported
stage `initialize` even though the supervisor was already running. The parser
also kept its first-line flag set after rejecting an oversized first line, so
a UTF-8 BOM at the start of the *second* line was incorrectly accepted.

The `diagnostics` and `cli` CTests reproduced both mismatches before the fix.
The parser now consumes first-line status before checking size, and oversized
input is labeled stage `input`. Both focused tests passed; the complete
Release suite passed 22/22 on the real-WHP host in 68.83 seconds. This does not
change the documented rule that a BOM is accepted only at the start of a file.

## Cancellation failure: final state checked on real WHP

The original real-WHP lifecycle tests covered successful host stop and guest
deadline, but could not inject a `WHvCancelRunVirtualProcessor` error. The
`WhpApi` seam now includes that call. A lifecycle fixture invokes the real WHP
cancel operation so the infinite guest can terminate, then reports `E_FAIL` to
exercise the error path. The VM finished with `state: failed`, `outcome:
failed`, `failure_stage: stop`, and the WHP operation in its diagnostic. The
focused lifecycle test and complete Release suite passed (22/22, real-WHP
host, 53.06 seconds). This verifies that an observed cancellation API error is
not silently reported as a clean stop. It does not establish that a direct
in-process `Vm::stop` is bounded when the OS cancel operation fails to stop a
guest; the released supervisor's separate five-second worker boundary is the
containment mechanism for that case.

## Confirmed finding: JUnit suite totals hid a failed case in a package

The release verifier checked the JUnit suite's declared zero failure/error/skip
totals and test count, but did not inspect individual `<testcase>` results. A
disposable archive with two unique names, zero suite failures, and a nested
`<failure>` element passed verification after its manifest and checksum sidecar
were updated. The `package_verifier` CTest reproduced this false acceptance.

Packaging and verification now reject any test case containing `failure`,
`error`, or `skipped`, and reject a non-`run` status when present. The focused
test covers all three nested result elements and passed after the correction.
The unchanged frozen T6 archive still verified with its recorded SHA-256
`1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`.
The complete Release suite passed 22/22 on real WHP in 61.67 seconds. As with
the duplicate-name finding, this checks internal evidence consistency; the
checksum sidecar must still come from a trusted release source.

## Confirmed finding: empty or mismatched WHP preflight was accepted

The release verifier checked the top-level `success` and `partition_probe`
flags plus whether any listed HRESULT was nonzero. An empty `checks` array
therefore passed as partition/vCPU proof. A disposable archive with a complete
seven-operation probe but a different Windows build than the manifest also
passed. The `package_verifier` CTest reproduced both false acceptances.

Packaging and verification now require the exact probe sequence: hypervisor
capability, partition creation, processor-count property, partition setup,
vCPU creation, vCPU deletion, and partition deletion. They require each HRESULT
to be zero, `mode: partition-probe`, x64 process architecture, and a reported
hypervisor. Packaging compares the probe's Windows version to its current
host; verification compares it to the manifest's approved host-A version. The
focused test rejects an empty probe, duplicate operation hiding missing
partition cleanup, and a different Windows build. The unchanged frozen T6
archive still verified, and the complete Release suite passed 22/22 on real
WHP in 54.96 seconds. This checks internal consistency; it cannot establish
that a separately supplied preflight JSON was genuinely produced on that host.

The packaging path was also exercised from an isolated clean local clone at
commit `6a4cc6733e38b5dea637bb8b4c67f44e51d6c6de`. MSVC 19.44.35229.0,
Windows SDK 10.0.26100.0, and CMake 3.31.6-msvc6 configured a Release build.
The fresh WHP probe reported seven successful operations; the fresh Release
CTest passed 22/22 with no skips in 71.63 seconds. `package-release.ps1`
created `build/audit-package-6a4cc67/build/release-candidate/atlas-6a4cc6733e38-windows-x64.zip`;
`verify-release-package.ps1` accepted its manifest, 13 payload files, commit,
and checksum `79a422630b41f14adf0b64ac4a4c8e8aea54bca656ebf0a58ed4fe77f6d0c12a`.
This is disposable local audit output, not a newly approved release candidate.

## Confirmed finding: rejected reconfiguration lost its actual reason

An adversarial CLI script filled eight reservations, attempted invalid RAM and
count operations, shrank one ready VM, deleted another, and then attempted to
reconfigure the ready VM to a different RAM size. The worker correctly rejected
that state transition, but the supervisor compared its unchanged configuration
against the requested one before reading `accepted: false`. It reported a
protocol configuration mismatch rather than the worker's actual `Configure
requires a created or stopped VM` reason. The reservation remained within the
eight-VM and 128-MiB limits.

A real-worker `worker_faults` regression reproduced the wrong reason before the
fix and passed afterward. `WorkerVm::exchange` now checks an explicit worker
rejection after identity validation and before comparing successful reply
configuration. Rejected commands still fail the VM and terminate its worker,
as the existing fail-closed policy requires; they now retain the command's
actual rejection reason and `configure` failure stage. The adversarial CLI
sequence returned exit 1, eight reservations totaling 117,506,048 bytes, and
the expected reason. The full Release suite passed 22/22 on real WHP in
53.62 seconds.

## Guest payload construction and negative-exit campaign

Source inspection found the built-in payload byte sequences consistent with
their intended arithmetic, memory, console, invalid-I/O, and protected-memory
behaviors.
The positive smoke, memory, benchmark, console and lifecycle cases remain
covered by the Release suite and benchmark checks. To recheck the negative
payloads after the worker changes on this audit branch, the saved
`t7-negative-guest-exits-v1` campaign was run against the current executable
SHA-256 `190ff9ca28b7bc363bea71a6003c8a27bee073ee09d8769b7a7c841f824fd11c`.
All 11 negative payloads at 64, 1,024 and 16,384 KiB passed: 33/33 expected
exit-code-1 failures, zero timeouts, and zero observed orphan workers. This is
the campaign's scoped oracle, not exhaustive x86 instruction coverage.

The [raw campaign archive](project-debug-guest-exits-1e7aa13.zip) contains all
33 command files, stdout/stderr streams and `summary.json` (100 entries), with
SHA-256 `1b99c1460e4e0caa183e6e462479a99c8914ce19c5544be4a7f546cd36a5cd1a`.
The summary itself hashes to
`d95a0dbcd5d406983a4abd5a7ed4473a26adb8099ca166bedc76ba223bd3457b`.
No new payload defect was reproduced in this campaign.

## Confirmed finding: impossible canceled start reply

The worker server handles one control command at a time. Its `start` command
clears the stop request before launching execution, and no later `stop` can be
processed until the start reply is sent. An adversarial worker fixture returned
an accepted `stopped`/`canceled` snapshot directly from `start`. The supervisor
accepted this impossible cancellation as a terminal result. The new fixture
made `worker_terminal_replies` fail before the fix; the supervisor now rejects
that reply as a protocol failure and terminates the worker. The focused test
passed afterward, and the full Release suite passed 22/22 on real WHP in
56.18 seconds. This closes the specific canceled-start case; it does not prove
all possible worker-result combinations are valid.

The same fixture then returned `stopped`/`canceled` from `inspect` after a
running `start`, again without any `stop` command. The focused test failed
before the follow-up fix. The supervisor now tracks whether it accepted a
`stop` since the last start and rejects canceled inspect replies without one.
The real-worker concurrent wait/stop test remains in the full suite to check
that a genuine cancellation is still accepted. The full Release suite passed
22/22 on real WHP in 57.03 seconds after this follow-up.

## Confirmed finding: unconfirmed job termination lacked process fallback

`cleanup_process` waited on the owned worker after requesting job termination,
but a failed request followed by a still-running child ended cleanup without
using the exact child process handle. A simulated job API failure and two
running observations reproduced this gap before the fix. Cleanup now requests
termination of that exact process and waits again whenever a verified job
request does not yield a confirmed child exit. The result retains the primary
job error and fallback error, and reports cleanup unresolved if the last
observation still shows a live child. The focused `worker_launch` test passed
afterward, including the still-unresolved case, and the full Release suite
passed 22/22 on real WHP in 53.96 seconds. This deterministic API-seam test
does not claim that a real Windows termination API failure occurred.

## Confirmed finding: benchmark acceptance trusted stale summary metrics

The benchmark acceptance check matched the raw CSV hash to a JSON summary but
used the JSON performance metrics without recomputing them. A fixture changed
two complete eight-VM startup batches to 999,999 ms, updated the CSV hash in
the JSON, and left its old passing p95 in place. The old check reported PASS.
The check now requires each of the 930 expected workload/sample/worker slots,
validates their identities and key workload facts, calculates the gate median
and nearest-rank p95 values directly from CSV, and compares those values with
the reported summary before applying thresholds. The forged fixture now fails
at the eight-VM full-lifecycle gate. The focused benchmark checks passed, and
the full Release suite passed 22/22 on real WHP in 54.39 seconds. This tests
the saved prototype benchmark acceptance policy; it is not a T10 release
benchmark rerun on the frozen candidate and second host.

## Archive entry ambiguity at the release verifier boundary

The verifier previously checked archive paths for traversal but did not check
for repeated entry names before extraction. Exact and case-colliding copies of
`verification/ctest-results.xml` failed only because `Expand-Archive` raised a
cleanup error; neither was falsely verified in this probe. The verifier now
rejects both variants explicitly before extraction using a case-insensitive
set of logical entry names. The focused `package_verifier` regression
passed, the unchanged frozen T6 archive still verified at SHA-256
`1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`,
and the full Release suite passed 22/22 on real WHP in 55.96 seconds.

## Confirmed finding: later command hid original guest failure

A real-WHP CLI script ran `wrong-result` to a failed terminal state, tried an
invalid restart, deleted the VM, recreated the same name with `smoke`, and
completed a successful fresh run. Before the fix, the rejected restart
terminated the old worker as intended but replaced the deleted VM's original
`run` failure stage and guest-result diagnostic with the later `start`
rejection. The new CLI regression reproduced that loss. Worker failure
handling now retains the first failed snapshot's stage and diagnostic, appends
a bounded description of the later worker failure, and still terminates the
worker. The focused CLI test passed afterward, as did the full Release suite
22/22 on real WHP in 56.83 seconds. The script's overall exit remains 1
because a failure occurred, even though the new smoke VM succeeded.

## Confirmed finding: terminal worker failure lacked usable diagnosis

The worker protocol permitted an accepted `failed` snapshot with failure stage
`none` and an empty diagnostic. An adversarial worker fixture showed that the
supervisor accepted it and emitted `vm_failure` with no stage or message.
A second fixture used stage `run` but only whitespace for the diagnostic;
it also passed the old validation. The supervisor now rejects both terminal
replies as protocol failures and terminates the worker. The focused
`worker_terminal_replies` test failed before each validation change and passed
afterward. The full Release suite passed 22/22 on real WHP in 67.78 seconds.
Actual VM execution failures retain their stage and diagnostic; transient
nonterminal snapshots may still carry the default failed outcome while running.

## Confirmed finding: WHP probe accepted a non-S_OK result

The probe's HRESULT recorder treated every nonnegative result as success,
while candidate packaging requires `0x00000000` for each WHP operation. A new
host-only policy test preloads a stub WHP API that returns `0x00000001` for
`WHvGetCapability(HypervisorPresent)` and zero for the other calls. Before the
fix, `probe-whp.ps1 -ProbePartition` reported `success: true`,
`partition_probe: passed`, and exit 0 despite recording that non-S_OK result.
The recorder now requires exact zero and preserves the positive result in a
failed JSON report. The focused test passed in isolation, and a separate real
local WHP probe returned S_OK for all seven operations. One focused CTest timed
out at 20 seconds when run concurrently with the real probe; the isolated
rerun took 2.12 seconds. The full Release suite, including the new policy test
and real-WHP cases, passed 23/23 in 60.80 seconds. This stub checks the probe's
result handling, not the Windows WHP API's actual behavior for positive codes.

## Confirmed finding: backend accepted non-S_OK WHP operations

The backend's acquisition and run checks, and its teardown recorder, used
`FAILED(result)`. WHP documents `S_OK` as the successful result for
[partition creation](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvcreatepartition),
[GPA mapping](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvmapgparange),
and [partition deletion](https://learn.microsoft.com/en-us/virtualization/api/hypervisor-platform/funcs/whvdeletepartition).
An injected `S_FALSE` returned after real partition creation was admitted by
the old backend. A separate injected `S_FALSE` from partition deletion could
make cleanup forget the still-live partition and free its backing RAM. The
new `whp_setup` regression failed before the fix. Both paths now require exact
`S_OK`; the create fault unwinds the owned real partition, and the delete fault
retains the partition and backing RAM for a successful retry. The focused test
passed afterward, and the full Release suite passed 23/23 on real WHP in
61.38 seconds. These are injected status results; the local WHP API returned
`S_OK` in the unmodified real-hardware cases.

## Confirmed finding: worker accepted an impossible stopping reply

The worker server handles control commands serially and writes each reply only
after the VM operation returns. `Vm::stop` may enter `stopping` internally, but
its reply is written after stop completes. The supervisor nevertheless accepted
`stopping` from a fabricated `start` or `inspect` reply. A fixture reproduced
both paths; the focused `worker_terminal_replies` test failed before the
validation change. The supervisor now treats that state as a protocol failure
and terminates the worker. The focused test and full Release suite passed
afterward (23/23, zero failures, 63.22 seconds on real WHP).

## Confirmed finding: nonterminal worker reply carried a guest result

The worker's `created`, `ready`, and `running` snapshots have an empty
`RunResult` until execution reaches a terminal state. The supervisor accepted
a fabricated `running` reply containing `rax=42`, output `*`, and an exit
count, from either `start` or `inspect`. The new fixture made
`worker_terminal_replies` fail before validation. The supervisor now rejects
nonterminal replies whose result differs from the default empty result and
terminates that worker. The focused regression passed afterward, and the
complete Release suite passed 23/23 on real WHP in 70.16 seconds. This
prevents a faulty worker from publishing guest-result fields before a
terminal state; it does not claim an untrusted worker process is a security
boundary.

## Confirmed finding: cleanup reply erased a terminal guest failure

`valid_continuation` allowed `stop` or `shutdown` to replace an already
`failed` worker snapshot with `stopped`. A faulty-worker fixture first
reported a real-shaped `run` failure, then returned a fabricated successful
halt from cleanup. After correcting the fixture to keep its pipe open for the
reply, the pre-fix focused test showed `stop` changing the supervisor snapshot
to `stopped` with failure stage `none` while the worker remained alive. The
transition rule now requires an already failed VM to remain failed through
both cleanup commands. The focused test passed for `stop` and `shutdown`, and
the full Release suite passed 23/23 on real WHP in 67.49 seconds. A protocol
rejection preserves the original `run` stage and diagnostic while terminating
the faulty worker.

## Confirmed finding: benchmark summary accepted missing first output

Every measured benchmark workload emits at least one console byte, but the
raw CSV summarizer exempted `guest_first_output_ms` from its nonnegative
measurement check. Replacing one startup row's measured value with the `-1`
"no output" sentinel still produced a valid summary. The new focused Python
regression failed against the old validator and passed after it required a
nonnegative first-output time. The unmodified 930-row CSV still summarizes;
the complete Release suite passed 23/23 on real WHP in 63.39 seconds. This
fix validates the presence of a reported first-output measurement; it does
not independently remeasure the historical benchmark run.

Follow-up: the independent PowerShell release acceptance check still admitted
a CSV whose startup row had `guest_first_output_ms=-1` when its summary hash
was updated. A new `benchmark_integrity` mutation reproduced this false pass
before the acceptance check was changed. That check now requires a finite,
nonnegative first-output measurement on every raw row. Focused benchmark
acceptance/integrity tests passed 2/2; the complete Release suite passed
23/23 on real WHP in 75.02 seconds. A matching hash alone does not establish
that every raw measurement is valid.

## Confirmed finding: package verifier accepted an incomplete archive

The release packager declares two executables, nine operator documents, and
two verification records, but the verifier previously accepted any
self-consistent manifest. Its test fixture contained only the two verification
records and returned `verified_files=2` as a successful candidate. The new
regression failed before the fix. The verifier now requires the complete
thirteen-path payload set; the fixture supplies those paths for its valid
case and still checks malformed evidence and colliding ZIP entries. The
focused package test passed after the fix, and the complete Release suite
passed 23/23 on real WHP in 66.02 seconds. The fixture uses placeholder file
bytes, so this check proves archive completeness and manifest consistency,
not executable provenance or release approval.

## Final verification and residual risks

The current release verifier accepted the actual frozen T6 archive after its
payload-completeness hardening: commit
`4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, ZIP SHA-256
`1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`,
and 13 verified files. A current-tree MSVC `/p:RunCodeAnalysis=true /m:2`
build completed. It repeated the baseline three `Vm::Impl::execute`
lock-tracking warnings and the test-only `VirtualFree` wrapper annotation
warnings; no new warning class appeared. Renaming the two scoped guards in a
temporary probe did not remove the lock warnings, so that no-behavior edit was
reverted. These warnings remain source-reviewed but are not runtime proof of a
deadlock or a clean static-analysis result.

The repository-wide documentation check found that `docs/limitations.md`
still stated that no fuzzing had occurred and listed fuzzing solely as future
work. The accepted T7 record documents 50,000 deterministic worker-wire
mutations and 66 real-WHP negative guest runs. The limitation now states that
bounded coverage and retains the explicit lack of an independent penetration
test or production security certification. The linked T7 result file exists.
The build guide also called its historical 13/13 suite "current"; it now
states the 2026-10-30 local 23/23 result and directs readers to run the suite
for the source under review. The dated 2026-10-24 project-status ledger is
explicitly labeled as a historical snapshot.

An interactive real-WHP CLI probe exercised a background failure without a
`wait` command: `create vm loop 1024 20`, `configure`, `start`, a 100 ms pause,
then `list` and `quit`. The `list` snapshot reported `failed` with stage `run`
and `Execution deadline exceeded`; shutdown preserved that result, and the
supervisor exited 1. This closes the specific concern that a background
deadline observed only through `list` would be reported as a clean exit. It
does not prove every CLI failure transition. A persistent `cli` regression
now waits for the actual `start` reply before delaying and checking the later
`list`/shutdown states. Its first version used a pause measured before `start`
was processed and failed intermittently with a still-running `list` snapshot;
the synchronized version passed three repeated real-WHP runs. The full
Release suite then passed 23/23 in 79.68 seconds.

A worker-reply fixture then reproduced a terminal-result integrity defect:
after an accepted `stop` reply recorded `stopped/canceled`, a later `inspect`
reply could replace it with `stopped/halted` and the expected smoke output.
The focused `worker_terminal_replies` test failed before the fix. The
supervisor now requires a stopped result to remain identical across subsequent
stopped replies, excluding only its own process-start and per-command control
timings. A transition to `failed` remains possible for a real cleanup error.
The focused test passed after the fix, and the complete Release suite passed
23/23 on real WHP in 68.83 seconds. This proves the exercised control-reply
boundary; it does not establish trust in a compromised worker's first
terminal reply.

The CLI emitted `state: stopped` for both a completed guest and a host-canceled
guest without an explicit outcome field. A real-WHP CLI regression failed
against the old JSON because the field was absent. Snapshots now emit
`outcome: null` before terminal state, then `halted`, `canceled`, or `failed`.
The test covers a smoke halt, an executing loop stopped by the host, and a
deadline failure. The focused CLI test passed after the change, followed by
the full Release suite at 23/23 on real WHP in 69.69 seconds. CLI consumers
can now distinguish these terminal outcomes without interpreting diagnostics.

The same source was also built in MSVC Debug configuration and exercised with
the complete CTest suite on this real-WHP host: 23/23 passed in 87.86 seconds.
The Debug benchmark schema case took 20.25 seconds against its 30-second test
timeout. This is additional configuration coverage, not a substitute for the
required Release candidate build or a timing guarantee on other hosts.

The release candidate packager compared current CTest names to JUnit names
with PowerShell's default case-insensitive `Compare-Object`. A two-name probe
showed that changing `wire` to `WIRE` produced zero differences, so the
packager could accept a JUnit case with a different name. The packager now
uses `-CaseSensitive`. Executing its actual comparison block against the same
probe rejected the changed case and accepted the exact names. The separate
`package_verifier` CTest passed. This checks the name comparison, not a full
candidate packaging run; the latter requires the clean approved checkout and
fresh preflight/CTest evidence.

The recovery smoke script and both forced-death drill checks previously
accepted a `stopped` wait with the expected RAX/output without asserting the
guest outcome. They now require the CLI's explicit `outcome: halted`, so a
canceled result with partial matching output cannot be labeled recovered.
The real-WHP `recovery_drill` CTest passed, the recovery smoke command emitted
`outcome: passed` for the current Release executable, and the tabletop recorder
test passed. The tabletop's `awaiting_review` status still denotes recorded
answers, not observer approval; its test intentionally permits a blank action
for later human review.

A real-WHP `console-burst` timing probe exposed a watchdog scheduling race.
With `deadline_ms=17`, 98 of 100 runs reported `stopped/halted` even though
their measured guest execution took 17.5–27 ms; two runs failed. A 20-run
`whp_lifecycle` regression failed before the fix with an over-deadline halt.
The VM now records its absolute execution deadline and checks completion time
itself, while distinguishing a host stop requested before the deadline from a
late or watchdog cancellation. The focused regression passed after the fix;
a second 100-run CLI probe reported zero late halts (100 deadline failures),
and a 100 ms deadline still permitted a normal halt. The full Release suite
passed 23/23 on real WHP in 80.33 seconds, 20 repeated focused Release runs
passed, and the focused Debug lifecycle test passed. This addresses the
observed late-success race; it does not prove a hard wall-clock stop bound if
the host cannot schedule or interrupt a blocked WHP call.

The PowerShell WHP probe had a second evidence status gap. Running
`-ProbePartition -WhatIf` returned exit 0 and `success: true` while its JSON
said `partition_probe: not-run`; no partition API was called. A new
`whp_probe_contract` fixture with an injected successful capability query
failed before the fix. The probe now treats a declined `ShouldProcess` as an
incomplete requested check, returning exit 1 and `success: false` while
retaining `partition_probe: not-run`. The focused regression passed, a real
partition/vCPU setup and cleanup probe still returned seven S_OK operations
with `partition_probe: passed`, and the full Release suite passed 23/23 on
real WHP in 70.12 seconds. The package gate already required `passed`, so
this closes the probe's misleading direct exit/JSON signal.

Current-tree verification on 2026-10-30: the Release and Debug MSVC builds
passed; the full real-WHP CTest suite passed 23/23 in Release (68.22 seconds)
and 23/23 in Debug (98.50 seconds). The two standalone Python summarizer
regressions passed. MSVC code analysis completed with the same three
`Vm::Impl::execute` lock-tracking warnings and the test-wrapper `VirtualFree`
annotation warnings reviewed above; no new warning class appeared. No
`#region debug log` instrumentation remains in `src`, `include`, `tools`, or
`tests`. The unchanged frozen T6 archive at SHA-256
`1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`
verified 13 files and passed a reference-manifest comparison with another
archive from the same commit. Their ZIP hashes differ because the manifest
time and the run-specific preflight/JUnit files differ; their other payload
hashes match, as the release contract permits. This verifies the archive
check, not a new candidate built from the audit branch.

All reproduced defects in this record have a fix and scoped verification.
The following boundaries remain outside a claim of exhaustive correctness:

1. The supervisor rejects the reproduced false worker replies, but cannot
   independently attest an arbitrary compromised worker's first plausible
   terminal result. A new reply form requires its own reproduction and policy
   test before claiming that form is covered.
2. Process ownership and cleanup were exercised through actual and injected
   failures. A crash on an operator host still requires the runbook's external
   process inventory and owner reconciliation; a process-exit test alone does
   not prove an OS-wide absence of orphans.
3. The late-halt deadline race and cancellation-error path are covered. WHP
   or host scheduling can still delay physical interruption of a blocked run;
   the supervisor's worker-process timeout is the outer control bound.
4. The CLI budget and failure probes cover the recorded cases, not every
   possible input or state interleaving. New behavior needs a specific failing
   reproduction and regression before it is treated as verified.

These are explicit limits of the completed debugging pass. T5 review, second
host qualification, and release approval remain separate decisions with their
own evidence requirements.

## Integration review addendum (2026-10-30)

Reviewing this branch for merge exposed a restart reply edge case. If a new
guest run completed before the worker answered `start`, the supervisor compared
its terminal result with the previous run's result and could fail the worker
when valid per-run timing changed. A deterministic worker fixture with two
immediate successful runs reproduced the rejection before the fix. The
supervisor now compares terminal results only for continuation commands, not
for a new `start`. The focused `worker_terminal_replies` test passed after the
fix. Complete real-WHP CTest runs then passed 23/23 in Release (71.62 seconds)
and 23/23 in Debug (91.01 seconds).
