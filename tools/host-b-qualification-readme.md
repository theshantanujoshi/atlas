# Atlas host B qualification kit

This kit runs technical qualification checks on the proposed **host B — Devaansh's laptop**
against the Atlas release candidate. It runs the sequence from
[`docs/day-5-t8-host-b-intake.md`](https://github.com/theshantanujoshi/atlas/blob/main/docs/day-5-t8-host-b-intake.md),
steps (2) to (5), and produces an evidence bundle that the release owner
reviews.

Nothing here is trusted until it has run on host B. A qualified second host
does not exist yet, and one host running twice does not satisfy the two-host
gate.

## What is in the kit

| Path | Contents |
|---|---|
| `source/atlas-source-eb4e72a3088c.zip` | The candidate's source tree, exactly at the candidate commit, as a git archive |
| `candidate/atlas-eb4e72a3088c-windows-x64.zip` | The verified release candidate, with its checksum sidecar and manifest |
| `tools/host-b-qualification.ps1` | The qualification script |
| `kit-manifest.json` | The candidate commit and the archive hashes |
| `sha256sums.txt` | The hash of every other packaged file; its own hash is supplied independently by the release owner |
| `verification/ctest-registry.json` | Required test names and count derived from the frozen candidate's CMake file |

## Before you start

- **Mains power, not battery.** The intake recorded host B on battery; the
  benchmark and the suite both need a stable clock and free CPU.
- **Close other work.** The suite includes a benchmark that asserts eight
  guests really run at the same time. A busy machine makes that fail.
- **Do not edit anything in the kit.** The script checks every file against
  `sha256sums.txt` before extraction or execution.
- **Obtain the candidate commit and two hashes from the release owner through
  a channel independent of the kit:** the SHA-256 of `sha256sums.txt` and of
  `tools/host-b-qualification.ps1`. Before running the script, compare the
  verifier hash locally with `Get-FileHash`:

  ```powershell
  (Get-FileHash -Algorithm SHA256 .\tools\host-b-qualification.ps1).Hash
  ```

  Stop if it differs. The verifier cannot establish its own trust if the kit
  was replaced with a malicious script. Keep the owner-supplied sum-list hash
  for the command below.

## Running it

Open **PowerShell 7** (`pwsh`). The script re-launches itself under PowerShell 7
if it was started with Windows PowerShell 5.1, and it tells you to install
PowerShell 7 if it is missing:

```powershell
winget install --id Microsoft.PowerShell --exact --source winget
```

Then, from the kit folder:

```powershell
pwsh -NoProfile -File .\tools\host-b-qualification.ps1 -KitDirectory . `
  -ExpectedKitSha256 <owner-supplied-sha256sums-hash> `
  -ExpectedCandidateCommit <owner-approved-40-character-commit>
```

The script will:

1. require the independent checksum root and verify every kit file and its
   manifest before extracting or executing anything from the kit;
2. record the host identity, the toolchain it will use, and whether the machine
   is on battery;
3. run the WHP partition probe and keep its JSON and exit code;
4. verify the candidate archive, its executables and its licence against the
   kit manifest, and run the package verifier;
5. build the candidate's source and run the **complete** Release CTest suite on
   real WHP, keeping the full output, a JUnit record, and the focused
   lifecycle, isolation, negative-I/O, worker-failure and supervisor-death
   results from that same build;
6. run the negative-guest campaign, the recovery drill and the smoke check
   against the **frozen candidate executable**;
7. write an evidence bundle and a machine-readable verdict.

Useful switches:

| Switch | Effect |
|---|---|
| `-WorkDirectory <path>` | Build in a fresh directory other than `<kit>\work` |

The script always builds the source. It never installs PowerShell. It refuses
existing work and evidence directories so a repeat cannot erase prior evidence.
`-VerifyKitOnly` stops after integrity and candidate identity checks, without
creating evidence or qualifying a host; it is useful for a transfer check.

## What it will not do

- It does not skip anything. A missing prerequisite, a failed WHP probe, a
  skipped hardware test or a failed test is a failure, and the verdict says so.
- It does not accept a different source tree. The kit's source archive is the
  candidate's commit, and its hash is checked.
- It does not qualify the host by itself. The release owner reviews the
  evidence and approves or rejects host B explicitly.

## One thing to expect

Host B's toolchain differs from the candidate's: the intake recorded Visual
Studio 2026 / MSVC 14.51 / CMake 4.4.3 there, against the candidate's Visual
Studio 17.14 / MSVC 14.44 / CMake 3.31.6-msvc6. The script therefore builds a
**separately rebuilt binary** for the test run and records that. The candidate
executables themselves are still verified by hash and are what the
candidate-level drills run against. This is what the intake anticipated, and it
is not a deviation — but it is recorded rather than glossed over.

## What to send back

The whole `evidence` folder. It contains the host metadata, the toolchain record, the WHP
preflight JSON, the full CTest output and JUnit record, the focused results,
the candidate drill outputs, a `sha256sums.txt`, and `host-b-verdict.json`.

Send it to the release owner. The gate stays open until the evidence is
reviewed and host B is approved or rejected.
