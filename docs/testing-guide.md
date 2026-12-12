# Testing guide

This guide describes how Atlas is tested: the test layers, every registered
CTest, how to run subsets, what real-WHP execution requires, how CI runs the
suite, and how to interpret and retain results. Build prerequisites are in the
[build guide](build-and-test.md). The registry below matches
[`cmakelists.txt`](../cmakelists.txt); re-read that file if they differ.

A build, a policy-only run, or a skipped test is not evidence that guests
executed. Only the tests labelled `hardware` drive real guest code through the
Windows Hypervisor Platform (WHP).

## Test layers

| Layer | What it exercises | Needs WHP? | Examples |
|---|---|---|---|
| Policy and parsing | Configuration validation, admission budget, GPA range checks, wire encoding, deterministic fuzzing | No | `policy`, `wire`, `wire_fuzz` |
| Process | Worker launch, job assignment, cleanup state machine, and supervisor reply validation against a fake worker (`worker_fixture.exe`) | No | `worker_launch`, `worker_terminal_replies` |
| Hardware | Real partitions, vCPUs, guest execution, exits, memory permissions, lifecycle, isolation and worker processes | Yes | `whp_setup`, `whp_smoke`, `whp_io`, `whp_lifecycle`, `whp_isolation`, `workers`, `worker_faults`, `recovery_timeout` |
| Script | The built `hybrid_vmm.exe` driven through its CLI, stderr diagnostics, supervisor/worker death and recovery | Yes, except `recovery_tabletop` and `whp_probe_contract` | `cli`, `diagnostics`, `supervisor_death`, `recovery_drill` |
| Integration | The GitHub App service, webhook validation, job journal, named pipe, Atlas adapter and Check Run client; the pipeline runs a real WHP guest while the GitHub API is a local mock | Only `github_pipeline` | `github_unit`, `github_residuals`, `github_reporting`, `github_checks_recovery`, `github_ingress`, `github_pipeline` |
| Evidence | The retained benchmark CSV and summary, the summarizer, release-package verifier, candidate kit registry and synthetic soak gates | No, except `benchmark_schema` | `benchmark_acceptance`, `benchmark_integrity`, `benchmark_summary`, `package_verifier`, `host_b_kit`, `soak_analyzer` |

Hardware tests do not skip when WHP is unavailable; they fail (for example with
`UNSUPPORTED: WHP hypervisor absent`). CTest is not configured with a skip
return code, so a pass always means the test ran.

## Requirements

- Everything in the [build guide](build-and-test.md), including PowerShell 7:
  configuring with `BUILD_TESTING=ON` (the default) stops with an error when
  `pwsh` 7 or newer is not found.
- Python 3 for `benchmark_summary`. If CMake cannot find an interpreter it
  prints a warning and does not register that test (the suite then has 37
  tests instead of 38).
- For `hardware` tests: a Windows x64 host with Windows Hypervisor Platform
  enabled and functional. Run `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition`
  first; it must exit 0. The probe creates and deletes an empty partition and
  vCPU; it does not execute a guest.
- Hardware tests start real partitions and child processes. Run them on an
  otherwise quiet host; timing assertions in some tests (for example prompt
  stop within two seconds) assume a host that is not saturated.

## Test registry

