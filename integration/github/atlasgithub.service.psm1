# Atlas GitHub integration — service: job manager, token cache, result mapping.
#
# This module holds the GitHub-facing half of the integration. It never opens
# the Atlas supervisor; it reaches Atlas only through the named pipe.

Set-StrictMode -Version Latest

# A module states its own dependencies, so that importing it is enough.
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Common)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.common.psm1') -Global -ErrorAction Stop
}
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Policy)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.policy.psm1') -Global -ErrorAction Stop
}
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Jobs)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.jobs.psm1') -Global -ErrorAction Stop
}
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Checks)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.checks.psm1') -Global -ErrorAction Stop
}
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Atlas)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.atlas.psm1') -Global -ErrorAction Stop
}

function Request-AtlasJobCancellation {    <#
    .SYNOPSIS
    Records that a job has been asked to stop.
    .DESCRIPTION
    The request is a flag, not a kill. The worker observes it at its next
    poll, asks Atlas to stop the guest, and records the job as cancelled.
    Unknown and terminal jobs are refused so arbitrary IDs cannot accumulate
    in the process-wide cancellation registry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][object]$Jobs
    )

    if (-not $Jobs.ContainsKey($JobId)) { throw 'The job does not exist.' }
    $job = $Jobs[$JobId]
    [System.Threading.Monitor]::Enter($job)
    try {
        if (Test-AtlasTerminalState -State ([string]$job.state)) {
            throw 'The job is already terminal.'
        }
        (Get-AtlasSharedState).Cancellations[$JobId] = $true
        Write-AtlasLog -Level 'info' -Event 'job_cancellation_requested' -Fields @{ job_id = $JobId }
        return $true
    } finally {
        [System.Threading.Monitor]::Exit($job)
    }
}

function Test-AtlasJobCancelled {
    <#
    .SYNOPSIS
    Reports whether a job has been asked to stop.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$JobId)

    $state = Get-AtlasSharedState
    if (-not $state.Cancellations.ContainsKey($JobId)) { return $false }
    return [bool]$state.Cancellations[$JobId]
}

function New-AtlasJobQueue {
    <#
    .SYNOPSIS
    Creates the bounded hand-off queue between the webhook handler and the job
    manager.
    .DESCRIPTION
    The queue is returned wrapped in a one-element array. PowerShell unrolls a
    collection that a function returns, so an empty queue would otherwise
    reach the caller as nothing at all.
    #>
    [CmdletBinding()]
    param()
    $queue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    return , $queue
}

function Assert-AtlasRecoveryCapacity {
    <#
    .SYNOPSIS
    Refuses startup when a recovered backlog exceeds the configured admission bound.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$RecoveredCount,
        [Parameter(Mandatory)][int]$MaxQueue,
        [Parameter(Mandatory)][int]$MaxConcurrent
    )
    if ($RecoveredCount -gt $MaxQueue + $MaxConcurrent) {
        throw 'Recovered jobs exceed the configured queue and concurrency capacity.'
    }
}

function Get-AtlasApiToken {
    <#
    .SYNOPSIS
    Returns an installation access token, minting or refreshing it as needed.
    .DESCRIPTION
    Tokens are held in memory only and are never journalled. A token that is
    about to expire is replaced before it is used.

    The cache lives in the process-wide shared state, so that the workers,
    which run in separate runspaces, mint one token between them rather than
    one each.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallationId,
        [Parameter(Mandatory)][string]$AppId,
        [Parameter(Mandatory)][string]$PrivateKeyPath,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $now = [DateTimeOffset]::UtcNow
    $cache = (Get-AtlasSharedState).TokenCache
    $cached = $null
    if ($cache.TryGetValue($InstallationId, [ref]$cached)) {
        if ($cached.expires_at -gt $now.AddMinutes(5)) { return $cached.token }
    }
    $jwt = New-AtlasAppJwt -PrivateKeyPath $PrivateKeyPath -AppId $AppId
    $token = Get-AtlasInstallationToken -Jwt $jwt -InstallationId $InstallationId `
        -ApiBaseUrl $ApiBaseUrl -ApiVersion $ApiVersion -UserAgent $UserAgent `
        -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds
    $cache[$InstallationId] = @{
        token = $token
        expires_at = $now.AddMinutes(55)
    }
    return $token
}

function Test-AtlasWorkloadExpectation {
    <#
    .SYNOPSIS
    Checks a completed Atlas snapshot against the policy's expectation.
    .DESCRIPTION
    A guest that halts with the wrong result is a failure, not a success. The
    expectation comes from the policy table, never from the event.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Workload,
        [Parameter(Mandatory)][object]$Snapshot
    )

    $failures = [System.Collections.Generic.List[string]]::new()
    if ([string]$Snapshot.outcome -ne $Workload.ExpectOutcome) {
        $failures.Add("outcome=$($Snapshot.outcome), expected=$($Workload.ExpectOutcome)")
    }
    if (-not [string]::IsNullOrWhiteSpace($Workload.ExpectFailureStage) -and
        [string]$Snapshot.failure_stage -ne $Workload.ExpectFailureStage) {
        $failures.Add("failure_stage=$($Snapshot.failure_stage), expected=$($Workload.ExpectFailureStage)")
    }
    if ($Workload.ExpectRax -ne 0 -and [int]$Snapshot.rax -ne [int]$Workload.ExpectRax) {
        $failures.Add("rax=$($Snapshot.rax), expected=$($Workload.ExpectRax)")
    }
    return [pscustomobject]@{
        matched = ($failures.Count -eq 0)
        detail = ($failures -join '; ')
    }
}

