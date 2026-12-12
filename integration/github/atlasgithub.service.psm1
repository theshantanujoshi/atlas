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

    When a journal path is supplied, the request is also written to the
    durable job record. The process-wide registry does not survive a restart;
    without the durable flag, a restart could resume work that an operator had
    already cancelled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][object]$Jobs,
        [AllowEmptyString()][string]$JournalPath = ''
    )

    if (-not $Jobs.ContainsKey($JobId)) { throw 'The job does not exist.' }
    $job = $Jobs[$JobId]
    [System.Threading.Monitor]::Enter($job)
    try {
        if (Test-AtlasTerminalState -State ([string]$job.state)) {
            throw 'The job is already terminal.'
        }
        if (-not [string]::IsNullOrWhiteSpace($JournalPath)) {
            $null = Add-AtlasCancelRequest -JournalPath $JournalPath -Job $job
        } else {
            $job | Add-Member -NotePropertyName cancel_requested -NotePropertyValue $true -Force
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
    Reports whether a job has been asked to stop, in memory or durably.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobId,
        [AllowNull()][object]$Job = $null
    )

    $state = Get-AtlasSharedState
    if ($state.Cancellations.ContainsKey($JobId) -and [bool]$state.Cancellations[$JobId]) {
        return $true
    }
    if ($null -ne $Job) { return (Test-AtlasJobCancellationRequested -Job $Job) }
    return $false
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
    $raxText = if ($null -ne $Snapshot.PSObject.Properties['rax']) { [string]$Snapshot.rax } else { '' }
    $observedRax = [uint64]0
    if (-not [uint64]::TryParse($raxText, [ref]$observedRax) -or
        $observedRax -ne [uint64]$Workload.ExpectRax) {
        $failures.Add("rax=$raxText, expected=$($Workload.ExpectRax)")
    }
    $outputHex = if ($null -ne $Snapshot.PSObject.Properties['output_hex']) {
        [string]$Snapshot.output_hex
    } else { '' }
    if ($null -eq $Snapshot.PSObject.Properties['output_hex'] -or
        $outputHex.Length % 2 -ne 0 -or $outputHex -cnotmatch '^[0-9a-fA-F]*$') {
        $failures.Add('console output was missing or malformed')
    } elseif ($outputHex.Length / 2 -gt [uint32]$Workload.MaxConsoleBytes) {
        $failures.Add('console output exceeded the workload policy')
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

    Normal delivery admission can cache this answer briefly so the external
    request path does not need a second API call. Recovery and Check Run
    reporting pass CacheSeconds=0 and always ask GitHub again.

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
        [int]$CacheSeconds = 60,
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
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
            -UserAgent ([string]$github.user_agent) -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds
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

    $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$Config.atlas.pipe_name) `
        -PipeSecret $PipeSecret -VmName $VmName -StopFirst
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
        [Parameter(Mandatory)][string]$VmName,
        [switch]$StopFirst
    )

    if ($StopFirst) {
        try {
            $null = Invoke-AtlasPipeRequest -PipeName $PipeName -Secret $PipeSecret -Request @{
                verb = 'cancel'; vm = $VmName
            }
        } catch {
            # A guest that is not running cannot be stopped. The delete below
            # still has to succeed before cleanup can be reported.
        }
    }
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

function Complete-AtlasCancelledExecution {
    <#
    .SYNOPSIS
    Resolves a job whose cancellation request is durable.
    .DESCRIPTION
    A cancellation that a worker has not yet observed is written to the
    journal, so recovery must honour it. The guest is stopped and deleted
    before the Check Run is completed, so a restart cannot leave cancelled
    work running or report success for it.

    The three cleanup cases are kept distinct: a guest that exists is stopped
    and deleted, a guest that the adapter reports absent is already gone, and
    a never-started job has nothing to release. An adapter that cannot be
    reached leaves cleanup unconfirmed and the job becomes SUPERVISOR_LOST.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][string]$PipeSecret,
        [Parameter(Mandatory)][string]$VmName,
        [switch]$GuestMayExist,
        [switch]$GuestAbsent
    )

    $cleanup = 'not created'
    $lifecycle = 'unknown'
    if ($GuestAbsent) {
        $cleanup = 'released'
        $lifecycle = 'stopped'
    } elseif ($GuestMayExist) {
        $inspection = $null
        try {
            $inspection = Invoke-AtlasPipeRequest -PipeName ([string]$Config.atlas.pipe_name) `
                -Secret $PipeSecret -Request @{ verb = 'inspect'; vm = $VmName }
        } catch {
            $cleanup = 'delete unreachable'
        }
        if ($null -ne $inspection) {
            if ($inspection.ok -and $null -ne $inspection.snapshot) {
                $lifecycle = [string]$inspection.snapshot.state
                $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$Config.atlas.pipe_name) `
                    -PipeSecret $PipeSecret -VmName $VmName -StopFirst
            } else {
                # The adapter answered that no guest exists under this name.
                $cleanup = 'released'
                $lifecycle = 'stopped'
            }
        }
    }

    if ($cleanup -notin @('released', 'not created')) {
        $result = [pscustomobject]@{
            job_state = 'SUPERVISOR_LOST'; failure_stage = 'cleanup'
            diagnostic = 'The cancelled Atlas VM cleanup could not be confirmed.'
            outcome = 'failed'; vm_lifecycle = 'unknown'
            guest_result = 'unknown'; resource_policy = 'within policy'; cleanup = $cleanup
        }
    } else {
        $result = [pscustomobject]@{
            job_state = 'CANCELLED'; failure_stage = $null
            diagnostic = 'The job was cancelled.'
            outcome = 'cancelled'; vm_lifecycle = $lifecycle
            guest_result = 'cancelled'; resource_policy = 'within policy'; cleanup = $cleanup
        }
    }

    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'COLLECTING_RESULT' `
        -Result $result -FailureStage $result.failure_stage -Note $result.diagnostic
    return (Complete-AtlasJobReport -Job $Job -Config $Config -Result $result `
        -FailureStage $result.failure_stage -Diagnostic $result.diagnostic -JournalPath $JournalPath)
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

function Set-AtlasPrecheckFailure {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][ValidateSet('FAILED', 'REJECTED')][string]$State,
        [Parameter(Mandatory)][string]$FailureStage,
        [Parameter(Mandatory)][string]$Diagnostic
    )
    # The webhook has already returned 202. Until GitHub has received a
    # terminal Check Run, this is a recoverable reporting failure, not a
    # terminal local job with no visible result.
    $result = [pscustomobject]@{
        job_state = $State; outcome = 'failed'; vm_lifecycle = 'unknown'
        guest_result = 'not completed'; resource_policy = 'unknown'
        cleanup = 'unknown'; failure_stage = $FailureStage
        diagnostic = $Diagnostic
    }
    return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
        -Result $result -FailureStage $FailureStage -Note $Diagnostic)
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
    $vmName = Get-AtlasVmName -JobKey $Job.job_id -Prefix ([string]$atlas.vm_name_prefix)
    $reattaching = [string]$Job.state -eq 'QUEUED' -and
        -not [string]::IsNullOrWhiteSpace([string]$Job.github_check_run_id)
    # A guest may already exist only when the journal says an earlier attempt
    # had started it. A pre-execution failure for such a job must release it;
    # a job that never started has nothing to release.
    $guestMayExist = $reattaching -or [string]$Job.state -in @('STARTING', 'RUNNING')

    $appId = [Environment]::GetEnvironmentVariable([string]$github.app_id_env)
    $privateKeyPath = [Environment]::GetEnvironmentVariable([string]$github.private_key_path_env)
    $appIdValue = 0L
    if ([string]::IsNullOrWhiteSpace($appId) -or [string]::IsNullOrWhiteSpace($privateKeyPath) -or
        -not [long]::TryParse([string]$appId, [ref]$appIdValue) -or $appIdValue -lt 1) {
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'FAILED' `
            -FailureStage 'github_auth' -Diagnostic 'The GitHub App credentials are not configured.'
        return $Job
    }

    # Reattaching never skips authorization. The journal is local state, but
    # the Check Run identifier, repository identity and installation grant are
    # all re-confirmed with GitHub before a recovered guest is touched or a
    # result is collected.
    try {
        $token = Get-AtlasApiToken -InstallationId $Job.installation_id -AppId $appId `
            -PrivateKeyPath $privateKeyPath -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
    } catch {
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'FAILED' `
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
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'FAILED' `
            -FailureStage 'github_api' -Diagnostic 'The repository identity could not be confirmed with GitHub.'
        return $Job
    }
    if ($null -eq $repository -or [string]$repository.id -cne [string]$Job.repository_id -or
        [string]$repository.full_name -ine [string]$Job.repository_full_name) {
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'REJECTED' `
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
        -CacheSeconds $(if ($reattaching) { 0 } else { Get-AtlasInstallationCacheSeconds -Config $Config })
    if (-not $authority.authorized) {
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        if ([string]$authority.reason -eq 'unreachable') {
            $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'FAILED' `
                -FailureStage 'github_api' `
                -Diagnostic 'The installation could not be confirmed with GitHub.'
        } else {
            $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'REJECTED' `
                -FailureStage 'github_authorization' `
                -Diagnostic 'The installation does not cover this repository.'
        }
        return $Job
    }

    # 1. Confirm the Check Run before doing any work. A stored identifier is
    # not trusted until GitHub confirms that it is this App's run for this
    # commit, name and job.
    $checkRunId = 0L
    $storedCheckId = [string]$Job.github_check_run_id
    try {
        if (-not [string]::IsNullOrWhiteSpace($storedCheckId)) {
            $remoteCheck = Get-AtlasCheckRun -RepositoryFullName ([string]$Job.repository_full_name) `
                -CheckRunId ([long]$storedCheckId) -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
                -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
            if ($null -eq $remoteCheck) {
                throw 'The Check Run recorded for this job no longer exists.'
            }
            if (-not (Test-AtlasCheckRunIdentity -CheckRun $remoteCheck -CommitSha ([string]$Job.commit_sha) `
                    -JobId ([string]$Job.job_id) -CheckName ([string]$github.check_name) -AppId $appIdValue)) {
                throw 'The stored Check Run does not belong to this job.'
            }
            $checkRunId = [long]$storedCheckId
        } else {
            # A previous POST may have succeeded just before this process died.
            # GitHub's external_id is a reference, not a uniqueness constraint;
            # ambiguous or unavailable lookups stop execution rather than create
            # a possibly conflicting second Check Run.
            $visibilityAttempts = if ([string]$Job.state -eq 'CHECK_CREATING') { 5 } else { 1 }
            $foundCheckId = Find-AtlasCheckRunByJobId -RepositoryFullName $Job.repository_full_name `
                -CommitSha $Job.commit_sha -CheckName ([string]$github.check_name) -JobId $Job.job_id `
                -AppId $appIdValue -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
                -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent) `
                -VisibilityAttempts $visibilityAttempts
            if ($null -eq $foundCheckId -and [string]$Job.state -eq 'CHECK_CREATING') {
                throw 'A previous Check Run creation has no confirmed remote result.'
            }
            if ($null -eq $foundCheckId) {
                # This marker is durable before the non-idempotent remote POST.
                # On restart, an uncertain result may be looked up but is never
                # posted a second time if GitHub has not made it visible.
                $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'CHECK_CREATING'
                $foundCheckId = New-AtlasCheckRun -RepositoryFullName $Job.repository_full_name `
                    -CommitSha $Job.commit_sha -CheckName ([string]$github.check_name) -JobId $Job.job_id `
                    -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
                    -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent)
            }
            $checkRunId = [long]$foundCheckId
        }
    } catch {
        if ($guestMayExist) {
            $null = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                -PipeSecret $PipeSecret -VmName $vmName -StopFirst
        }
        $Job = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $Job -State 'FAILED' `
            -FailureStage 'github_api' -Diagnostic 'Could not confirm the check run.'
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

    # 2. Start the workload, or reattach to the one an earlier attempt left.
    #    A reattaching job never calls submit: if the guest has disappeared, it
    #    fails closed instead of executing the workload a second time.
    $snapshot = $null
    $guestStarted = $reattaching
    $cancelled = Test-AtlasJobCancelled -JobId ([string]$Job.job_id) -Job $Job
    $timedOut = $false

    if ($reattaching) {
        try {
            $existing = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request @{
                verb = 'inspect'
                vm = $vmName
            }
        } catch {
            if ($cancelled) {
                return (Complete-AtlasCancelledExecution -Job $Job -Config $Config -JournalPath $JournalPath `
                    -PipeSecret $PipeSecret -VmName $vmName -GuestMayExist)
            }
            return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
                -FailureStage 'atlas_adapter' -Diagnostic 'The recovered Atlas guest could not be inspected.')
        }
        if (-not $existing.ok -or $null -eq $existing.snapshot) {
            if ($cancelled) {
                return (Complete-AtlasCancelledExecution -Job $Job -Config $Config -JournalPath $JournalPath `
                    -PipeSecret $PipeSecret -VmName $vmName -GuestAbsent)
            }
            return (Complete-AtlasExecutionFailure -Job $Job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -State 'SUPERVISOR_LOST' `
                -FailureStage 'cleanup' -Diagnostic 'The recovered Atlas guest no longer exists.')
        }
        $snapshot = $existing.snapshot
    } elseif (-not $cancelled) {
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
        $snapshot = $submit.snapshot
        $guestStarted = $true
    }

    # 3. Poll for the terminal snapshot, honouring the job timeout. A
    #    recovered job keeps its original deadline; a missing legacy timestamp
    #    is bounded from now rather than treated as an unlimited run.
    $timeoutBase = [DateTime]::UtcNow
    if ($reattaching -and -not [string]::IsNullOrWhiteSpace([string]$Job.started_at)) {
        try {
            $started = $Job.started_at
            if ($started -is [DateTimeOffset]) {
                $timeoutBase = $started.UtcDateTime
            } elseif ($started -is [DateTime]) {
                $timeoutBase = $started.ToUniversalTime()
            } else {
                $timeoutBase = [DateTimeOffset]::Parse([string]$started,
                    [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
            }
        } catch { }
    }
    $timeout = $timeoutBase.AddMilliseconds([int]$Workload.JobTimeoutMs)

    while (-not $cancelled -and -not $timedOut) {
        if ($null -ne $snapshot) {
            $snapshotState = [string]$snapshot.state
            if ($snapshotState -eq 'stopped' -or $snapshotState -eq 'failed') { break }
        }
        if (Test-AtlasJobCancelled -JobId ([string]$Job.job_id) -Job $Job) { $cancelled = $true; break }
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
    }

    if (($cancelled -or $timedOut) -and $guestStarted) {
        try {
            # The stop reply is the terminal snapshot. Resolving the stale
            # pre-cancel snapshot would report a running VM as an unexpected
            # failure instead of a cancellation or timeout.
            $cancelReply = Invoke-AtlasPipeRequest -PipeName ([string]$atlas.pipe_name) -Secret $PipeSecret -Request @{
                verb = 'cancel'; vm = $vmName
            }
            if ($cancelReply.ok -and $null -ne $cancelReply.snapshot) {
                $snapshot = $cancelReply.snapshot
            }
        } catch { }
    }

    # 4. Release the VM before recording a potentially successful result.
    #    If this process dies during cleanup, restart reconciliation reports
    #    an infrastructure failure instead of an unconfirmed success.
    $cleanup = 'not created'
    if ($guestStarted) {
        $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
            -PipeSecret $PipeSecret -VmName $vmName -StopFirst:($cancelled -or $timedOut)
    }

    if ($cleanup -notin @('released', 'not created')) {
        $resolved = [pscustomobject]@{
            job_state = 'SUPERVISOR_LOST'; failure_stage = 'cleanup'
            diagnostic = 'The Atlas VM cleanup could not be confirmed.'
            outcome = 'failed'; vm_lifecycle = 'unknown'
            guest_result = 'unknown'; resource_policy = 'within policy'; cleanup = $cleanup
        }
    } elseif ($timedOut) {
        $resolved = [pscustomobject]@{
            job_state = 'TIMED_OUT'; failure_stage = 'run'
            diagnostic = 'The workload did not finish within its job timeout.'
            outcome = 'timed_out'; vm_lifecycle = if ($null -ne $snapshot) { [string]$snapshot.state } else { 'unknown' }
            guest_result = 'not completed'; resource_policy = 'within policy'; cleanup = $cleanup
        }
    } elseif ($cancelled) {
        $resolved = [pscustomobject]@{
            job_state = 'CANCELLED'; failure_stage = $null
            diagnostic = 'The job was cancelled.'
            outcome = 'cancelled'; vm_lifecycle = if ($null -ne $snapshot) { [string]$snapshot.state } else { 'unknown' }
            guest_result = 'cancelled'; resource_policy = 'within policy'; cleanup = $cleanup
        }
    } else {
        $resolved = Resolve-AtlasJobResult -Workload $Workload -Snapshot $snapshot `
            -CancellationRequested $cancelled -TimedOut $timedOut
        $resolved.cleanup = $cleanup
    }

    $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'COLLECTING_RESULT' `
        -Result $resolved -FailureStage $resolved.failure_stage -Note $resolved.diagnostic

    # 5. Report the result.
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
    # A report that keeps failing is bounded. The durable result stays in the
    # journal, and the terminal REPORT_ABANDONED state says plainly that
    # GitHub was never told; it never turns into an apparent success.
    $maxReportAttempts = Get-AtlasReportAttemptLimit -Config $Config
    $retryCount = 0
    if ($null -ne $Job.PSObject.Properties['retry_count']) { $retryCount = [int]$Job.retry_count }
    if ([string]$Job.state -eq 'REPORTING_FAILED' -and $retryCount -ge $maxReportAttempts) {
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORT_ABANDONED' `
            -Note 'reporting retries exhausted')
    }
    $appId = [Environment]::GetEnvironmentVariable([string]$github.app_id_env)
    $privateKeyPath = [Environment]::GetEnvironmentVariable([string]$github.private_key_path_env)
    $appIdValue = 0L
    if ([string]::IsNullOrWhiteSpace($appId) -or [string]::IsNullOrWhiteSpace($privateKeyPath) -or
        -not [long]::TryParse([string]$appId, [ref]$appIdValue) -or $appIdValue -lt 1) {
        return (Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
            -FailureStage 'github_auth' -DiagnosticReference 'GitHub reporting pending')
    }
    if ([string]::IsNullOrWhiteSpace($CheckRunId)) { $CheckRunId = [string]$Job.github_check_run_id }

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
        # Installation access can be revoked while a guest is running or
        # while its durable result waits for GitHub. Recheck the grant before
        # every report, including retries for an existing Check Run.
        $jwt = New-AtlasAppJwt -PrivateKeyPath $privateKeyPath -AppId $appId
        $authority = Test-AtlasRepositoryAuthorized -InstallationId ([string]$Job.installation_id) `
            -RepositoryFullName ([string]$Job.repository_full_name) -Config $Config -Token $jwt `
            -CacheSeconds 0 -MaxAttempts $MaxApiAttempts -TimeoutSeconds $ApiTimeoutSeconds
        if (-not $authority.authorized) {
            throw 'The App installation no longer covers this repository.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$CheckRunId)) {
            # A job accepted by the webhook may fail before Check creation.
            # Recover reporting without re-executing the guest. A prior POST
            # is never repeated when its outcome is uncertain.
            $attempted = $null -ne $Job.PSObject.Properties['check_create_attempted'] -and
                [bool]$Job.check_create_attempted
            $found = Find-AtlasCheckRunByJobId -RepositoryFullName ([string]$Job.repository_full_name) `
                -CommitSha ([string]$Job.commit_sha) -CheckName ([string]$github.check_name) `
                -JobId ([string]$Job.job_id) -AppId $appIdValue -Token $token `
                -ApiBaseUrl ([string]$github.api_base_url) -ApiVersion ([string]$github.api_version) `
                -UserAgent ([string]$github.user_agent) `
                -MaxAttempts $MaxApiAttempts -TimeoutSeconds $ApiTimeoutSeconds `
                -VisibilityAttempts $(if ($attempted) { 5 } else { 1 })
            if ($null -eq $found -and $attempted) {
                throw 'A prior Check Run POST has an uncertain outcome; no duplicate was created.'
            }
            if ($null -eq $found) {
                $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
                    -MarkCheckCreateAttempt
                $found = New-AtlasCheckRun -RepositoryFullName ([string]$Job.repository_full_name) `
                    -CommitSha ([string]$Job.commit_sha) -CheckName ([string]$github.check_name) `
                    -JobId ([string]$Job.job_id) -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
                    -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent) `
                    -TimeoutSeconds $ApiTimeoutSeconds
            }
            $CheckRunId = [string]$found
            $Job = Update-AtlasJobState -JournalPath $JournalPath -Job $Job -To 'REPORTING_FAILED' `
                -CheckRunId $CheckRunId
        }
        # The identifier is durable local state. Confirm that it still names
        # this App's run for this commit, name and job before updating it.
        $remoteCheck = Get-AtlasCheckRun -RepositoryFullName ([string]$Job.repository_full_name) `
            -CheckRunId ([long]$CheckRunId) -Token $token -ApiBaseUrl ([string]$github.api_base_url) `
            -ApiVersion ([string]$github.api_version) -UserAgent ([string]$github.user_agent) `
            -MaxAttempts $MaxApiAttempts -TimeoutSeconds $ApiTimeoutSeconds
        if ($null -eq $remoteCheck) {
            throw 'The Check Run recorded for this job no longer exists.'
        }
        if (-not (Test-AtlasCheckRunIdentity -CheckRun $remoteCheck -CommitSha ([string]$Job.commit_sha) `
                -JobId ([string]$Job.job_id) -CheckName ([string]$github.check_name) -AppId $appIdValue `
                -AllowCompleted)) {
            throw 'The Check Run does not belong to this job.'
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
                $maxReportAttempts = Get-AtlasReportAttemptLimit -Config $Config
                $retryCount = 0
                if ($null -ne $job.PSObject.Properties['retry_count']) { $retryCount = [int]$job.retry_count }
                if ($retryCount -ge $maxReportAttempts) {
                    $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'REPORT_ABANDONED' `
                        -Note 'reporting retries exhausted'
                    Write-AtlasLog -Level 'error' -Event 'report_abandoned' -Fields @{ job_id = $job.job_id }
                } else {
                    $null = Add-AtlasReportRetry -JournalPath $JournalPath -Job $job
                    $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $job.result `
                        -FailureStage ([string]$job.failure_stage) -Diagnostic $null -JournalPath $JournalPath
                    Write-AtlasLog -Level 'info' -Event 'reconciliation_reported' -Fields @{ job_id = $job.job_id }
                }
            }
            continue
        }
        # A cancellation that arrived before the previous process died is
        # durable. It must not be forgotten just because the in-process
        # registry is empty after a restart.
        if ((Test-AtlasJobCancellationRequested -Job $job) -and $state -in @('STARTING', 'RUNNING')) {
            $vmName = Get-AtlasVmName -JobKey $job.job_id -Prefix ([string]$atlas.vm_name_prefix)
            $null = Complete-AtlasCancelledExecution -Job $job -Config $Config -JournalPath $JournalPath `
                -PipeSecret $PipeSecret -VmName $vmName -GuestMayExist
            Write-AtlasLog -Level 'info' -Event 'reconciliation_cancelled' -Fields @{ job_id = $job.job_id }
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
                $vmName = Get-AtlasVmName -JobKey $job.job_id -Prefix ([string]$atlas.vm_name_prefix)
                $cleanup = Remove-AtlasGuestForResult -PipeName ([string]$atlas.pipe_name) `
                    -PipeSecret $PipeSecret -VmName $vmName -StopFirst
                $result = [pscustomobject]@{
                    job_state = 'SUPERVISOR_LOST'; outcome = 'failed'; vm_lifecycle = 'unknown'
                    guest_result = 'unknown'; resource_policy = 'unknown'; cleanup = $cleanup
                    failure_stage = 'atlas_adapter'
                    diagnostic = 'The collected result was missing after restart.'
                }
                $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'REPORTING_FAILED' `
                    -Result $result -FailureStage 'atlas_adapter' -Note $result.diagnostic
                $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $result `
                    -FailureStage 'atlas_adapter' -Diagnostic $result.diagnostic -JournalPath $JournalPath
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
                $null = Set-AtlasPrecheckFailure -JournalPath $JournalPath -Job $job -State 'FAILED' `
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

function Get-AtlasJobSettingValue {
    <#
    .SYNOPSIS
    Reads one optional jobs setting from a config object or dictionary.
    .DESCRIPTION
    Configuration loaded from disk always carries every jobs setting. Tests
    and embedding callers may build a smaller object, so an absent setting
    falls back to its documented default instead of failing under StrictMode.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Config,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][int]$Default,
        [ValidateRange(0, [int]::MaxValue)][int]$Minimum = 0,
        [ValidateRange(1, [int]::MaxValue)][int]$Maximum = [int]::MaxValue
    )

    $jobs = $null
    if ($Config -is [System.Collections.IDictionary]) {
        if ($Config.Contains('jobs')) { $jobs = $Config['jobs'] }
    } elseif ($null -ne $Config.PSObject.Properties['jobs']) {
        $jobs = $Config.jobs
    }
    if ($null -eq $jobs) { return $Default }
    $raw = $null
    if ($jobs -is [System.Collections.IDictionary]) {
        if (-not $jobs.Contains($Name)) { return $Default }
        $raw = $jobs[$Name]
    } elseif ($null -ne $jobs.PSObject.Properties[$Name]) {
        $raw = $jobs.$Name
    } else {
        return $Default
    }
    $value = 0
    if (-not [int]::TryParse([string]$raw, [ref]$value)) { return $Default }
    if ($value -lt $Minimum) { return $Minimum }
    if ($value -gt $Maximum) { return $Maximum }
    return $value
}

