# Release evidence index

The authoritative **current engineering gate assessment** is
[the gate matrix](../release-gate-current.md). The formal release decision is
**NO-GO**. The audit-remediation changes have not completed a new
release qualification. A result in this directory applies only to the exact
source, executable, host and date it names.

| Evidence | Scope |
|---|---|
| [2026-11-18 final campaign report](final-report-2026-11-18.md) | The campaign's §1–§24 release-qualification report at merged HEAD `91c84a6`: verdict **NO-GO**, driven by qualification evidence and environmental gates, not by engineering correctness. Supersedes `final-report-2026-11-16.md` for repository state, test results, soak results and the contract matrix; the 11-16 report is retained unmodified. |
| [2026-11-18 attempt 3 soak outcome](candidate-soak-attempt3-outcome-2026-11-18.md) | Outcome of the third current-hash soak attempt: 18 h 55 min 29 s, 1,488 batches, 0 harness failures, ended by host power loss with no `result.json`; closes no gate. Records the owner's 2026-11-18 decision not to re-attempt the 24-hour soak locally. |
| [2026-11-17 soak record](candidate-soak-2026-11-17.md) | Launch record for an attempted current-hash soak; superseded by the attempt 3 outcome record above. No completed 24-hour result or reboot drill is claimed here. |
| [2026-11-15 corrected candidate CTest](candidate-ctest-2026-11-15-realhalt.log) | Retained host-A Release suite for the named earlier executable. |
| [2026-11-15 candidate soak](candidate-soak-2026-11-15.md) | Earlier incomplete or shorter attempts; see its own outcome and the current gate matrix. |
| [Host B kit validation](host-b-kit-validation-2026-11-12/) | Historical instrument validation on host A. It does not qualify host B or validate the current kit changes. |
| [2026-10-31 Day 7 decision](day-7-t11-release-decision.md) | Formal historical NO-GO decision for its frozen candidate. |

Other dated logs, raw bundles, debug investigations and review reports are
preserved as provenance. They are not interchangeable with current release
evidence. Do not infer a gate pass from a filename, a launched process, a
historical summary or a test result for a different hash.
