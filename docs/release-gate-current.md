# Current restricted release gate matrix — updated 2026-11-17

This is an engineering status record, not a release-owner decision. The formal
release verdict remains **NO-GO**. The corrected executable is SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
The halt correction and GitHub hardening were merged in
[PR #31](https://github.com/theshantanujoshi/atlas/pull/31) as commit
`c31c2b6` (candidate source head `273022c`). The
[PR CI run](https://github.com/theshantanujoshi/atlas/actions/runs/43927960683)
passed hosted tests, all 31 real-WHP tests, package creation and package
verification on host A. Its package is a CI artifact, not an approved release
or a substitute for the current-artifact install/rollback drill. The local
executable hash above names the pre-merge tested binary; the CI package's own
manifest and checksums identify its build.

The audit-remediation edits to the qualification kit, soak
supervisor, worker and GitHub integration have no new release qualification
evidence. The dated candidate and CI results below describe earlier code and
must not be applied to these edits. The soak launch recorded below is not a
completed soak result.

| Gate | Evidence on this checkout | Current assessment |
|---|---|---|
| 1. Scope and ownership | Contract revision 0.2 names hosts A and B. | Host B is approved as a target but remains unqualified; owner decision pending. |
| 2. Security | Halt-RIP and GitHub boundary regressions have fixes and local tests. | Independent security review pending. |
| 3. Correctness | Host A [local Release CTest 31/31](results/candidate-ctest-2026-11-15-realhalt.log) and [PR CI 31/31](https://github.com/theshantanujoshi/atlas/actions/runs/43927960683), including real WHP. | Host B full suite missing. |
| 4. Reliability | The earlier [135.38-minute run](results/candidate-soak-2026-11-15.md) passed its scoped lifecycle, drill and resource checks on an older executable. The third 1440-minute attempt on this executable reached **18 h 55 min 29 s** with 1,488 passing batches and zero harness failures, then ended on host power without a `result.json` ([outcome record](results/candidate-soak-attempt3-outcome-2026-11-18.md)). | **Fail.** No completed 24-hour run exists, so gate 4.1 is not closed, and no analyzer verdict covers 4.2-4.4 or 4.6. The host-restart drill (4.5) was never performed. On 2026-11-18 the release owner decided **not to re-attempt the 24-hour soak locally**, so this gate stays Fail unless the owner re-opens it on an environment that can hold a continuous 24-hour window. |
| 5. Performance | Previous candidate has 30-sample evidence. | Current-hash quiet-host and host B benchmark evidence is not retained here. |
| 6. Delivery and rollback | Prior host-A rollback rehearsal took 70.3 seconds. PR CI created and verified a package from the merged source. | Current-artifact install/rollback rehearsal is pending; the CI package is not an approved release. |
| 7. Evidence integrity | The local executable hash, retained test logs and CI package manifest identify their respective builds. | Interrupted-run streams and independent evidence review remain missing. |

The 2026-11-15 full-suite result does not qualify the subsequent source edits by
itself; the PR CI run supplies a fresh full suite for the merged source. No
interrupted soak is counted as a completed 24-hour run. Preserve each candidate
hash and rerun affected gates before a release decision.
