# Public deployment and TLS ingress runbook

Assessment date: 2026-11-14. **Status: not deployed. Owner action required.**
No public host, DNS record, certificate, reverse proxy or App webhook has been
created. The examples below are design guidance, not qualification evidence; the
public path has not been executed or reviewed.

The private pilot ran on a local endpoint. The [security assessment](github-security.md)
requires TLS termination at a reviewed reverse proxy and the [App guide](github-app.md)
keeps the receiver on loopback. This page turns those requirements into an
operator runbook.

## Topology

```text
GitHub webhook delivery
        │  HTTPS 443, POST /webhook
        ▼
TLS reverse proxy (Caddy, nginx or IIS ARR)
        │  HTTP/1.1, 127.0.0.1:18080, POST /webhook
        ▼
atlasgithub.service.ps1 ── named pipe ──► atlasgithub.atlasadapter.ps1
        │                                        │
        │  journal (JSONL)                       ▼
        │                                 hybrid_vmm.exe (WHP guest)
        └── HTTPS 443 ──► api.github.com (Check Runs)
```

The receiver is deliberately HTTP/1.1 and loopback-only. It is not an
internet-facing TLS server and must not be bound to a public address.
It processes one connection at a time. Even with the service's request size
and 10-second read limits, slow connections can delay later signed deliveries.
The public proxy must bound concurrent upstream connections, per-client request
rate, header/body read time and queue time. No public saturation test has been
performed; do not present proxy configuration alone as proof of availability.

## Host prerequisites

- Windows x64 with Windows Hypervisor Platform enabled and the hypervisor
  running; the same host prerequisites as the [build guide](../build-and-test.md).
- PowerShell 7 (`pwsh`), a Release build of `hybrid_vmm.exe`, and the integration
  tree at a stable path.
- A dedicated account for the two processes. A split-account launch and the file
  ACL review have not been performed, so this remains an owner qualification
  step, not a proven boundary.
- A public DNS name and a certificate the proxy can use. A public address is not
  required if the proxy is reached through a reviewed tunnel, but that adds a
  third-party dependency and is not covered by this runbook.

## Network and firewall

| Direction | Port | Purpose |
|---|---|---|
| Inbound | 443/TCP | GitHub webhook deliveries to the proxy |
| Loopback only | 18080/TCP | Proxy to the service; never expose this port |
| Outbound | 443/TCP | `api.github.com` for installation tokens and Check Runs |
| Outbound | 123/UDP | Time synchronization; token and certificate validity depend on it |

Do not expose the service port, the adapter pipe or the control pipe to the
network. The control pipe is a local named pipe guarded by a per-instance
secret; it is not a remote API.

## Build and configuration

1. Build the Release supervisor using the [build guide](../build-and-test.md).
2. Copy `integration/github/config/service.example.json` to a deployment path
   outside the repository, for example `C:\ProgramData\Atlas\config\service.json`.
3. Set `instance_id`, stable journal and supervisor paths, and the intended
   `max_concurrent` (1–8) and `max_queue` (1–64) limits.
4. Keep `webhook.listen_address` on `127.0.0.1`. The configuration validator
   refuses a public bind address.
5. Point `atlas.supervisor_path` at the built executable and `policy.path` at
   the reviewed policy table.
   Set `atlas.vm_name_prefix` to one to seven lowercase letters, digits, dots,
   underscores, or dashes (starting with a letter or digit). Longer prefixes
   could erase the job ID from Atlas's 32-character VM name.
   Set each workload's outer `job_timeout_ms` in the policy table above its
   `deadline_ms`, with a maximum of 120,000 ms.
6. Keep the journal path stable across restarts. One service owns one journal;
   a second process using the same journal fails startup.

Configuration holds names and paths, not secrets. The service reads secrets from
the environment variables named in the configuration.

## Secret provisioning

| Secret | Variable (from the example) | Storage |
|---|---|---|
| Webhook secret | `ATLAS_GITHUB_WEBHOOK_SECRET` | Secret store or machine environment for the service account |
| Previous webhook secret | `ATLAS_GITHUB_PREVIOUS_WEBHOOK_SECRET` | Only during rotation; empty otherwise |
| Pipe secret | `ATLAS_GITHUB_PIPE_SECRET` | Secret store or machine environment for both processes |
| App ID | `ATLAS_GITHUB_APP_ID` | Ordinary configuration, not a secret |
| Private key path | `ATLAS_GITHUB_PRIVATE_KEY_PATH` | Path only; the key file is ACL-restricted to the service account |