function Resolve-AtlasJobResult {
    <#
    .SYNOPSIS
    Translates an Atlas snapshot into a job result and a failure stage.
    .DESCRIPTION
    The mapping is total: every terminal Atlas state produces exactly one job
    outcome. A guest that halts with the wrong result is a failure. A guest
    that is cancelled without a cancellation request is a failure, not a
    success.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Workload,
        [AllowNull()][object]$Snapshot,
        [bool]$CancellationRequested = $false,
        [bool]$TimedOut = $false
    )

    if ($null -eq $Snapshot) {
        return [pscustomobject]@{
            job_state = 'SUPERVISOR_LOST'
            failure_stage = 'atlas_adapter'
            diagnostic = 'The Atlas adapter returned no snapshot.'
            outcome = $null
            vm_lifecycle = 'unknown'
            guest_result = 'unknown'
            resource_policy = 'unknown'
            cleanup = 'unknown'
        }
    }
    $state = [string]$Snapshot.state
    $outcome = [string]$Snapshot.outcome
    $stage = [string]$Snapshot.failure_stage

    if ($TimedOut) {
        return [pscustomobject]@{
            job_state = 'TIMED_OUT'; failure_stage = 'run'
            diagnostic = 'The workload did not finish within its job timeout.'
            outcome = 'timed_out'; vm_lifecycle = $state
            guest_result = 'not completed'; resource_policy = 'within policy'; cleanup = 'requested'
        }
    }
    switch -Regex ($state) {
        '^stopped$' {
            if ($outcome -eq 'halted') {
                $expectation = Test-AtlasWorkloadExpectation -Workload $Workload -Snapshot $Snapshot
                if (-not $expectation.matched) {
                    return [pscustomobject]@{
                        job_state = 'FAILED'; failure_stage = 'guest_result'
                        diagnostic = "The guest result did not match the policy expectation: $($expectation.detail)"
                        outcome = $outcome; vm_lifecycle = $state
                        guest_result = 'mismatch'; resource_policy = 'within policy'; cleanup = 'requested'
                    }
                }
                return [pscustomobject]@{
                    job_state = 'COMPLETED'; failure_stage = $null
                    diagnostic = $null
                    outcome = $outcome; vm_lifecycle = $state
                    guest_result = 'matched'; resource_policy = 'within policy'; cleanup = 'requested'
                }
            }
            if ($CancellationRequested) {
                return [pscustomobject]@{
                    job_state = 'CANCELLED'; failure_stage = $null
                    diagnostic = 'The job was cancelled.'
                    outcome = 'cancelled'; vm_lifecycle = $state
                    guest_result = 'cancelled'; resource_policy = 'within policy'; cleanup = 'requested'
                }
            }
            return [pscustomobject]@{
                job_state = 'FAILED'; failure_stage = 'run'
                diagnostic = 'The guest stopped without producing the expected result.'
                outcome = 'failed'; vm_lifecycle = $state
                guest_result = 'unexpected stop'; resource_policy = 'within policy'; cleanup = 'requested'
            }
        }
        '^failed$' {
            $stage = if ($stage -in @('initialize', 'configure', 'start', 'run', 'stop', 'worker', 'protocol', 'shutdown', 'cleanup')) {
                $stage
            } else { 'run' }
            return [pscustomobject]@{
                job_state = 'FAILED'; failure_stage = $stage
                diagnostic = 'Atlas reported a failed guest run.'
                outcome = 'failed'; vm_lifecycle = $state
                guest_result = 'failed'; resource_policy = 'within policy'; cleanup = 'requested'
            }
        }
        default {
            return [pscustomobject]@{
                job_state = 'FAILED'; failure_stage = 'run'
                diagnostic = 'The Atlas VM ended in an unexpected state.'
                outcome = 'failed'; vm_lifecycle = 'unknown'
                guest_result = 'unknown'; resource_policy = 'within policy'; cleanup = 'requested'
            }
        }
    }
}

function Test-AtlasRepositoryAuthorized {
    <#
    .SYNOPSIS
    Confirms that the installation named by a delivery covers the repository.
    .DESCRIPTION
    A webhook payload is a claim. This asks GitHub whether the claim is true:
    the installation that the delivery named must be the installation that
    GitHub reports for that repository.

    The answer is cached briefly, because a delivery is not a rare event and
    the check must not be on the request path. The window is short enough
    that removing the App from a repository takes effect within a minute.

    The check fails closed. It reports one of three outcomes:

    - 'authorized'  the installation covers the repository.
    - 'not_installed' GitHub reports a different installation, or none.
    - 'unreachable' the question could not be answered at all.

    The last two both mean that no workload may run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallationId,
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$Token,
        [int]$CacheSeconds = 60
    )

    $github = $Config.github
    $key = "$InstallationId|$RepositoryFullName"
    $cache = (Get-AtlasSharedState).InstallationCache
    $cached = $null
    if ($cache.TryGetValue($key, [ref]$cached)) {
        if ($cached.checked_at -gt [DateTimeOffset]::UtcNow.AddSeconds(-$CacheSeconds)) {
            return [pscustomobject]@{ authorized = [bool]$cached.authorized; reason = [string]$cached.reason }
        }
    }

    $installation = $null
    $authorized = $false
    $reason = 'not_installed'
    try {
        $installation = Get-AtlasRepositoryInstallation -RepositoryFullName $RepositoryFullName -Token $Token `
            -ApiBaseUrl ([string]$github.api_base_url) -ApiVersion ([string]$github.api_version) `
            -UserAgent ([string]$github.user_agent)
        if ($null -ne $installation -and [string]$installation.id -eq $InstallationId) {
            $authorized = $true
            $reason = 'authorized'
        }
    } catch {
        Write-AtlasLog -Level 'warn' -Event 'installation_check_failed' -Fields @{
            repository = $RepositoryFullName; error_type = $_.Exception.GetType().Name
        }
        $authorized = $false
        $reason = 'unreachable'
    }

    $cache[$key] = @{
        authorized = $authorized
        reason = $reason
        checked_at = [DateTimeOffset]::UtcNow
    }
    return [pscustomobject]@{ authorized = $authorized; reason = $reason }
}

