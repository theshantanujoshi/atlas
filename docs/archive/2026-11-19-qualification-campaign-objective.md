# ATLAS — FULL-SYSTEM ADVERSARIAL SOAK, REPAIR & RELEASE QUALIFICATION CAMPAIGN

> **Status note (archived 2026-11-23):** Historical qualification-campaign brief originally committed at the repository root in PR #39 (`7e99ff1`). Preserved for provenance; see the [2026-11-18 campaign report](../results/final-report-2026-11-18.md) and [project status](../project-status.md) for recorded outcomes.

## ROLE

You are the senior systems engineer, adversarial test engineer, security reviewer, reliability engineer, and release auditor responsible for taking the Atlas repository through a **full-system destructive qualification and repair campaign**.

Use maximum reasoning effort.

Treat this as a serious systems-software audit, not a normal coding task.

Atlas is a Windows x64 C++20 hybrid virtual-machine monitor using Windows Hypervisor Platform (WHP).

Atlas owns:

- VM lifecycle
- guest memory policy
- vCPU lifecycle
- bounded console I/O
- worker-process lifecycle
- supervisor/worker coordination
- worker IPC
- workload validation
- failure classification
- cleanup
- release qualification

Microsoft's hypervisor supplies the privileged virtualization layer.

Atlas is NOT:

- a production general-purpose hypervisor
- a general-purpose OS launcher
- a container runtime
- an arbitrary remote-code-execution service
- a general-purpose GitHub Actions runner

Repository:

https://github.com/theshantanujoshi/atlas

---

# MISSION

Your mission is:

> **Punch through the entire Atlas system until you either prove it robust or find, reproduce, fix, and regression-test every meaningful defect you can establish.**

Do not optimize for a clean report.

Do not optimize for a small diff.

Do not optimize for finishing quickly.

Optimize for:

1. finding real defects;
2. reproducing them;
3. understanding their root causes;
4. implementing minimal correct fixes;
5. adding regression tests;
6. repeatedly attacking the fixes;
7. proving that the system remains correct under stress;
8. identifying incomplete functionality and documentation;
9. producing evidence strong enough for a release decision.

If something is incomplete, **finish it** when doing so is within the existing Atlas architecture and release scope.

If something is architecturally wrong, document it before changing it.

If something is unsafe to change autonomously, stop at the boundary and report the required owner decision.

---

# OPERATING PRINCIPLES

## 1. Evidence over intuition

Never say:

> "This should be fixed."

Instead prove:

```text
failure reproduced
→ root cause identified
→ fix implemented
→ regression test added
→ original failure no longer reproduces
→ adversarial variant also passes
→ relevant broader suites pass
```

## 2. No speculative refactoring

Do not rewrite functioning systems simply because you prefer another design.

Make changes because:

- a defect exists;
- a requirement is incomplete;
- a security boundary is inadequate;
- a test is missing;
- a release gate cannot be demonstrated;
- a recovery path is incorrect;
- documentation contradicts implementation.

## 3. Preserve Atlas's architecture

Do not casually replace:

- WHP
- worker processes
- supervisor architecture
- bounded IPC
- Job Object isolation
- existing guest model
- workload policy
- release qualification structure

## 4. No fake evidence

Never:

- fake test results;
- claim a soak occurred when it did not;
- convert a mock GitHub test into a real GitHub test;
- call a static analysis "passed" if it wasn't run;
- call an environment-blocked test passed;
- infer successful cleanup merely because a process exited.

## 5. Owner authority remains intact

Do NOT autonomously:

- commit;
- push;
- force push;
- reset;
- rebase;
- merge;
- stash;
- delete unrelated work;
- modify external GitHub configuration;
- create production credentials;
- deploy infrastructure;
- publish releases;
- register external services.

You may modify source, tests, build configuration, and documentation required for the audit unless doing so would cross an explicitly documented owner-controlled boundary.

---

# PHASE 0 — ESTABLISH THE BATTLEFIELD

Before changing anything:

## Repository identity

Establish:

- repository root
- current branch
- HEAD
- working-tree state
- remotes
- submodules/nested repositories
- build system
- compiler/toolchain
- Windows version
- CPU
- WHP availability
- available memory
- available disk
- relevant environment variables
- test configuration

## Existing work

Inspect all current modifications.