Do not put a secret on a command line, in a checked-in file or in a scheduled
task argument. Machine environment variables are readable by administrators and
same-account processes; a same-account compromise is outside the integration's
threat model. A dedicated-account deployment reduces, but does not prove away,
that exposure.

## Reverse proxy

The proxy must:

- terminate TLS with a valid certificate and keep SSL verification enabled in
  GitHub;
- accept only `POST /webhook`, returning `404` for everything else;
- preserve the raw request body and its `Content-Length`; the receiver rejects
  chunked bodies, so verify the upstream request is not converted to chunked
  transfer encoding;
- allow at least 1 MiB and no more than a small headroom above it, so the
  service can enforce its own 1 MiB limit;
- use a short connect timeout and a response timeout of about 30 seconds;
- impose a short client header/body read deadline and per-source connection and
  request-rate limits so slow clients cannot monopolize the single upstream;
- avoid caching and avoid logging bodies, signatures or secret headers.

### Caddy example

```caddyfile
{
    admin off
}

atlas.example.com {
    encode zstd gzip
    header {
        Strict-Transport-Security "max-age=31536000; includeSubDomains"
        X-Content-Type-Options "nosniff"
        Referrer-Policy "no-referrer"
    }

    @webhook {
        method POST
        path /webhook
    }
    handle @webhook {
        reverse_proxy 127.0.0.1:18080 {
            header_up Host {host}
            transport http {
                versions 1.1
            }
        }
    }
    handle {
        respond 404
    }
}
```

Caddy obtains and renews the certificate automatically. Run it under a service
supervisor and confirm the upstream request carries `Content-Length`.

### nginx example

```nginx
server {
    listen 443 ssl;
    server_name atlas.example.com;

    ssl_certificate     C:/ProgramData/Atlas/tls/fullchain.pem;
    ssl_certificate_key C:/ProgramData/Atlas/tls/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    client_max_body_size 2m;

    access_log C:/ProgramData/Atlas/logs/nginx-access.log;
    error_log  C:/ProgramData/Atlas/logs/nginx-error.log warn;

    location = /webhook {
        limit_except POST { deny all; }
        proxy_pass http://127.0.0.1:18080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_request_buffering on;
        proxy_buffering off;
        proxy_connect_timeout 5s;
        proxy_read_timeout 30s;
        proxy_send_timeout 30s;
    }

    location / { return 404; }
}
```

These snippets are examples. They have not been reviewed for a specific proxy
version, operating system or certificate workflow.

## Process supervision and logs

The two scripts write structured JSON logs to stdout. A production host needs a
supervisor that restarts a failed process and captures that output. Task
Scheduler can restart a task, but it does not capture stdout by itself. NSSM,
WinSW or an equivalent service wrapper is the practical option; the choice and
its configuration are owner decisions and have not been tested here.

Start order:

1. Start the adapter.
2. Start the service.
3. Verify both processes remain alive and the listener is present.

An illustrative NSSM configuration (not executed, not a recommendation of a
specific version):

```powershell
nssm install AtlasGitHubAdapter "C:\Program Files\PowerShell\7\pwsh.exe"
nssm set AtlasGitHubAdapter AppParameters "-NoProfile -File ""C:\Atlas\integration\github\atlasgithub.atlasadapter.ps1"" -Config ""C:\ProgramData\Atlas\config\service.json"" -IntegrationRoot ""C:\Atlas\integration\github"""
nssm install AtlasGitHubService "C:\Program Files\PowerShell\7\pwsh.exe"
nssm set AtlasGitHubService AppParameters "-NoProfile -File ""C:\Atlas\integration\github\atlasgithub.service.ps1"" -Config ""C:\ProgramData\Atlas\config\service.json"" -IntegrationRoot ""C:\Atlas\integration\github"""
nssm set AtlasGitHubAdapter AppDirectory C:\Atlas
nssm set AtlasGitHubService AppDirectory C:\Atlas
nssm set AtlasGitHubAdapter AppStdout C:\ProgramData\Atlas\logs\adapter.log
nssm set AtlasGitHubAdapter AppStderr C:\ProgramData\Atlas\logs\adapter-error.log
nssm set AtlasGitHubService AppStdout C:\ProgramData\Atlas\logs\service.log
nssm set AtlasGitHubService AppStderr C:\ProgramData\Atlas\logs\service-error.log
nssm set AtlasGitHubAdapter AppExit Default Restart
nssm set AtlasGitHubService AppExit Default Restart
```

