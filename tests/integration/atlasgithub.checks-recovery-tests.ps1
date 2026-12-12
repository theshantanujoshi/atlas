<# Host-only, bounded recovery schedules over an ephemeral loopback API.
   No Atlas supervisor, real GitHub credential, or external service is used. #>
[CmdletBinding()]
param([string]$Case = '*')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$integrationRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../integration/github'))
Import-Module (Join-Path $PSScriptRoot 'atlasgithub.mockapi.psm1') -Force
Import-Module (Join-Path $integrationRoot 'atlasgithub.service.psm1') -Force

function Assert-Recovery([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Assert-RecoveryFailure([scriptblock]$Action, [string]$Expected) {
    $actual = $null
    try { $null = & $Action } catch { $actual = $_.Exception.Message }
    Assert-Recovery ($actual -ceq $Expected) "Expected '$Expected'; received '$actual'"
}
function New-RecoveryRun($Fixture, [long]$Id = 4242, [string]$ExternalId = '') {
    if ($ExternalId -eq '') { $ExternalId = $Fixture.Job.job_id }
    return [pscustomobject]@{
        id = $Id; external_id = $ExternalId; head_sha = $Fixture.Job.commit_sha
        name = 'Atlas'; status = 'queued'; app = @{ id = 123456 }
    }
}
function Add-RecoveryFillers($Fixture, [int]$Count) {
    for ($i = 0; $i -lt $Count; $i++) {
        $Fixture.Mock.check_runs.Add((New-RecoveryRun $Fixture (5000 + $i) "other-$i"))
    }
}
function Find-RecoveryRun($Fixture, [int]$VisibilityAttempts = 1) {
    $lookup = $Fixture.Lookup
    Find-AtlasCheckRunByJobId @lookup -VisibilityAttempts $VisibilityAttempts -VisibilityDelayMilliseconds 0
}
function Invoke-RecoveryReport($Fixture) {
    $Fixture.Job = Complete-AtlasJobReport -Job $Fixture.Job -Config $Fixture.Config -Result $Fixture.Job.result `
        -FailureStage 'run' -JournalPath $Fixture.Journal -MaxApiAttempts 1 -ApiTimeoutSeconds 2
    # Every recovery invocation starts from the persisted job, as after restart.
    $Fixture.Job = (Read-AtlasJournal -JournalPath $Fixture.Journal)[$Fixture.Job.job_id]
}
function Assert-RecoveryIdentity($Fixture) {
    foreach ($field in @('job_id', 'installation_id', 'repository_id', 'repository_full_name', 'commit_sha', 'workload_id')) {
        Assert-Recovery ([string]$Fixture.Job.$field -ceq [string]$Fixture.Original.$field) "Recovery changed $field"
    }
    Assert-Recovery ($Fixture.Job.result.job_state -ceq 'FAILED' -and $Fixture.Job.result.cleanup -ceq 'released') `
        'Recovery changed the durable execution result or cleanup'
}
function Assert-RecoveryDeferred($Fixture) {
    Assert-Recovery ($Fixture.Job.state -ceq 'REPORTING_FAILED') "Recovery became $($Fixture.Job.state)"
    Assert-RecoveryIdentity $Fixture
}
function Assert-RecoveryWrites($Fixture, [int]$Posts, [int]$Patches) {
    Assert-Recovery ((Get-AtlasMockRequest -State $Fixture.Mock -Method POST -PathLike '*/check-runs').Count -eq $Posts) `
        "Expected $Posts Check Run POSTs"
    Assert-Recovery ((Get-AtlasMockRequest -State $Fixture.Mock -Method PATCH -PathLike '*/check-runs/*').Count -eq $Patches) `
        "Expected $Patches Check Run PATCHs"
}
function Assert-RecoveryLookupCount($Fixture, [int]$Expected) {
    $gets = Get-AtlasMockRequest -State $Fixture.Mock -Method GET -PathLike '*/commits/*/check-runs?*'
    Assert-Recovery ($gets.Count -eq $Expected) "Expected $Expected list requests; got $($gets.Count)"
    foreach ($get in $gets) {
        Assert-Recovery ($get.path -like "/repos/o/r/commits/$($Fixture.Job.commit_sha)/check-runs?*") `
            'A lookup changed the repository or immutable commit'
        foreach ($query in @('check_name=Atlas', 'filter=all', 'app_id=123456', 'per_page=100')) {
            Assert-Recovery ($get.path.Contains($query)) "A lookup omitted $query"
        }
    }
}
function Set-RecoveryAttempted($Fixture) {
    $Fixture.Job = Update-AtlasJobState -JournalPath $Fixture.Journal -Job $Fixture.Job -To REPORTING_FAILED -MarkCheckCreateAttempt
}
function Set-RecoveryStoredRun($Fixture) {
    $Fixture.Mock.check_runs.Add((New-RecoveryRun $Fixture))
    $Fixture.Job = Update-AtlasJobState -JournalPath $Fixture.Journal -Job $Fixture.Job -To REPORTING_FAILED -CheckRunId '4242'
}

$keyPath = Join-Path ([IO.Path]::GetTempPath()) ('atlas-recovery-key-' + [guid]::NewGuid().ToString('N') + '.pem')
$rsa = [Security.Cryptography.RSA]::Create(2048)
try { [IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem()) } finally { $rsa.Dispose() }
$savedApp = $env:ATLAS_RECOVERY_TEST_APP
$savedKey = $env:ATLAS_RECOVERY_TEST_KEY
$env:ATLAS_RECOVERY_TEST_APP = '123456'
$env:ATLAS_RECOVERY_TEST_KEY = $keyPath
$script:passed = 0
$script:failed = [Collections.Generic.List[string]]::new()

function Test-RecoveryCase([string]$Name, [scriptblock]$Action) {
    if ($Name -notlike $Case) { return }
    $mock = Start-AtlasMockGitHubApi -Port 0
    $mock.repository_full_name = 'o/r'
    $journal = Join-Path ([IO.Path]::GetTempPath()) ('atlas-recovery-' + [guid]::NewGuid().ToString('N') + '.jsonl')
    try {
        $job = New-AtlasJob -JobKey ([guid]::NewGuid().ToString('N')) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha ('a' * 40) -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' `
            -EventType 'check_suite' -DeliveryId 'aabbccdd'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To VALIDATED
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To QUEUED
        $result = [pscustomobject]@{
            job_state = 'FAILED'; outcome = 'failed'; vm_lifecycle = 'stopped'; guest_result = 'failed'
            resource_policy = 'within policy'; cleanup = 'released'; failure_stage = 'run'
        }
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To REPORTING_FAILED -Result $result -FailureStage run
        (Get-AtlasSharedState).TokenCache.Clear()
        (Get-AtlasSharedState).InstallationCache.Clear()
        $fixture = [pscustomobject]@{
            Mock = $mock; Journal = $journal; Job = $job; Original = ($job | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
            Config = [pscustomobject]@{
                github = [pscustomobject]@{
                    app_id_env = 'ATLAS_RECOVERY_TEST_APP'; private_key_path_env = 'ATLAS_RECOVERY_TEST_KEY'
                    api_base_url = $mock.base_url; api_version = '2022-11-28'; user_agent = 'Atlas'; check_name = 'Atlas'
                }
                jobs = [pscustomobject]@{ max_report_attempts = 3; max_concurrent = 1 }
            }
            Lookup = @{
                RepositoryFullName = 'o/r'; CommitSha = $job.commit_sha; CheckName = 'Atlas'; JobId = $job.job_id
                AppId = 123456; Token = $mock.token; ApiBaseUrl = $mock.base_url; MaxAttempts = 1; TimeoutSeconds = 2
            }
        }
        & $Action $fixture
        Assert-RecoveryIdentity $fixture
        Assert-Recovery ($mock.responses.Count -eq 0) 'A scheduled mock response was never reached'
        Assert-Recovery ($mock.errors.Count -eq 0) "Mock handler errors: $($mock.errors.ToArray() | ConvertTo-Json -Compress)"
        $script:passed++
        Write-Host "PASS recovery $Name"
    } catch {
        $script:failed.Add("${Name}: $($_.Exception.Message)")
        Write-Host "FAIL recovery ${Name}: $($_.Exception.Message) at $($_.ScriptStackTrace)"
    } finally {
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Item -LiteralPath $journal -Force -ErrorAction SilentlyContinue
    }
}

try {
    Test-RecoveryCase 'saturation-refuses-early-match' {
        param($f)
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        Add-RecoveryFillers $f 999
        Assert-RecoveryFailure { Find-RecoveryRun $f } 'The check run lookup window was saturated.'
        Assert-RecoveryLookupCount $f 10
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'last-unsaturated-page-preserves-unique-match' {
        param($f)
        Add-RecoveryFillers $f 998
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        Assert-Recovery ((Find-RecoveryRun $f) -eq 4242) 'A unique run on page ten was lost'
        Assert-RecoveryLookupCount $f 10
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'duplicate-external-id-across-pages' {
        param($f)
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        Add-RecoveryFillers $f 99
        $f.Mock.check_runs.Add((New-RecoveryRun $f 4243))
        Assert-RecoveryFailure { Find-RecoveryRun $f } 'More than one Check Run matches this Atlas job.'
        Assert-RecoveryLookupCount $f 2
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery ([string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) 'An ambiguous ID became durable'
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'later-page-api-failure-does-not-trust-early-match' {
        param($f)
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        Add-RecoveryFillers $f 100
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*&page=2' -Status 503 -Body '{"message":"unavailable"}'
        Assert-RecoveryFailure { Find-RecoveryRun $f } 'Looking up a prior check run failed with HTTP 503.'
        Assert-RecoveryLookupCount $f 2
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*&page=2' -Status 503 -Body '{}'
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery ([string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) 'An incomplete search supplied a durable ID'
        Assert-RecoveryLookupCount $f 4
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'visibility-lag-then-ambiguity' {
        param($f)
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        $f.Mock.check_runs.Add((New-RecoveryRun $f 4243))
        $f.Mock.hidden_check_run_sha = $f.Job.commit_sha
        $f.Mock.hidden_check_run_lookups = 1
        Assert-RecoveryFailure { Find-RecoveryRun $f 3 } 'More than one Check Run matches this Atlas job.'
        Assert-RecoveryLookupCount $f 2
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'visibility-exhaustion-replays-without-posting' {
        param($f)
        Set-RecoveryAttempted $f
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        $f.Mock.hidden_check_run_sha = $f.Job.commit_sha
        $f.Mock.hidden_check_run_lookups = 5
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-RecoveryLookupCount $f 5
        Assert-Recovery ($f.Job.check_create_attempted -and [string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) `
            'Visibility exhaustion lost the uncertain-create identity'
        Assert-RecoveryWrites $f 0 0
        Invoke-RecoveryReport $f
        Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'Replay failed to recover the existing run'
        Assert-RecoveryLookupCount $f 6
        Assert-RecoveryWrites $f 0 1
    }
    foreach ($mode in @('disconnect', 'malformed-201', 'accepted-503')) {
        Test-RecoveryCase "accepted-post-$mode-replays-once" {
            param($f)
            switch ($mode) {
                'disconnect' { Add-AtlasMockResponse -State $f.Mock -Method POST -PathLike '*/check-runs' -Disconnect -AfterEndpoint }
                'malformed-201' { Add-AtlasMockResponse -State $f.Mock -Method POST -PathLike '*/check-runs' -Status 201 -Body '{}' -AfterEndpoint }
                'accepted-503' { Add-AtlasMockResponse -State $f.Mock -Method POST -PathLike '*/check-runs' -Status 503 -Body '{"message":"uncertain"}' -AfterEndpoint }
            }
            Invoke-RecoveryReport $f
            Assert-RecoveryDeferred $f
            Assert-Recovery ($f.Mock.check_runs.Count -eq 1 -and $f.Job.check_create_attempted -and
                [string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) 'Lost response was not a durable uncertain create'
            Assert-RecoveryWrites $f 1 0
            $f.Mock.hidden_check_run_sha = $f.Job.commit_sha
            $f.Mock.hidden_check_run_lookups = 2
            Invoke-RecoveryReport $f
            Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'Replay did not recover the accepted POST'
            Assert-RecoveryLookupCount $f 4
            Assert-RecoveryWrites $f 1 1
            $patch = (Get-AtlasMockRequest -State $f.Mock -Method PATCH)[0].body | ConvertFrom-Json
            Assert-Recovery ($patch.conclusion -ceq 'failure' -and $patch.output.summary.Contains('Result:     FAILED')) `
                'Recovery published a different durable outcome'
        }
    }
    Test-RecoveryCase 'lookup-api-error-is-not-absence' {
        param($f)
        Set-RecoveryAttempted $f
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/commits/*/check-runs?*' -Status 503 -Body '{}'
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-RecoveryLookupCount $f 1
        Assert-RecoveryWrites $f 0 0
        Assert-Recovery $f.Job.check_create_attempted 'API error cleared the no-repost marker'
    }
    foreach ($change in @('id', 'full_name')) {
        Test-RecoveryCase "repository-$change-changed-before-recovery" {
            param($f)
            Set-RecoveryStoredRun $f
            $metadata = @{ id = 555111; full_name = 'o/r' }
            if ($change -eq 'id') { $metadata.id = 999999 } else { $metadata.full_name = 'o/renamed' }
            Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '/repos/o/r' -Body ($metadata | ConvertTo-Json -Compress)
            Invoke-RecoveryReport $f
            Assert-RecoveryDeferred $f
            Assert-RecoveryWrites $f 0 0
            Assert-Recovery ((Get-AtlasMockRequest -State $f.Mock -PathLike '*/check-runs/*').Count -eq 0) 'A changed repository reached a Check Run'
            Invoke-RecoveryReport $f
            Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'Restored repository did not recover its original run'
            Assert-RecoveryWrites $f 0 1
        }
    }
    foreach ($endpoint in @('metadata', 'read', 'patch')) {
        Test-RecoveryCase "repository-rename-redirect-at-$endpoint" {
            param($f)
            Set-RecoveryStoredRun $f
            $method = if ($endpoint -eq 'patch') { 'PATCH' } else { 'GET' }
            $path = if ($endpoint -eq 'metadata') { '/repos/o/r' } else { '*/check-runs/4242' }
            Add-AtlasMockResponse -State $f.Mock -Method $method -PathLike $path -Status 301 -Body '{}' `
                -Location "$($f.Mock.base_url)/repos/o/renamed/check-runs/4242"
            Invoke-RecoveryReport $f
            Assert-RecoveryDeferred $f
            Assert-Recovery ($f.Job.github_check_run_id -eq '4242') 'A rename replaced the stored Check Run ID'
            Assert-Recovery ((Get-AtlasMockRequest -State $f.Mock -PathLike '/repos/o/renamed*').Count -eq 0) 'Recovery followed a repository rename redirect'
            $patches = if ($endpoint -eq 'patch') { 1 } else { 0 }
            Assert-RecoveryWrites $f 0 $patches
            $remote = $f.Mock.check_runs.ToArray()[0]
            Assert-Recovery ($remote.status -ceq 'queued') 'A refused rename redirect changed the remote run'
            Invoke-RecoveryReport $f
            Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'Original repository failed to recover after rename fault'
            Assert-RecoveryWrites $f 0 ($patches + 1)
        }
    }
    Test-RecoveryCase 'remote-identity-changes-between-list-and-read' {
        param($f)
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        $replacement = New-RecoveryRun $f
        $replacement.head_sha = 'b' * 40
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/check-runs/4242' -Body ($replacement | ConvertTo-Json -Compress -Depth 5)
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery ($f.Job.github_check_run_id -eq '4242') 'Lookup identity was not durably retained'
        Assert-RecoveryWrites $f 0 0
        Invoke-RecoveryReport $f
        Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'Identity restoration did not recover the same run'
        Assert-RecoveryLookupCount $f 1
        Assert-RecoveryWrites $f 0 1
    }

    # These malformed responses must never supply a durable ID or an absence
    # signal. They exercise concrete fail-closed gaps separately from GitHub's
    # existing ten-full-page saturation behavior.
    Test-RecoveryCase 'fractional-app-lookup-fails-closed' {
        param($f)
        $run = New-RecoveryRun $f
        $run.app.id = 123456.1
        $f.Mock.check_runs.Add($run)
        Assert-RecoveryFailure { Find-RecoveryRun $f } 'The check run lookup returned an invalid App identifier.'
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery (-not $f.Job.check_create_attempted -and [string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) `
            'A fractional App identity reached the create boundary'
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'fractional-app-read-identity-fails-closed' {
        param($f)
        $run = New-RecoveryRun $f
        Assert-Recovery (Test-AtlasCheckRunIdentity -CheckRun $run -CommitSha $f.Job.commit_sha `
                -JobId $f.Job.job_id -CheckName Atlas -AppId 123456) 'A valid dictionary App identity was rejected'
        $run.app.id = 123456.1
        $identityMatches = Test-AtlasCheckRunIdentity -CheckRun $run -CommitSha $f.Job.commit_sha `
            -JobId $f.Job.job_id -CheckName Atlas -AppId 123456
        Assert-Recovery (-not $identityMatches) 'A fractional App ID matched the configured identity'
        Set-RecoveryStoredRun $f
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/check-runs/4242' `
            -Body ($run | ConvertTo-Json -Compress -Depth 5)
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery ($f.Job.github_check_run_id -eq '4242') 'An invalid App identity changed the stored Check Run ID'
        Assert-RecoveryWrites $f 0 0
    }
    foreach ($invalidId in @('0', '-1')) {
        Test-RecoveryCase "malformed-matching-id-$invalidId" {
            param($f)
            $f.Mock.check_runs.Add((New-RecoveryRun $f ([long]$invalidId)))
            Assert-RecoveryFailure { Find-RecoveryRun $f } 'The check run lookup returned an invalid identifier.'
            Invoke-RecoveryReport $f
            Assert-RecoveryDeferred $f
            Assert-Recovery ([string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) 'A malformed identifier became durable'
            Assert-RecoveryWrites $f 0 0
        }
    }
    Test-RecoveryCase 'short-page-advertises-unseen-runs' {
        param($f)
        $run = New-RecoveryRun $f
        $body = @{ total_count = 1001; check_runs = @($run) } | ConvertTo-Json -Compress -Depth 5
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/commits/*/check-runs?*' -Body $body
        Assert-RecoveryFailure { Find-RecoveryRun $f } 'The check run lookup ended before all advertised runs were returned.'
        Assert-RecoveryLookupCount $f 1
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'lookup-schema-and-short-empty-page-cannot-authorize-post' {
        param($f)
        $malformed = @(
            '{"check_runs":[]}',
            '{"total_count":-1,"check_runs":[]}',
            '{"total_count":1.5,"check_runs":[]}',
            '{"total_count":"unavailable","check_runs":[]}',
            '{"total_count":0,"check_runs":null}',
            '{"total_count":0,"check_runs":{"external_id":"some-other-job"}}',
            '{"total_count":0,"check_runs":"some-other-job"}'
        )
        foreach ($body in $malformed) {
            Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/commits/*/check-runs?*' -Body $body
            Assert-RecoveryFailure { Find-RecoveryRun $f } 'The check run lookup response was malformed.'
            Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/commits/*/check-runs?*' -Body $body
            Invoke-RecoveryReport $f
            Assert-RecoveryDeferred $f
            Assert-RecoveryWrites $f 0 0
        }
        Add-AtlasMockResponse -State $f.Mock -Method GET -PathLike '*/commits/*/check-runs?*' `
            -Body '{"total_count":1001,"check_runs":[]}'
        Invoke-RecoveryReport $f
        Assert-RecoveryDeferred $f
        Assert-Recovery (-not $f.Job.check_create_attempted -and [string]::IsNullOrEmpty([string]$f.Job.github_check_run_id)) `
            'An incomplete lookup reached the create boundary'
        Assert-RecoveryLookupCount $f 15
        Assert-RecoveryWrites $f 0 0
    }
    Test-RecoveryCase 'visibility-last-allowed-read-recovers-without-repost' {
        param($f)
        Set-RecoveryAttempted $f
        $f.Mock.check_runs.Add((New-RecoveryRun $f))
        $f.Mock.hidden_check_run_sha = $f.Job.commit_sha
        $f.Mock.hidden_check_run_lookups = 4
        Invoke-RecoveryReport $f
        Assert-Recovery ($f.Job.state -ceq 'FAILED' -and $f.Job.github_check_run_id -eq '4242') 'The last permitted visibility read was missed'
        Assert-RecoveryLookupCount $f 5
        Assert-RecoveryWrites $f 0 1
    }
    if ($script:failed.Count -gt 0) { throw ($script:failed -join '; ') }
    if ($script:passed -eq 0) { throw "No recovery cases matched '$Case'" }
    Write-Output "All $script:passed Check recovery cases passed."
} finally {
    Remove-Item -LiteralPath $keyPath -Force -ErrorAction SilentlyContinue
    $env:ATLAS_RECOVERY_TEST_APP = $savedApp
    $env:ATLAS_RECOVERY_TEST_KEY = $savedKey
}