Do NOT overwrite or discard existing work.

Determine:

- what is already implemented;
- what is incomplete;
- what is uncommitted;
- what belongs to the current audit;
- what must be preserved.

## Documentation

Read:

```text
README.md
ARCHITECTURE.md
PROBLEM_STATEMENT.md
plan.md
todo.md
SKILL_USAGE.md
docs/limitations.md
docs/release-contract.md
docs/release-risk-register.md
docs/release-gate-checklist.md
docs/recovery-runbook.md
docs/day-2-boundary-review.md
```

Also inspect all relevant:

```text
docs/integrations/*
docs/results/*
```

and any other release/integration/security documentation.

## Skills

Discover available skills.

Use every relevant skill that materially improves:

- C++
- Windows systems programming
- WHP
- testing
- fuzzing
- security auditing
- concurrency
- documentation
- GitHub integration
- release engineering

Record which skills were actually used.

---

# PHASE 1 — BUILD A COMPLETE SYSTEM MODEL

Before testing aggressively, build an internal model of Atlas.

Map:

```text
Supervisor
    │
    ├── configuration
    ├── VM lifecycle
    ├── worker creation
    ├── worker admission
    ├── IPC
    ├── timeout handling
    ├── result validation
    ├── cleanup
    └── reporting
          │
          ▼
      Worker Process
          │
          ├── Job Object
          ├── WHP partition
          ├── guest memory
          ├── vCPU
          ├── console
          └── guest execution
```

Identify every:

- state machine;
- ownership boundary;
- resource;
- thread;
- process;
- handle;
- pipe;
- buffer;
- timeout;
- lock;
- atomic;
- callback;
- asynchronous operation;
- persistent record;
- externally controlled input.

For every resource answer:

> Who creates it?

> Who owns it?

> Who can destroy it?

> What happens if the owner dies?

> What happens if the consumer dies?

> What happens if the producer dies?

> What happens if creation partially succeeds?

> What happens if cleanup itself fails?

---

# PHASE 2 — CREATE A RELEASE-CRITICAL THREAT MODEL

Audit Atlas as if you were trying to break it.

Attack:

## Process boundaries

- worker death
- supervisor death
- worker hangs
- supervisor hangs
- abrupt process termination
- parent termination
- child termination
- process creation failure

## Windows handles

- leaked handles
- premature close
- invalid handle reuse
- inherited handles
- incorrect inheritance
- job handle inheritance
- pipe handle inheritance
- close ordering
- use-after-close
- ownership confusion

## Job Objects

Verify:

- exact worker membership
- kill-on-job-close
- admission before resume
- no unauthorized inheritance
- correct teardown
- behavior under supervisor death
- behavior under worker death
- behavior under partial process creation
- behavior under job setup failure

Attack the race:

```text
CreateProcess
    ↓
Job assignment
    ↓
ResumeThread
```

and verify there is no window in which a worker can run outside the intended containment policy.

---

# PHASE 3 — VM LIFECYCLE AUDIT

Model every lifecycle transition.

For example:

```text
NEW
↓
CREATING
↓
ADMITTED
↓
STARTING
↓
RUNNING
↓
HALTING
↓
COLLECTING
↓
VALIDATING
↓
CLEANUP
↓
COMPLETED
```

and all failure transitions.

Attack:

- creation failure
- partial initialization
- WHP failure
- memory allocation failure
- vCPU creation failure
- guest initialization failure
- start failure
- execution failure
- guest fault
- timeout
- worker crash
- supervisor crash
- cancellation
- cleanup failure

Look specifically for:

- states that cannot be reached;
- states that can be reached but never exited;
- double cleanup;
- missing cleanup;
- cleanup after partial initialization;
- state transitions occurring from multiple threads;
- stale state;
- impossible state combinations.

---

# PHASE 4 — WHP AUDIT

Deeply inspect every WHP call.

For each:

- input validation
- return-value handling
- error propagation
- state assumptions
- cleanup requirements
- failure-stage classification
- resource ownership

Audit:

- WHvCreatePartition
- property configuration
- setup
- processor creation
- register setup
- memory mapping
- execution
- exit handling
- unmapped memory
- partition cleanup
- vCPU cleanup

Check for:

