# Host B qualification — Devaansh's laptop

**Status.** Row B is **approved by the release owner** and the qualification
instrument is prepared and validated. **The qualification run on host B has not
happened**, so the two-host gate is still open. Nothing in this document claims
a host B result.

| Item | Value |
|---|---|
| Row B identity | Devaansh's laptop — Lenovo Yoga Slim 7 14IMH9 (83CV) |
| Recorded configuration | Windows 11 Pro x64, version 26H2, build **26300.9818**; Intel Core Ultra 9 185H, 16 cores / 22 logical processors; 32 GiB RAM; Windows Hypervisor Platform enabled, Hyper-V disabled |
| Owner approval | Shantanu Joshi, 2026-11-12: "Second host is Devaansh's laptop." |
| Intake evidence | [day-5-t8-host-b-intake.md](day-5-t8-host-b-intake.md) and its retained raw outputs |
| Candidate under test | commit `eb4e72a3088ccae4182fca12183134848bf9032f`, archive SHA-256 `74aae445c78b616b05da2328e3046dcc901e8c212894dcd116de77fec2a06556` |
| Qualification instrument | [`tools/host-b-qualification-kit.ps1`](../tools/host-b-qualification-kit.ps1) and [`tools/host-b-qualification.ps1`](../tools/host-b-qualification.ps1) |
| Kit validation | [host-b-kit-validation-2026-11-12/](results/host-b-kit-validation-2026-11-12/) — the instrument was run end to end on host A and returned `passed` |

## Why an instrument rather than instructions

Host B is a different physical machine, so the qualification has to travel to it
and come back as evidence. A checklist in prose invites a host to be declared
qualified from a partial run. The instrument therefore does the whole sequence,
keeps the raw outputs, hashes them, and writes a machine-readable verdict that
**fails** on a missing prerequisite, a failed WHP probe, a skipped hardware test
or a failed test. There is no path through it that reports a pass without
running the suite.

## What the operator does

1. Copy the kit folder to the laptop. The kit is produced on the release machine:

   ```powershell
   pwsh -NoProfile -File tools/host-b-qualification-kit.ps1 `
     -CandidateArchive build/package-2026-11-12/atlas-eb4e72a3088c-windows-x64.zip `
     -CandidateCommit eb4e72a3088ccae4182fca12183134848bf9032f `
     -OutputDirectory build/host-b-kit
   ```

2. On the laptop, install PowerShell 7 if it is not present. The intake recorded
   that it was missing, and the project's test configuration requires it:

   ```powershell
   winget install --id Microsoft.PowerShell --exact --source winget
   ```

3. Run the qualification from the kit folder, on mains power, with other work
   closed:

   ```powershell
   pwsh -NoProfile -File .\tools\host-b-qualification.ps1 -KitDirectory .
   ```

4. Send back the `evidence` folder.

The kit's own README (`tools/host-b-qualification-readme.md`, copied into the kit
as `readme.md`) says the same thing to the operator.

## What the instrument does

| Step | What it establishes |
|---|---|
| Kit integrity | Every kit file matches its recorded SHA-256 |
| Host identity | Windows edition and build, CPU, memory, WHP feature state, power source, process count |
| Toolchain | The Visual Studio installation, generator, CMake and PowerShell actually used, and that it differs from the candidate's |
| WHP probe | `tools/probe-whp.ps1 -ProbePartition` with its JSON and exit code — partition and vCPU setup and cleanup |
| Candidate identity | The candidate archive hash, both executables' hashes, the licence's presence, and the full package verifier |
| Build | The candidate's source, configured and built in Release from the kit's git archive |
| Release suite | The **complete** Release CTest suite on real WHP, with the full output and a JUnit record, and the focused lifecycle, isolation, negative-I/O, worker-failure and supervisor-death results from that same build |
| Candidate drills | The negative-guest campaign, the recovery drill and the smoke check run against the **frozen candidate executable** |
| Verdict | A bundle with `sha256sums.txt` and `host-b-verdict.json` |

The build on host B is a **separately rebuilt binary**, because the intake recorded
a different toolchain there (Visual Studio 2026 / MSVC 14.51 / CMake 4.4.3 against
the candidate's Visual Studio 17.14 / MSVC 14.44 / CMake 3.31.6-msvc6). The
instrument records that rather than hiding it, and the candidate executables are
still verified by hash and are what the candidate-level drills run against. The
intake anticipated exactly this.

## Two measurements to watch

- **The WHP optional-feature state can read `Disabled` on a host where WHP
  works**, because the hypervisor is already running. Host A reports it that way
  today. The instrument records the state but treats the **partition probe** as
  authoritative, never the feature flag.
- **Host B cannot be busy.** The suite includes a benchmark that asserts eight
  guests really run at the same time. The same assertion fails on a loaded
  machine, which is what stopped one release CI job during the 2026-11-12 work.
  The kit asks for mains power and a quiet machine for this reason.

## Acceptance

The qualification closes the two-host gate when all of the following hold, and the
release owner reviews and approves or rejects host B explicitly:

1. every instrument step is `ok` and the verdict is `passed`;
2. the complete Release suite passed on real WHP with zero failures, errors and
   skips;
3. the focused hardware cases — `workers`, `worker_faults`, `recovery_timeout`,
   `whp_io`, `whp_lifecycle`, `whp_isolation`, `supervisor_death`, `recovery_drill`
   — all passed;
4. the candidate archive, its executables and its licence verified against the
   recorded hashes;
5. the evidence bundle's `sha256sums.txt` matches its files;
6. the owner has approved host B in the [release contract](release-contract.md).

**One host running twice does not satisfy the two-host gate.** Until step 6
happens, gates 1 and 3 of the checklist stay open.
