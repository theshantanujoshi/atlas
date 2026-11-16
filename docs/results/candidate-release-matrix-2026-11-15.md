# Candidate release-gate matrix — updated 2026-11-16

This is an engineering status record, not a release-owner decision. The formal
release verdict remains **NO-GO**. The corrected executable is SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
The source changes are not yet tied to a clean-checkout release package.

| Gate | Evidence on this checkout | Current assessment |
|---|---|---|
| 1. Scope and ownership | Contract revision 0.2 names hosts A and B. | Host B is approved as a target but remains unqualified; owner decision pending. |
| 2. Security | Halt-RIP and GitHub boundary regressions have fixes and local tests. | Independent security review pending. |
| 3. Correctness | Host A [Release CTest 31/31](candidate-ctest-2026-11-15-realhalt.log), including real WHP. | Host B full suite missing. |
| 4. Reliability | The earlier [135.38-minute run](candidate-soak-2026-11-15.md) passed its scoped lifecycle, drill and resource checks on an older executable. | No qualifying 24-hour run or measured post-soak host-restart drill. Two later attempts on the corrected executable were interrupted by host power-offs. Their raw streams and final results are absent from this checkout; only the 2026-11-15 attempt's plan remains. |
| 5. Performance | Previous candidate has 30-sample evidence. | Current-hash quiet-host and host B benchmark evidence is not retained here. |
| 6. Delivery and rollback | Prior host-A rollback rehearsal took 70.3 seconds. | A clean-checkout package and current-artifact install/rollback rehearsal are pending. |
| 7. Evidence integrity | The executable hash and retained test logs identify their candidates. | Interrupted-run streams and current package manifest are missing; independent evidence review pending. |

The 2026-11-15 full-suite result does not qualify the subsequent source edits by
itself. No interrupted soak is counted as a completed 24-hour run. Preserve
each candidate hash and rerun affected gates before a release decision.
