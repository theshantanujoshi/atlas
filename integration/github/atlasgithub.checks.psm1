# Atlas GitHub integration — GitHub Checks API client.
#
# The Check Run is how Atlas reports a result to GitHub. Every call uses the
# commit SHA the job was created for, so a result can never be attached to a
# different commit.

Set-StrictMode -Version Latest

# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Common)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.common.psm1') -Global -ErrorAction Stop
}

$script:ConclusionMap = @{
    'COMPLETED'         = 'success'
    'REJECTED'          = 'failure'
    'FAILED'            = 'failure'
    'TIMED_OUT'         = 'timed_out'
    'CANCELLED'         = 'cancelled'
    'WORKER_LOST'       = 'failure'
    'SUPERVISOR_LOST'   = 'failure'
}
$script:PublicFailureStages = @(
    'github_auth', 'github_api', 'github_authorization', 'atlas_adapter',
    'queue', 'policy', 'guest_result', 'initialize', 'configure', 'start', 'run',
    'stop', 'worker', 'protocol', 'shutdown', 'cleanup'
)

# The Atlas adapter is a separate process. A Check Run summary must not echo a
# string from that process verbatim: a defective or compromised adapter could
# return a host path or a diagnostic. Every value published to GitHub is
# therefore reduced to a value from one of these fixed vocabularies.
$script:PublicOutcomes = @('halted', 'failed', 'timed_out', 'cancelled', 'unknown')
$script:PublicLifecycles = @('stopped', 'failed', 'running', 'unknown')
$script:PublicGuestResults = @(
    'matched', 'mismatch', 'failed', 'cancelled', 'unexpected stop',
    'not completed', 'unknown'
)
$script:PublicResourcePolicies = @('within policy', 'outside policy', 'unknown')
$script:PublicCleanup = @(
    'released', 'delete rejected', 'delete unreachable', 'requested',
    'unconfirmed', 'unknown'
)

function Format-AtlasPublicValue {
    <#
    .SYNOPSIS
    Reduces a result field to a fixed, allowlisted public value.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]$Value,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Allowed
    )

    $text = [string]$Value
    if ($Allowed -contains $text) { return $text }
    return 'unknown'
}

function Get-AtlasCheckConclusion {
    <#
    .SYNOPSIS
    Maps an Atlas job state onto a GitHub check conclusion.
    .DESCRIPTION
    Infrastructure failures map to failure, never to success. A policy rejection
    maps to failure rather than neutral, so that a repository cannot make a
    check look inconclusive by asking for a workload that is not permitted.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$State)

    if (-not $script:ConclusionMap.ContainsKey($State)) {
        throw "No check conclusion is defined for job state '$State'."
    }
    return $script:ConclusionMap[$State]
}

