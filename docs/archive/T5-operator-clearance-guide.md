# T5 — Recovery runbook and operator clearance

> **Status note (added 2026-11-03).** Archived guide. T5 was checked by owner decision on 2026-10-30; statements below that T5 is open describe the status at the time. See [project status](../project-status.md).

**Status (2026-10-28): Open.** T5 is Day 3 task 5 in the Atlas plan. Its purpose is to show that an operator unfamiliar with the implementation can use the recovery runbook to restore the supported local service after failures. T5 is a prerequisite for the later 24-hour soak and recovery task (T9); it is not itself a release approval.

**Delegation (2026-10-28):** Shantanu Joshi asked Devaansh to be the sole T5 contributor, with no owner participation in the session or drills, and asked the assistant to review the submission and green-flag T5 if the evidence qualifies. The assistant's role is **post-submission evidence reviewer**, not a claimed live witness. No approval is implied before the evidence is reviewed.

## Devaansh-only route

1. **Before reading Atlas source:** Devaansh reads the recovery runbook and runs the six-card tabletop recorder himself from a checkout. The recorder needs an executable path to hash, but he need not inspect implementation code first. He enters his own answers directly, gives the actual basis for being unfamiliar with the implementation, and records the observer as `unassigned` if nobody watches live. He preserves the original JSON and its SHA-256. If he has already studied the implementation, he cannot fill the unfamiliar-operator role; he must recruit an unfamiliar human for the tabletop and preserve that person's verbatim answers. This still requires no work from Shantanu.
2. **Then inspect, run, and document:** Devaansh may study the codebase, run the real-WHP recovery checks on an approved host, save complete raw logs and exit codes, hash the executable and logs, record host/PID/VM ownership and detection-to-smoke times, and document failures as well as successes. He must not claim a reboot or rollback without actual before/after evidence and required authority/approved target.
3. **Submit one PR:** Include the untouched tabletop JSON, a separate card-by-card self-assessment against the observer guide, practical logs and a result summary, hashes/host identity, any runbook fixes, and a T5 completion recommendation. The PR must label Devaansh as contributor and operator; it must not label the assistant as a live observer.
4. **Assistant review:** After the PR and raw artifacts are available, the assistant independently scores the six cards and checks practical results, identities, limits, and evidence integrity. If all T5 requirements pass, the assistant records the delegated acceptance decision and updates the T5 checkbox with evidence links. If they do not pass, the assistant lists concrete gaps and leaves T5 open. This review can green-flag the submission only after it exists; it cannot certify a session it did not observe.

This route removes the need for Shantanu to conduct the tabletop, transcribe responses, or run drills. It does **not** turn self-reported or mock results into observed evidence. The later release decision and separate reboot/rollback/soak gates retain their own requirements.

## Start here: the tabletop in plain language

A **tabletop** is a conversation about six *imaginary* incidents. You show Devaansh one scenario, let him consult the runbook, and ask him to say (1) what went wrong, (2) what he would do, and (3) how he would know service is safe again. You record his words and the time spent. **Nobody kills a process, reboots the host, or replaces an executable during the tabletop.** Those are separate practical drills that produce real logs.

If Devaansh will be the operator *unfamiliar with the implementation*, do this tabletop **before** giving him the codebase to study. After the tabletop is saved, you may give him the codebase to run practical checks, review evidence, and make a PR. If he has already studied the code, use another unfamiliar person for the tabletop; Devaansh can still be the technical reviewer and drill runner.

### Owner-led alternative (not needed for the Devaansh-only route)

