# GitHub Actions custom action — evaluation

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-program-and-actions.md#2-actions-integration-models). Preserved here as historical record.

**Status.** Evaluated. The design below is **specified** in writing
only; no action is implemented, no action is published, and no workflow in this
repository uses one. The conclusion is that the action is **not required** by the
implemented design and **not supported** by this repository today.

**Question.** Should Atlas also ship a GitHub Actions custom action, so that a
workflow can call the Atlas virtualization check as a step?

The current App observes `check_suite.requested` for in-repository commits only.
It does not cover fork pull requests, and its fixed guest does not test commit
contents. The hypothetical action below would consume that limited result; it
would not add source-code validation or fork coverage.

**Short answer.** The implemented integration already reports its result as a
GitHub Check Run, and a Check Run is what branch protection and required
status checks consume. An action that reads that Check Run back and turns it
into a step failure adds a workflow dependency, a runner-side credential and a
second place for the result to be wrong, in exchange for a line in the job log.
It is worth having only if a consumer wants the result *inside* an Actions job
rather than only in the pull request.

## 1. What the action would have to do

The Atlas service holds the App credential and produces the Check Run. A
workflow step cannot reach that service the way the service reaches Atlas: the
service is on the operator's host, the runner is somewhere else, and the
service has no runner-reachable job-submission API. Its loopback listener
accepts GitHub webhooks through a separately managed HTTPS ingress.

That leaves two shapes for an action.

### Shape 1: the action reads the Check Run back (read-only)

```yaml
- name: Atlas virtualization check
  uses: atlas/check-virtualization@v1
  with:
    check-name: Atlas Virtualization Check
```

The action would use the workflow's `GITHUB_TOKEN` to read the check runs for
`github.event.pull_request.head.sha`, find the one whose name matches, wait
for it to reach a terminal conclusion, and fail the step if that conclusion is
not `success`.

This shape needs no network path to the Atlas host and no Atlas credential. It
reads a result that the service has already published.

**Properties**

| Property | Value |
|---|---|
| Atlas credential in the runner | None |
| Network path to the Atlas host | None |
| Runner credential | `GITHUB_TOKEN` with `checks: read` |
| Trust in the result | The result comes from GitHub's own API, not from the runner |
| Latency cost | The action waits for the check to finish, which may exceed the job's timeout |
| Failure mode of the action | A slow or missing check run fails the step, even when the workload passed |

### Shape 2: the action asks the Atlas service to run (request/response)

```yaml
- name: Atlas virtualization check
  uses: atlas/check-virtualization@v1
  env:
    ATLAS_SERVICE_URL: ${{ secrets.ATLAS_SERVICE_URL }}
    ATLAS_SERVICE_TOKEN: ${{ secrets.ATLAS_SERVICE_TOKEN }}
```

The action would call an HTTP endpoint on the Atlas service to request a run
and wait for the result.

**This shape is rejected.** It requires a runner-reachable job-submission
endpoint beyond the bounded webhook receiver: the service would become
reachable from every runner that can reach the host, and the runner is the
least trusted machine in the whole arrangement. The request would also have to
carry a credential, and GitHub's own guidance is that a value used to derive
another credential must itself be registered as a secret so that it is redacted
from logs.

The GitHub App + Checks model already provides asynchronous submission and
reporting through signed webhooks and GitHub's API, without a runner-side
Atlas credential or a runner-reachable Atlas endpoint.

## 2. Requirements an action would have to satisfy

These are GitHub's documented requirements for an action, not opinions.

**Pin the dependency.** GitHub's secure-use reference states that pinning an
action to a full-length commit SHA "helps mitigate the risk of a bad actor
adding a backdoor to the action's repository", and that a tag is only safe if
you trust the creator, because a tag can be moved. GitHub now also offers
workflow dependency lockfiles, which it describes as "the strongest protection
available, and supersedes SHA pinning for repositories that adopt it". Note the
corresponding limitation: Dependabot does not support auto-update for actions
pinned to a SHA, so a SHA-pinned action needs a deliberate update.

**Do not build a shell command out of event data.** GitHub's guidance for
script injection is to pass the context value as an *argument* to a JavaScript
action rather than interpolate it into a script, or to move it into an
environment variable first. An action that runs `pwsh -c "... ${{ github.event.pull_request.head.sha }} ..."` would reintroduce the injection class that the Check Run design avoids entirely: the commit SHA in the implemented design never reaches a shell.

**Least privilege.** The `GITHUB_TOKEN` handed to the step should have
`checks: read` and nothing else. GitHub's guidance is to grant the minimum
required permissions and to default the token to read access only.

**Do not trust the trigger.** `pull_request_target` and `workflow_run` are
privileged and expose the repository to compromise when they check out
untrusted content. A workflow that wants the Atlas check should use the
`pull_request` trigger.

**Pin and audit.** GitHub's reference is explicit that the source of an action
must be audited, and that a compromised action can read every secret in the
repository and use the `GITHUB_TOKEN` to write to it.

## 3. What the action would cost

| Cost | Detail |
|---|---|
| A second consumer of the result | Two things can now be wrong: the Check Run and the step |
| A repository dependency | Every consumer repository takes a dependency on the action, pinned and updated |
| A runner-side secret | Shape 1 needs `checks: read` on the workflow token; shape 2 needs a real credential |
| A timeout interaction | The action must wait for the check to finish, which is not bounded by the action's own logic |
| A support surface | A consumer whose step fails must be told whether the workload failed or the action did |
| No new capability | The result is already in the pull request, and branch protection already consumes it |

## 4. Comparison with the implemented design

| Property | Implemented design | Action, shape 1 | Action, shape 2 |
|---|---|---|---|
| Result reaches the pull request | Yes, as a Check Run | Yes, unchanged | Yes, unchanged |
| Branch protection consumes it | Yes | Yes | Yes |
| Atlas credential leaves the operator's host | No | No | Yes |
| Runner-reachable Atlas job API | No | No | Yes |
| Untrusted code runs on the Atlas host | No | No | No |
| Extra dependency for a consumer | None | The action | The action plus a secret |
| Extra failure surface | None | The step | The step plus the request |

## 5. Conclusion

- **Not required.** The Check Run is already the result, and it is already
  consumable by branch protection.
- **Not implemented.** No action exists in this repository.
- **Not supported.** This repository publishes no action, no marketplace
  listing and no workflow that uses one.
- **Specified.** The shape-1 design above is specific enough to implement if a
  consumer asks for it, and it would be a small JavaScript action that reads
  the Check Run through the API. It would still be pinned by its consumers, and
  it would add no security property to the integration.

The [runner analysis](github-actions-runner-analysis.md) covers the larger
question of whether Atlas should run workflow code at all. The answer there is
no, and it is the reason this document's conclusion is negative rather than
merely cautious.