| Test | Labels | Timeout (s) | Command | Checks |
|---|---|---:|---|---|
| `policy` | policy | 15 | `policy_tests` | Name, payload, RAM and deadline validation; 8-VM/128 MiB budget; GPA range overflow; benchmark checksum vectors |
| `wire` | policy | 15 | `wire_tests` | Literal header and configuration fixtures; every truncated reply prefix; enum, state and timing validation; size bounds |
| `wire_fuzz` | policy;fuzz | 60 | `wire_fuzz` | Eight fixed invalid inputs (header magic, version, command and size; empty name; zero RAM; reply status; VM state), then 50,000 deterministic mutations of header, configuration and reply seeds; every accepted input must re-encode to the identical bytes |
| `worker_launch` | policy;process | 15 | `worker_launch_tests` | Cleanup state machine with a simulated API; job verification before the worker thread resumes; real launch with job membership, kill-on-close and handle isolation; failed creation |
| `adversarial` | hardware;process;adversarial | 300 | `adversarial_tests` | Forged terminal replies and forged guest-fault fields are rejected; a halt outside the configured payload's code is rejected (exact-RIP regression); real-worker halt ground truth; 60 malformed worker inputs exit bounded and non-zero; concurrent control successes; 40-cycle handle growth |
| `soak_harness` | hardware;soak | 600 | `tests/soak-harness-tests.ps1 -Executable <exe>` | The soak harness itself: plan-only invocation, candidate-hash rejection before evidence creation, one full cycle (four lifecycle batches, two fault/cancel drills, two recovery drills, plateau resource samples), `soak-summary.json`, and a partial run never reported as passing overall |
| `soak_analyzer` | policy;soak | 180 | `tests/soak-analyzer-tests.ps1` | Synthetic 24-hour evidence: resource growth, persistent worker continuity and PID stability, timestamp and batch identity, missing evidence, lifecycle and restart gates, plus a clean synthetic pass; no real soak or reboot |
| `soak_installer` | policy;soak | 60 | `tests/soak-supervisor-install-tests.ps1 -Installer tools/soak-supervisor-install.ps1` | Removal needs no executable and leaves no logon hook; installation without `-Executable` or `-ExpectedSha256` is rejected; a rejected installation creates no logon hook |
| `guest_exit_fuzz` | hardware;fuzz | 900 | `tests/guest-exit-fuzz-tests.ps1 …` | The negative guest-exit matrix: every fault fixture fails at `run` with its own diagnostic, never with a timeout and never with an orphan worker (wraps `tools/fuzz-guest-exits.ps1` at 64/1024/16384 KiB) |
| `doc_links` | policy;documentation | 180 | `tools/check-doc-links.ps1 -Root <repo>` | Every relative Markdown link and anchor in the repository resolves |
| `publication_content` | policy;documentation | 180 | `tools/Test-PublicationContent.ps1 -Path <repo>` | No credential, contact or host-identifier finding unless the owner has accepted that exact `path|kind|masked-value` in `tools/publication-accepted-findings.txt`; a stale, duplicate or malformed acceptlist entry also fails |
| `workers` | hardware;process | 45 | `worker_tests` | Distinct worker processes and partitions; restart; concurrent wait/stop; deadline; benchmark checksum; resource metrics; idle reconfiguration |
| `worker_faults` | hardware;process | 60 | `worker_tests faults` | Malformed, oversized, truncated, mismatched, rejected, silent and exiting workers; malformed requests to the real worker; launch-failure handle leaks; abrupt worker death beside a surviving VM; repeated create/shutdown |
| `worker_terminal_replies` | policy;process | 15 | `worker_tests terminal-replies` | Supervisor rejection of false or inconsistent terminal replies from `worker_fixture.exe` |
| `recovery_timeout` | hardware;process;recovery | 20 | `worker_tests recovery-timeout` | Five-second control timeout on a silent worker, then a fresh `smoke` guest; prints a JSON recovery record |
| `whp_setup` | hardware | 30 | `hardware_tests` | Ten real setup/cleanup cycles; injected failure at every acquisition and cleanup step |
| `whp_smoke` | hardware | 15 | `hardware_tests smoke` | `smoke` guest computes 42, emits `*`, halts with exactly two exits |
| `whp_io` | hardware | 30 | `hardware_tests io` | Rejected I/O forms; exact 64 KiB output cap; wrong halt result; host stop racing a guest exit |
| `whp_lifecycle` | hardware | 30 | `hardware_tests lifecycle` | State transitions; restart; loop cancellation; deadline; failed re-acquisition; 50 start/stop races; destruction while running; handle and memory growth |
| `whp_isolation` | hardware | 30 | `hardware_tests isolation` | Write-code, execute-data and unmapped faults; a live victim beside an attacking worker; 1/2/4/8 concurrent guests at identical GPAs; eight overlapping loops; 32-bit wraparound |
| `cli` | hardware;cli | 45 | `tests/cli-tests.ps1` | CLI lifecycle, outcomes, comments, BOM, invalid input, state errors, duplicates, VM and RAM caps, deadline, EOF/quit with a running guest |
| `diagnostics` | hardware;process;diagnostics | 45 | `tests/diagnostic-tests.ps1` | Health, deadline, worker, protocol and WHP setup/cleanup records on stderr; 512-byte message bound; no guest output in diagnostics |
| `supervisor_death` | hardware;process | 20 | `tests/supervisor-death.ps1` | Killing the supervisor terminates both running workers through their jobs |
| `recovery_drill` | hardware;process;recovery | 45 | `tests/recovery-drill.ps1` | Forced supervisor death then restart; forced worker death then smoke recovery; JSON records with elapsed times |
| `recovery_tabletop` | policy;recovery | 20 | `tests/recovery-tabletop-tests.ps1` | The tabletop recorder preserves partial input, refuses to overwrite a record and aligns six cards |
| `whp_probe_contract` | policy | 20 | `tests/probe-whp-tests.ps1` | `probe-whp.ps1` rejects a non-`S_OK` result and a skipped (`-WhatIf`) probe |
| `benchmark_schema` | hardware;benchmark | 30 | `tests/benchmark-schema.ps1` | One-sample `hybrid_benchmark.exe` run: 31-row CSV schema, checksums, overlap, cold-start fields |
| `benchmark_acceptance` | policy;benchmark | 15 | `tests/benchmark-acceptance.ps1` | Retained CSV hash against `benchmark-summary.json`; 930 rows; prototype performance thresholds |
| `benchmark_integrity` | policy;benchmark | 15 | `tests/benchmark-integrity-tests.ps1` | Mutated CSV and forged summaries are rejected by the acceptance check |
| `benchmark_summary` | policy;benchmark | 30 | `tests/test_summarize_benchmark.py` | Summarizer regression cases (missing first output, conflicting batch wall time) |
| `package_verifier` | policy;package | 60 | `tests/package-verifier-tests.ps1` | `verify-release-package.ps1` accepts a valid package and rejects duplicate, hidden failed/error/skipped cases |
| `host_b_kit` | policy;package | 60 | `tests/host-b-qualification-kit-tests.ps1` | Kit test registry matches the selected commit's archived lowercase `cmakelists.txt`, even when its working tree differs; synthetic package, no Host B qualification |
| `github_unit` | policy;integration | 120 | `tests/integration/atlasgithub.unit.ps1` | 137 GitHub integration unit cases: signatures, policy, job journal, state machine, API client, adapter protocol and recovery logic against a local mock; no supervisor or WHP |
| `github_residuals` | policy;integration | 60 | `tests/integration/atlasgithub.residuals.ps1` | Six groups: cross-runspace mock snapshots, bounded matching fault latency, explicit rejection of incomplete core identities, supported legacy defaults, immutable identity and delivery preservation, corruption and transition rejection |
| `github_reporting` | policy;integration | 120 | `tests/integration/atlasgithub.reporting-tests.ps1 -IncludeSupervision` | Seven API boundaries under 503 and one-second timeout faults, single-attempt POST and uncertain-create recovery, durable results, and manager worker-loss supervision during downstream 503 and delayed responses; local mock only |
| `github_checks_recovery` | policy;integration | 120 | `tests/integration/atlasgithub.checks-recovery-tests.ps1` | 23 cases: ten-page saturation, cross-page duplicates, visibility lag, accepted POST with lost response, repository/Check identity changes, redirects, invalid or fractional IDs and incomplete/schema-invalid lookup responses; ephemeral loopback mock, no supervisor or WHP |
| `github_ingress` | policy;integration | 120 | `tests/integration/atlasgithub.ingress-tests.ps1` | Five groups: serial stalled-header recovery, shared ten-second head/body read budget, queue-full rejection and redelivery, six malformed/over-limit requests, and trickle deadlines; real loopback listener with inert reconciliation/manager/control fixtures, no supervisor or WHP |
| `github_pipeline` | hardware;integration | 420 | `tests/integration/atlasgithub.pipeline.ps1 -SupervisorPath <exe>` | 38 live cases: real service, named pipe, supervisor, worker and WHP guest, with a mock GitHub API; signed delivery through Check Run, duplicates, outages, cancellation and process-loss recovery |

