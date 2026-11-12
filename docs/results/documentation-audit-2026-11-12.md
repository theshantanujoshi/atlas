# Documentation and repository-presentation audit — 2026-11-12

> **Status note (added 2026-11-12, later the same day).** Two of the open owner
> decisions this audit raised were decided by the owner afterwards: the project
> is now licensed under the MIT License, and the stale commit count in
> `docs/project-status.md` was corrected. See
> [the owner decisions](owner-decisions-2026-11-12.md). The findings below are
> left as they were written, because this is a dated record of that audit.

**Scope.** The public and internal documentation of the current `main` tree, its
GitHub presentation, and the cross-references between them. This is a
documentation pass: it changed no product behaviour, ran no new release gate,
and closes none of the open release remediations.

**Artifact audited.** Current `main` (base commit `6b6b335`) plus the audit
fixes recorded in [the final engineering audit](final-release-audit-2026-11-12.md).
The audited executable is SHA-256
`F7294C43B7CE04A77ADEEDC1532616B985B56BB87FAE61A2C3BE91618F1160F9`.

**Host.** Reference host A — Windows 11 Home Single Language x64 build
`10.0.26300`, AMD Ryzen 5 5600H, WHP present and verified.

## 1. Executive summary

The repository already held a strong documentation set: an accurate CLI
reference, a wire-protocol specification, a security model, a testing guide with
a complete CTest registry, a governed release contract and a dated evidence
tree. The failures this pass found were **not** missing substance. They were
defects of *presentation and reachability*: links that only resolved on the
author's own machine, a description on GitHub that overstated a property the
security model explicitly disclaims, a language signal that presented a C++
systems project as a PowerShell project, no security policy, no community files,
and a README that did not say plainly what Atlas is not.

| Measure | Before | After |
|---|---|---|
| Markdown documents | 76 | 80 |
| Relative links checked | 617 | 672 |
| Broken links or anchors | **29** | **0** |
| Machine-specific `file:///d:/hypervisor/…` links | **21** | **0** |
| GitHub About description | claimed "isolated x86 guests" | states what Atlas is, without overstating isolation |
| GitHub topics | 8, two off-target | 10, all accurate |
| GitHub primary language | PowerShell (228,698 B) | C++ (219,033 B) after excluding tooling from Linguist statistics |
| Security policy | none | `SECURITY.md`, private-reporting route, no invented contacts |
| Community files | none | pull-request template, two issue templates, contact config |
| README | overview only | landing page with scope boundaries, properties, quick start, status split, license state and documentation map |
| Architecture document | one state machine | supervisor and worker lifecycle state machines, explicit category separation, corrected deadline description |
| Link-checking | manual | `tools/check-doc-links.ps1`, 672 references validated in one command |

## 2. Skills used

| Skill | Source | Why applicable | How used |
|---|---|---|---|
| `find-skills` | Global skill directory | The mission requires skill discovery before documentation work | Searched the registry for README and documentation skills; used `npx skills find` to locate and install `documentation-writer` |
| `write-documentation` | Global skill directory (`agent-skills` ecosystem) | Its scope is exactly this task: bring project documentation into line with the code, with evidence over memory | Supplied the evidence-over-memory stance, the document-type separation, the "run every documented command or mark it unverified" rule, the relative-link check pattern, the "do not change source code during a documentation task" guardrail, and the "list stale documents noticed outside scope in the report" pattern |
| `documentation-writer` | `github/awesome-copilot@documentation-writer` (28.4K installs), installed during this pass | Diátaxis framing for a repository that mixes landing page, reference, explanation and evidence | Applied quadrant separation: the README is a landing page that links; the CLI, protocol, testing and architecture documents carry the reference and explanation depth. Prevented the README from becoming a duplicate of the reference set |
| `hypervisor-workflow-orchestrator` | Repository-local, `.agents/skills/` | Project-specific routing for exactly this codebase | Used its source-of-truth ordering (ledger, architecture, contract) and its rule that documentation must follow the implementation |
| `vcpu-lifecycle` | Repository-local | Describes the real vCPU creation, register state, exit dispatch and teardown | Source of truth for the architecture document's backend and exit-handling sections, and for the deadline-classification correction |
| `guest-memory-management` | Repository-local | The GPA map, permissions and cleanup ordering | Verified the architecture document's memory table and the cleanup ordering against the code |
| `host-hypervisor-bridge` | Repository-local | Process-per-VM design, Job Objects, handle inheritance, wire framing | Verified the IPC, job-ownership and framing statements, and the new worker-lifecycle state machine |
| `device-and-io-virtualization` | Repository-local | The port `0xE9` contract and its rejection rules | Verified the device-model claims and the fault-payload descriptions |
| `hypervisor-security-review` | Repository-local | The trust boundaries, resource-exhaustion limits and failure-state invariance | Verified the security model's claims and the in-scope list in `SECURITY.md` |
| `hypervisor-benchmarking` | Repository-local | The workload definitions and the predeclared thresholds | Verified the benchmark statements and the performance limits in the limitations document |
| `virtualization-research` | Repository-local | The WHP API surface, exit-reason mapping and the "one partition per process" constraint | Verified the platform claims, the exit-reason list and the SLAT-flag warning |

