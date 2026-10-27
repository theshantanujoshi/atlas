# Day 4 T6 candidate verification

Candidate source commit: `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`.
The frozen candidate is the archive in [GitHub Actions run 40582976310](https://github.com/theshantanujoshi/atlas/actions/runs/40582976310), artifact ID `12769623606`, named
`atlas-candidate-4cd75c8ff49c55802f1ccff00a6bd7e62de20493-40582976310-1`.
The archive inside that artifact is `atlas-4cd75c8ff49c-windows-x64.zip`,
SHA-256 `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`.
Its adjacent `.zip.sha256` contains the same digest. The GitHub artifact
expires on 2027-01-25; retain or promote the ZIP and sidecar before then if
the candidate is still in use. Never replace bytes under this identity.

The GitHub run used a clean checkout of that commit. Its hosted build and
policy job, real-WHP hardware job, and required-checks aggregator all passed.
The hardware job probed partition and vCPU creation, built Release, and ran
the complete CTest suite: 18 passed, 0 failed, 0 skipped. The archive bundles
the preflight and JUnit records. `tools/verify-release-package.ps1` verified
its commit, ZIP checksum, manifest, and all 13 bundled files.

A fresh local Release build of the same committed tree in
`build/t6-candidate-rebuild` on reference host A also passed 18/18 CTests
with no skips. Its WHP partition probe passed every step. Packaging it with
`tools/package-release.ps1` produced a locally verified archive, SHA-256
`487294d55d98b11f0199bac9e82a5bf4937cb234af6a220d50fef71d5a729a38`.
The reference-manifest comparison of the downloaded CI archive against this
local rebuild passed for every payload file. The ZIP digests differ because
the bundles contain separately generated preflight and JUnit records and
manifest creation times; the verifier excludes that run-specific evidence
from payload hash comparison.

Before the candidate commit, two independent clean Release builds from the
same source with MSVC `/Brepro` produced identical hashes for both shipped
executables: `hybrid_vmm.exe`
`3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861`
and `hybrid_benchmark.exe`
`8d6c1a15a753e20e887856925b803bd027455129f0b1c899449bb2ae4f61e8ca`.
The candidate manifests record these same hashes. Markdown payloads are
normalized to LF and UTF-8 without BOM before hashing, so checkout line
endings do not change the payload.

The candidate manifest records Windows `10.0.26300.0` x64, Visual Studio
`17.14.37806.7`, MSVC toolset `14.44.35207`, compiler `19.44.35229.0`, CMake
`3.31.6-msvc6`, Windows SDK `10.0.26100.0`, Visual Studio 17 2022 generator,
and Release configuration. T5 remains open; this candidate does not imply
recovery tabletop acceptance, second-host qualification, soak, benchmark, or
release approval.