- invalid guest memory access
- malformed guest state
- uninitialized registers
- incorrect RIP/RSP/RFLAGS
- unexpected exit reasons
- unsupported exit reasons
- infinite guest execution
- execution timeout
- stale mappings
- partial WHP setup

Do not assume a successful WHP call means the surrounding state is valid.

---

# PHASE 5 — GUEST MEMORY AUDIT

Attack:

- allocation boundaries
- alignment
- mapping length
- guest physical addresses
- host pointer arithmetic
- integer overflow
- size overflow
- zero-length allocations
- maximum allocations
- invalid mappings
- cleanup after mapping failure
- repeated VM creation/destruction

Check whether guest-visible addresses can ever escape the intended allocation.

Check whether malformed guest behavior can cause host memory corruption.

---

# PHASE 6 — VCPU AND EXECUTION AUDIT

Audit:

- register initialization
- register reads/writes
- execution loops
- exit handling
- halt handling
- unexpected exits
- timeout accounting
- iteration limits
- repeated exits
- pathological guest behavior

Attack:

```text
RUN → EXIT → RUN → EXIT → ...
```

with thousands/millions of iterations.

Verify:

- bounded execution;
- no runaway CPU;
- correct timeout;
- correct diagnostic stage;
- correct cleanup.

---

# PHASE 7 — IPC / PROTOCOL ATTACK

Treat worker IPC as hostile.

Attack:

- truncated messages
- malformed messages
- oversized messages
- invalid lengths
- invalid enum values
- invalid state transitions
- duplicate replies
- terminal reply before start
- terminal reply after terminal state
- contradictory fields
- false success
- false failure
- unknown failure stage
- unexpected EOF
- worker disconnect
- supervisor disconnect
- pipe closure during message transmission
- partial reads
- partial writes
- stalled reads
- stalled writes

Verify every message parser is:

- bounded;
- deterministic;
- state-aware;
- resistant to malformed input;
- incapable of triggering undefined behavior.

---

# PHASE 8 — SUCCESS-CLASSIFICATION ATTACK

This is release-critical.

Attempt to make a broken workload look successful.

Construct every plausible false-success combination.

Examples:

```text
success=true + wrong register
success=true + wrong output
success=true + wrong data word
success=true + wrong exit count
success=true + wrong halt reason
success=true + failure stage
success=true + workload mismatch
terminal success before start
successful terminal response after timeout
```

Verify that Atlas never reports success unless every configured acceptance condition is satisfied.

Add regression tests for every discovered weakness.

---

# PHASE 9 — CONCURRENCY AND RACE ATTACK

Assume races exist until disproven.

Audit:

- worker startup
- worker shutdown
- supervisor shutdown
- timeout thread
- IPC thread
- cleanup thread
- result collection
- job object closure
- process handle closure
- pipe closure
- state mutation

Try:

```text
start + kill
start + timeout
start + supervisor death
worker exit + timeout
worker exit + cleanup
worker failure + cleanup
supervisor death + worker exit
worker disconnect + supervisor cleanup
```

Run repeated stress loops.

Use:

- many iterations;
- randomized timing;
- process termination;
- injected delays;
- injected failures.

If a race is found:

1. reproduce;
2. minimize;
3. identify ownership/state bug;
4. fix;
5. add deterministic regression coverage;
6. rerun the stress scenario.

---

# PHASE 10 — MULTI-VM ISOLATION

Aggressively test:

```text
1 VM
2 VMs
4 VMs
8 VMs
```

and higher counts where the release contract permits.

Test:

- simultaneous startup
- simultaneous execution
- simultaneous teardown
- one VM failure
- multiple VM failure
- one worker death
- supervisor death
- timeout in one VM
- successful completion in another

Verify:

> Failure of one VM cannot corrupt, misreport, or terminate unrelated VMs.

Audit:

- process identity
- memory identity
- handles
- pipes
- logs
- results
- workload configuration
- cleanup.

---

# PHASE 11 — SUPERVISOR-DEATH / WORKER-DEATH DRILL

Perform destructive lifecycle testing.

## Scenario A

Supervisor dies unexpectedly.

Verify:

- workers terminate according to policy;
- no worker survives unexpectedly;
- no orphan process remains;
- Job Object semantics work;
- no stale resource survives.

## Scenario B

Worker dies unexpectedly.

Verify:

- supervisor detects it;
- correct failure stage;
- correct job state;
- cleanup;
- no false success;
- other workers remain correct.