### Desired skills that were not available

- **`samber/developer-relations-skills@readme-optimization`** — found in the
  registry (13.5K installs) and installation was attempted twice; the target
  directory exists but contains no `SKILL.md`, because the install was
  interrupted each time. It was **not** used, and no guidance from it is
  claimed. The README work followed the mission's own quality bar and the
  Diátaxis framing instead.
- No dedicated **documentation-linting**, **GitHub-repository-optimization** or
  **cross-reference-validation** skill beyond the above was available in the
  global, repository-local or registry catalogues. The link checker in
  `tools/check-doc-links.ps1` was written for this pass to cover the
  highest-value of those failure modes.

## 3. Documentation audit

| Area | Status | Findings | Action |
|---|---|---|---|
| README | **Rewritten** | Accurate but thin: no scope-boundary section, no key-properties table, no license, no contributing section, no soak disclosure, no pointer to the current-tree audit; described "isolated" guests in the repository description | Rewritten as the landing page: what Atlas is, why it exists, what it does, what it does **not** do, key properties, verified quick start, architecture, testing, project status (implemented/tested/qualified/experimental/planned), limitations, documentation map, contributing, license, layout |
| Architecture | **Corrected and extended** | The deadline section described a `timed_out` flag that the current implementation no longer has — a documentation/implementation mismatch introduced by the audit fix | Corrected to the implemented behaviour (watchdog requests cancellation; the run thread classifies the deadline against the observed vCPU exit time). Added a "how to read this document" section separating architecture, implementation detail, policy, operational behaviour and known limitation, plus supervisor and worker lifecycle state machines |
| Development / build | Accurate | Commands verified against the repository; the "Developer PowerShell" requirement is stated | Added the link-check command; verified every command in the guide by running it |
| Testing | Accurate | Registry matches `cmakelists.txt`; 24 tests, 13 hardware | Added the link checker and the stress campaign to the manual-tools table; added a verified 10-day quick-campaign result to the README |
| Operations / recovery | Accurate | The runbook is organised as the six incident cards, with a common return-to-service gate | No change required; cross-linked from the README and the security policy |
| Security | **New policy added**; model verified | No `SECURITY.md`; the GitHub About description claimed "isolated x86 guests", which the security model explicitly disclaims | Added `SECURITY.md` with a usable private-reporting route, in-scope/out-of-scope definitions and honest expectations. Corrected the GitHub description |
| Limitations | **Strengthened** | No explicit non-production statement; no navigable index | Added a status block with the NO-GO decision and the 24-hour soak limitation, and an index mapping each limitation class to its section |
| Release | Accurate | Contract, checklist, risk register and evidence tree are consistent and dated | Preserved. Added the current-tree audit to the evidence index; the release decision and remediations are unchanged |
| Contributing | **Strengthened** | No issue or pull-request templates, though a PR checklist existed | Added a pull-request template mirroring the existing checklist, two issue templates, and a "reporting problems" section that routes vulnerabilities to `SECURITY.md` |
| CLI / protocol | Accurate | `docs/cli.md` and `docs/wire-protocol.md` match the implementation | No change required; verified against `src/main.cpp`, `src/wire.cpp` and the `cli` test |
| Evidence | Accurate, one repair | One dated owner-submission record carried six broken relative links | Repaired the link **targets only**. No claim, value, hash or timestamp in the evidence was altered; the diff is six lines |
| Terminology | Consistent | "VMM", "hypervisor", "supervisor", "worker", "guest", "partition", "vCPU" are used consistently; the glossary already encodes the VM/worker, guest/payload and failure/timeout distinctions | Added the missing **timeout** and **deadline overrun** terms, and aligned the run-thread and watchdog entries with the corrected implementation |
| Cross-references | **Repaired** | 21 machine-specific absolute links and 6 broken relative links | All 672 relative links and anchors across 80 documents now resolve; the check is automated |
| Diagrams | Valid | 8 Mermaid diagrams | All 8 validated by rendering with `mermaid-cli` 11, the same engine GitHub uses; 2 are new |
| Repository presentation | **Corrected** | PowerShell was the detected primary language; description overstated isolation; topics off-target | `.gitattributes` excludes the PowerShell tooling from Linguist statistics; description and topics corrected |

## 4. Files created