function Complete-AtlasExecutionFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][string]$State,
        [Parameter(Mandatory)][string]$FailureStage,
        [Parameter(Mandatory)][string]$Diagnostic
    )

    $cleanup = 'unconfirmed'
    try {
        $deleted = Invoke-AtlasPipeRequest -PipeName ([string]$Config.atlas.pipe_name) `
            -Secret $PipeSecret -Request @{ verb = 'delete'; vm = $VmName }
        if ($deleted.ok) { $cleanup = 'released' }
    } catch { }
    $result = [pscustomobject]@{
        job_state = $State
        outcome = 'failed'
        vm_lifecycle = 'unknown'
        guest_result = 'unknown'
        resource_policy = 'within policy'
        cleanup = $cleanup
        failure_stage = $FailureStage
        diagnostic = $Diagnostic
    }
    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'COLLECTING_RESULT' `
        -Result $result -FailureStage $FailureStage -Note $Diagnostic
    return (Complete-AtlasJobReport -Job $Job -Config $Config -Result $result `
        -FailureStage $FailureStage -Diagnostic $Diagnostic -JournalPath $JournalPath)
}

function Remove-AtlasGuestForResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$VmName
    )

    try {
        $delete = Invoke-AtlasPipeRequest -PipeName $PipeName -Secret $PipeSecret -Request @{
            verb = 'delete'; vm = $VmName
        }
        if ($delete.ok) { return 'released' }
        return 'delete rejected'
    } catch {
        return 'delete unreachable'
    }
}

function Complete-AtlasRecoveredTerminalGuest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][object]$Snapshot
    )

    $workload = Resolve-AtlasWorkload -WorkloadId ([string]$Job.workload_id)
    $resolved = Resolve-AtlasJobResult -Workload $workload -Snapshot $Snapshot
    $resolved.cleanup = Remove-AtlasGuestForResult -PipeName ([string]$Config.atlas.pipe_name) `
        -PipeSecret $PipeSecret -VmName $VmName
    if ($resolved.cleanup -ne 'released') {
        $resolved.job_state = 'SUPERVISOR_LOST'
        $resolved.outcome = 'failed'
        $resolved.failure_stage = 'cleanup'
        $resolved.diagnostic = 'The Atlas VM cleanup could not be confirmed.'
    }
    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'COLLECTING_RESULT' `
        -Result $resolved -FailureStage $resolved.failure_stage -Note $resolved.diagnostic
    return (Complete-AtlasJobReport -Job $Job -Config $Config -Result $resolved `
        -FailureStage $resolved.failure_stage -Diagnostic $resolved.diagnostic -JournalPath $JournalPath)
}