With Python available, **twenty-one** tests carry the `policy` label and run without WHP; **seventeen** require WHP (`hardware`). Without Python, there are **twenty** policy tests.
`tests/fixtures/two-ready-vms.txt` is input for the `cli` test. The fake worker
`worker_fixture.exe` selects its behaviour from the `HYBRID_TEST_WORKER_MODE`
environment variable set by `worker_tests`; `whp_probe_contract` sets
`HYBRID_TEST_PROBE_CAPABILITY` to simulate probe results. Both variables are
test hooks and must not be set in normal use.

## Running tests

From the repository root, after a Release build in `build`:

```powershell
# Complete suite (requires WHP)
ctest --test-dir build -C Release --output-on-failure

# Host-only checks (what the hosted CI job runs)
ctest --test-dir build -C Release -L policy --output-on-failure

# Real-WHP checks only
ctest --test-dir build -C Release -L hardware --output-on-failure

# One test, with full output kept for evidence
ctest --test-dir build -C Release -R '^recovery_drill$' -V

# JUnit record for a release candidate
ctest --test-dir build -C Release --output-junit (Join-Path (Resolve-Path build) 'ctest-results.xml')
```

Other labels select `process`, `recovery`, `benchmark`, `fuzz`, `cli`,
`diagnostics`, `package` and `integration` subsets. The test executables can also be run
directly from `build/Release` with the scenario arguments shown in the
registry; `worker_tests` and `hardware_tests` expect `hybrid_vmm.exe` (and, for
`worker_tests`, `worker_fixture.exe`) in the same directory.

