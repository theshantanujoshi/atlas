# MSVC static analysis — 2026-11-15

The production `hybrid_vmm` target was configured in the separate
`build/static-analysis` directory with `BUILD_TESTING=OFF` and
`CMAKE_CXX_FLAGS=/analyze`, then built in Release using MSVC 19.44.35229.0 and
Windows SDK 10.0.26100.0. CMake's cache records `/analyze`. The
[retained build log](static-analysis-2026-11-15.log) records C/C++ Code
Analysis on `hybrid_policy`, `hybrid_backend` and `hybrid_control`, followed by
a successful `hybrid_vmm` link. It contains no `warning` or `error` lines.
The log SHA-256 is
`e55d8a59eebb68f371ab31de0980dfa942c11e8c8b94c15202a54882220788e7`.

This checks the current uncommitted production C++ source with the MSVC
analyzer. It is separate from the frozen executable under the 24-hour soak.
The absence of analyzer diagnostics is limited to the rules enabled by this
toolchain and does not substitute for runtime, sanitizer or host-B evidence.