function Invoke-AtlasJobExecution {
    <#
    .SYNOPSIS
    Executes one job end to end and reports the result to GitHub.
    .DESCRIPTION
    The order is fixed: create the Check Run, execute the workload, collect
    the result, delete the VM, then complete the Check Run. The VM is deleted
    before reporting is attempted, so a GitHub outage cannot leave a worker
    running.

    The function returns the job's terminal state. It never returns success
    for a workload that did not produce the expected result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][object]$Workload,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$JournalPath
    )

    $github = $Config.github
    $atlas = $Config.atlas
    $reattaching = [string]$Job.state -eq 'QUEUED' -and
        -not [string]::IsNullOrWhiteSpace([string]$Job.github_check_run_id)
    $appId = [Environment]::GetEnvironmentVariable([string]$github.app_id_env)
    $privateKeyPath = [Environment]::GetEnvironmentVariable([string]$github.private_key_path_env)
    if (-not $reattaching -and
        ([string]::IsNullOrWhiteSpace($appId) -or [string]::IsNullOrWhiteSpace($privateKeyPath))) {
        $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
            -FailureStage 'github_auth' -Diagnostic 'The GitHub App credentials are not configured.'
        return $Job
    }

    # A recovered running guest already has a Check Run. Reattach and clean
    # up that guest even during a GitHub outage; reporting can retry later.
    $token = $null
    if (-not $reattaching) {
    # 1. Report that the job exists before doing any work.
    try {
        $token = Get-AtlasApiToken -InstallationId $Job.installation_id -AppId $appId `
            -PrivateKeyPath $privateKeyPath -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
    } catch {
        $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
            -FailureStage 'github_auth' -Diagnostic 'Could not obtain an installation token.'
        return $Job
    }

    # The signed webhook names both a mutable repository path and an immutable
    # ID. Resolve that path with the installation token before using it for
    # Checks, so a rename or name reuse cannot steer a job to another repo.
    try {
        $repository = Get-AtlasRepositoryMetadata -RepositoryFullName ([string]$Job.repository_full_name) `
            -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
    } catch {
        $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
            -FailureStage 'github_api' -Diagnostic 'The repository identity could not be confirmed with GitHub.'
        return $Job
    }
    if ($null -eq $repository -or [string]$repository.id -cne [string]$Job.repository_id -or
        [string]$repository.full_name -ine [string]$Job.repository_full_name) {
        $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REJECTED' `
            -FailureStage 'github_authorization' -Diagnostic 'The repository identity no longer matches GitHub.'
        return $Job
    }

    # This App endpoint requires an App JWT, not an installation token.
    # The delivery named an installation. Confirm with GitHub that this
    # installation really covers this repository before any workload runs.
    # The check fails closed: an installation that does not cover the
    # repository, and a question that could not be answered, both stop the
    # job here.
    $appJwt = New-AtlasAppJwt -PrivateKeyPath $privateKeyPath -AppId $appId
    $authority = Test-AtlasRepositoryAuthorized -InstallationId ([string]$Job.installation_id) `
        -RepositoryFullName ([string]$Job.repository_full_name) -Config $Config -Token $appJwt `
        -CacheSeconds ([int]$Config.jobs.installation_cache_seconds)
    if (-not $authority.authorized) {
        if ([string]$authority.reason -eq 'unreachable') {
            $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
                -FailureStage 'github_api' `
                -Diagnostic 'The installation could not be confirmed with GitHub.'
        } else {
            $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REJECTED' `
                -FailureStage 'github_authorization' `
                -Diagnostic 'The installation does not cover this repository.'
        }
        return $Job
    }

    try {
        # A previous POST may have succeeded just before this process died.
        # GitHub's external_id is a reference, not a uniqueness constraint;
        # ambiguous or unavailable lookups stop execution rather than create
        # a possibly conflicting second Check Run.
        $visibilityAttempts = if ([string]$Job.state -eq 'CHECK_CREATING') { 5 } else { 1 }
        $checkRunId = Find-AtlasCheckRunByJobId -RepositoryFullName $Job.repository_full_name `
            -CommitSha $Job.commit_sha -CheckName ([string]$github.check_name) -JobId $Job.job_id `
            -AppId ([long]$appId) -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent) `
            -VisibilityAttempts $visibilityAttempts
        if ($null -eq $checkRunId -and [string]$Job.state -eq 'CHECK_CREATING') {
            throw 'A previous Check Run creation has no confirmed remote result.'
        }
        if ($null -eq $checkRunId) {
            # This marker is durable before the non-idempotent remote POST.
            # On restart, an uncertain result may be looked up but is never
            # posted a second time if GitHub has not made it visible.
            $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'CHECK_CREATING'
            $checkRunId = New-AtlasCheckRun -RepositoryFullName $Job.repository_full_name `
                -CommitSha $Job.commit_sha -CheckName ([string]$github.check_name) -JobId $Job.job_id `
                -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
                -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
        }
    } catch {
        $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
            -FailureStage 'github_api' -Diagnostic 'Could not create the check run.'
        return $Job
    }
    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'STARTING' -CheckRunId ([string]$checkRunId)
    try {
        $null = Set-AtlasCheckRunInProgress -RepositoryFullName $Job.repository_full_name `
            -CheckRunId $checkRunId -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
    } catch {
        # Reporting is retried later; the execution still proceeds.
        Write-AtlasLog -Level 'warn' -Event 'check_run_update_failed' -Fields @{
            job_id = $Job.job_id; check_run_id = $checkRunId
        }
    }
    } else {
        $checkRunId = [long]$Job.github_check_run_id
    }

    $vmName = Get-AtlasVmName -JobKey $Job.job_id -Prefix ([string]$atlas.vm_name_prefix)
    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'RUNNING'

    # The policy version is a human label. Its bytes can change while the
    # service and adapter are running, so require the accepted job, this worker
    # and the adapter to agree on the loaded policy before any guest executes.
    $localFingerprint = Get-AtlasPolicyFingerprint
    if ([string]::IsNullOrWhiteSpace([string]$Job.policy_fingerprint) -or
        [string]$Job.policy_fingerprint -cne $localFingerprint) {
        return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
            -PipeSecret $PipeSecret -VmName $vmName -State 'FAILED' -FailureStage 'policy' `
            -Diagnostic 'The accepted workload policy no longer matches the worker policy.')
    }
    $health = $null
    try {
        $health = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret `
            -Request @{ verb = 'health' }
    } catch {
        return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
            -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
            -FailureStage 'atlas_adapter' -Diagnostic 'The Atlas adapter did not confirm its policy.')
    }
    if (-not $health.ok -or [string]$health.policy_fingerprint -cne $localFingerprint) {
        return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
            -PipeSecret $PipeSecret -VmName $vmName -State 'FAILED' -FailureStage 'policy' `
            -Diagnostic 'The Atlas adapter workload policy does not match the accepted policy.')
    }

    $submit = $null
    try {
        # Only the workload identifier crosses the boundary. The adapter
        # resolves the payload, size and deadline from its own policy copy, so
        # this side cannot even state what should run.
        $request = @{
            verb = 'submit'
            vm = $vmName
            workload_id = $Workload.WorkloadId
        }
        # A second line of defence on the object that actually crosses the
        # boundary: a request that names a command, a path, an image or a
        # size is refused before it is sent.
        if (-not (Test-AtlasPolicyRequest -Request ([pscustomobject]$request))) {
            throw 'The request carries a field that may not cross the boundary.'
        }
        $submit = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request $request
    } catch {
        return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
            -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
            -FailureStage 'atlas_adapter' -Diagnostic 'The Atlas adapter did not accept the workload.')
    }
    if (-not $submit.ok) {
        # The adapter names the stage it refused at. A reply that does not
        # name one is still a refusal, and is recorded as one.
        $stage = 'atlas_adapter'
        if ($null -ne $submit.PSObject.Properties['stage'] -and
            [string]$submit.stage -in @('initialize', 'configure', 'start', 'run', 'stop', 'worker', 'protocol', 'shutdown', 'cleanup')) {
            $stage = [string]$submit.stage
        }
        return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
            -PipeSecret $PipeSecret -VmName $vmName -State 'FAILED' `
            -FailureStage $stage -Diagnostic 'The Atlas adapter refused the workload.')
    }

    # 2. Poll for the terminal snapshot, honouring the job timeout.
    $timeout = if ($reattaching) {
        ([DateTimeOffset]::Parse([string]$Job.started_at)).UtcDateTime.AddMilliseconds([int]$Workload.JobTimeoutMs)
    } else {
        [DateTime]::UtcNow.AddMilliseconds([int]$Workload.JobTimeoutMs)
    }
    $snapshot = $submit.snapshot
    $cancelled = $false
    $timedOut = $false
    while ($true) {
        if (Test-AtlasJobCancelled -JobId ([string]$Job.job_id)) { $cancelled = $true; break }
        if ([DateTime]::UtcNow -ge $timeout) { $timedOut = $true; break }
        Start-Sleep -Milliseconds 50
        try {
            $probe = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request @{
                verb = 'result'
                vm = $vmName
            }
        } catch {
            return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
                -FailureStage 'atlas_adapter' -Diagnostic 'The Atlas adapter stopped answering.')
        }
        if (-not $probe.ok) {
            return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -State 'FAILED' `
                -FailureStage 'run' -Diagnostic 'The Atlas adapter could not inspect the workload.')
        }
        $snapshot = $probe.snapshot
        if ($probe.terminal) { break }
    }

    if ($cancelled) {
        try {
            # The stop reply is the terminal snapshot. Resolving the stale
            # pre-cancel snapshot would report a running VM as an unexpected
            # failure instead of a cancellation.
            $cancelReply = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request @{
                verb = 'cancel'; vm = $vmName
            }
            if ($cancelReply.ok -and $null -ne $cancelReply.snapshot) {
                $snapshot = $cancelReply.snapshot
            }
        } catch { }
    }

    $resolved = Resolve-AtlasJobResult -Workload $Workload -Snapshot $snapshot `
        -CancellationRequested $cancelled -TimedOut $timedOut

    # 3. Release the VM before recording a potentially successful result.
    #    If this process dies during cleanup, restart reconciliation reports
    #    an infrastructure failure instead of an unconfirmed success.
    $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
        -PipeSecret $PipeSecret -VmName $vmName
    $resolved.cleanup = $cleanup
    if ($cleanup -ne 'released') {
        $resolved.job_state = 'SUPERVISOR_LOST'
        $resolved.outcome = 'failed'
        $resolved.failure_stage = 'cleanup'
        $resolved.diagnostic = 'The Atlas VM cleanup could not be confirmed.'
    }

    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'COLLECTING_RESULT' `
        -Result $resolved -FailureStage $resolved.failure_stage -Note $resolved.diagnostic

    # 4. Report the result.
    return (Complete-AtlasJobReport -Job $Job -Config $Config -Result $resolved `
        -FailureStage $resolved.failure_stage -Diagnostic $resolved.diagnostic -JournalPath $JournalPath)
}

function Complete-AtlasJobReport {
    <#
    .SYNOPSIS
    Reports a job's durable result to GitHub as a completed Check Run.
    .DESCRIPTION
    The result is already durable when this is called, so a GitHub outage moves
    the job to REPORTING_FAILED rather than losing the result. The same
    function serves the normal path and the reconciliation path after a
    restart.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][object]$Result,
        [AllowNull()]$FailureStage,
        [AllowNull()]$Diagnostic,
        [Parameter(Mandatory)][string]$JournalPath,
        [AllowNull()]$CheckRunId,
        [ValidateRange(1, 4)][int]$MaxApiAttempts = 1,
        [ValidateRange(1, 20)][int]$ApiTimeoutSeconds = 5
    )

    $github = $Config.github
    $appId = [Environment]::GetEnvironmentVariable([string]$github.app_id_env)
    $privateKeyPath = [Environment]::GetEnvironmentVariable([string]$github.private_key_path_env)
    if ([string]::IsNullOrWhiteSpace($appId) -or [string]::IsNullOrWhiteSpace($privateKeyPath)) {
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
            -FailureStage 'github_auth' -DiagnosticReference 'GitHub reporting pending')
    }
    if ([string]::IsNullOrWhiteSpace($CheckRunId)) { $CheckRunId = [string]$Job.github_check_run_id }
    if ([string]::IsNullOrWhiteSpace([string]$CheckRunId)) {
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'FAILED' `
            -FailureStage 'github_api' -Diagnostic 'No check run exists for this job.')
    }

    $conclusion = Get-AtlasCheckConclusion -State ([string]$Result.job_state)
    $summary = Format-AtlasCheckOutput -Job $Job -Result $Result `
        -FailureStage $FailureStage -Diagnostic $Diagnostic
    $title = "Atlas Virtualization Check: $conclusion"
    try {
        $token = Get-AtlasApiToken -InstallationId $Job.installation_id -AppId $appId -PrivateKeyPath $privateKeyPath `
            -ApiBaseUrl ([string]$github.api_base_url) -ApiVersion ([string]$github.api_version) `
            -UserAgent ([string]$github.user_agent) -MaxAttempts $MaxApiAttempts `
            -TimeoutSeconds $ApiTimeoutSeconds
        # A report may be retried long after the Check Run was created. Recheck
        # the name-to-ID mapping before every PATCH, including startup recovery.
        $repository = Get-AtlasRepositoryMetadata -RepositoryFullName ([string]$Job.repository_full_name) `
            -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent) `
            -MaxAttempts $MaxApiAttempts -TimeoutSeconds $ApiTimeoutSeconds
        if ($null -eq $repository -or [string]$repository.id -cne [string]$Job.repository_id -or
            [string]$repository.full_name -ine [string]$Job.repository_full_name) {
            throw 'The repository identity no longer matches GitHub.'
        }
        $null = Complete-AtlasCheckRun -RepositoryFullName $Job.repository_full_name -CheckRunId ([long]$CheckRunId) `
            -Conclusion $conclusion -Title $title -Summary $summary -Token $token `
            -ApiBaseUrl ([string]$github.api_base_url) -ApiVersion ([string]$github.api_version) `
            -UserAgent ([string]$github.user_agent) -MaxAttempts $MaxApiAttempts `
            -TimeoutSeconds $ApiTimeoutSeconds
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To ([string]$Result.job_state) `
            -Result $Result -FailureStage $FailureStage -DiagnosticReference $title -Note $Diagnostic)
    } catch {
        Write-AtlasLog -Level 'warn' -Event 'check_run_completion_deferred' -Fields @{
            job_id = $Job.job_id; check_run_id = $CheckRunId
        }
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
            -Result $Result -FailureStage $FailureStage -DiagnosticReference $title -Note $Diagnostic)
    }
}

function Invoke-AtlasJobReconciliation {
    <#
    .SYNOPSIS
    Resolves every non-terminal job left behind by a restart.
    .DESCRIPTION
    A job is never left ambiguous. A job that already collected its result is
    reported. A job whose guest is still running is requeued and reattached; the
    adapter's submit is idempotent, so no second execution happens. A job whose
    guest has disappeared is failed explicitly.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Jobs,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$PolicyPath
    )

    $null = Import-AtlasPolicy -Path $PolicyPath
    $atlas = $Config.atlas
    $reconciled = [System.Collections.Generic.List[object]]::new()
    foreach ($job in $Jobs.Values) {
        $state = [string]$job.state
        if (Test-AtlasTerminalState -State $state) {
            if ($state -eq 'REPORTING_FAILED' -and $null -ne $job.result) {
                $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $job.result `
                    -FailureStage ([string]$job.failure_stage) -Diagnostic $null -JournalPath $JournalPath
                Write-AtlasLog -Level 'info' -Event 'reconciliation_reported' -Fields @{ job_id = $job.job_id }
            }
            continue
        }
        if ($state -in @('QUEUED', 'VALIDATED', 'CHECK_CREATING')) {
            $reconciled.Add($job)
            continue
        }
        if ($state -eq 'COLLECTING_RESULT') {
            if ($null -ne $job.result) {
                $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $job.result `
                    -FailureStage ([string]$job.failure_stage) -Diagnostic $null -JournalPath $JournalPath
            } else {
                $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'SUPERVISOR_LOST' `
                    -FailureStage 'atlas_adapter' -Note 'The collected result was missing after restart.'
            }
            continue
        }
        # STARTING or RUNNING: ask Atlas what happened to the guest.
        $vmName = Get-AtlasVmName -JobKey $job.job_id -Prefix ([string]$atlas.vm_name_prefix)
        $probe = $null
        try {
            $probe = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request @{
                verb = 'result'; vm = $vmName
            }
        } catch { }
        if ($null -eq $probe -or -not $probe.ok) {
            $null = Complete-AtlasExecutionFailure -Job $job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
                -FailureStage 'atlas_adapter' -Diagnostic 'The guest could not be located after a restart.'
            continue
        }
        if ($probe.terminal) {
            $null = Complete-AtlasRecoveredTerminalGuest -Job $job -Config $Config `
                -JournalPath $JournalPath -PipeSecret $PipeSecret -VmName $vmName -Snapshot $probe.snapshot
            continue
        }
        # The guest is still running: reattach without executing it again.
        $job = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'QUEUED' -Note 'requeued after a restart'
        $reconciled.Add($job)
    }
    # The list is returned wrapped, so that an empty reconciliation reaches
    # the caller as an empty list rather than as nothing.
    return , $reconciled
}

function Start-AtlasJobWorker {
    <#
    .SYNOPSIS
    Runs one job to completion on its own thread.
    .DESCRIPTION
    The worker runs in its own runspace, so that several jobs may execute at
    once. Everything the workers share - the queue, the token cache, the
    cancellation registry and the journal - is a process-wide concurrent
    object or a file, and nothing is shared through module state.

    The policy table is loaded in the worker's own runspace, because each
    runspace has its own copy of the module that holds it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Item,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$PolicyPath
    )

    $job = $Item.job
    try {
        $null = Import-AtlasPolicy -Path $PolicyPath
        $workload = Resolve-AtlasWorkload -WorkloadId ([string]$job.workload_id)
        $null = Invoke-AtlasJobExecution -Job $job -Config $Config -Workload $workload `
            -PipeSecret $PipeSecret -JournalPath $JournalPath
    } catch {
        Write-AtlasLog -Level 'error' -Event 'job_execution_failed' -Fields @{
            job_id = $job.job_id; error_type = $_.Exception.GetType().Name
        }
        try {
            if (Test-AtlasTerminalState -State ([string]$job.state)) { return }
            $vmName = Get-AtlasVmName -JobKey $job.job_id -Prefix ([string]$Config.atlas.vm_name_prefix)
            if ([string]$job.state -eq 'QUEUED' -and
                -not [string]::IsNullOrWhiteSpace([string]$job.github_check_run_id)) {
                # A recovered guest can be queued with an existing Check Run.
                $job = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'RUNNING'
            }
            if ([string]$job.state -in @('STARTING', 'RUNNING')) {
                $null = Complete-AtlasExecutionFailure -Job $job -Config $Config -JournalPath $JournalPath `
                    -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
                    -FailureStage 'worker' -Diagnostic 'The Atlas job worker stopped unexpectedly.'
            } elseif ([string]$job.state -eq 'COLLECTING_RESULT') {
                # The guest may still exist if the exception occurred during cleanup.
                $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$Config.atlas.pipe_name) `
                    -PipeSecret $PipeSecret -VmName $vmName
                $result = [pscustomobject]@{
                    job_state = 'SUPERVISOR_LOST'; outcome = 'failed'; vm_lifecycle = 'unknown'
                    guest_result = 'unknown'; resource_policy = 'within policy'; cleanup = $cleanup
                    failure_stage = 'worker'; diagnostic = 'The Atlas job worker stopped unexpectedly.'
                }
                $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $result `
                    -FailureStage 'worker' -Diagnostic $result.diagnostic -JournalPath $JournalPath
            } else {
                # No guest was started and there may be no remote Check Run.
                $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'FAILED' `
                    -FailureStage 'worker' -Diagnostic 'The Atlas job worker stopped unexpectedly.'
            }
        } catch {
            Write-AtlasLog -Level 'error' -Event 'job_failure_record_failed' -Fields @{
                job_id = $job.job_id; error_type = $_.Exception.GetType().Name
            }
            throw
        }
    } finally {
        # A cancellation is meaningful only while this worker owns the job.
        # Coordinate with the control pipe so a late request cannot be left
        # behind after the worker has already removed its registry entry.
        [System.Threading.Monitor]::Enter($job)
        try {
            $removed = $false
            $null = (Get-AtlasSharedState).Cancellations.TryRemove([string]$job.job_id, [ref]$removed)
        } finally {
            [System.Threading.Monitor]::Exit($job)
        }
    }
}