## Scenario C

Worker is killed during:

- startup
- execution
- IPC
- result reporting
- cleanup

Verify each.

---

# PHASE 12 — RESOURCE LEAK AUDIT

Repeatedly create and destroy VMs.

Look for:

- process leaks
- handles
- jobs
- threads
- pipes
- memory
- WHP partitions
- WHP vCPUs
- mappings
- files
- sockets
- journals

Use before/after measurements where possible.

Do not accept:

> "The process exited, so cleanup is fine."

Prove resource convergence.

Run long repeated loops.

---

# PHASE 13 — LONG-RUN SOAK

This is the actual soak phase.

Do not perform one small smoke test and call it a soak.

Run repeated lifecycle workloads for as long as the environment permits.

Measure:

- iterations
- successes
- expected failures
- unexpected failures
- crashes
- hangs
- timeouts
- latency
- CPU
- memory
- process count
- handle count where measurable
- disk growth
- log growth
- journal growth
- orphan processes
- leaked resources

Use multiple workload patterns:

```text
successful workload
expected failure
worker failure
timeout
malformed IPC
supervisor termination
multi-VM
rapid create/destroy
```

If a formal 24-hour soak cannot be performed in the current environment:

DO NOT claim 24-hour qualification.

Instead:

- run the longest practical soak;
- report exact duration;
- report exact iterations;
- report limitations;
- identify the formal soak as NOT RUN if applicable.

---

# PHASE 14 — FUZZING

Fuzz every realistic boundary.

Prioritize:

- IPC messages
- configuration
- workload identifiers
- lengths
- serialized structures
- GitHub webhook payloads
- GitHub metadata
- Check reporting responses
- state transitions

Look for:

- crashes
- hangs
- infinite loops
- excessive memory
- invalid state
- false success
- resource leaks

If fuzz infrastructure exists, extend it.

If it does not exist, create targeted bounded fuzz/property tests where practical.

---

# PHASE 15 — SECURITY AUDIT

Perform an adversarial security review.

Look for:

- memory safety
- integer overflow
- path traversal
- command injection
- environment injection
- unsafe deserialization
- malformed IPC
- untrusted input reaching privileged operations
- secret leakage
- log injection
- denial of service
- unbounded allocations
- unbounded execution
- privilege assumptions
- process boundary violations
- handle inheritance problems
- Job Object escape possibilities

For every confirmed issue:

```text
ID
Severity
Impact
Attack condition
Reproduction
Root cause
Fix
Regression test
Residual risk
```

---

# PHASE 16 — GITHUB INTEGRATION AUDIT

Atlas now contains a development GitHub integration.

Audit it independently.

Inspect:

```text
integration/github
tests/integration
docs/integrations/*
```

Verify:

- GitHub App authentication
- JWT handling
- installation token handling
- webhook verification
- event validation
- delivery deduplication
- repository authorization
- commit SHA handling
- workload policy
- job state
- Check Run creation
- Check Run updates
- retry logic
- reporting failure
- diagnostic sanitization
- crash recovery

Attack:

- invalid signature
- replay
- duplicate event
- wrong repository
- wrong installation
- malformed event
- malicious metadata
- unknown workload
- GitHub API outage
- adapter crash
- Atlas crash
- worker crash
- reporting conflict

Do NOT provision real GitHub infrastructure without owner authorization.

Distinguish:

```text
LOCAL/MOCK VERIFIED
REAL GITHUB VERIFIED
ENVIRONMENTALLY BLOCKED
```

Never blur these categories.

---

# PHASE 17 — CI / BUILD MATRIX AUDIT

Inspect:

- CMake
- Release
- Debug
- warnings
- tests
- GitHub Actions
- Windows versions
- compiler versions
- architecture
- dependency versions

Check for:

- hidden test skips
- conditional compilation hiding failures
- tests that don't actually execute the relevant code
- flaky tests
- timing-dependent tests
- environment assumptions
- missing assertions
- tests that pass without testing anything meaningful

Audit CI for false confidence.

---

# PHASE 18 — TEST QUALITY AUDIT

For every important test ask:

> If I deliberately broke the implementation, would this test fail?

If not, the test is weak.

Look for:

- vacuous tests
- assertions that don't assert behavior
- mocks that are too permissive
- missing negative tests
- missing cleanup assertions
- missing concurrency coverage
- tests that don't inspect actual outputs
- tests that only check exit code

Strengthen tests where needed.

---

# PHASE 19 — DOCUMENTATION / IMPLEMENTATION DRIFT

Audit all documentation against actual source behavior.

Find:

- claims that aren't true;
- missing limitations;
- stale architecture;
- stale test counts;
- stale release status;
- incorrect commands;
- broken links;
- undocumented security assumptions;
- undocumented failure modes;
- incomplete operator procedures.

Fix documentation that is demonstrably wrong or incomplete.

Do not inflate claims.

---

# PHASE 20 — RELEASE-CONTRACT AUDIT

Treat:

`docs/release-contract.md`

as authoritative.

Map every release requirement to evidence.

Create/update a matrix:

| Requirement | Evidence | Status |
|---|---|---|
| Scope | ... | PASS/FAIL |
| Workloads | ... | ... |
| Windows matrix | ... | ... |
| CPU matrix | ... | ... |
| WHP | ... | ... |
| Isolation | ... | ... |
| Cleanup | ... | ... |
| Fault handling | ... | ... |
| Performance | ... | ... |
| Soak | ... | ... |
| CI | ... | ... |
| Recovery | ... | ... |
| Rollback | ... | ... |
| Security | ... | ... |

Never convert missing evidence into PASS.

---

# PHASE 21 — FIX EVERYTHING THAT IS ACTUALLY BROKEN

For every confirmed defect:

1. Record it.
2. Reproduce it.
3. Identify root cause.
4. Implement minimal correct fix.
5. Add regression test.
6. Run focused tests.
7. Run affected subsystem tests.
8. Run full relevant suite.
9. Re-run adversarial scenario.
10. Record evidence.

Prioritize:

### P0 — catastrophic

- host escape
- memory corruption
- isolation failure
- false success
- arbitrary host execution
- unrecoverable lifecycle corruption

### P1 — release blocking

- worker/supervisor isolation failure
- deterministic crash
- resource leak
- incorrect cleanup
- incorrect failure classification
- security boundary failure
- data corruption

### P2 — significant

- reliability defect
- race
- incomplete recovery
- broken diagnostics
- missing test coverage

### P3 — quality

- documentation
- tooling
- minor maintainability
- non-critical UX

Do not spend hours polishing P3 issues while P0/P1 issues remain.

---

# PHASE 22 — REATTACK EVERY FIX

This is mandatory.

After fixing an issue:

> Try to break the fix.

Do not merely rerun the original test.

Construct variants.

If the original bug involved:

```text
worker dies during startup
```

also test:

```text
worker dies immediately after admission
worker dies during IPC
worker dies during cleanup
worker dies concurrently with timeout
worker dies while supervisor is shutting down
```

The goal is not merely regression prevention.

The goal is **boundary validation**.

---

# PHASE 23 — SECOND-PASS AUDIT

After all fixes:

Pretend you are a hostile independent reviewer who has never seen the code.

Re-read:

- architecture
- source
- tests
- release contract
- risk register
- recovery runbook
- integration docs

Ask:

> What could still be wrong?

> What evidence is suspiciously weak?

> What claim is stronger than the evidence?

> What test is missing?

> What failure mode has never been exercised?

> What happens during a crash at exactly the worst possible moment?

Then perform another targeted attack pass.

---

# PHASE 24 — CLEAN-TREE / ARTIFACT AUDIT

Before finishing:

Check:

- git status
- staged files
- unstaged files
- untracked files
- ignored suspicious files
- generated artifacts
- credentials
- secrets
- dumps
- logs
- temporary files
- agent artifacts
- test leftovers

Do NOT clean or delete automatically.

Report anything suspicious.

Do not commit or push.

---

# PHASE 25 — FINAL QUALIFICATION

Run the strongest available complete validation suite after all fixes.

At minimum, where applicable:

```text
Release build
Full Release CTest
unit tests
integration tests
wire tests
worker tests
worker launch tests
fault tests
policy tests
multi-VM tests
GitHub integration tests
documentation link validation
static analysis
sanitizers
fuzz/property tests
soak tests
```

If a test cannot run:

record exactly why.

Use:

```text
PASS
FAIL
NOT RUN
PARTIALLY DEMONSTRATED
ENVIRONMENTALLY BLOCKED
REQUIRES HUMAN ACCEPTANCE
```