| File | Purpose |
|---|---|
| `SECURITY.md` | Responsible-disclosure policy: reporting route, what is in scope, honest expectations, and the missing contact recorded as an open item |
| `.github/PULL_REQUEST_TEMPLATE.md` | Collects the facts a reviewer needs, mirroring the checklist in `contributing.md` |
| `.github/ISSUE_TEMPLATE/bug_report.md` | Behavioural defect report, with the environment details needed to reproduce |
| `.github/ISSUE_TEMPLATE/documentation.md` | Documentation defect report |
| `.github/ISSUE_TEMPLATE/config.yml` | Disables blank issues and links the private vulnerability-reporting route |
| `tools/check-doc-links.ps1` | Validates every relative link and anchor in the repository, including archive directories on request |

Created earlier in this session and referenced by this pass:
`docs/results/final-release-audit-2026-11-12.md` (the engineering audit) and
`tools/audit-accelerated-stress.ps1` (the accelerated stress instrument).

## 5. Files updated

| File | Purpose of the change |
|---|---|
| `readme.md` | Rewritten as the public landing page |
| `architecture.md` | Category separation, supervisor and worker lifecycle state machines, corrected deadline description, renamed final section |
| `contributing.md` | Link-check command, reporting-problem routes, pull-request template reference |
| `docs/readme.md` | Security policy in the index; a new evidence table; the stress campaign reclassified from historical to current-with-limits |
| `docs/glossary.md` | Added the timeout and deadline-overrun terms; aligned run thread and watchdog |
| `docs/guest-execution.md` | Corrected the deadline-classification sentence |
| `docs/limitations.md` | Status block with the NO-GO decision and the soak limitation; limitation-class index |
| `docs/stress-testing-10-day-series.md` | 21 absolute links converted to relative; explicit status banner stating that the 24-hour stage has not run |
| `docs/testing-guide.md` | Link checker and stress campaign added to the manual-tools table |
| `docs/results/day-3-t5-devaansh-submission-raw.md` | Six broken link **targets** repaired; no other byte of the record changed |
| `tasks/todo.md` | RC-6 (completed documentation remediation) and RC-7 (open owner decisions) |
| `.gitattributes` | Linguist attribute so the repository presents as the C++ project it is |

## 6. Files removed

None. No evidence, dated record or superseded document was deleted. The
unavailable `readme-optimization` skill directory outside the repository was
left in place rather than cleaned up, because it is outside the repository's
scope and removing it is not this repository's decision.

## 7. GitHub repository metadata

