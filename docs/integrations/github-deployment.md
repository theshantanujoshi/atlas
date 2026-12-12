# Public App registration and deployment runbook

**Status as of 2026-11-23: Not registered or deployed. Owner action required.**
No public GitHub App, public host, DNS record, TLS certificate, or reviewed
reverse proxy exists. The configuration and proxy examples below are design
guidance, not qualification evidence.

The private pilot ran on a local endpoint behind an ephemeral tunnel. The
[security assessment](github-security.md) requires TLS termination at a reviewed
reverse proxy in front of the loopback receiver (`127.0.0.1`).

## Topology

```text
GitHub webhook delivery
        │  HTTPS 443, POST /webhook
        ▼
TLS reverse proxy (Caddy, nginx, or IIS ARR)
        │  HTTP/1.1, 127.0.0.1:18080, POST /webhook
        ▼
atlasgithub.service.ps1 ── named pipe ──► atlasgithub.atlasadapter.ps1
        │                                        │
        │  journal (JSONL)                       ▼
        │                                 hybrid_vmm.exe (WHP guest)
        └── HTTPS 443 ──► api.github.com (Check Runs)
```

The receiver processes one connection at a time (`F13`) and rejects non-loopback
bind addresses. The public proxy must enforce client connection limits,
request-rate limits, and short read timeouts while preserving the raw request
body and `Content-Length` (chunked transfer encoding is rejected).

The receiver uses `System.Net.Sockets.TcpListener`, not `HttpListener` or
HTTP.sys. HTTP.sys URL reservations, request queues and timeout settings do not
protect it. An accepted connection has a shared 10-second header/body read
budget and a 1-second synchronous socket write timeout. These bounds start at
acceptance; time spent waiting in the OS TCP backlog is additional. The backlog
uses the system default, and there is no application ingress worker pool.
The job queue (`jobs.max_queue`) is a separate, post-validation admission limit:
capacity rejection returns `503` without journalling or deduplicating that
delivery. These controls bound individual operations; one or several slow
clients can still delay healthy deliveries and runspace-failure detection.

## Host prerequisites and network rules

- Windows x64 with WHP enabled ([build guide](../build-and-test.md)), PowerShell 7
  (`pwsh`), a Release build of `hybrid_vmm.exe`, and `integration/github/`.
- Dedicated Windows account(s) for service and adapter (split-account execution
  via `atlas.service_sid` and file ACLs remain an unverified owner step).
- Public DNS name and trusted TLS certificate at the reverse proxy.

| Direction | Port | Purpose |
|---|---|---|
| Inbound | `443/TCP` | GitHub webhook deliveries to reverse proxy |
| Loopback only | `18080/TCP` | Reverse proxy to `atlasgithub.service.ps1` (never expose externally) |
| Outbound | `443/TCP` | `api.github.com` for JWT, installation tokens, and Checks API |
| Outbound | `123/UDP` | Time sync (JWT expiry and TLS validity depend on accurate clock) |

## Configuration and secrets

1. Build Release `hybrid_vmm.exe` per the [build guide](../build-and-test.md).
2. Copy `integration/github/config/service.example.json` outside the repo (e.g.
   `C:\ProgramData\Atlas\config\service.json`).
3. Keep `webhook.listen_address` on `127.0.0.1`, set `instance_id`, stable
   `jobs.journal_path`, `atlas.supervisor_path`, `policy.path`, `max_concurrent`
   (`1`–`8`), `max_queue` (`1`–`64`), and `jobs.max_report_attempts` (`1`–`60`).
4. Set `atlas.vm_name_prefix` to `1`–`7` lowercase characters (`[a-z0-9][a-z0-9_.-]{0,6}`)
   so the 32-character Atlas VM name retains the full job ID.
5. Set each workload's outer `job_timeout_ms` above `deadline_ms` (≤ `120,000` ms).

Read secrets strictly from environment variables (never on command lines or in
JSON config files):

| Secret | Example env var | Scope |
|---|---|---|
| Webhook secret | `ATLAS_GITHUB_WEBHOOK_SECRET` | Service account only |
| Previous webhook secret | `ATLAS_GITHUB_PREVIOUS_WEBHOOK_SECRET` | Temporary during rotation; empty otherwise |
| Pipe secret | `ATLAS_GITHUB_PIPE_SECRET` | Both service and adapter accounts |
| Previous pipe secret | `ATLAS_GITHUB_PREVIOUS_PIPE_SECRET` | Temporary during rotation; empty otherwise |
| App ID | `ATLAS_GITHUB_APP_ID` | Numeric App ID (non-secret) |
| App private key path | `ATLAS_GITHUB_PRIVATE_KEY_PATH` | Path to PEM key ACL-restricted to service account |

