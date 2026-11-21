# Security policy

Atlas is a research prototype, not a deployed service. This policy says what to
report, how to report it, and what the project can realistically do about it. It
is deliberately short: the interesting security content lives in
[docs/security-model.md](docs/security-model.md), which documents the trust
boundaries, the protections the code actually implements, the assumptions it
relies on, and the residual risks. Atlas's intended GitHub App product direction
uses the separate integration in `integration/github/`; its trust model,
credentials, webhook listener and residual risks are assessed in
[docs/integrations/github-security.md](docs/integrations/github-security.md).
That assessment does not qualify it for public deployment.

## Supported versions

| Version | Supported |
|---|---|
| `main` (current source) | Yes — issues are triaged against the current tree |
| Release candidates under `docs/results/` | No — they are frozen, dated evidence records; a defect there is a defect in `main` too |

There is no released version. Atlas has never been released or deployed; the
restricted-release decision is NO-GO ([decision record](docs/results/day-7-t11-release-decision.md)).

## How to report a vulnerability

**Use GitHub's private vulnerability reporting.** In this repository, open the
**Security** tab, choose **Report a vulnerability**, and describe the issue.
That channel is private to the repository and reaches the maintainer without
exposing the report publicly.

> **Known limitation of this policy.** This repository does not publish a
> security contact e-mail address, because the project owner has not designated
> one. GitHub's private advisory channel is therefore the only reporting route
> documented here. Adding a monitored e-mail alias is an open owner action
> (tracked in the [task ledger](tasks/todo.md)); when one exists, it should be
> recorded in this section.

Please do **not** open a public issue for a vulnerability, and do not include
exploit details in a public issue or a pull request. If you cannot use the
private channel, say so in a brief public issue that contains no technical
detail, and the maintainer will arrange a private route.

### What to include

- the Atlas commit SHA or executable SHA-256 you tested;
- the host configuration (Windows build, CPU, WHP availability) — see
  [docs/results/toolchain.json](docs/results/toolchain.json) for the format;
- the exact steps or input needed to reproduce;
- the observed behaviour, and the behaviour you believe is correct;
- the impact you believe is achievable.

Do not include third-party data, credentials or personal data in a report. Use
synthetic inputs only.

## What is in scope

- Guest code escaping the intended memory or device model — for example
  reaching a GPA that should be unmapped, or executing from a non-executable page.
- A worker or a supervisor reply being accepted as a **successful** guest result
  when the guest actually failed (a false-success path).
- Host memory disclosure, handle leakage or a cleanup path that leaves WHP
  resources or worker processes behind.
- A supervisor–worker protocol violation that the supervisor fails to detect.
- Anything that lets a worker outlive the supervisor when it should have been
  terminated by its job.
- The GitHub App product integration's webhook validation, fixed-workload
  policy, local adapter pipe or Check Run reporting, within the limits recorded
  in [the GitHub security assessment](docs/integrations/github-security.md).

## What is out of scope

- Attacks that require administrator or SYSTEM rights on the host. The operator
  and every worker run with the same Windows account; there is no privilege
  separation to defeat.
- Defects in Windows, the Windows hypervisor or WHP. Atlas relies on the
  platform for address translation, vCPU confinement and process termination
  and makes no claim about it.
- Denial of service against the whole host, or resource exhaustion by an
  operator who already has the machine.
- The `loop`, `io-*` and other fault fixtures behaving as fault fixtures. They
  are *designed* to fail; see [docs/guest-execution.md](docs/guest-execution.md).
- Findings that require a non-approved guest image or a guest loader. There is
  no guest loader; arbitrary guest code cannot be run.

## What to expect

Atlas is maintained by one person as a prototype, so expectations should be
modest and honest:

- A report is acknowledged, triaged and either fixed with a regression test or
  explicitly declined with a reason.
- Genuine findings are recorded in the
  [project debugging audit](docs/results/project-debug-audit.md) and in
  [docs/security-model.md](docs/security-model.md), with the fix, the
  regression test and the verification result.
- The project makes **no** service-level commitment, no embargo and no
  coordinated-disclosure timeline. If that matters to you, treat Atlas as
  unsuitable for exposure to untrusted users.

## Reporting something that is not a vulnerability

If a behaviour is surprising but is documented intended behaviour, it is
probably not a vulnerability. Check [docs/limitations.md](docs/limitations.md)
and [docs/security-model.md](docs/security-model.md) first, then open a normal
issue. Documentation defects belong in a normal issue against the affected
document; the [contributing.md](contributing.md) guide covers how to report
them.