Do not grant more privilege than the processes need. The App key and journal
belong to the service account; the policy file and pipe secret belong to both
accounts. Review file ACLs before the first start.

## Verification

Run these from the host and from a network outside it.

| Check | Command or action | Expected |
|---|---|---|
| Listener | `Test-NetConnection 127.0.0.1 -Port 18080` | `TcpTestSucceeded : True` |
| TLS and routing | `curl.exe -sS -o NUL -w "%{http_code}" https://atlas.example.com/` | `404`, not a TLS or connection error |
| Unsigned webhook | `curl.exe -sS -o NUL -w "%{http_code}" -X POST https://atlas.example.com/webhook` | `400` from the service; `502`/`504` means the proxy cannot reach it |
| App ping | Create or update the App webhook and open **Recent Deliveries** | `202` and no queued work |
| Installation event | Install on a test repository | `202` and no queued work |
| Check suite | Request a suite on the test repository | One Check Run, created and completed |
| Duplicate delivery | Redeliver the same delivery | `202`, still one Check Run |
| Tampered signature | Send a modified body with a copied signature | `400`, no Check Run |
| Log hygiene | Read the service and proxy logs | No key, token, secret or raw webhook body |

The receiver has no `GET /health` endpoint. A TCP connect proves only that the
listener is bound; it does not prove the adapter, supervisor or GitHub token path
is healthy. A real health check must exercise the Check Run path or inspect the
local adapter and control pipes.

## Capacity and retention

- `jobs.max_concurrent` is capped at 8 and `jobs.max_queue` at 64. The service
  refuses a recovered backlog above `max_queue + max_concurrent`.
- One service per journal; the journal file lock prevents a second owner.
- The live journal is append-only between maintenance windows. With the service
  stopped, `tools/compact-atlas-github-journal.ps1 -JournalPath <path>` archives
  the byte-for-byte original and retains one current snapshot per job. The
  legacy delivery ledger remains active. Identity growth, archive storage and
  startup memory are still unbounded for unlimited unique deliveries; GH-7
  remains open. Monitor disk space and never rewrite either file while the
  service is running.
- Installation tokens are cached in memory and refreshed before expiry. A
  restart discards the cache.

## Pending Check Run reports

An HTTP 202 means the job was durably accepted, not that GitHub has received a
terminal Check Run. Inspect the journal for `REPORTING_FAILED` and
`REPORT_ABANDONED`. The former retries with a cap; the latter retains the
result for operator action. Restore GitHub credentials, installation access and
API availability before requesting a retry. From a local PowerShell session
with access to the control-pipe secret:

```powershell
Import-Module C:\Atlas\integration\github\atlasgithub.atlas.psm1
Invoke-AtlasPipeRequest -PipeName '<configured-control-pipe>' `
  -Secret $env:ATLAS_GITHUB_PIPE_SECRET `
  -Request @{ op = 'retry-report'; job_id = '<32-character-job-id>' }
```

If a Check Run POST may have succeeded but its ID was not journalled, the
service searches for that exact App, job, commit and check name. It does not
repeat the POST merely because search returned no match. An operator may set
`confirm_no_remote_check = $true` on `retry-report` only after independently
checking GitHub that no matching run exists; otherwise a duplicate is possible.
Record that decision and preserve the journal. No automated remote absence
proof or production reporting recovery has been validated.

## Rollback

1. Suspend the installation or deactivate the App webhook; stop accepting deliveries.
2. Stop the service, then the adapter.
3. Restore the previous configuration and certificate.
4. Revoke the webhook secret and any key created for the deployment.
5. Remove the DNS record or tunnel only after the webhook is inactive.
6. Remove the installation from test repositories.

Existing Check Runs remain on GitHub. Rollback does not clean them up.

## Not verified by this runbook

Public network exposure, a reviewed TLS configuration, split-account operation,
proxy body preservation for every proxy version, load and saturation behavior,
fork pull requests, service-wrapper behavior and the GH-7 storage/retention work
remain unverified. A successful local verification does not qualify the
integration for production or for a code-quality gate.