function Format-AtlasCheckOutput {
    <#
    .SYNOPSIS
    Builds the bounded check output for a job result.
    .DESCRIPTION
    The output names the workload, commit, execution, lifecycle and cleanup.
    Only an allowlisted stage and a fixed diagnostic are published. Detailed
    adapter or guest diagnostics stay local because they may contain host data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [AllowNull()]$Result,
        [AllowNull()][string]$FailureStage,
        [AllowNull()][string]$Diagnostic
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("Workload:    $($Job.workload_id)")
    $lines.Add("Commit:     $($Job.commit_sha)")
    $lines.Add("Policy:     $($Job.policy_version)")
    # A reporting retry runs while the job is REPORTING_FAILED. The durable
    # result is the outcome, so the published line must name it rather than
    # the transient reporting state.
    $resultState = if ($null -ne $Result -and
        $null -ne $Result.PSObject.Properties['job_state'] -and
        -not [string]::IsNullOrWhiteSpace([string]$Result.job_state)) {
        [string]$Result.job_state
    } else {
        [string]$Job.state
    }
    $lines.Add("Result:     $resultState")

    if ($null -ne $Result) {
        $lines.Add("Execution:  $(Format-AtlasPublicValue -Value $Result.outcome -Allowed $script:PublicOutcomes)")
        $lines.Add("VM life:    $(Format-AtlasPublicValue -Value $Result.vm_lifecycle -Allowed $script:PublicLifecycles)")
        $lines.Add("Guest:      $(Format-AtlasPublicValue -Value $Result.guest_result -Allowed $script:PublicGuestResults)")
        $lines.Add("Resources:  $(Format-AtlasPublicValue -Value $Result.resource_policy -Allowed $script:PublicResourcePolicies)")
        $lines.Add("Cleanup:    $(Format-AtlasPublicValue -Value $Result.cleanup -Allowed $script:PublicCleanup)")
    }
    if (-not [string]::IsNullOrWhiteSpace($FailureStage)) {
        $publicStage = if ($script:PublicFailureStages -contains $FailureStage) { $FailureStage } else { 'unknown' }
        $lines.Add("Failure stage: $publicStage")
    }
    if (-not [string]::IsNullOrWhiteSpace($Diagnostic)) {
        $lines.Add('Diagnostic: Review the local Atlas job record for details.')
    }
    $summary = $lines -join "`n"
    # GitHub bounds a Check Run summary. Truncate deterministically rather than
    # letting the API reject the report and strand the job in reporting.
    if ($summary.Length -gt 60000) { $summary = $summary.Substring(0, 60000) }
    return $summary
}

function New-AtlasCheckRun {
    <#
    .SYNOPSIS
    Creates a queued Check Run for a job's commit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][string]$CommitSha,
        [Parameter(Mandatory)][string]$CheckName,
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName/check-runs"
    $body = @{
        name = $CheckName
        head_sha = $CommitSha
        status = 'queued'
        external_id = $JobId
    }
    # Creating a Check Run is not idempotent. A lost response may still mean
    # GitHub created it, so never retry this POST blindly.
    $response = Invoke-AtlasRestMethod -Method 'POST' -Uri $uri -Body $body -MaxAttempts 1 -TimeoutSeconds $TimeoutSeconds -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    }
    if ($response.StatusCode -ne 201) {
        throw "Creating the check run failed with HTTP $($response.StatusCode)."
    }
    $checkRunId = 0L
    if (-not [long]::TryParse([string](($response.Body | ConvertFrom-Json).id), [ref]$checkRunId) -or $checkRunId -lt 1) {
        throw 'The check run response did not contain a valid identifier.'
    }
    return $checkRunId
}

