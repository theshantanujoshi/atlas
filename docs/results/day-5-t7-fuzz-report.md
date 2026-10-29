# Day 5 T7 fuzz and negative-exit result

**Date:** 2026-10-29. **Host:** `LAPTOP-2O63UI8T`, Windows `10.0.26300` x64, approved reference row A with actual WHP execution. **Current source base:** `908134aaa5827a53ff3cce005f36ad4b0eb43feb` plus this T7 worktree; the built executable is identified by SHA-256 below. **Campaigns:** deterministic worker-wire mutation and real-WHP negative guest exits. T5 and T8 remain separate open tasks.

| Run | Scope | Result |
|---|---|---|
| `build/Release/wire_fuzz.exe 10000` | Five wire seed classes; 50,000 deterministic header/config/reply mutations and eight independent known-invalid checks | Exit 0; 6,166 canonical inputs accepted, 43,834 rejected; zero crash, hang, or known-invalid success |
| `tools/fuzz-guest-exits.ps1` on current executable | 11 negative payloads × 3 RAM sizes = 33 actual WHP guest runs | 33/33 expected failures; zero 15-second timeout or observed orphan; executable SHA-256 `633c6fd287e445a9bdd1cf1308f51122050f91f2af3ecd4834490e07fcd9a6b1` |
| Same guest campaign on frozen T6 executable | Same 33 cases through the released CLI, using the extracted candidate archive | 33/33 expected failures; zero timeout or observed orphan; executable SHA-256 `3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861` |
| Complete current Release CTest | All configured policy, worker, WHP, CLI, recovery and benchmark checks, including new `wire_fuzz` | 19/19 passed, zero failed; 13 hardware-labeled tests executed |

The frozen T6 ZIP was read from `build/ci-candidate-4cd75c8/atlas-4cd75c8ff49c-windows-x64.zip`; its SHA-256 is `1e4ec72a853ce8986b9f404713b4c8124d1b7b66fffaf89aba52db54dfe8295e`, matching the [candidate record](day-4-t6-candidate.md). The extracted executable hash also matches that record. The new harness and scripts were **not** inserted into or substituted for the frozen archive.

## Commands and preserved evidence

The exact corpus and replay method are in [the corpus record](day-5-t7-corpus.md). The guest harness saves each six-command input, stdout, stderr, exit code, failure stage, diagnostic, worker PID, timeout/orphan observation, and per-file SHA-256. The ZIP contains 200 entries across the two runs. A deliberately failed guest makes the CLI exit 1; the harness requires that code instead of treating it as an overall campaign failure.

| Evidence file | SHA-256 |
|---|---|
| [`day-5-t7-wire-fuzz.log`](day-5-t7-wire-fuzz.log) — all seed hex strings and aggregate result | `6603863a4cabfeebcbb12c21dfa52a87a03b5484867bc4913a5570a1cd7b220f` |
| [`day-5-t7-guest-raw.zip`](day-5-t7-guest-raw.zip) — both guest campaigns, scripts, raw streams and summary JSON | `b72053f9a6591d62592ba3512faacb47ec281ecaa5fa880ae6215c0ef860049c` |
| [`day-5-t7-full-ctest.log`](day-5-t7-full-ctest.log) — complete current Release CTest | `96723609cbd7041a082041f2351c9fd819d57c3f66c603d86fe5968f00e3824f` |

Wire command: `build/Release/wire_fuzz.exe 10000`. Guest command: `pwsh -NoProfile -File tools/fuzz-guest-exits.ps1 -Executable <current-or-candidate-exe> -OutputDirectory <new-build-output-path>`. Full-suite command: `ctest --test-dir build -C Release --output-on-failure`. The local build used Visual Studio 2022 Build Tools, Windows SDK 10.0.26100.0, CMake 3.31.6-msvc6, and PowerShell 7.6.0-preview.4. The first in-sandbox MSBuild attempt hit a file-tracker permission error; the same build succeeded with the necessary filesystem access. That was a build-environment failure, not a fuzz finding.

## Finding triage and acceptance scope

No generated case crashed or hung, and no independently known-invalid wire case or negative guest exit was reported as success. There are **zero findings to minimize or rerun** against the T6 artifact. The guest corpus itself was rerun directly against the exact frozen T6 executable, as shown above. Raw worker frames are not exposed through the released CLI, so the in-process wire mutation campaign cannot be replayed byte-for-byte through the candidate executable; this is a delivery-interface limit, not an artifact result. Existing real process/IPC CTests passed in the full suite.

Within the specified T7 surfaces and saved corpus, the acceptance criterion is met: zero unresolved crash, hang, or invalid-input success. This does not claim exhaustive instruction-space coverage, production security, or completion of T5/T8 or the later soak/release gates.