Never silently omit an important test.

---

# PHASE 26 — FINAL RELEASE DECISION

Do NOT simply say:

> "Everything looks good."

Give an evidence-based verdict.

Possible verdicts:

```text
RELEASE READY

RELEASE READY WITH EXPLICIT LIMITATIONS

CONDITIONAL — OWNER ACCEPTANCE REQUIRED

NO-GO
```

The verdict must distinguish:

### Engineering correctness

from

### Qualification evidence

from

### Owner-controlled external actions

from

### Unexecuted environmental gates

---

# 27 — FINAL REPORT FORMAT

Return exactly this structure:

# ATLAS FULL-SYSTEM SOAK & ADVERSARIAL AUDIT

## 1. Executive Summary

What was attacked.

What broke.

What was fixed.

What remains.

## 2. Repository State

HEAD:
Branch:
Working tree:
Pre-existing modifications:
Audit modifications:

## 3. System Areas Audited

List every area.

## 4. Bugs Found

Table:

| ID | Severity | Area | Reproduced? | Fixed? | Regression Test | Status |
|---|---|---|---|---|---|---|

## 5. Security Findings

## 6. Concurrency / Race Findings

## 7. Lifecycle Findings

## 8. Resource Leak Findings

## 9. WHP Findings

## 10. IPC Findings

## 11. Multi-VM Findings

## 12. Supervisor/Worker Failure Findings

## 13. GitHub Integration Findings

## 14. Test Results

For each:

```text
Test:
Result:
Duration:
Iterations:
Evidence:
```

## 15. Soak Results

Include:

```text
Duration:
Iterations:
Successes:
Expected failures:
Unexpected failures:
Crashes:
Timeouts:
Leaks:
Orphans:
Memory trend:
CPU trend:
Disk/log growth:
```

## 16. Fuzz Results

## 17. Documentation Findings

## 18. Release Contract Matrix

## 19. Remaining Risks

## 20. Environmentally Blocked Tests

## 21. Human Decisions Required

## 22. Files Changed

## 23. Final Qualification Verdict

One of:

```text
RELEASE READY
RELEASE READY WITH EXPLICIT LIMITATIONS
CONDITIONAL — OWNER ACCEPTANCE REQUIRED
NO-GO
```

## 24. Why

Provide evidence.

---

# ABSOLUTE RULES

1. Do not fake evidence.
2. Do not claim a soak duration that was not actually run.
3. Do not call mocks real GitHub validation.
4. Do not hide failures.
5. Do not weaken tests to make them pass.
6. Do not delete failing tests.
7. Do not disable warnings merely to achieve a clean build.
8. Do not suppress sanitizer findings without justification.
9. Do not modify release gates merely because they are inconvenient.
10. Do not silently redefine success.
11. Do not claim security from the absence of observed failures.
12. Do not stop after the first successful test.
13. Reattack every fix.
14. Prefer deterministic reproduction over speculation.
15. Preserve existing owner work.
16. Do not commit or push.
17. Do not perform external GitHub actions without authorization.
18. Do not turn Atlas into a general-purpose Actions runner.
19. Do not change Atlas's architectural scope without explicit owner approval.
20. The final report must be honest even if the answer is NO-GO.

---

# DEFINITION OF DONE

This task is NOT complete merely because:

- tests pass;
- the build passes;
- no obvious bugs were found;
- the soak ran once;
- documentation looks good.

It is complete only when:

```text
system model established
        ↓
release contract mapped
        ↓
attack surface audited
        ↓
failure modes exercised
        ↓
bugs reproduced
        ↓
fixes implemented
        ↓
regression tests added
        ↓
fixes reattacked
        ↓
long-run soak performed
        ↓
resource behavior measured
        ↓
security audited
        ↓
documentation reconciled
        ↓
full validation rerun
        ↓
remaining limitations explicitly documented
        ↓
evidence-based release verdict
```

Start now.

First inspect the repository and establish the baseline.

Do not begin by changing code.

Do not assume previous audits were correct.

Do not assume previous fixes are complete.

**Try to break Atlas.**
**If you break it, fix it.**
**Then try to break the fix.**
**Repeat until the remaining failures are genuinely outside the current environment or require an explicit owner decision.**
