# Debug build and focused WHP checks — 2026-11-15

The current uncommitted source was configured in the separate
`build/debug-audit` directory with Visual Studio 17 2022 x64, MSVC
19.44.35229.0 and Windows SDK 10.0.26100.0. The complete Debug build
succeeded. The [retained build log](debug-build-2026-11-15.log) contains no
compiler warning or error diagnostics and has SHA-256
`a93378d401899fc93569483593673293e744e1e6f1bb216c9f864c8b22bb6dcb`.

Focused Debug CTest passed 7/7: `policy`, `wire`, `adversarial`, `workers`,
`whp_smoke`, `whp_io` and `whp_lifecycle`. The adversarial default includes
the real-WHP halt probe. The [retained test log](debug-focused-2026-11-15.log)
has SHA-256
`8fe4ffc1fe860954c688845cbe7d8d8a8504002fc8922c70d9bbfe9c17fefc38`.

This is a focused Debug check, not a complete Debug suite or a release
candidate. The complete 31/31 qualification result is the separate Release
run on the frozen executable hash.
