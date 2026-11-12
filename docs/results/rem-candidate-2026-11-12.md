# Candidate record — current candidate `eb4e72a` (2026-11-12)

This is the candidate that the 2026-11-12 release evidence cites. It replaces
the frozen T6 candidate (`4cd75c8`) as the artifact under test; the T6
candidate remains the **previous approved artifact** for rollback purposes and
is recorded in [its own record](day-4-t6-candidate.md).

## Identity

| Item | Value |
|---|---|
| Source commit | `eb4e72a3088ccae4182fca12183134848bf9032f` |
| Archive | `atlas-eb4e72a3088c-windows-x64.zip` |
| Archive SHA-256 | `74aae445c78b616b05da2328e3046dcc901e8c212894dcd116de77fec2a06556` |
| `bin/hybrid_vmm.exe` SHA-256 | `f7294c43b7ce04a77adeedc1532616b985b56bb87fae61a2c3be91618f1160f9` |
| `bin/hybrid_benchmark.exe` SHA-256 | `15551af1b84bb0467bf74e955eded478bf292f8322e447fe9a11621648fe9739` |
| Payload | 14 files: 2 executables, `LICENSE`, 9 operator documents, 2 verification records |
| Host | reference host A, Windows 11 x64 build 26300, AMD Ryzen 5 5600H, matrix row A |
| Toolchain | Visual Studio Build Tools 2022 17.14.42, MSVC toolset 14.44.35207 (compiler 19.44.35229.0), CMake 3.31.6-msvc6, Windows SDK 10.0.26100.0, Release |
| Release CTest in the candidate build | 24 tests, 0 failures, 0 errors, 0 skipped |
| WHP preflight | passed; every partition and vCPU operation `S_OK` |

The candidate was produced by the documented process in
[the release candidate guide](../release-candidate.md): a clean checkout of the
commit, a fresh Release build, a WHP partition preflight, the complete Release
CTest suite with a JUnit record, then `tools/package-release.ps1`, and
`tools/verify-release-package.ps1` reported `verified_files=14`.

## Rebuild comparison

A second clean Release build and package of a **later** commit
(`f134beabf08031a45711460e29afe7eddfee0fca`, which adds only documentation and
audit tooling) was compared with this candidate. Every payload file is
byte-identical:

| Payload file | Rebuilt | SHA-256 |
|---|---|---|
| `bin/hybrid_vmm.exe` | identical | `f7294c43…60f9` |
| `bin/hybrid_benchmark.exe` | identical | `15551af1…9739` |
| `LICENSE` | identical | MIT text, LF, UTF-8 without BOM |
| `README.md`, `ARCHITECTURE.md` | identical | |
| `docs/cli.md`, `docs/build-and-test.md`, `docs/diagnostic-schema.md` | identical | |
| `docs/limitations.md`, `docs/recovery-runbook.md` | identical | |
| `docs/release-candidate.md`, `docs/release-contract.md` | identical | |
| Toolchain record | identical | |

Twelve payload files, zero differences. Only the run-specific records differ:
`verification/whp-preflight.json` and `verification/ctest-results.xml` are
generated per run, and `manifest.json` records the commit and creation time.
The release contract's reference-manifest comparison is defined for a rebuild of
the *same* commit, and `tools/verify-release-package.ps1` correctly refuses a
cross-commit comparison; the file-level comparison above is the equivalent
statement for a later commit.

This confirms two things: the shipped executables are reproducible byte for byte
from the same source and toolchain, and the documentation commits made after the
candidate was frozen did not change a single shipped file.

## What this candidate does and does not establish

It establishes a traceable, verified, reproducible artifact for the 2026-11-12
evidence. It does not qualify a second host (REM-2), it does not complete the
24-hour soak (REM-3, in progress), and it does not change the release decision,
which remains NO-GO.

## Evidence cited against this candidate

| Record | Subject |
|---|---|
| [rem1-benchmark-2026-11-12.md](rem1-benchmark-2026-11-12.md) | REM-1, the performance gates |
| [rem4-rollback-2026-11-12.md](rem4-rollback-2026-11-12.md) | REM-4, the rollback rehearsal |
| [rem3-soak-2026-11-12.md](rem3-soak-2026-11-12.md) | REM-3, the 24-hour soak, in progress |
| [final-release-audit-2026-11-12.md](final-release-audit-2026-11-12.md) | The source audit and the four P2 fixes this candidate contains |
