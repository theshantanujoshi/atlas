<#
.SYNOPSIS
The GitHub-facing service: webhook ingress, job management and Check Run
reporting.

.DESCRIPTION
This process receives GitHub webhook deliveries over HTTP, validates them, and
turns them into Atlas jobs. It never executes a workload inside the request and
it never opens the Atlas supervisor: it reaches Atlas only through the named
pipe, naming a workload identifier and nothing else.

It also serves a local control pipe, so that a job can be cancelled from
outside the webhook request.

.PARAMETER Config
Path to the integration configuration.

.PARAMETER IntegrationRoot
Path to the integration directory that holds the modules and the policy table.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Config,
    [Parameter(Mandatory)][string]$IntegrationRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.policy.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.checks.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.webhook.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.service.psm1') -Force

$configuration = Get-AtlasGitHubConfig -Path $Config
if (-not (Test-AtlasServiceIdentity -ServiceSid ([string]$configuration.atlas.service_sid))) {
    throw 'The GitHub-facing service is not running as the configured service account.'
}
$policyPath = Resolve-AtlasPath -Base $IntegrationRoot -Path ([string]$configuration.policy.path)
$null = Import-AtlasPolicy -Path $policyPath
$journalPath = Resolve-AtlasRepoPath -IntegrationRoot $IntegrationRoot -Path ([string]$configuration.jobs.journal_path)
$journalLease = Enter-AtlasJournalLease -JournalPath $journalPath
try {

# Both the current secret and the previous one are accepted, so that a secret
# can be rotated without a window in which deliveries are rejected.
$webhookSecrets = Get-AtlasSecretPair -EnvironmentVariable ([string]$configuration.webhook.secret_env) `
    -PreviousEnvironmentVariable ([string]$configuration.webhook.previous_secret_env)
$pipeSecrets = Get-AtlasSecretPair -EnvironmentVariable ([string]$configuration.atlas.secret_env) `
    -PreviousEnvironmentVariable ([string]$configuration.atlas.previous_secret_env)
$pipeSecret = $pipeSecrets[0]

$controlPipeName = [string]$configuration.atlas.control_pipe_name
if ([string]::IsNullOrWhiteSpace($controlPipeName)) {
    $controlPipeName = "$($configuration.atlas.pipe_name)-control"
}

# The requested check suite maps to a fixed Atlas workload.
$workloadByEvent = @{
    'check_suite' = 'atlas-ci-v1'
}

Write-AtlasLog -Level 'info' -Event 'service_started' -Fields @{
    instance = [string]$configuration.instance_id
    policy_version = (Get-AtlasPolicyVersion)
    journal = $journalPath
    listen = "$($configuration.webhook.listen_address):$($configuration.webhook.listen_port)"
    control_pipe = $controlPipeName
}

$queue = New-AtlasJobQueue

# The job table is concurrent, because the workers and the control pipe read
# it while the webhook handler writes it.
$jobs = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
$recovered = Read-AtlasJournal -JournalPath $journalPath
foreach ($key in @($recovered.Keys)) { $jobs[[string]$key] = $recovered[[string]$key] }
Write-AtlasLog -Level 'info' -Event 'journal_recovered' -Fields @{ jobs = $jobs.Count }

# A workload delivery and its job are one durable journal record. Rebuild the
# delivery index from those records; include an older separate ledger if one
# exists so that a service upgrade does not forget historical deliveries.
$ledgerPath = Get-AtlasDeliveryLedgerPath -JournalPath $journalPath
$deliveries = Get-AtlasRecoveredDeliveries -Jobs $recovered
if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
    $legacyDeliveries = Read-AtlasDeliveryLedger -LedgerPath $ledgerPath
    foreach ($deliveryId in $legacyDeliveries) { $null = $deliveries.Add($deliveryId) }
}
Write-AtlasLog -Level 'info' -Event 'delivery_index_recovered' -Fields @{ deliveries = $deliveries.Count }