function Start-AtlasJobWorkerLoop {
    <#
    .SYNOPSIS
    Takes jobs from the queue and runs them until the pool is stopped.
    .DESCRIPTION
    The caller loads the modules: this loop runs in a runspace of its own,
    and a runspace has to load them for itself.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Queue,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$IntegrationRoot
    )

    while ($true) {
        $item = $null
        if ($Queue.TryDequeue([ref]$item)) {
            Start-AtlasJobWorker -Item $item -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -PolicyPath $PolicyPath
        } else {
            Start-Sleep -Milliseconds 25
        }
    }
}

function Get-AtlasReportRetryDelaySeconds {
    <#
    .SYNOPSIS
    Bounds retry pressure when GitHub remains unavailable.
    .DESCRIPTION
    The first pending report is still retried on the next ten-second sweep.
    Each failed retry then doubles the delay up to fifteen minutes. The
    schedule is process-local; restart may make one attempt sooner.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateRange(0, [int]::MaxValue)][int]$RetryCount)

    $exponent = [Math]::Min(7, $RetryCount)
    return [int][Math]::Min(900, 10 * [Math]::Pow(2, $exponent))
}

function Start-AtlasJobManager {
    <#
    .SYNOPSIS
    Starts the worker pool and supervises it.
    .DESCRIPTION
    The pool holds 'max_concurrent' workers, each in its own runspace, each
    taking jobs from the same queue. The concurrency is therefore the
    configured one, not one.

    The pool uses only the PowerShell SDK that ships with the host: a
    background job module would add a dependency that the host is removing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Queue,
        [Parameter(Mandatory)][object]$Jobs,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$IntegrationRoot
    )

    $max = [int]$Config.jobs.max_concurrent
    if ($max -lt 1) { $max = 1 }
    $pool = [System.Collections.Generic.List[object]]::new()
    for ($index = 0; $index -lt $max; $index++) {
        $shell = [PowerShell]::Create()
        $null = $shell.AddScript({
            param($Queue, $Config, $JournalPath, $PipeSecret, $PolicyPath, $IntegrationRoot)
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.policy.psm1') -Force
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1') -Force
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.checks.psm1') -Force
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force
            Import-Module (Join-Path $IntegrationRoot 'atlasgithub.service.psm1') -Force
            Start-AtlasJobWorkerLoop -Queue $Queue -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -PolicyPath $PolicyPath -IntegrationRoot $IntegrationRoot
        })
        foreach ($argument in @($Queue, $Config, $JournalPath, $PipeSecret, $PolicyPath, $IntegrationRoot)) {
            $null = $shell.AddArgument($argument)
        }
        $handle = $shell.BeginInvoke()
        $pool.Add([pscustomobject]@{ Shell = $shell; Handle = $handle; Reported = $false })
    }
    Write-AtlasLog -Level 'info' -Event 'job_pool_started' -Fields @{ workers = $max }

    $nextReportSweep = [DateTimeOffset]::UtcNow.AddSeconds(10)
    $reportCursor = 0
    $reportNextAttempt = @{}
    while ($true) {
        Start-Sleep -Milliseconds 500
        for ($index = 0; $index -lt $pool.Count; $index++) {
            if ($pool[$index].Reported) { continue }
            $state = [string]$pool[$index].Shell.InvocationStateInfo.State
            if (-not $pool[$index].Handle.IsCompleted) { continue }
            $pool[$index].Reported = $true
            Write-AtlasLog -Level 'error' -Event 'job_worker_stopped' -Fields @{
                worker = $index; state = $state
            }
            # A missing worker can leave accepted jobs in the queue forever.
            # Stop the manager so the ingress loop can stop accepting work;
            # the durable journal is reconciled when the service restarts.
            throw 'An Atlas GitHub job worker stopped unexpectedly.'
        }
        if ([DateTimeOffset]::UtcNow -ge $nextReportSweep) {
            $nextReportSweep = [DateTimeOffset]::UtcNow.AddSeconds(10)
            $now = [DateTimeOffset]::UtcNow
            $pending = @($Jobs.Values | Where-Object {
                [string]$_.state -eq 'REPORTING_FAILED' -and $null -ne $_.result -and
                    (-not $reportNextAttempt.ContainsKey([string]$_.job_id) -or
                        $reportNextAttempt[[string]$_.job_id] -le $now)
            })
            if ($pending.Count -gt 0) {
                $job = $pending[$reportCursor % $pending.Count]
                $reportCursor++
                try {
                    $null = Add-AtlasReportRetry -JournalPath $JournalPath -Job $job
                    $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $job.result `
                        -FailureStage ([string]$job.failure_stage) -Diagnostic $null -JournalPath $JournalPath `
                        -MaxApiAttempts 1 -ApiTimeoutSeconds 5
                } catch {
                    Write-AtlasLog -Level 'warn' -Event 'report_retry_failed' -Fields @{
                        job_id = $job.job_id; error_type = $_.Exception.GetType().Name
                    }
                } finally {
                    if ([string]$job.state -eq 'REPORTING_FAILED') {
                        $delay = Get-AtlasReportRetryDelaySeconds -RetryCount ([int]$job.retry_count)
                        $reportNextAttempt[[string]$job.job_id] = [DateTimeOffset]::UtcNow.AddSeconds($delay)
                    } else {
                        $reportNextAttempt.Remove([string]$job.job_id)
                    }
                }
            }
        }
    }
}