## Continuous integration

[`.github/workflows/windows-release.yml`](../.github/workflows/windows-release.yml)
runs on pushes and pull requests to `main` and on manual dispatch. A newer push to
the same pull request cancels the older run.

| Job | Runner | What it does |
|---|---|---|
| `hosted-build` | `windows-2022` (GitHub-hosted) | Configure with Visual Studio 17 2022, build Release, run `ctest -L policy` with a JUnit record, upload executables, manifest and logs |
| `whp-hardware` | self-hosted with labels `self-hosted`, `Windows`, `X64`, `whp` | Probe WHP; on success configure, build and run the **complete** suite; package and verify a candidate archive; upload evidence. Skipped for pull requests from forks |
| `required-checks` | `windows-2022` | Fails unless `hosted-build` succeeded and `whp-hardware` succeeded (or was skipped for a fork pull request) |

GitHub-hosted runners cannot run the hardware tests: GitHub does not support
nested virtualization on them. A real-WHP runner must be a Windows x64 machine
with WHP enabled, registered to the repository with the custom `whp` label
(declared in [`.github/actionlint.yaml`](../.github/actionlint.yaml)). The job
also packages a candidate with [`tools/package-release.ps1`](../tools/package-release.ps1),
which requires the toolchain recorded in
[`docs/results/toolchain.json`](results/toolchain.json) and Windows build 26300 by
default; a runner with a different toolchain fails at that step.

When the WHP probe reports an unsupported host or a failed preflight, the job
writes that reason to the run summary and fails; it never reports an
unsupported host as a passed hardware suite. A WHP job that stays queued means
no matching self-hosted runner is online; GitHub cancels a job that waits more
than 24 hours.

### Setting up a WHP runner