| Item | Result | Detail |
|---|---|---|
| About description | **Updated** | Was: "C++20 Windows Hypervisor Platform VMM prototype with **isolated** x86 guests, lifecycle management, and reproducible benchmarks." Now: "Windows x64 C++20 virtual-machine monitor on the Windows Hypervisor Platform: process-per-VM supervision, a bounded guest model, validated worker IPC, and reproducible release evidence." The word "isolated" was removed because the security model states that jobs control lifetime and are not a sandbox |
| Topics | **Updated** | Removed `benchmarking` and `virtual-machine` (off-target for the project's category); added `vmm`, `virtual-machine-monitor`, `windows`, `cpp`. Ten topics in total, each verified to exist on GitHub |
| Homepage | **Not applicable** | The project has no website; inventing a URL would be fabrication. Left empty |
| License | **Needs owner action** | No license file exists and the owner has not chosen one. The README states this explicitly instead of implying a license |
| Community health | **Updated; two items need owner action** | `SECURITY.md`, a pull-request template and two issue templates added. `CODE_OF_CONDUCT.md` and `CODEOWNERS` are *not* written: the first would invent a community process that does not exist, the second needs owner-named accounts. Both are recorded as RC-7 |
| Badges | **Updated** | One badge added: the real `Atlas Windows Release` workflow status, linking to the workflow. No license, release or documentation badges, because none of those artifacts exists |
| Social preview | **Needs owner action** | No social-preview image is configured and none was generated. The repository does not depend on a visual asset, and an invented banner would add decoration without credibility |
| Repository visibility | **Needs owner action** | The repository is **private**. Making it public changes who can read the qualified evidence and the released scope, and is the owner's decision |

## 8. Cross-reference results

| Check | Result |
|---|---|
| Internal relative links | **672** across **80** Markdown documents; all resolve |
| Broken links | **29 before, 0 after** |
| Missing files | 21 machine-specific `file:///d:/hypervisor/…` links (all targets existed) and 6 relative links in one evidence record; all repaired |
| Invalid anchors | **0** |
| Stale references | 1: the architecture document's description of the removed `timed_out` flag; corrected |
| Mermaid diagrams | 8 blocks, all rendered successfully with `mermaid-cli` 11 |
| Documented commands executed | `tools/probe-whp.ps1 -ProbePartition` (exit 0), `tools/recovery-smoke.ps1` (passed, 77 ms), `tools/fuzz-guest-exits.ps1` (33/33 negative payload cases passed), `tools/check-doc-links.ps1`, `tools/stress/run-stress-suite.ps1 -All -Quick` (**10/10 stages passed**, 139 s), `tools/audit-accelerated-stress.ps1`, `tools/run-soak.ps1`, `tools/analyze-soak.ps1`, the CLI quick start, and the full CTest suite (**24/24 passed**, 63.36 s) |
| Commands not executed | The remaining `tools/stress/day*.ps1` scripts individually (the master controller ran all of them), `tools/package-release.ps1` and `tools/verify-release-package.ps1` (exercised by the `package_verifier` CTest against synthetic packages), `tools/recovery-tabletop.ps1` (exercised by the `recovery_tabletop` CTest) |

## 9. Evidence and claims audit

**Claims removed or reworded**

| Claim | Problem | Action |
|---|---|---|
| "VMM prototype with **isolated** x86 guests" (GitHub About) | The security model states that worker jobs control lifetime and are *not* a sandbox; the wording overstates a protection | Replaced with a description of what Atlas does |
| The stress series' implicit 24-hour soak framing | A reader could reasonably infer that a 24-hour soak had been run | Added an explicit status banner: the campaign is implemented and passes in quick mode, and **the 24-hour stage has not been run**; the script itself refuses a full soak without the frozen candidate |
| "The testing suite is fully implemented as runnable scripts in `file:///d:/hypervisor/tools/stress/`" | The links resolved only on the original author's machine | Converted to repository-relative links; the claim itself was true |
| "At the deadline the watchdog sets the stop and timed-out flags" (architecture) | The flag no longer exists in the implementation | Corrected to the implemented behaviour |

**Claims verified before being made**

- The quick-start output (`"state":"stopped"`, `"outcome":"halted"`, `"rax":42`,
  `"output_hex":"2a"`) was produced by running the documented commands.
- "24 tests, 13 requiring WHP" matches `cmakelists.txt` and the CTest registry.
- "10/10 stress stages pass" was observed on the current tree.
- "24/24 CTest passed" was observed after every change.

**Claims deliberately not made**: production readiness, release readiness,
general-purpose virtualization, security certification, 24-hour soak
completion, second-host qualification, or any performance figure not bound to
a recorded run.

## 10. Remaining gaps

1. The `docs/results/` tree grows without a retention or index policy. It is
   correct evidence, but a maintainer returning later needs a way to find the
   record that answers a given question.
2. The repository has no Markdown lint gate. `tools/check-doc-links.ps1` covers
   link and anchor integrity, which is the failure mode that actually bit this
   repository; style linting is available but not configured.
3. `docs/stress-testing-10-day-series.md` still reads partly as a blueprint
   rather than as a description of live tooling. Its status banner now states
   the position, but the body could be rewritten.
4. Some dated records under `docs/results/` still refer to the frozen candidate
   and the 13- or 19-test suites of their dates. They are correct for their
   dates and must not be rewritten; a reader needs the date to interpret them.
5. No `AGENTS.md`-style entry point for agent-assisted work. `operating_protocol.md`
   and `skill_usage.md` already cover the ground, so an entry point would be a
   convenience rather than a requirement.

## 11. Human decisions required

Recorded as RC-7 in [`tasks/todo.md`](../../tasks/todo.md). None of these can be
inferred from the code, the contract or the evidence:

1. **License.** Choose one and add the file. Until then the default copyright
   rules apply and the README says so.
2. **Repository visibility.** The repository is private; whether it becomes
   public is a release-scope decision.
3. **`CODE_OF_CONDUCT.md`.** Whether a single-owner prototype needs one.
4. **`CODEOWNERS`.** Which accounts own the WHP-sensitive paths.
5. **Security contact.** A monitored e-mail alias to publish in `SECURITY.md`.
6. **GitHub release, tag and homepage.** Whether to publish a release, and the
   URL a homepage should point at.
7. **Social-preview image.** Whether to provide one.
8. **The 24-hour soak and the remaining release remediations (REM-1 to
   REM-4).** Unchanged by this documentation work; they need a real 24-hour
   run, a host restart, a rollback rehearsal, a second approved host, a fresh
   benchmark on the current tree, and human acceptance.

## 12. Final assessment

**DOCUMENTATION READY WITH MINOR OWNER ACTIONS**

Every internal reference resolves, the public landing page states the project's
scope and evidence accurately, the architecture and security documents match
the implementation, the 24-hour soak limitation is disclosed wherever a reader
might otherwise infer otherwise, and every command in the documented quick
start has been executed with the output shown. The remaining items are owner
decisions about licensing, visibility and community policy, not documentation
defects.
