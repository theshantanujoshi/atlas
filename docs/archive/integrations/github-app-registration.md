# Public GitHub App registration packet

> **Status note (archived 2026-11-23):** Consolidated into [the active GitHub integration guide](../../integrations/github-deployment.md#public-github-app-registration-worksheet). Preserved here as historical record.

Assessment date: 2026-11-14. **Status: not registered. Owner action required.**
The private pilot App is described in the [App guide](github-app.md) and the
[readiness checklist](github-developer-program-readiness.md). This page is the
worksheet for a public registration; it does not register anything.

GitHub owns the registration UI and its fields. The [registration guide](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app),
[permission guide](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app)
and [public/private guide](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/making-a-github-app-public-or-private)
are authoritative. If the UI differs, follow GitHub.

## Preconditions

| Precondition | Why |
|---|---|
| A public HTTPS webhook endpoint exists | GitHub must reach `https://<host>/webhook`; the receiver itself is loopback-only |
| The endpoint has a trusted certificate and SSL verification is on | Webhook payloads and Check Run results cross the public internet |
| A public homepage or landing page exists | The registration form asks for a homepage URL; a public page is expected for a public App's install page and support |
| A public support contact and privacy statement exist | Users need a way to ask for help and understand what the App receives |
| The support address is held for the registration form | It is intentionally not written into this repository |
| A webhook secret and pipe secret are generated and stored outside the repository | The service reads them from named environment variables |
| A private key storage location and ACL are prepared | The key authenticates every App-level API call |
| The [deployment runbook](../../integrations/github-deployment.md) checks pass | Registration should not be the first test of the ingress |

The current development tree acknowledges a signed `ping` with `202` and creates
no work. That makes a newly created or updated webhook show a successful
delivery. The private pilot predates this case; it is covered by the unit suite.

## Registration fields

| Field | Value to enter | Notes |
|---|---|---|
| GitHub App name | Owner chooses a unique name, at most 34 characters | Names are globally unique; choose the public product name, not a temporary label |
| Description | Runs a fixed Atlas WHP guest check on a requested check suite and reports the result | Do not claim code building, testing or a general runner |
| Homepage URL | `https://<public-host>/` | Must be publicly reachable for a public App |
| Callback URL | Leave blank | The App does not act on behalf of a user or request user tokens |
| Request user authorization during installation | Off | No OAuth user flow is implemented |
| Enable Device Flow | Off | Not used |
| Setup URL | Blank, or a public page that explains installation | No post-install automation exists |
| Redirect on update | Off | No setup redirect is implemented |
| Webhook | Active | The integration is webhook-driven |
| Webhook URL | `https://<public-host>/webhook` | The service accepts only `POST /webhook` at the proxy |
| Webhook secret | Generate at least 32 random bytes; store outside the repository | Set the variable named by `webhook.secret_env` |
| SSL verification | Enabled | Do not disable it to work around a certificate problem |
| Repository permission: Metadata | Read-only | Automatic for every App; used for the repository identity check |
| Repository permission: Checks | Read and write | Creates, reads and completes Check Runs; automatically subscribes to `check_suite` |
| Other permissions | No access | No Contents, Pull requests, Actions, Administration, Secrets or organization permissions |
| Subscribe to events | `check_suite`; optionally `installation` and `installation_repositories` | `check_suite` is automatic with Checks write; the installation events are acknowledged but create no work |
| Where can this App be installed? | **Any account** for a public App; **Only on this account** for a private pilot | Public visibility exposes the install page to every GitHub account |

Do not request a permission because it seems useful later. A permission change
requires a new security review and installation-owner approval.

## Registration order

1. Deploy and verify the ingress using the [deployment runbook](../../integrations/github-deployment.md).
2. Register the App with the fields above.
3. Record the App ID and the public slug. Do not record the private key in any
   document.
4. Generate a private key, move it to the prepared location, and restrict its
   ACL to the service account.
5. Set the App ID, key path, webhook secret and pipe secret in the environment
   the service account reads. Do not put secrets on a command line.
6. Install the App on one test repository.
7. Confirm the `installation` and `ping` deliveries return `202`, then request a
   check suite and confirm the Check Run lifecycle.
8. Only after those checks pass, decide whether to switch the App from private
   to public. The App's visibility is a setting; the code and permissions do not
   change.

## Credential and secret handling

| Item | Handling |
|---|---|
| App private key | Generate in GitHub, download once, store outside the repository, ACL to the service account. Never paste it into chat, logs or an issue |
| Webhook secret | Generate randomly, store in the secret store, set the configured environment variable. Rotate with the three-step procedure in the [operations guide](../../integrations/github.md#10-configuration-and-operations) |
| Pipe secret | Generate independently of the webhook secret; it guards the local service-to-adapter pipe |
| Installation token | Minted by the service and cached in process memory; never persisted |
| App ID / installation ID | Identifiers, not credentials. Record them in sanitized evidence; do not treat them as secrets |

## Post-registration evidence

Record, in a dated sanitized note:

- App name, slug, visibility and owner;
- App ID and installation ID;
- permission set and subscribed events as configured;
- the public webhook host (not the secret);
- timestamps and delivery IDs for the `ping`, `installation` and one
  `check_suite.requested` delivery;
- the Check Run name, conclusion and timestamp;
- confirmation that no key or secret appears in the journal or logs.

Do not record the private key, webhook secret, pipe secret, installation token
or full webhook bodies containing repository content.

## Rollback

1. Suspend the installation and, if the App was public, make it private.
2. Stop the service so no further deliveries are processed.
3. Remove the webhook URL or deactivate the webhook.
4. Delete the App's private keys in GitHub.
5. Revoke the webhook and pipe secrets from the environment and secret store.
6. Remove the installation from the test repository if it is no longer needed.

Deleting the App registration removes its credentials; it does not delete
previously published Check Runs.

## Claims not established by registration

A public App is not a Marketplace listing, a Developer Program acceptance, a
production service, a code-quality gate or a general-purpose runner. Registering
the App does not change the integration's release status.