function Get-AtlasReportAttemptLimit {
    <#
    .SYNOPSIS
    Returns the configured bound on failed Check Run reporting attempts.
    .DESCRIPTION
    A result that cannot be reported is retried, but not forever. The default
    is deliberately finite: after the bound, the job moves to
    REPORT_ABANDONED with its durable result intact, so an operator can see
    that execution finished and GitHub was never told.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Config)

    return (Get-AtlasJobSettingValue -Config $Config -Name 'max_report_attempts' -Default 60 `
        -Minimum 1 -Maximum 60)
}

function Get-AtlasInstallationCacheSeconds {
    <#
    .SYNOPSIS
    Returns the configured lifetime of an installation-authorization answer.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Config)

    return (Get-AtlasJobSettingValue -Config $Config -Name 'installation_cache_seconds' -Default 60 `
        -Minimum 0 -Maximum 3600)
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
                $maxReportAttempts = Get-AtlasReportAttemptLimit -Config $Config
                try {
                    if ([int]$job.retry_count -ge $maxReportAttempts) {
                        $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job -To 'REPORT_ABANDONED' `
                            -Note 'reporting retries exhausted'
                        Write-AtlasLog -Level 'error' -Event 'report_abandoned' -Fields @{ job_id = $job.job_id }
                    } else {
                        $null = Add-AtlasReportRetry -JournalPath $JournalPath -Job $job
                        $null = Complete-AtlasJobReport -Job $job -Config $Config -Result $job.result `
                            -FailureStage ([string]$job.failure_stage) -Diagnostic $null -JournalPath $JournalPath `
                            -MaxApiAttempts 1 -ApiTimeoutSeconds 5
                    }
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
        [Parameter(Mandatory)][System.Threading.CancellationTokenSource]$Shutdown,
        [AllowEmptyString()][string]$JournalPath = ''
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
            # A bounded read that times out disposes the pipe instance, because
            # a pending named-pipe read can only be cancelled by closing the
            # handle. The instance is then replaced so the next client is
            # served promptly instead of queueing behind a dead stream.
            $rearm = $false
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
                        $null = Request-AtlasJobCancellation -JobId $jobId -Jobs $Jobs -JournalPath $JournalPath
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
                    'retry-report' {
                        $jobId = [string]$request.job_id
                        if ($jobId -notmatch '^[0-9a-f]{32}$' -or -not $Jobs.ContainsKey($jobId)) {
                            throw 'The report job identifier is unknown or malformed.'
                        }
                        $job = $Jobs[$jobId]
                        if ([string]$job.state -ne 'REPORT_ABANDONED' -or $null -eq $job.result) {
                            throw 'Only an abandoned job with a durable result can be retried.'
                        }
                        $confirmNoRemoteCheck = $null -ne $request.PSObject.Properties['confirm_no_remote_check'] -and
                            $request.confirm_no_remote_check -eq $true
                        $null = Update-AtlasJobState -JournalPath $JournalPath -Job $job `
                            -To 'REPORTING_FAILED' -ResetRetryCount `
                            -ClearCheckCreateAttempt:$confirmNoRemoteCheck `
                            -Note 'operator requested reporting retry'
                        Write-AtlasLog -Level 'warn' -Event 'operator_report_retry' -Fields @{
                            job_id = $jobId; confirmed_no_remote_check = $confirmNoRemoteCheck
                        }
                        $payload = @{ ok = $true; reply = @{ job_id = $jobId; state = 'REPORTING_FAILED' } } |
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
                if ($_.Exception -is [System.TimeoutException]) { $rearm = $true }
            }
            finally {
                if ($rearm) {
                    # The timed-out client sent nothing, so it gets no reply.
                    Write-AtlasLog -Level 'warn' -Event 'control_request_timed_out' -Fields @{}
                    try { $pipe.Dispose() } catch { }
                    $pipe = Start-AtlasPipeServer -PipeName $PipeName
                } else {
                    try {
                        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
                        $pipe.Write($bytes, 0, $bytes.Length)
                        $pipe.Flush()
                    } catch { }
                    try { $pipe.Disconnect() } catch { }
                }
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
    'Complete-AtlasCancelledExecution', 'Remove-AtlasGuestForResult',
    'Invoke-AtlasJobReconciliation',
    'Start-AtlasJobWorker', 'Start-AtlasJobWorkerLoop',
    'Start-AtlasJobManager', 'Get-AtlasReportRetryDelaySeconds', 'Get-AtlasReportAttemptLimit',
    'Request-AtlasJobCancellation', 'Test-AtlasJobCancelled',
    'Start-AtlasControlPipe', 'Test-AtlasRepositoryAuthorized'
)