1. Prepare a Windows x64 host as described in
   [build and test](build-and-test.md): WHP enabled, Visual Studio 17.14 with the
   C++ workload and Windows SDK 10.0.26100, PowerShell 7 (`pwsh`) and Python 3
   on `PATH`. The job finds CMake on `PATH` or, through `vswhere.exe`, in the
   Visual Studio installation.
2. Confirm the host with `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition`.
3. Register a self-hosted runner for the repository (repository **Settings** >
   **Actions** > **Runners**) and add the custom label `whp`. The runner's
   default labels supply `self-hosted`, `Windows` and `X64`.
4. Run the runner as the account that will own the guests; the job uses that
   account's token, and the worker processes inherit it.

Each run builds into a fresh `build/ci-<run id>-<attempt>` directory and
refuses to reuse one that already exists. The job's time limit is 30 minutes.

### Workflow artifacts

| Artifact | Job | Contents |
|---|---|---|
| `atlas-hosted-build-<run>-<attempt>` | `hosted-build` (always) | Release executables, artifact manifest, policy JUnit XML, `LastTest.log`, `readme.md`, `architecture.md`, `problem_statement.md`, `AGENTS.md`, `skill_usage.md`, `tasks/plan.md`, `tasks/todo.md` and `docs/**/*.md` |
| `atlas-candidate-<sha>-<run>-<attempt>` | `whp-hardware` (on success) | Candidate ZIP and `.sha256` |
| `atlas-whp-<run>-<attempt>` | `whp-hardware` (always) | WHP preflight JSON, complete-suite JUnit XML, `LastTest.log`, hardware manifest, `readme.md`, `architecture.md`, `problem_statement.md`, `AGENTS.md`, `skill_usage.md`, `tasks/plan.md`, `tasks/todo.md` and `docs/**/*.md` |

