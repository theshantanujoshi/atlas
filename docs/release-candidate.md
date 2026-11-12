# Atlas Day 4 candidate build and verification

T6 produces a candidate only from a clean checkout of a full 40-character
commit on approved reference host A. The real-WHP job uses a new build
directory for each GitHub run attempt, probes partition/vCPU creation, runs
the complete Release CTest suite with zero failures and skips, and packages
the tested binaries with operator documentation and evidence. Fork pull
requests run the hosted policy build but do not execute code on the
self-hosted WHP runner. Main pushes and manually dispatched runs require
both jobs through the `Required checks` aggregator.

The archive contains `bin/hybrid_vmm.exe`, `bin/hybrid_benchmark.exe`, the
`license` file, the named operator/architecture/release documents,
`verification/whp-preflight.json`, `verification/ctest-results.xml`, and
`manifest.json`. The licence travels with the archive: MIT requires the
copyright notice to accompany copies of the software, and a redistributed
package that omitted it would not satisfy the terms the project is released
under. The manifest records the
commit, host build, exact MSVC toolset/compiler, CMake, SDK, test count,
and SHA-256 and byte count of every other archive file. An adjacent
`.zip.sha256` identifies the immutable ZIP bytes. The verifier compares the
sidecar, manifest, bundled evidence, and extracted file hashes, and rejects an
archive whose payload set does not include the licence. A reference
manifest may be supplied to compare a later clean rebuild's payload hashes;
run-specific preflight and JUnit bytes are excluded from that comparison.
Release executables use MSVC `/Brepro` so clean builds of the same source and
toolchain produce identical PE bytes. Packaged Markdown and the licence are
normalized to LF and UTF-8 without BOM before hashing, regardless of the
checkout's line
ending policy. These rules apply to the archive payload; source files remain
unchanged.

## Rebuild on reference host A

Use a clean checkout of the recorded candidate commit and Developer
PowerShell with the recorded Visual Studio 2022 toolchain. The packaging
script enforces the exact toolset, compiler, CMake and SDK recorded in
[`results/toolchain.json`](results/toolchain.json), Windows build 26300,
and successful WHP preflight. Run the block in a PowerShell 7 (`pwsh`)
session with the Visual Studio developer environment loaded (for example
`Launch-VsDevShell.ps1` from the Visual Studio installation). The default
Developer PowerShell shortcut opens Windows PowerShell 5.1, which rejects
`-Encoding utf8NoBOM`. From the checkout root:

```powershell
$commit = (git rev-parse HEAD).Trim()
if (git status --porcelain) { throw 'Checkout is not clean' }
$buildDir = Join-Path $PWD 'build/ci-manual'
$packageDir = Join-Path $PWD 'build/package-manual'
if (Test-Path $buildDir) { throw 'Use a fresh build directory' }
cmake -S . -B $buildDir -G 'Visual Studio 17 2022' -A x64
if ($LASTEXITCODE -ne 0) { throw 'Configure failed' }
cmake --build $buildDir --config Release
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition |
  Set-Content -LiteralPath (Join-Path $buildDir 'whp-preflight.json') -Encoding utf8NoBOM
if ($LASTEXITCODE -ne 0) { throw 'WHP preflight failed' }
ctest --test-dir $buildDir -C Release --output-on-failure `
  --output-junit (Join-Path $buildDir 'ctest-results.xml')
if ($LASTEXITCODE -ne 0) { throw 'Release CTest failed' }
pwsh -NoProfile -File tools/package-release.ps1 `
  -BuildDirectory $buildDir -OutputDirectory $packageDir -Commit $commit `
  -PreflightJson (Join-Path $buildDir 'whp-preflight.json') `
  -CtestJunit (Join-Path $buildDir 'ctest-results.xml')
if ($LASTEXITCODE -ne 0) { throw 'Candidate package failed' }
$archive = @(Get-ChildItem -LiteralPath $packageDir -Filter '*.zip' -File)
if ($archive.Count -ne 1) { throw 'Expected one candidate archive' }
pwsh -NoProfile -File tools/verify-release-package.ps1 `
  -Archive $archive[0].FullName -ChecksumFile "$($archive[0].FullName).sha256" `
  -ExpectedCommit $commit
if ($LASTEXITCODE -ne 0) { throw 'Candidate verification failed' }
```

For a second clean rebuild of the **same** commit and toolchain, use fresh
build/package directories and pass `-ReferenceManifest` pointing to the
first candidate's extracted `manifest.json`. Keep the first archive and
checksum unchanged. Any payload hash mismatch is a failed rebuild comparison
until explained and corrected; do not substitute a new artifact under the
old candidate identity.

T6 candidate identity does not accept T5, the second-host test, fuzz/soak,
benchmark, rollback, or the Day 7 go decision. Those gates must cite this
exact candidate artifact, or a later frozen candidate after affected
evidence is repeated.
