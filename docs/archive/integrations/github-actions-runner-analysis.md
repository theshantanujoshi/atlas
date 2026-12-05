# GitHub Actions runner models — feasibility analysis

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-program-and-actions.md#2-actions-integration-models). Preserved here as historical record.

**Status.** Analysed. Models A and B are **not supported** by this repository.
Model C is tested locally against a mock GitHub API and in a private
real-GitHub pilot; public deployment is not qualified. Nothing here is a plan
to build a runner.

**Separate repository CI boundary.** The existing
`.github/workflows/windows-release.yml` does use a persistent self-hosted WHP
runner for real-hardware release tests. Its same-repository pull-request gate
limits which PRs schedule the job but does not make checked-out PR code trusted.
That job builds source and runs test scripts from the checkout as normal host
code. Keep the runner isolated from the GitHub App's service account, key,
journal and production artifacts; restrict runner group/repository access and
who may submit or approve same-repository PRs and workflow changes. These
controls are outside this repository and have not been verified here. The
owner must decide whether to use an ephemeral/reimaged runner or a protected
approval boundary before treating this workflow as safe for less-trusted
contributors. This is a trust exposure, not a demonstrated compromise.

**Question.** If Atlas is to be reachable from GitHub, which of these three
arrangements should it use?

- **Model A — a custom action.** The Atlas check runs as a step in a workflow
  on a runner that GitHub or the repository owner operates.
- **Model B — an Actions runner backend.** The Atlas host registers itself as a
  GitHub Actions self-hosted runner and executes workflow jobs.
- **Model C — a GitHub App with Checks.** A GitHub App receives suite events and
  reports results as Check Runs. No workflow code runs on the Atlas host.

The analysis is driven by one question that GitHub itself has answered in its
own documentation, and by one property that Atlas cannot give up.

## 1. The constraint GitHub states

GitHub's secure-use reference says this about hosted and self-hosted runners:

> **GitHub-hosted** runners execute code within ephemeral and clean isolated
> virtual machines, meaning there is no way to persistently compromise this
> environment, or otherwise gain access to more information than was placed in
> this environment during the bootstrap process.
>
> **Self-hosted** runners for GitHub do not have guarantees around running in
> ephemeral clean virtual machines, and can be persistently compromised by
> untrusted code in a workflow.

And its conclusion:

> self-hosted runners should almost **never** be used for public repositories on
> GitHub, because any user can open pull requests against the repository and
> compromise the environment.

GitHub also records the limits of the common mitigation of destroying a
runner after each job:

> there is no way to guarantee that a self-hosted runner only runs one job.
> Some jobs will use secrets as command-line arguments which can be seen by
> another job running on the same runner.

Just-in-time runners are GitHub's own answer to the persistence problem: they
"perform at most one job before being automatically removed". They do not
remove the fact that untrusted workflow code runs, with the workflow's
credentials, on the machine that holds the runner.

**Sources.** GitHub, *Secure use reference* —
<https://docs.github.com/en/actions/how-tos/security-for-github-actions/security-guides/security-hardening-for-github-actions>
(accessed 2026-11-12). See also *Self-hosted runners reference*, *Ephemeral
runners for autoscaling*, and *REST API endpoints for self-hosted runners*.

## 2. The constraint Atlas has

Atlas is a hypervisor prototype whose whole purpose is to run constrained
guests and to keep them from the host. Its release contract scopes it to a
small set of approved workloads on approved hosts, with the operator as the
only party who decides what runs.

A GitHub Actions runner is the opposite of that. The runner's contract is to
execute *whatever the workflow says*, on behalf of *whoever opened the pull
request*, with the repository's secrets. On a public repository that is any
anonymous user on the internet.

Putting the two together would mean that the machine which can create and
control a WHP partition is also the machine that executes arbitrary workflow
code. A compromise of that machine is not a compromised check run; it is a
compromised hypervisor host.

## 3. The three models

### Model A — a custom action

The workflow, on a runner, invokes an action that requests or reads an Atlas
result.

**What Atlas would have to give up.** Nothing, if the action only reads the
Check Run back. The runner never reaches the Atlas host.

**What it does not give.** A result that is only in the pull request is already
the result that branch protection consumes. The action's added value is a line
in the job log. The cost is a repository dependency that consumers must pin
and update, and a second place for the result to be wrong.

**Verdict: not supported, and not needed.** See
[the action evaluation](github-actions.md). This is the only one of the three
models that does not require Atlas to run untrusted code, and it is the weakest
one.

### Model B — an Actions runner backend

The Atlas host registers as a self-hosted runner. Workflow jobs run on it.

**What Atlas would have to give up.**

1. **The host's isolation story.** Untrusted workflow code would run as a
   normal user process on the machine that owns the WHP partition. GitHub
   documents that a self-hosted runner "can be persistently compromised by
   untrusted code in a workflow".
2. **The release contract's operator model.** The contract scopes Atlas to
   operator-approved workloads on approved hosts. A runner's workload set is
   determined by the repository's workflow files, which a contributor can
   change.
3. **The repository's own secrets.** The runner would hold the repository's
   secrets and a `GITHUB_TOKEN`, on the same host that holds the Atlas
   supervisor and the release artefacts.
4. **The whole point of the isolation.** Atlas exists to run a *bounded* guest
   on behalf of an operator. A runner inverts that: it runs an *unbounded*
   guest on behalf of a contributor.