The workflow sets no `retention-days`, so the repository's artifact retention
setting applies (GitHub's default is 90 days). Artifacts expire; evidence that a
release decision depends on must be copied into `docs/results/` with its hashes,
as described under [evidence retention](#evidence-retention).

A passing workflow shows that the commit builds and its tests pass on the hosts
that ran them. It does not by itself satisfy a release gate; see the
[release contract](release-contract.md).

## Interpreting failures

| Symptom | Likely cause |
|---|---|
| Configure error `PowerShell 7 (pwsh) is required` | `pwsh` 7 not on `PATH`; install it or configure with `-DBUILD_TESTING=OFF` |
| CMake warning that `benchmark_summary` is not registered | No Python 3 interpreter found |
| Hardware tests fail with `UNSUPPORTED: WHP hypervisor absent` or a `WHvCreatePartition`/`WHvSetupPartition` error | WHP disabled, unavailable, or blocked on this host; run the probe |
| `benchmark_acceptance`: `Benchmark CSV hash differs` | The CSV bytes differ from the recorded hash; `.gitattributes` pins the file to CRLF, so check for local edits |
| A test reports `Timeout` | The host is overloaded or a worker/guest hung; rerun with `-V` and keep the output |
| `tools/package-release.ps1` stops with `Toolchain mismatch`, a Windows build difference or a Visual Studio version outside 17.14 | The runner's toolchain or Windows build differs from `docs/results/toolchain.json` and the approved build; `package_verifier` itself uses synthetic packages and does not depend on the toolchain |

Keep the full `-V` output and the exit code of any failing run. Do not edit a
test to make it pass; fix the cause or record the failure.

## Manual verification tools

These scripts are not registered in CTest. Run them deliberately and keep their
output.

| Tool | Purpose | Notes |
|---|---|---|
| `tools/probe-whp.ps1 [-ProbePartition]` | WHP capability query and empty-partition probe | JSON on stdout; exit 0 only if every requested check succeeded |
| `tools/recovery-smoke.ps1 -Executable <exe>` | Create, run, wait for and delete one `smoke` VM | Prints one JSON line with `outcome`, elapsed time and executable hash |
| `tools/fuzz-guest-exits.ps1 -Executable <exe> -OutputDirectory <new dir>` | Run every negative guest payload at 64/1024/16384 KiB | Each case must fail at `run` with its payload's own diagnostic; refuses an existing output directory |
| `tools/run-soak.ps1 -Executable <exe> -EvidenceDirectory <new dir> [-DurationMinutes N] [-MaximumCycles N] [-PlateauSeconds N] [-ExpectedCandidateSha256 <64-hex>] [-PlanOnly]` | Soak harness: lifecycle batches, resource plateaus on a persistent supervisor, fault, cancellation and recovery drills | Binds the run to `-ExpectedCandidateSha256` (default: the frozen T6 candidate `3356fa30…f861`); an executable whose hash does not match is rejected before any evidence directory is created |
| `tools/audit-accelerated-stress.ps1 -Executable <exe> -EvidenceDirectory <new dir> [-ExpectedSha256 <hash>] [-LifecycleBatches N] [-FaultCycles N] [-SupervisorKillCycles N] [-ReuseCycles N] [-ResourceRounds N] [-ResourceVmCount N]` | Accelerated lifecycle/fault stress: repeated 1/2/4/8-VM lifecycles, guest reuse, deadline and cancellation drills, repeated fault-injection binaries, a long-lived supervisor resource series, and supervisor-death orphan checks | Audit instrument, **not** a soak. Its summary records `soak_24h_completed: false` and states that the 24-hour soak gate is not demonstrated by the run |
| `tools/analyze-soak.ps1 -EvidenceDirectory <dir> [-ExpectedCandidateSha256 <64-hex>] [-AllowPartial]` | Evaluates soak evidence against the contract's soak gates | Candidate hash checked via `-ExpectedCandidateSha256` (default: the frozen T6 candidate `3356fa30…f861`); requires `result.json` unless `-AllowPartial` is given |
| `tests/soak-harness-tests.ps1 -Executable <exe>` and `tests/soak-acceptance.ps1 -EvidenceDirectory <dir>` | Harness self-test and acceptance check | The self-test runs a one-cycle soak against the candidate |
| `tools/check-doc-links.ps1 [-Root <repo>] [-IncludeArchived]` | Validates every relative Markdown link and anchor | Also registered in CTest as `doc_links` (without `-IncludeArchived`); run `-IncludeArchived` when modifying `docs/archive/` |
| `tools/Test-PublicationContent.ps1 [-Path <repo>] [-IncludeArchived] [-NoAcceptList]` | Scans repository text files against `tools/publication-accepted-findings.txt` | Registered in CTest as `publication_content` |
| `tools/host-b-qualification-kit.ps1 -CandidateArchive <zip> -CandidateCommit <sha> -OutputDirectory <dir>` | Assembles the host B qualification kit: the candidate's source archive, the verified candidate, the qualification script and an operator README | Run on the release machine; the kit then travels to host B |
| `tools/host-b-qualification.ps1 -KitDirectory <dir> -ExpectedKitSha256 <owner-supplied-hash> -ExpectedCandidateCommit <owner-approved-commit> [-WorkDirectory <fresh-dir>]` | Verifies the independently rooted kit and candidate identity, then runs host B technical checks: identity, toolchain, WHP probe, fresh build, exact frozen-candidate Release suite on real WHP, focused hardware cases, candidate drills and evidence verdict. Requires separate owner host-identity approval. `-VerifyKitOnly` checks transfer integrity without qualifying a host. | Not a CTest; see the [host B qualification guide](host-b-qualification.md) |
| `hybrid_benchmark.exe` with `tools/summarize-benchmark.py` | Benchmark measurement and summary | See the [benchmarking guide](benchmarking.md) |

## Evidence retention

- New runs write to `build/` or a scratch directory. Do not overwrite files in
  [`docs/results/`](results/); those are dated records for a specific commit,
  executable and host.
- For a result you intend to cite, keep the exact command, the full output
  (`-V` for CTest), the exit code, UTC start and end times, the executable
  SHA-256, the commit, and the host identity.
- Report failures and skips as they occurred. A test count from an earlier run
  does not validate a changed suite.