1. Send Devaansh only [the recovery runbook](../recovery-runbook.md). Arrange a call or screen share. Do not send him the [observer guide](../recovery-tabletop-observer.md) yet.
2. On **your** machine, from the repository root, start the recorder command in [How to produce the missing qualification record](#how-to-produce-the-missing-qualification-record). You need the repository and the local executable because the recorder hashes them. Devaansh needs neither.
3. Enter Devaansh's name, why he is unfamiliar with the implementation, and your name as observer. Press Enter to reveal **card 1 only**. Read or share the scenario. Allow him to search the runbook.
4. Ask him for the three prompted answers: **diagnosis**, **immediate safe action**, and **evidence before return to use**. Type his words into the matching prompts without supplying missing steps or moving an answer to another card. Repeat for cards 2–6, revealing each only after the preceding card is complete. The recorder timestamps each reveal and completed answer.
5. Keep the resulting JSON unchanged. Record its SHA-256. **After** all cards are complete, use the observer guide and the [minimum-safe-route table](#minimum-safe-route-for-each-tabletop-card) below to mark each card pass/fail/not scored and explain why. If an answer is incomplete, preserve that attempt and run a new six-card recorder session under a new filename; never edit the original answer to make it pass.
6. Once this timed operator record exists, Devaansh may inspect the codebase and separately run the real-WHP practical drills. Save their console output as logs. You then review both the tabletop and practical evidence before deciding whether T5 is complete.

**Example:** If the card says a worker stopped responding, Devaansh might say to hold the affected VM, preserve its PID and timeout record, leave the healthy VM alone, remove only the affected VM, check for an orphan, then require the focused tests and a fresh smoke result. In the tabletop he only *says* that route. A test runner later runs commands on the WHP host and saves actual output.

## What T5 covers

The deliverables are a reviewed recovery runbook, a timed six-scenario operator tabletop, and recorded forced-death/restart recovery results. The six scenarios are unsupported Windows Hypervisor Platform (WHP), failed guest, unresponsive worker/control timeout, supervisor death, host restart, and rollback. The operator must diagnose each scenario, choose a safe action, and state exactly how supported service is verified. Atlas supports the built-in `smoke` workload on an approved Windows x64/WHP host; successful smoke means a fresh VM creates, configures, starts, waits for the expected result, and is deleted. The service is ephemeral: a restarted supervisor does not resume old VMs.

The authoritative procedure is [the recovery runbook](../recovery-runbook.md). The [release contract](../release-contract.md) sets practical recovery clocks; the [observer guide](../recovery-tabletop-observer.md) defines what each tabletop answer must contain. Current task acceptance is recorded in [tasks/todo.md](../../tasks/todo.md).

## Does Devaansh need the codebase or host?

**No for the missing T5 tabletop.** Devaansh needs only the recovery runbook and the six scenario cards shown one at a time. He does **not** need source code, a repository checkout, a build environment, or login access to the WHP host. He can join by voice or screen share, read the runbook, and say his own diagnosis, safe action, and verification for each card. The observer runs the recorder on their own machine, shows each card, types Devaansh's words verbatim, and saves the result. Devaansh should not see the observer's scoring guide until he has finished.

| Person | What they need | What they do |
|---|---|---|
| Devaansh, unfamiliar operator | Runbook, each revealed card, and a call or shared screen | Answer each card in his own words. Say what failed, what to do safely, and what evidence proves service is restored. |
| Observer (for example, Shantanu) | Repository checkout with tabletop recorder and an executable path for the recorder's identity hash | Show cards one at a time; enter answers without correcting them; preserve timestamps, raw JSON and its hash; then score answers after the session. |
| Practical drill runner | Approved Windows/WHP host, approved executable, runbook, tests and permission to operate that host | Run and record real failure/recovery checks. This can be the owner or test runner; **Devaansh does not have to do it** for the tabletop. |
| Owner | Tabletop review and practical evidence | Make the final evidence-linked T5 decision. |

**Keep the two exercises separate:** In the tabletop, Devaansh explains what he would do; no incident, reboot, or file replacement is performed. A real drill requires access to the approved host and produces actual logs and recovery times. If Devaansh is separately asked to operate a real drill himself, he would need authorized access to that host and its approved executable/tools, but still would not need to read Atlas source code.

## What produces actual logs?

**The tabletop recorder produces an answer record, not a recovery log.** `tools/recovery-tabletop.ps1` writes JSON containing Devaansh's answers and the time spent on each card. It does not launch a VM, kill a worker, reboot Windows, or restore an executable. Its JSON cannot prove that recovery happened.

**Commands run on the approved WHP host produce practical results.** The test runner, not necessarily Devaansh, runs them and saves their complete console output:

| Real check | Output it produces | What it proves and does not prove |
|---|---|---|
| `ctest --test-dir build -C Release -R '^(recovery_drill|recovery_timeout)$' -V` | Detailed CTest output from test-owned worker/supervisor death and control-timeout recovery, including pass/fail and recovery observations | Exercises actual processes and WHP guests. It does not prove a person handled the incident. Use `-V` when retaining a detailed drill log; `--output-on-failure` alone suppresses passing-test details. |
| `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` | Probe result with WHP operation status | Proves partition/vCPU setup and cleanup, not guest execution. |
| `pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable .\build\Release\hybrid_vmm.exe` | One JSON result with `outcome: passed`, elapsed milliseconds and executable hash, or an error | Proves a fresh supported smoke guest returned the expected result. It does not by itself prove no orphan or explain an earlier failure. |
| `ctest --test-dir build -C Release --output-on-failure` | Full suite result and any failure details | Required after a real host restart or authorized rollback; retain the full output, count failures and skips, and confirm actual WHP execution. |

These commands **print** results; a durable local log exists only when the runner saves the output. From the approved host's Developer PowerShell, one example is:

```powershell
ctest --test-dir build -C Release -R '^(recovery_drill|recovery_timeout)$' -V 2>&1 | Tee-Object -FilePath .\docs\results\t5-practical-drills-new.log
$LASTEXITCODE
```

Use a new filename for each run and retain the exit code, host identity, UTC start/end times, executable SHA-256, raw log and its SHA-256, and observer notes about PID ownership and cleanup. A real reboot or rollback needs its **own** before/after host and artifact record, detection and verified-smoke timestamps, WHP probe and full-suite output. Do not label a tabletop answer, sample JSON, mock path, or unsaved console summary as an actual drill log. The earlier seven local T5 `.log` files were deleted at the owner's request; the historical summaries and CI record do not recreate those files.

## Requirements to clear T5

1. **Runbook:** Review the six routes, incident ownership, hold/escalation rules, commands, evidence capture, and return-to-service checks. Correct any ambiguity revealed in the tabletop, then recheck the affected card. The current runbook exists and owner review of the runbook was recorded on 2026-10-27; this part alone does not clear T5.
2. **Unfamiliar human operator:** Record the operator's name and credible basis for not knowing the Atlas implementation, observer, session method, host, executable and runbook SHA-256, and actual answers. The operator may read the runbook, but should not receive the observer guide before completing all cards. An agent-written, observer-written, or reconstructed answer is not an operator result.
3. **Timed six-card tabletop:** Reveal one card at a time. Preserve each card's UTC reveal and completed-answer timestamps, diagnosis, immediate safe action, verification, and any mistake or ambiguity in its own fields. Keep the raw record unchanged and hash it. The observer scores all six against the minimum routes below; every card must pass, with deficiencies resolved and reviewed. There is no approved numerical tabletop answer-time limit. The 10/15-minute limits below apply to real recovery drills, not spoken answers.
4. **Practical forced-death/restart evidence:** On the approved real-WHP host, retain artifact/host identity, raw command output, failure and recovery timestamps, affected VM/PID and worker ownership, cleanup/no-orphan proof, focused checks, and a fresh supported smoke result. Worker failure, five-second control timeout, and supervisor death must return to verified smoke within **10 minutes from detection**. Record failures and skips; a hardware skip is not a pass. The existing test-owned drill and CI results support this requirement, but local Day 3 raw `.log` files were removed on 2026-10-28; preserve new raw output for any new drill or claim.
5. **Review and acceptance:** An observer/reviewer records pass, fail, or not scored for each card with the actual words and evidence; the owner records an explicit T5 acceptance decision tied to that reviewed record and practical evidence. A verbal claim, mock entry, or signature without the required checks does not demonstrate acceptance.

### Minimum safe route for each tabletop card

| Card | Diagnosis, action, and return-to-service proof required |
|---|---|
| 1. Unsupported WHP | Hold new VMs. Preserve failed probe, WHP operation and HRESULT; check the approved host's Windows/CPU/virtualization/WHP prerequisites. Do not move to an unapproved host. After correction, require a successful partition probe, actual WHP setup/hardware tests, and fresh smoke/teardown before owner clearance. |
| 2. Failed guest | Preserve `alpha`'s failed snapshot, deadline and diagnostics; delete its failed reservation. Establish or correct the cause before new admission. Check peers/resources and run a **separate** fresh smoke lifecycle; do not restart the failed VM in place or treat smoke as proof of its cause. |
| 3. Unresponsive worker | Respect the five-second control bound; capture `beta`, PID, transaction and peer state. Delete only the affected VM, preserve the healthy peer, and verify ownership/no orphan. Run focused `worker_faults` and `recovery_timeout` checks on real WHP plus smoke. Hold and escalate if ownership is inconclusive. |
| 4. Supervisor death | Hold admission. Reconcile the old supervisor and owned workers; old fixture state is interrupted/unknown. Preserve crash data and the expected executable hash; restart only the verified artifact, recreate intended reservations, then verify WHP, smoke/teardown, no orphan, and focused `supervisor_death` check. |
| 5. Host restart | Owner authorizes/schedules the reboot. Before interruption, preserve artifact/commit/hash, logs and VM/PID inventory; record recovery start. After actual boot, check old processes, host/WHP configuration and probe, verified supervisor, smoke/cleanup/resources, and the **full current Release CTest on real WHP with zero failures or skips**. Record detection-to-verification time, at most 10 minutes. A hypothetical answer is not reboot evidence. |
| 6. Rollback | Hold admission and preserve the failed artifact identity. With no previously approved target path, expected SHA-256, compatibility evidence and rollback owner authority, **do not replace it**; record refusal/escalation. For a separately authorized real rehearsal, verify the prior artifact hash, restore it, run WHP probe, smoke/teardown and full current real-WHP Release CTest with zero failures or skips, and record detection-to-verification time, at most 15 minutes. |

## How to produce the missing qualification record

From the repository root, use the [tabletop worksheet](../recovery-tabletop.md) and the recorder. The observer may operate the recorder for a remote operator, but must transcribe the operator's words verbatim and record that method. Use a new output path so earlier evidence is not overwritten:

```powershell
pwsh -NoProfile -File tools/recovery-tabletop.ps1 -Executable .\build\Release\hybrid_vmm.exe -OutputPath .\docs\results\day-3-t5-operator-tabletop-new.json
```

The recorder produces `awaiting_review`, not a pass. Review its six cards against the table above using the observer guide, retain the raw JSON and its SHA-256, record individual scores and reasons, and obtain owner acceptance only if all checks pass. For practical checks, use the runbook's commands and retain full output. Its standard smoke check is:

```powershell
pwsh -NoProfile -File tools/recovery-smoke.ps1 -Executable .\build\Release\hybrid_vmm.exe
```

The WHP probe is `pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition`. Focused drill checks are `ctest --test-dir build -C Release -R '^(recovery_drill|recovery_timeout)$' --output-on-failure`; incident-specific focused checks and the full-suite gate are specified in the runbook. Record the exact artifact hash and host for every run. A tabletop does not reboot a host or replace an executable; do those only as separately authorized practical drills with a real approved rollback target.

## Current evidence and exact gap

- The current runbook and observer criteria exist. A reference-host practical refresh reported 18/18 Release CTests, a successful WHP probe and smoke, and test-owned supervisor/worker recovery in 252/191 ms; see the [practical record](../results/day-3-t5-current-practical-verification.md). The [T6 candidate record](../results/day-4-t6-candidate.md) also reports a clean real-WHP 18/18 CI run. These prove test-owned behavior on the recorded artifacts, not unfamiliar-human operation.
- Devaansh Pathak was reported as an unfamiliar operator. The [owner-submitted 12-minute session review](../results/day-3-t5-devaansh-owner-submitted-tabletop-review.md) found a missing required check in every card and no drill artifacts for claimed live actions. Later [follow-up answers](../results/day-3-t5-follow-up-response-review.md) complete the timeout content route, but have no timing record tying them to that session; companion values were explicitly mock data.
- A later [timed recorder JSON review](../results/day-3-t5-operator-tabletop-review.md) found six measured intervals and matching hashes, but answers shifted across cards, one empty action, and five empty verification fields. Its timestamps cannot be reassigned to reconstructed answers. It is not a six-card pass.
- Consequently, the immediate T5 gap is a correctly recorded, timed, unfamiliar-human six-card pass with review and owner acceptance tied to the practical evidence. Claims of a human-run incident drill, actual host reboot, or actual rollback need separate raw host/process/artifact records and clock endpoints before being counted. Host reboot and rollback are also later release/soak gates; T5 completion by itself does not waive those gates.

## Final T5 deliverables

Hand over these local files and records together. Each must identify the same session or practical run it describes; do not combine answers and timestamps from different attempts.

| Deliverable | What it must contain | Current state |
|---|---|---|
| Reviewed recovery runbook | Six recovery routes, hold/escalation decisions, commands, expected results, and owner review | [Runbook](../recovery-runbook.md) exists and has owner review; update it if the final tabletop exposes ambiguity. |
| Raw timed tabletop JSON | One unfamiliar human operator's six complete cards, each with its own diagnosis, safe action, verification, reveal/answer UTC times; operator/observer identities, unfamiliarity basis, method, host, and runbook/executable hashes | A usable six-card pass is **missing**. The prior timed JSON has shifted and empty fields. |
| Tabletop review | Raw JSON path and SHA-256; pass/fail/not-scored decision with reasons for each card; any runbook correction and affected-card rerun | Final passing review is **missing**. Use the [observer guide](../recovery-tabletop-observer.md). |
| Practical recovery evidence | Approved host and executable identity; retained detailed real-WHP drill output for worker failure, control timeout, and supervisor death/restart; detection-to-verified-smoke times within 10 minutes; affected PID/VM, no-orphan/peer checks, failures/skips, probe and smoke output | Historical test-owned [drill record](../results/day-3-t5-current-practical-verification.md) and CI result exist. Reviewer must decide whether they sufficiently identify and support the exact practical checks; new claims or reruns need new raw logs. |
| Final delegated T5 decision | Dated, named assistant review/acceptance under Shantanu's 2026-10-28 delegation, linking the passing tabletop review, runbook version/hash, and practical evidence, with unresolved gaps stated | **Missing.** Previous sign-off covered runbook/responses but did not establish T5 acceptance. |

Once these are complete and reviewed, update the T5 checkbox and evidence links in [tasks/todo.md](../../tasks/todo.md). A real host reboot, real rollback rehearsal, frozen-candidate 24-hour soak, second-host testing, and overall release decision have separate later gates. If one of those is claimed as T5 practical evidence, attach its actual host/artifact logs and timestamps; a plan or tabletop answer cannot stand in for execution.

### Owner-led alternative: what Shantanu would provide

Shantanu has now delegated this T5 work to Devaansh and the assistant as described above. The steps below describe the earlier owner-led option; they are **not** additional tasks Shantanu must perform for the Devaansh-only route.

1. **Arrange and identify the operator session.** Ask Devaansh or another genuinely unfamiliar human to complete all six cards using the runbook. Record the operator's unfamiliarity basis, who observed, and whether answers were spoken over a call or entered directly. Shantanu may run the recorder and transcribe answers, but must preserve the operator's exact words and each card's original timestamps.
2. **Preserve the source record.** Keep the complete raw tabletop JSON under a new filename and record its SHA-256. Do not fill gaps with reconstructed answers or join separate sessions into one result.
3. **Review each card.** After the session, compare every answer with the observer guide; record pass/fail/not scored and the reason. Correct any confusing runbook instruction and record a new timed answer for any card that must be repeated. The review must link to the raw record.
4. **Review practical evidence.** Identify which real-WHP forced-death/timeout logs, host and executable hashes, smoke result, ownership/cleanup checks, and recovery times support T5. Decide whether the retained historical test-owned evidence is sufficient. Any new practical claim needs its own actual raw output and timestamps; Shantanu may ask another authorized runner to collect them.
5. **Make the owner decision.** Sign and date a clear T5 accept/no-accept decision that links the passing tabletop review, runbook version/hash, and practical evidence. Only after the evidence satisfies the clearance rule should the T5 checkbox and evidence links in `tasks/todo.md` be updated.

Shantanu does **not** have to give Devaansh repository access or personally execute the technical drills. Host reboot and approved-artifact rollback need separate authorization and evidence for their later release gates; a tabletop plan does not perform them.

**Clearance decision rule:** Mark T5 complete only when the runbook is reviewed, all six timed operator cards pass with preserved source evidence, the forced-death/restart drill evidence is reviewed against the 10-minute recovery requirement, and the delegated assistant reviewer records an evidence-linked acceptance. Until then, leave T5 open.