function Find-AtlasCheckRunByJobId {
    <#
    .SYNOPSIS
    Finds an earlier Check Run when creation succeeded before its ID was journalled.
    .DESCRIPTION
    GitHub does not enforce uniqueness of external_id. Search every returned
    page, and fail closed on an API error, ambiguous match, or a saturated
    search window. After an uncertain create, a bounded number of reads can
    cover a delay before GitHub exposes the new run. The commit is always an
    immutable SHA, never a branch name.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][string]$CommitSha,
        [Parameter(Mandatory)][string]$CheckName,
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][long]$AppId,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 10)][int]$VisibilityAttempts = 1,
        [ValidateRange(0, 5000)][int]$VisibilityDelayMilliseconds = 1000,
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    for ($attempt = 1; $attempt -le $VisibilityAttempts; $attempt++) {
        $matches = [System.Collections.Generic.List[long]]::new()
        for ($page = 1; $page -le 10; $page++) {
            $name = [uri]::EscapeDataString($CheckName)
            $uri = "$ApiBaseUrl/repos/$RepositoryFullName/commits/$CommitSha/check-runs?check_name=$name&filter=all&app_id=$AppId&per_page=100&page=$page"
            $response = Invoke-AtlasRestMethod -Method 'GET' -Uri $uri -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds -Headers @{
                'Authorization' = "Bearer $Token"
                'Accept' = 'application/vnd.github+json'
                'X-GitHub-Api-Version' = $ApiVersion
                'User-Agent' = $UserAgent
            }
            if ($response.StatusCode -ne 200) {
                throw "Looking up a prior check run failed with HTTP $($response.StatusCode)."
            }
            $body = $response.Body | ConvertFrom-Json
            $totalCount = 0L
            if ($null -eq $body -or $null -eq $body.PSObject.Properties['check_runs'] -or
                $body.check_runs -isnot [array] -or $null -eq $body.PSObject.Properties['total_count'] -or
                -not [long]::TryParse([string]$body.total_count, [ref]$totalCount) -or $totalCount -lt 0) {
                throw 'The check run lookup response was malformed.'
            }
            $runs = @($body.check_runs)
            foreach ($run in $runs) {
                if ([string]$run.external_id -ceq $JobId -and
                    [string]$run.head_sha -ceq $CommitSha -and
                    [string]$run.name -ceq $CheckName) {
                    $runAppId = 0L
                    if ($null -eq $run.PSObject.Properties['app'] -or $null -eq $run.app -or
                        ($run.app -is [Collections.IDictionary] -and -not $run.app.Contains('id')) -or
                        ($run.app -isnot [Collections.IDictionary] -and $null -eq $run.app.PSObject.Properties['id']) -or
                        -not [long]::TryParse([string]$run.app.id, [ref]$runAppId) -or $runAppId -lt 1) {
                        throw 'The check run lookup returned an invalid App identifier.'
                    }
                    if ($runAppId -ne $AppId) { continue }
                    if ([string]$run.status -cne 'queued') {
                        throw 'A matching Check Run is no longer queued.'
                    }
                    $runId = 0L
                    if ($null -eq $run.PSObject.Properties['id'] -or
                        -not [long]::TryParse([string]$run.id, [ref]$runId) -or $runId -lt 1) {
                        throw 'The check run lookup returned an invalid identifier.'
                    }
                    $matches.Add($runId)
                }
            }
            if ($runs.Count -lt 100) {
                # A short page cannot prove absence or uniqueness if GitHub
                # still advertises unseen runs (truncation or a changing list).
                if ($totalCount -gt (($page - 1) * 100 + $runs.Count)) {
                    throw 'The check run lookup ended before all advertised runs were returned.'
                }
                break
            }
            if ($page -eq 10) { throw 'The check run lookup window was saturated.' }
        }
        if ($matches.Count -gt 1) { throw 'More than one Check Run matches this Atlas job.' }
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($attempt -lt $VisibilityAttempts) { Start-Sleep -Milliseconds $VisibilityDelayMilliseconds }
    }
    return $null
}

function Set-AtlasCheckRunInProgress {
    <#
    .SYNOPSIS
    Moves a Check Run to in_progress.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][long]$CheckRunId,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas'
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName/check-runs/$CheckRunId"
    $response = Invoke-AtlasRestMethod -Method 'PATCH' -Uri $uri -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    } -Body @{ status = 'in_progress' }
    if ($response.StatusCode -ne 200) {
        throw "Updating the check run to in_progress failed with HTTP $($response.StatusCode)."
    }
}

function Complete-AtlasCheckRun {
    <#
    .SYNOPSIS
    Completes a Check Run with the conclusion and output for a job.
    .DESCRIPTION
    Only a successful update confirms the intended conclusion. A conflict does
    not prove that GitHub recorded the same result, so it remains a reporting
    failure for reconciliation.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][long]$CheckRunId,
        [Parameter(Mandatory)][string]$Conclusion,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Summary,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName/check-runs/$CheckRunId"
    $response = Invoke-AtlasRestMethod -Method 'PATCH' -Uri $uri -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    } -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds -Body @{
        status = 'completed'
        conclusion = $Conclusion
        completed_at = [DateTimeOffset]::UtcNow.ToString('o')
        output = @{ title = $Title; summary = $Summary }
    }
    if ($response.StatusCode -eq 200) { return $true }
    throw "Completing the check run failed with HTTP $($response.StatusCode)."
}

