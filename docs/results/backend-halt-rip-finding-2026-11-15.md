# Backend halt-RIP classification finding — 2026-11-15

**Status:** reproduced and fixed in the current uncommitted source. Focused
real-WHP and adversarial tests pass; the complete Release suite passed 31/31.

## Finding

The direct `Backend::run` result classified a WHP halt as successful when its
RAX and console output matched the payload, regardless of the reported RIP.
The supervisor's independent worker-reply check already rejects such a result,
but callers of the backend API could receive a false `halted` outcome before
the configured payload's final instruction had executed.

## Reproduction and repair

An injected WHP run function returned a halt at the start of the `memory`
payload with the expected RAX value. The new `whp_smoke` regression failed on
the original backend code with:

```text
FAIL hardware: Backend accepted a halt before the configured guest code completed
```

The backend now requires RIP to equal the code GPA plus the loaded payload's
code length, in addition to its existing RAX and output checks. The regression
reattacks with a halt at the first code byte, one byte before the expected
terminal RIP, and one byte after it. All three are rejected. The real WHP
smoke test confirms an actual completed guest still succeeds. A synthetic
stop-versus-halt race now supplies the real payload's terminal RIP so that it
continues to test the intended race. The previous diagnostic for an unexpected
register or output is preserved; an incorrect RIP has its own diagnostic.

The focused `adversarial`, `whp_smoke`, `whp_lifecycle` and `whp_isolation`
CTest selection passed 4/4 after the source fix. The expanded three-location
regression passed `whp_smoke` 1/1. An initial complete Release run passed
28/31: `guest_exit_fuzz` and `cli` expected the earlier wrong-result message,
and `whp_io` fabricated a successful halt without a RIP. Its
[failure log](candidate-ctest-2026-11-15-backend-initial-fail.log) is retained.
The backend now preserves the old wrong-result message and emits a distinct
RIP diagnosis; the race fixture supplies the configured payload's terminal
RIP. The four affected tests passed 4/4 after those corrections. The complete
Release rerun passed 31/31, including the 37-case GitHub pipeline; its
[retained log](candidate-ctest-2026-11-15-backend-rip.log) has SHA-256
`9fff5bb0f856533f4650fc0669257f99c2a5b7f8c401a96f2e9720565018a4c0`.
After the adversarial test's real-WHP probe was added to its default mode and
its CI label corrected, the complete suite passed 31/31 again on the same
executable hash; the [newer log](candidate-ctest-2026-11-15-realhalt.log)
is the strongest full-suite evidence.

## Scope and limits

The injected WHP exit is a host-side fault fixture. It does not demonstrate
that a real guest escaped its mappings or that WHP fabricated an exit. It
demonstrates that the backend's success predicate had accepted an impossible
exit context. The still-running 135-minute soak and earlier benchmark use
different executable hashes and cannot qualify this fix. The new executable
SHA-256 is `926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
A separate frozen copy with that hash began a 24-hour soak at 16:41 UTC on
2026-11-15 after the older run exited. Its first 1/2/4/8-VM batches passed;
the full result is pending. This run does not perform the required host-restart
drill.