## Reverse proxy and process supervision

Configure the reverse proxy to terminate TLS, allow `POST /webhook` only
(returning `404` elsewhere), buffer and preserve the signed body bytes, send a
fixed `Content-Length` without chunking, and cap bodies at the configured
`webhook.max_body_bytes` (default `1 MiB`). Enforce both aggregate and per-client
admission limits; a per-IP limit alone cannot protect the serial backend.
Avoid logging webhook bodies or secret headers and disable automatic upstream
retries: a lost response can follow a durable acceptance.

<details>
<summary>Candidate nginx limits for owner review (not installed or proxy-tested)</summary>

This is an `http { ... }` fragment for one proxy instance with one worker.
The owner must select a supported platform/build and validate its syntax and
behavior before use; this does not approve nginx as a dependency or service.
Use `worker_processes 1;` and `events { worker_connections 128; }` in the main
configuration to bound proxy sockets, including incomplete-header connections.
The finite limits below intentionally shed excess requests rather than queue
them indefinitely. They are initial design values, not measured capacity.

```nginx
limit_req_zone $server_name zone=atlas_rate:1m rate=1r/s;
limit_conn_zone $server_name zone=atlas_total:1m;
limit_conn_zone $binary_remote_addr zone=atlas_client:1m;

upstream atlas_receiver {
    server 127.0.0.1:18080 max_conns=1;
}

server {
    listen 443 ssl backlog=32;
    server_name atlas.example.com;

    ssl_certificate     /owner-configured/fullchain.pem;
    ssl_certificate_key /owner-configured/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    access_log off;
    error_log logs/atlas-error.log crit;
    client_max_body_size 1m;
    client_header_buffer_size 1k;
    large_client_header_buffers 4 8k;
    client_header_timeout 5s;
    client_body_timeout 5s;
    send_timeout 5s;
    keepalive_timeout 5s;
    keepalive_requests 10;
    reset_timedout_connection on;
    limit_req_status 503;
    limit_conn_status 503;

    location = /webhook {
        if ($http_transfer_encoding != "") { return 400; }
        if ($http_content_length = "") { return 411; }
        limit_except POST { deny all; }
        limit_req zone=atlas_rate burst=2 nodelay;
        limit_conn atlas_total 4;
        limit_conn atlas_client 2;
        proxy_pass http://atlas_receiver;
        proxy_http_version 1.1;
        proxy_set_header Connection close;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_request_buffering on;
        proxy_buffering off;
        proxy_connect_timeout 1s;
        proxy_read_timeout 12s;
        proxy_send_timeout 2s;
        proxy_next_upstream off;
        error_page 502 =503 @unavailable;
    }

    location @unavailable { return 503; }
    location / { return 404; }
}
```

</details>

`client_body_timeout`, `proxy_send_timeout` and `proxy_read_timeout` measure
inactivity between operations; they are **not** absolute request lifetimes.
`limit_conn` counts requests after the complete header has been read and does
not bound slow partial headers. Socket/backlog limits, header timeout and TLS
handshake handling cover different phases. In nginx's HTTP module,
`client_header_timeout` also supplies the handshake wait; validate this on the
selected build rather than using the stream-module `ssl_handshake_timeout`
directive in an HTTP server. A continuously trickled body can
still occupy the finite proxy slots. An absolute edge body-receive deadline
requires a separately selected and validated proxy capability; this example
does not claim one. Changing those architecture/dependency boundaries requires
owner approval. Source-IP rules need review if another trusted proxy sits in
front; do not trust arbitrary `X-Forwarded-For` to enforce per-client limits.

Before approving a proxy profile, test at least: incomplete headers, incomplete
and continuously trickled bodies, over-limit headers/bodies, absent/duplicate
length and chunking, rate and connection rejection, backend unavailability,
and exact body/HMAC preservation. Prove one healthy request recovers after
each bounded attack, no rejected request reaches the job journal, no upstream
POST retry occurs, and excess upstream concurrency returns `503`. Test TLS and
HTTP framing with the actual selected proxy; local listener tests cannot
establish any of those proxy behaviors.

Local host-only regressions are available without a proxy or GitHub account:

```powershell
pwsh -NoProfile -File tests/integration/atlasgithub.ingress-tests.ps1 -OutputDirectory build/ingress-tests
```

