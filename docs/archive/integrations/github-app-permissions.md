# GitHub App permissions for the Atlas pilot

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github.md#5-github-app-permissions-and-events). Preserved here as historical record.

The selected event is `check_suite.requested`. GitHub automatically subscribes Apps with Checks write to `check_suite`; [GitHub's Checks guide](https://docs.github.com/en/rest/guides/using-the-rest-api-to-interact-with-checks) describes this flow. The handler ignores other suite actions. [App permission guidance](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app) and [webhook event requirements](https://docs.github.com/en/webhooks/webhook-events-and-payloads#check_suite) are authoritative.

| Permission | Why and exact operation | Level | Removable? | Security impact |
|---|---|---|---|---|
| Metadata | `GET /repos/{owner}/{repo}` with an installation token to compare GitHub's current immutable repository ID and full name with the signed delivery; GitHub grants this permission to every App | Read, automatic | No | Exposes basic repository metadata |
| Checks | Receive `check_suite`; `GET /repos/{owner}/{repo}/commits/{sha}/check-runs` to recover a prior run; `POST /repos/{owner}/{repo}/check-runs`, `PATCH /repos/{owner}/{repo}/check-runs/{id}`, and read a Check Run by ID | Read and write | No, not for this design | Can publish check conclusions on installed repositories |

The App-level `GET /repos/{owner}/{repo}/installation` uses an App JWT. It does not require Contents or Pull requests permissions. The repository metadata and Checks operations use an installation access token. See [repository metadata](https://docs.github.com/en/rest/repos/repos?apiVersion=2022-11-28#get-a-repository), [GitHub's installation endpoint](https://docs.github.com/en/rest/apps/apps?apiVersion=2022-11-28#get-a-repository-installation-for-the-authenticated-app) and the [Check Runs reference](https://docs.github.com/en/rest/checks/runs?apiVersion=2022-11-28).

Do not request Contents, Pull requests, Administration, Actions write, Secrets or organization permissions for this pilot. Direct `push` subscription would require Contents read; direct `pull_request` subscription would require Pull requests read. The current code accepts neither. Permission changes need a new review and installation-owner approval. A private pilot App's configured permission set was inspected: Metadata read and Checks write, with only the `check_suite` event. No public App is registered.