function Start-AtlasControlPipe {
    <#
    .SYNOPSIS
    Serves the local control endpoint: cancellation and job status.
    .DESCRIPTION
    The control endpoint is a Windows named pipe restricted to the current
    user and SYSTEM, guarded by the per-instance shared secret. It is not
    reachable from the network, and it never carries a GitHub credential.

    It exists so that a cancellation is reachable from outside the webhook
    request: a GitHub event may ask for a workload to run, and something else
    has to be able to stop it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [Parameter(Mandatory)][string]$Secret,
        [Parameter(Mandatory)][object]$Jobs,
        [Parameter(Mandatory)][System.Threading.CancellationTokenSource]$Shutdown
    )

    $pipe = Start-AtlasPipeServer -PipeName $PipeName
    Write-AtlasLog -Level 'info' -Event 'control_pipe_started' -Fields @{ pipe = $PipeName }
    try {
        while ($true) {
            try {
                $pipe.WaitForConnectionAsync($Shutdown.Token).GetAwaiter().GetResult()
            } catch [System.OperationCanceledException] {
                break
            }
            $payload = ''
            try {
                $line = Read-AtlasPipeLine -Stream $pipe -MaxBytes 16384 -TimeoutMilliseconds 10000
                if ([string]::IsNullOrWhiteSpace($line)) { throw 'The control request was empty.' }
                $envelope = $line | ConvertFrom-Json
                if (-not (Get-AtlasConstantTimeEquals -Left ([string]$envelope.secret) -Right $Secret)) {
                    throw 'The control secret did not verify.'
                }
                $request = $envelope.request
                $operation = [string]$request.op
                switch ($operation) {
                    'cancel' {
                        $jobId = [string]$request.job_id
                        if ($jobId -notmatch '^[0-9a-f]{32}$') { throw 'The job identifier is malformed.' }
                        $null = Request-AtlasJobCancellation -JobId $jobId -Jobs $Jobs
                        $payload = @{ ok = $true; reply = @{ cancelled = $true; job_id = $jobId } } |
                            ConvertTo-Json -Compress -Depth 6
                    }
                    'status' {
                        $jobId = [string]$request.job_id
                        $state = 'unknown'
                        if ($Jobs.ContainsKey($jobId)) { $state = [string]$Jobs[$jobId].state }
                        $payload = @{ ok = $true; reply = @{ job_id = $jobId; state = $state } } |
                            ConvertTo-Json -Compress -Depth 6
                    }
                    default { throw "Unknown control operation '$operation'." }
                }
            }
            catch {
                $payload = @{ ok = $false; error = 'The control request was rejected.' } | ConvertTo-Json -Compress -Depth 4
                Write-AtlasLog -Level 'warn' -Event 'control_request_rejected' -Fields @{
                    error_type = $_.Exception.GetType().Name
                }
            }
            finally {
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
                    $pipe.Write($bytes, 0, $bytes.Length)
                    $pipe.Flush()
                } catch { }
                try { $pipe.Disconnect() } catch { }
            }
        }
    }
    finally {
        try { $pipe.Dispose() } catch { }
        Write-AtlasLog -Level 'info' -Event 'control_pipe_stopped' -Fields @{}
    }
}

Export-ModuleMember -Function @(
    'New-AtlasJobQueue', 'Assert-AtlasRecoveryCapacity', 'Get-AtlasApiToken', 'Test-AtlasWorkloadExpectation', 'Resolve-AtlasJobResult',
    'Invoke-AtlasJobExecution', 'Complete-AtlasJobReport', 'Complete-AtlasRecoveredTerminalGuest',
    'Invoke-AtlasJobReconciliation',
    'Start-AtlasJobWorker', 'Start-AtlasJobWorkerLoop',
    'Start-AtlasJobManager', 'Get-AtlasReportRetryDelaySeconds',
    'Request-AtlasJobCancellation', 'Test-AtlasJobCancelled',
    'Start-AtlasControlPipe', 'Test-AtlasRepositoryAuthorized'
)