**Mitigations that were considered and why they are not enough.**

| Mitigation | Why it is not enough |
|---|---|
| Ephemeral, just-in-time runners | GitHub's own mitigation: one job per runner, then removal. The untrusted job still runs on the host, with the job's credentials, while it runs |
| Destroying the host after each job | GitHub documents that a runner cannot be guaranteed to run only one job, and that a later job can observe an earlier job's command-line secrets |
| Runner groups and repository scoping | Reduces *which* repositories reach a runner. It does not change *what* a job may do once it is on the host |
| A separate, disposable host | Converts the problem into a fleet to operate and a host that still runs untrusted code. It does not run the guest in the hypervisor either |
| Running only on private repositories | Reduces the population of attackers, and GitHub still warns to "be cautious when using self-hosted runners on private or internal repositories", because anyone who can open a pull request can compromise the runner |

**Verdict: not supported.** This model is excluded by GitHub's own guidance for
public repositories, and it would contradict the release contract's operator
model even on a private one. It is not planned, and this repository does not
contain a runner, a runner registration script or a runner configuration.

### Model C — a GitHub App with Checks

A GitHub App receives `check_suite.requested` deliveries. The service
validates them, resolves a workload identifier against a fixed policy table,
executes that workload through the Atlas supervisor, and reports the result as
a Check Run.

The GitHub App path runs no workflow code on its Atlas execution host. The
separate repository CI workflow above has a different trust boundary. The
event triggers one fixed workload; it
does not choose the payload. The built-in workload does not test commit files,
and the suite event does not cover fork pull requests.

**What it costs.** The service needs a webhook endpoint with TLS termination
in front of it, a GitHub App to register, and an operator to run two
processes.

**Verdict: implemented, locally tested, and exercised in a private real-GitHub
pilot; public deployment is not qualified.** This is the model in
[the architecture document](../../integrations/github.md).

## 4. Capability matrix

| Capability | Model A: custom action | Model B: runner backend | Model C: direct runner |
|---|---|---|---|
| Untrusted code runs on the Atlas host | No | **Yes** | No |
| Atlas executes a host command from GitHub input | No | **Yes, by design** | No |
| A GitHub event can choose anything but a workload ID | No | **Yes** | No |
| Result appears on the pull request | Yes | Yes | In-repository commits only; fork coverage unverified |
| Branch protection consumes the result | Yes | Yes | Mechanically possible, but this check does not test commit code |
| Result appears in the Actions job log | **Yes** | Yes | No |
| Repository secrets reach the Atlas host | No | **Yes** | No |
| Atlas credential reaches the runner | No | No | No |
| Network listener on the Atlas host | No | Yes (the runner's listener) | Only the webhook endpoint, behind TLS termination |
| Survives a compromised runner | n/a | **No** | Yes: nothing on the host is shared with a runner |
| Matches GitHub's guidance on self-hosted runners | n/a | **No** | Yes: there is no self-hosted runner |
| Matches the Atlas release contract's operator model | Yes | **No** | Yes |
| Additional dependency for a consuming repository | The action | The runner | None |
| Implemented in this repository | No | No | **Yes** |
| Tested in this repository | No | No | **Yes**, against a local GitHub API mock and in a private real-GitHub pilot |

## Runner requirement assessment

| Capability | Actions runner needs it | Atlas supports it | Work required | Security concern |
|---|---|---|---|---|
| Runner registration and lifecycle | Yes | No | Registration, credentials, ephemeral teardown | Persistent compromise |
| Job dispatch and concurrency | Yes | No | Implement Actions runner protocol or operate the official runner | Cross-job contamination |
| Workspace and checkout | Yes | No | Host filesystem and Git client | Untrusted repository files |
| Arbitrary workflow commands | Yes | No | Shell, processes and tool execution | Critical host execution |
| Logs and artifacts | Yes | No | Upload protocols and retention | Secret leakage |
| Environment and secrets | Yes | No | Secure injection and cleanup | Critical credential exposure |
| Networking and tool installation | Common | No | Network policy, package/tool management | Untrusted downloads |
| Cancellation, retries and cleanup | Yes | Partial Atlas VM lifecycle only | Actions-specific lifecycle | Orphan jobs and persistence |
| Isolation | Critical | Only fixed WHP guests | A separate disposable runner host and review | Host compromise |

**RECOMMENDATION: DO NOT IMPLEMENT GENERAL-PURPOSE RUNNER.** The [Atlas release
contract](../../) excludes arbitrary guest code and untrusted
operators; GitHub's [secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)
warns that self-hosted runners can be persistently compromised by untrusted
workflow code.

## 5. The decision

**Model C is the model.** It is the only one of the three that keeps untrusted
code off the Atlas host, keeps the repository's secrets off the Atlas host, and
lets the operator remain the only party who decides what runs.

Model A remains a reasonable *optional convenience* for a consumer that wants
the result in the job log, and it does not weaken anything, because it only
reads a result that Model C has already published.

Model B is excluded. It is excluded by GitHub's documented guidance for
public repositories, it is excluded by the release contract's operator model,
and it is excluded by the purpose of the project. If a future version of Atlas
were to offer an Actions runner backend, that would be a different project with
a different contract, and it would not be this one.