function Get-AtlasCheckRun {
    <#
    .SYNOPSIS
    Reads a Check Run, used when reconciling after a restart.
    .DESCRIPTION
    Only a 404 means the Check Run is absent. Any other non-200 response is a
    reporting/infrastructure failure, not evidence that the run disappeared.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][long]$CheckRunId,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName/check-runs/$CheckRunId"
    $response = Invoke-AtlasRestMethod -Method 'GET' -Uri $uri -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    }
    if ($response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -ne 200) {
        throw "Reading the check run failed with HTTP $($response.StatusCode)."
    }
    return ($response.Body | ConvertFrom-Json)
}

function Test-AtlasCheckRunIdentity {
    <#
    .SYNOPSIS
    Confirms that a Check Run still belongs to this job, commit and App.
    .DESCRIPTION
    A Check Run identifier is read from the journal, which is local durable
    state. Before a reattached job trusts it, the identifier must still resolve
    to this App's Check Run for the same commit, name and external job id.
    The endpoint is repository scoped, so GitHub has already bound the lookup
    to the repository named in the path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$CheckRun,
        [Parameter(Mandatory)][string]$CommitSha,
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][string]$CheckName,
        [Parameter(Mandatory)][long]$AppId,
        # A report may be retried after a PATCH succeeded but its journal
        # update was lost. In that one case a completed run is still ours.
        [switch]$AllowCompleted
    )

    if ([string]$CheckRun.head_sha -cne $CommitSha) { return $false }
    if ([string]$CheckRun.external_id -cne $JobId) { return $false }
    if ([string]$CheckRun.name -cne $CheckName) { return $false }
    $runAppId = 0L
    if ($null -eq $CheckRun.PSObject.Properties['app'] -or $null -eq $CheckRun.app -or
        ($CheckRun.app -is [Collections.IDictionary] -and -not $CheckRun.app.Contains('id')) -or
        ($CheckRun.app -isnot [Collections.IDictionary] -and $null -eq $CheckRun.app.PSObject.Properties['id']) -or
        -not [long]::TryParse([string]$CheckRun.app.id, [ref]$runAppId) -or
        $runAppId -lt 1 -or $runAppId -ne $AppId) { return $false }
    $status = [string]$CheckRun.status
    if ($AllowCompleted) { return $status -in @('queued', 'in_progress', 'completed') }
    return $status -in @('queued', 'in_progress')
}

function Get-AtlasRepositoryInstallation {
    <#
    .SYNOPSIS
    Reads the installation that GitHub reports for a repository.
    .DESCRIPTION
    The endpoint requires a GitHub App JWT and answers 404 when the App is not
    installed on the repository.
    That is the cross-check that a webhook payload alone cannot make: the
    payload names an installation, and this confirms that GitHub agrees that
    the installation covers this repository.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName/installation"
    $response = Invoke-AtlasRestMethod -Method 'GET' -Uri $uri -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    }
    if ($response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -ne 200) {
        throw "Reading the repository installation failed with HTTP $($response.StatusCode)."
    }
    return ($response.Body | ConvertFrom-Json)
}

function Get-AtlasRepositoryMetadata {
    <#
    .SYNOPSIS
    Confirms the immutable repository identity with an installation token.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][string]$Token,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/repos/$RepositoryFullName"
    $response = Invoke-AtlasRestMethod -Method 'GET' -Uri $uri -Headers @{
        'Authorization' = "Bearer $Token"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    } -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds
    if ($response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -ne 200) {
        throw "Reading repository metadata failed with HTTP $($response.StatusCode)."
    }
    return ($response.Body | ConvertFrom-Json)
}

Export-ModuleMember -Function @(
    'Get-AtlasCheckConclusion', 'Format-AtlasCheckOutput', 'New-AtlasCheckRun', 'Set-AtlasCheckRunInProgress',
    'Complete-AtlasCheckRun', 'Get-AtlasCheckRun', 'Test-AtlasCheckRunIdentity',
    'Get-AtlasRepositoryInstallation', 'Get-AtlasRepositoryMetadata', 'Find-AtlasCheckRunByJobId'
)