# Reconcile anything a previous run left unfinished.
try {
    $reconciled = Invoke-AtlasJobReconciliation -Jobs $jobs -Config $configuration -JournalPath $journalPath `
        -PipeSecret $pipeSecret -PolicyPath $policyPath
    Assert-AtlasRecoveryCapacity -RecoveredCount $reconciled.Count `
        -MaxQueue ([int]$configuration.jobs.max_queue) -MaxConcurrent ([int]$configuration.jobs.max_concurrent)
    foreach ($job in $reconciled) {
        if ([string]$job.state -ne 'CHECK_CREATING') {
            $null = Update-AtlasJobState -JournalPath $journalPath -Job $job -To 'QUEUED' -Note 'requeued at startup'
        }
        $queue.Enqueue([pscustomobject]@{ job = $job; cancelled = $false })
    }
    Write-AtlasLog -Level 'info' -Event 'reconciliation_complete' -Fields @{ requeued = $reconciled.Count }
} catch {
    Write-AtlasLog -Level 'error' -Event 'reconciliation_failed' -Fields @{ error_type = $_.Exception.GetType().Name }
    throw
}

# The job manager runs on its own thread so that the webhook handler never
# waits for a workload.
$manager = [PowerShell]::Create()
$null = $manager.AddScript({
    param($Queue, $Jobs, $Config, $JournalPath, $PipeSecret, $PolicyPath, $IntegrationRoot)
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.policy.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.checks.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.service.psm1') -Force
    Start-AtlasJobManager -Queue $Queue -Jobs $Jobs -Config $Config -JournalPath $JournalPath `
        -PipeSecret $PipeSecret -PolicyPath $PolicyPath -IntegrationRoot $IntegrationRoot
})
foreach ($argument in @($queue, $jobs, $configuration, $journalPath, $pipeSecret, $policyPath, $IntegrationRoot)) {
    $null = $manager.AddArgument($argument)
}
$managerHandle = $manager.BeginInvoke()

# The control pipe runs on its own thread for the same reason.
$controlShutdown = [System.Threading.CancellationTokenSource]::new()
$control = [PowerShell]::Create()
$null = $control.AddScript({
    param($PipeName, $Secret, $Jobs, $Shutdown, $JournalPath, $IntegrationRoot)
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force
    Import-Module (Join-Path $IntegrationRoot 'atlasgithub.service.psm1') -Force
    Start-AtlasControlPipe -PipeName $PipeName -Secret $Secret -Jobs $Jobs -Shutdown $Shutdown `
        -JournalPath $JournalPath
})
foreach ($argument in @($controlPipeName, $pipeSecret, $jobs, $controlShutdown, $journalPath, $IntegrationRoot)) {
    $null = $control.AddArgument($argument)
}
$controlHandle = $control.BeginInvoke()

$listener = [System.Net.Sockets.TcpListener]::new(
    [System.Net.IPAddress]::Parse([string]$configuration.webhook.listen_address),
    [int]$configuration.webhook.listen_port)
$listener.Start()

