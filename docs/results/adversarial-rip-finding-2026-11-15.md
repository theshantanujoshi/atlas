# Adversarial halt-RIP finding — 2026-11-15

**Status:** reproduced and fixed in the current uncommitted source; focused
regressions and the full Release suite pass. Benchmark and long-soak
qualification of the changed binary remain open.

## Finding

The supervisor accepted a worker's `stopped`/`halted` reply when RIP was
anywhere after `0x1000` through `0x2000`. All four approved built-in positive
payloads end with `HLT`, so their valid terminal RIP is exactly `0x1000` plus
that payload's code length. A reply for `smoke` carrying the correct register,
output, data word and exit count but RIP `0x1008` was reported as a successful
guest run, even though `smoke`'s actual halt is at `0x1009`.

This is a false-success weakness in supervisor-side worker reply validation.
It does not establish that a guest escaped WHP or that the production worker
emitted this reply. The test fixture forged the reply over the production wire
protocol to exercise the supervisor's trust boundary.

## Reproduction and repair

The new `forged-rip-in-code` adversarial case sent RIP `0x1008` for `smoke`.
Before the fix, `ctest --test-dir build/audit1 -C Release -R '^adversarial$'
--output-on-failure` failed with:

```text
FAIL adversarial: The supervisor published an impossible guest result as a clean success: forged-rip-in-code
```

`HaltExpectation` now records the configured built-in payload's exact terminal
RIP. The supervisor requires that RIP and zero memory-fault fields before it
accepts a halt. A reply claiming the end of the code page for the configured
`smoke` workload is also rejected. The adversarial suite compares real worker
RIPs for `smoke`, `memory`, `benchmark` and `console-burst` with their code
lengths, so the check is grounded in actual WHP replies.

After the fix, the Release build passed and focused CTest passed 4/4:
`adversarial`, `workers`, `whp_smoke` and `whp_io`. The adversarial case now
rejects the in-page forged RIP. The complete Release CTest then passed 31/31,
including the 37-case GitHub pipeline, with zero failures. Its
[retained log](candidate-ctest-2026-11-15-exact-rip.log) ended at 21:15 IST
on 2026-11-15. The retained log SHA-256 is
`fd6ecf3bfa11c95335d6d5c23cb7cfa7e76b7e9a804aec1a2ea88503f1f6fec4`.

## Candidate identity and limits

The completed 135-minute soak used executable SHA-256
`8a930961ed526cba427d99b945c89053ebfe19ff1c71d7d11a50c3ac327da27d`.
The rebuilt executable with this fix has SHA-256
`e146c1fa5ca4aa0080c81bac4451e61d48ceed2f19f3a748c6dfb51d292f4077`.
That soak and the earlier benchmark cannot qualify the changed binary.
Its quiet-host benchmark and long soak must be rerun and bound to the new hash
before any release decision. The 24-hour duration,
host-restart and second-host gates remain open independently.

A subsequent [backend halt-RIP finding](backend-halt-rip-finding-2026-11-15.md)
changed the executable again. The hash and 31/31 log above remain the evidence
for this earlier supervisor-only build; the latest build has separate evidence.

## CI coverage correction

The original default `adversarial` test did not call its `realhalt` scenario,
despite that scenario existing in the test executable. The test was also
labeled `policy`, causing the host-only GitHub runner to select a scenario
that requires real WHP. The default run now calls the real-worker probe and
the test carries the `hardware` label. A targeted CTest run passed and its
[retained log](adversarial-real-whp-2026-11-15.log) records actual halt RIPs
`0x1009`, `0x100d`, `0x102c` and `0x100b` for the four approved positive
payloads. `ctest -N -L policy` now selects 14 host-only tests and omits
`adversarial`; `ctest -N -L hardware` selects it. The complete Release suite
passed 31/31 with this stronger default test. The
[retained full log](candidate-ctest-2026-11-15-realhalt.log) has SHA-256
`40d7ed8c89350bd36add79041dccc79eca9fc94b68d0c4cc9e327a92364c747c`.
The hosted CI selection was also executed locally and passed 14/14; its
[retained log](candidate-ctest-2026-11-15-hosted-policy.log) has SHA-256
`01b8d784daa2ac4d91c1f5f0e7c277b81b07ea69d88ee613363567572e58fdd1`.
This verifies the selected tests on host A; the actual GitHub-hosted runner
has not run this uncommitted change.
