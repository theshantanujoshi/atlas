# T7 fuzz campaign plan

> **Status note (archived 2026-11-23; prior note 2026-11-03).** Historical fuzz plan; results are in the [T7 report](../results/day-5-t7-fuzz-report.md). The executed guest campaign (`tools/fuzz-guest-exits.ps1`) ran the eleven negative payloads and did not run `loop`. Statements about T5 describe the status at the time.

**Status:** Executed 2026-10-29. The [corpus](../results/day-5-t7-corpus.md), [raw evidence and result report](../results/day-5-t7-fuzz-report.md) record 50,000 wire mutations, 66 real-WHP negative guest runs across the current and frozen T6 executables, and a passing 19/19 Release suite. No finding remained to rerun against T6. T5 remains open. T7 depends on the frozen T6 candidate, not T5. The acceptance criterion in [the task tracker](../../tasks/todo.md) is zero unresolved crash, hang, or invalid-input success, with a saved corpus and findings rerun against the T6 artifact.

## Input surfaces and oracles

| Surface | Current implementation | Initial corpus | Failure to detect |
|---|---|---|---|
| Worker frame header | `wire::decode_header` in `src/wire.cpp`; 16-byte magic/version/command/body size, 4,096-byte request and 256 KiB reply limits | Valid v3 header, each truncated prefix, wrong magic/version/command, length boundary values | Exception escaping the harness, crash/hang, or acceptance of a known invalid command/oversize length |
| Worker configuration body | `wire::decode_config`; bounded name/payload, RAM/deadline/seed, `validate_config` | Valid `smoke` config, zero/oversize strings, truncated fields, invalid name/payload/RAM/deadline, trailing bytes | Crash/hang or acceptance of inputs independently marked invalid |
| Worker reply body | `wire::decode_reply`; state/outcome/stage consistency, timing values, output/diagnostic/error bounds | Valid stopped and failed replies, every truncated prefix, corrupt enums, inconsistent status/state, nonfinite timing, trailing bytes | Crash/hang or invalid reply reported as valid |
| Guest exits | `Backend::run` in `src/backend.cpp`; built-in fault payloads and real-WHP tests | `io-input`, `io-width`, `io-port`, `io-string`, `io-rep`, `io-quota`, `write-code`, `execute-data`, `unmapped-read`, `unmapped-write`, `wrong-result`, `loop` | Unsupported exit succeeds, wrong result succeeds, uncontrolled hang, peer/orphan or cleanup failure |

The existing `wire` and hardware tests establish example oracles, but are not a fuzz campaign. T7 added a deterministic seed-based mutation harness, retained the seed bytes and mutation parameters, recorded executable and host identity, bounded runs, and preserved outputs. A wire decoder accepting a mutated input is not automatically a defect: compare it to the protocol contract and classify it before reporting invalid-input success. Guest-exit checks require actual WHP execution; a host-only parser run cannot substitute for them.

## Execution and evidence

1. Preserve the immutable [T6 candidate](../results/day-4-t6-candidate.md), commit `4cd75c8ff49c55802f1ccff00a6bd7e62de20493`, and its checksum. Build a separate instrumented harness from source without changing bytes under the candidate identity.
2. Save a versioned wire seed corpus and deterministic mutation parameters. Run the harness with a fixed per-case timeout and capture input bytes, seed, case index, result, exit status, and stderr for every finding.
3. Run the negative guest-exit corpus on the approved real-WHP host. Capture the guest failure stage, outcome, exit reason, cleanup, host/peer state, and timeout for each case. Do not call a hardware skip a pass.
4. Minimize and triage each crash, hang, or invalid-input success. Fix defects with regressions, then rerun the original and minimized corpus.
5. Rerun every finding against the exact T6 artifact where the exposed path is reachable. If a harness-only input cannot be delivered through the released CLI or worker interface, state that limit explicitly; do not claim an artifact rerun occurred.
6. Produce a result report with corpus hashes, host/toolchain/candidate identities, sample counts, timeouts, findings and dispositions, complete command lines, raw logs, and a final zero-unresolved finding check. Only then review T7 for acceptance.

T8 can proceed in parallel once the owner nominates and approves the exact second Windows/CPU/WHP host row. T9 still depends on T5, T6, and T7.