try {
    while ($true) {
        if ($managerHandle.IsCompleted -or $controlHandle.IsCompleted) {
            Write-AtlasLog -Level 'error' -Event 'service_runspace_stopped' -Fields @{
                manager_stopped = [bool]$managerHandle.IsCompleted
                control_stopped = [bool]$controlHandle.IsCompleted
            }
            throw 'An Atlas GitHub service runspace stopped unexpectedly.'
        }
        # Poll so a dead manager or control pipe is noticed even when no new
        # webhook arrives. A blocking AcceptTcpClient would mask that failure.
        if (-not $listener.Pending()) {
            Start-Sleep -Milliseconds 50
            continue
        }
        $client = $listener.AcceptTcpClient()
        $client.NoDelay = $true
        $stream = $client.GetStream()
        # Responses are tiny and always close the connection. Do not let a
        # non-reading client leave a synchronous socket write unbounded.
        $stream.WriteTimeout = 1000
        # One accepted request gets one read budget, including both head and
        # body. Separate full budgets would let a slow head buy a fresh body
        # wait while every later connection waits in the serial accept loop.
        $requestReadBudget = [System.Diagnostics.Stopwatch]::StartNew()
        # A delivery that the client got wrong is permanent: GitHub does not
        # redeliver a 4xx. A failure on the service side is not permanent, so
        # it must be answered with a 5xx and must stop the service. Otherwise
        # a storage error would silently lose the delivery.
        $clientRejection = $false
        try {
            # Everything in this block inspects client-supplied input. Any
            # failure here is the client's fault and is answered with 400.
            try {
                $head = Read-AtlasHttpHead -Stream $stream -MaxBytes ([int]$configuration.webhook.max_head_bytes) `
                    -TimeoutMilliseconds 10000
                $request = ConvertTo-AtlasHttpRequest -Head $head
                if ($request.Method -ne 'POST') { throw 'Only POST is accepted.' }
                if ($request.Target -ne '/webhook') { throw 'Only the /webhook endpoint is accepted.' }
                $bodyReadMilliseconds = 10000 - [int]$requestReadBudget.ElapsedMilliseconds
                if ($bodyReadMilliseconds -le 0) { throw 'The request read timed out.' }
                $body = Read-AtlasHttpBody -Stream $stream -Headers $request.Headers -MaxBytes ([int]$configuration.webhook.max_body_bytes) `
                    -TimeoutMilliseconds $bodyReadMilliseconds

                $event = [string]$request.Headers['X-GitHub-Event']
                $workloadId = if ($workloadByEvent.ContainsKey($event)) { $workloadByEvent[$event] } else { '' }
                $jobRequest = Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
                    -Secrets $webhookSecrets -WorkloadId $workloadId
            }
            catch {
                $clientRejection = $true
                throw
            }

            if ($jobRequest.kind -ne 'workload') {
                # Non-requested suite and installation events create no work.
                Write-AtlasLog -Level 'info' -Event 'webhook_event_ignored' -Fields @{
                    delivery_id = $jobRequest.delivery_id; event = $jobRequest.event
                    installation_id = $jobRequest.installation_id
                }
                Write-AtlasHttpResponse -Stream $stream -StatusCode 202 -Reason 'Accepted'
                continue
            }

            if ($managerHandle.IsCompleted -or $controlHandle.IsCompleted) {
                throw 'The Atlas GitHub job manager or control pipe is unavailable.'
            }

            # A delivery is accepted at most once, whatever the job it names.
            if ($deliveries.Contains($jobRequest.delivery_id)) {
                Write-AtlasLog -Level 'info' -Event 'duplicate_delivery' -Fields @{
                    delivery_id = $jobRequest.delivery_id
                    repository_id = $jobRequest.repository_id
                }
                Write-AtlasHttpResponse -Stream $stream -StatusCode 202 -Reason 'Accepted'
                continue
            }

            $policyVersion = Get-AtlasPolicyVersion
            $policyFingerprint = Get-AtlasPolicyFingerprint
            $jobKey = Get-AtlasJobKey -RepositoryId $jobRequest.repository_id `
                -CommitSha $jobRequest.commit_sha -WorkloadId $jobRequest.workload_id -PolicyVersion $policyVersion

            if ($jobs.ContainsKey($jobKey)) {
                # The same logical work was already accepted. Record the
                # delivery and do not execute it twice. A key is deliberately
                # shorter than the full job identity, so a different App
                # installation, repository name or same-version policy must
                # not silently inherit the old job's Check Run.
                $existing = $jobs[$jobKey]
                if ([string]$existing.installation_id -cne [string]$jobRequest.installation_id -or
                    [string]$existing.repository_id -cne [string]$jobRequest.repository_id -or
                    [string]$existing.repository_full_name -cne [string]$jobRequest.repository_full_name -or
                    [string]$existing.commit_sha -cne [string]$jobRequest.commit_sha -or
                    [string]$existing.workload_id -cne [string]$jobRequest.workload_id -or
                    [string]$existing.policy_version -cne [string]$policyVersion -or
                    [string]$existing.policy_fingerprint -cne [string]$policyFingerprint -or
                    [string]$existing.event_type -cne [string]$jobRequest.event) {
                    Write-AtlasLog -Level 'warn' -Event 'duplicate_job_identity_conflict' -Fields @{
                        job_id = $jobKey; delivery_id = $jobRequest.delivery_id
                    }
                    Write-AtlasHttpResponse -Stream $stream -StatusCode 409 -Reason 'Conflict'
                    continue
                }
                $null = Add-AtlasJobDelivery -JournalPath $journalPath -Job $existing -DeliveryId $jobRequest.delivery_id
                $null = $deliveries.Add($jobRequest.delivery_id)
                Write-AtlasLog -Level 'info' -Event 'duplicate_job' -Fields @{
                    job_id = $jobKey; delivery_id = $jobRequest.delivery_id
                    repository_id = $jobRequest.repository_id
                }
                Write-AtlasHttpResponse -Stream $stream -StatusCode 202 -Reason 'Accepted'
                continue
            }

            # Capacity is a pre-acceptance decision. A 503 is deliberately not
            # journalled or deduplicated, so an operator can redeliver it after
            # capacity returns. A 202 must never hide a local queue rejection.
            if ($queue.Count -ge [int]$configuration.jobs.max_queue) {
                Write-AtlasLog -Level 'warn' -Event 'webhook_capacity_unavailable' -Fields @{
                    delivery_id = $jobRequest.delivery_id; repository_id = $jobRequest.repository_id
                }
                Write-AtlasHttpResponse -Stream $stream -StatusCode 503 -Reason 'Service Unavailable'
                continue
            }

            $job = New-AtlasJob -JobKey $jobKey -InstallationId $jobRequest.installation_id `
                -RepositoryId $jobRequest.repository_id -RepositoryFullName $jobRequest.repository_full_name `
                -CommitSha $jobRequest.commit_sha -WorkloadId $jobRequest.workload_id `
                -PolicyVersion $policyVersion -PolicyFingerprint $policyFingerprint `
                -EventType $jobRequest.event `
                -PullRequestNumber $jobRequest.pull_request_number -DeliveryId $jobRequest.delivery_id
            $job = Update-AtlasJobState -JournalPath $journalPath -Job $job -To 'VALIDATED'
            # The first record already owns this job key and delivery ID. Keep
            # the live indexes in sync before any later journal transition can
            # fail; otherwise a redelivery could append another first record.
            $jobs[$jobKey] = $job
            $null = $deliveries.Add($jobRequest.delivery_id)

            $job = Update-AtlasJobState -JournalPath $journalPath -Job $job -To 'QUEUED'
            $queue.Enqueue([pscustomobject]@{ job = $job; cancelled = $false })
            Write-AtlasLog -Level 'info' -Event 'job_queued' -Fields @{
                job_id = $jobKey; delivery_id = $jobRequest.delivery_id
                repository_id = $jobRequest.repository_id; commit_sha = $jobRequest.commit_sha
                workload_id = $jobRequest.workload_id
            }
            Write-AtlasHttpResponse -Stream $stream -StatusCode 202 -Reason 'Accepted'
        }
        catch {
            if ($clientRejection) {
                Write-AtlasLog -Level 'warn' -Event 'webhook_rejected' -Fields @{ error_type = $_.Exception.GetType().Name }
                try { Write-AtlasHttpResponse -Stream $stream -StatusCode 400 -Reason 'Bad Request' } catch { }
            } else {
                # An internal failure: the journal could not be written, or a
                # dependency was lost. GitHub treats 4xx as permanent and does
                # not redeliver it, so the delivery is answered with 503 and
                # the service stops. Staying live on a broken journal would
                # lose every later delivery the same way.
                Write-AtlasLog -Level 'error' -Event 'webhook_ingress_failed' -Fields @{
                    error_type = $_.Exception.GetType().Name
                }
                try { Write-AtlasHttpResponse -Stream $stream -StatusCode 503 -Reason 'Service Unavailable' } catch { }
                throw 'The service stopped after an internal failure while accepting a delivery.'
            }
        }
        finally {
            try { $stream.Dispose() } catch { }
            try { $client.Dispose() } catch { }
        }
    }
}
finally {
    $listener.Stop()
    $controlShutdown.Cancel()
    # The control pipe's cancellable wait can now end without a connection.
    # Request the manager's stop without blocking the failure path.
    try { $null = $manager.BeginStop($null, $null) } catch { }
    try { $null = $controlHandle.AsyncWaitHandle.WaitOne(5000) } catch { }
    Write-AtlasLog -Level 'info' -Event 'service_stopped' -Fields @{}
}
} finally {
    $journalLease.Dispose()
}