They use ephemeral loopback ports, signed synthetic requests and the production
listener/parser/journal, with inert reconciliation, manager and control-pipe
fixtures. They measure serial blocking/read recovery, the shared read budget,
trickle deadlines, input rejection, and one-slot job-queue saturation. The
fixture manager releases exactly one queue slot on command to test redelivery;
it does not execute or reconcile jobs. No guest, real GitHub, public proxy,
throughput load or kernel-backlog saturation is exercised. `results.json` and
fixture logs identify each run. F13 remains open for public qualification.

Run both scripts under a process supervisor that captures stdout JSON logs and
restarts on exit (e.g., NSSM or WinSW; Task Scheduler does not capture stdout).
Start order: (1) start `atlasgithub.atlasadapter.ps1`, (2) start
`atlasgithub.service.ps1`, (3) verify both stay alive and `127.0.0.1:18080`
listens.

## Public GitHub App registration worksheet

Owner-operated in GitHub's UI following
[registering a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app):

- **Preconditions:** Deployed HTTPS `/webhook` endpoint, public homepage/landing
  URL, public support contact (held outside this repo), generated secrets and
  key storage, and verified local ingress checks.
- **Fields:**
  - **Name:** Owner-chosen product name (≤ 34 chars).
  - **Description:** Runs a fixed Atlas WHP guest check on a requested check suite and reports the result (do not claim source builds/tests or general Actions execution).
  - **Homepage URL:** `https://<public-host>/`; **Callback / Setup URL:** blank; **User auth / Device Flow / Redirect on update:** Off.
  - **Webhook:** Active, `https://<public-host>/webhook`, SSL verification **Enabled**, random ≥ 32-byte secret.
  - **Permissions:** Repository **Metadata: Read-only** (automatic) and **Checks: Read and write** only. No Contents, Pull requests, Actions, Administration, Secrets, or organization permissions.
  - **Events:** `check_suite` (automatic); optionally `installation` and `installation_repositories` (acknowledged, create no work).
  - **Install target:** **Only on this account** during staging; **Any account** only after owner authorization for public use.
- **Order:** Deploy and verify ingress -> register App -> record App ID & slug ->
  generate private key and ACL to service account -> configure env vars ->
  install on one test repository -> verify `ping` (`202`), `installation` (`202`),
  and one `check_suite.requested` Check Run before any visibility change.

## Verification, journal maintenance, and pending reports

| Check | Action / Command | Expected |
|---|---|---|
| Loopback listener | `Test-NetConnection 127.0.0.1 -Port 18080` | `TcpTestSucceeded : True` (note: receiver has no `GET /health` route) |
| TLS & routing | `curl.exe -sS -o NUL -w "%{http_code}" https://<host>/` | `404` |
| Unsigned webhook | `curl.exe -sS -o NUL -w "%{http_code}" -X POST https://<host>/webhook` | `400` from service |
| Ping & suite flow | App webhook `ping` + test repo `check_suite` + redelivery | `202` on ping; 1 Check Run completed; `202` and still 1 run on replay |
| Log hygiene | Inspect stdout logs and journal | No private key, token, secret, or raw body |

**Journal compaction (offline maintenance):** With the service stopped, run
`tools/compact-atlas-github-journal.ps1 -JournalPath <path>` to archive the
original journal and keep one snapshot per job. Total identities and disk growth
remain unbounded until [GH-7 storage migration](github-storage.md) lands.

**Pending or abandoned Check Run reports:** When `REPORTING_FAILED` exhausts
`jobs.max_report_attempts` and transitions to `REPORT_ABANDONED`, restore
credentials/connectivity and invoke `retry-report` over the local control pipe:

```powershell
Import-Module C:\Atlas\integration\github\atlasgithub.atlas.psm1
Invoke-AtlasPipeRequest -PipeName '<configured-control-pipe>' `
  -Secret $env:ATLAS_GITHUB_PIPE_SECRET `
  -Request @{ op = 'retry-report'; job_id = '<32-hex-job-id>' }
```

Only set `confirm_no_remote_check = $true` after independently confirming on
GitHub that no matching Check Run exists for an uncertain `CHECK_CREATING` POST.

## Rollback and unverified scope

**Deployment rollback:** Suspend the App installation (or toggle private), stop
the service then adapter, restore prior config/certs, revoke secrets/keys, and
remove DNS/tunnel once inactive. Published Check Runs remain on GitHub.

**Unverified scope:** Public network exposure, reviewed reverse-proxy TLS,
split-account execution, traffic saturation, fork pull requests, NSSM/WinSW
supervision, and GH-7 SQLite storage remain unverified.
