[CmdletBinding()]
param([string]$Case = '*', [switch]$IncludeSupervision)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$integrationRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../integration/github'))
Import-Module (Join-Path $PSScriptRoot 'atlasgithub.mockapi.psm1') -Force
Import-Module (Join-Path $integrationRoot 'atlasgithub.service.psm1') -Force

function Assert-Report([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function New-ReportFixture([string]$Endpoint) {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $probe.Start()
    $port = ([Net.IPEndPoint]$probe.LocalEndpoint).Port
    $probe.Stop()
    $mock = Start-AtlasMockGitHubApi -Port $port
    $mock.repository_full_name = 'o/r'
    $journal = Join-Path ([IO.Path]::GetTempPath()) ('atlas-report-' + [guid]::NewGuid().ToString('N') + '.jsonl')
    $job = New-AtlasJob -JobKey ([guid]::NewGuid().ToString('N')) -InstallationId '987654' -RepositoryId '555111' `
        -RepositoryFullName 'o/r' -CommitSha ('a' * 40) -WorkloadId 'atlas-ci-v1' `
        -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'aabbccdd'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $result = [pscustomobject]@{
        job_state = 'FAILED'; outcome = 'failed'; vm_lifecycle = 'stopped'
        guest_result = 'failed'; resource_policy = 'within policy'; cleanup = 'released'; failure_stage = 'run'
    }
    $id = if ($Endpoint -in @('lookup', 'create')) { $null } else { '4242' }
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REPORTING_FAILED' -Result $result `
        -FailureStage 'run' -CheckRunId $id
    if ($null -ne $id) {
        $mock.check_runs.Add([pscustomobject]@{
            id = 4242; head_sha = $job.commit_sha; name = 'Atlas'; external_id = $job.job_id
            status = 'queued'; app = @{ id = 123456 }
        })
    }
    (Get-AtlasSharedState).TokenCache.Clear()
    (Get-AtlasSharedState).InstallationCache.Clear()
    $config = [pscustomobject]@{
        github = [pscustomobject]@{
            app_id_env = 'ATLAS_REPORT_TEST_APP'; private_key_path_env = 'ATLAS_REPORT_TEST_KEY'
            api_base_url = $mock.base_url; api_version = '2022-11-28'; user_agent = 'Atlas'; check_name = 'Atlas'
        }
        jobs = [pscustomobject]@{ max_report_attempts = 3; max_concurrent = 1 }
    }
    $fault = switch ($Endpoint) {
        'token' { @('POST', '*/access_tokens') }
        'metadata' { @('GET', '/repos/o/r') }
        'authorization' { @('GET', '*/installation') }
        'lookup' { @('GET', '*/commits/*/check-runs?*') }
        'create' { @('POST', '*/check-runs') }
        'identity' { @('GET', '*/check-runs/4242') }
        'completion' { @('PATCH', '*/check-runs/4242') }
    }
    $mock.failure_mode = 'error'; $mock.failure_status = 503; $mock.failure_count = 1
    $mock.failure_method = $fault[0]; $mock.failure_path_like = $fault[1]
    return [pscustomobject]@{ Mock = $mock; Job = $job; Journal = $journal; Config = $config }
}
function Remove-ReportFixture($Fixture) {
    Stop-AtlasMockGitHubApi -State $Fixture.Mock
    Remove-Item -LiteralPath $Fixture.Journal -Force -ErrorAction SilentlyContinue
}

$keyPath = Join-Path ([IO.Path]::GetTempPath()) ('atlas-report-key-' + [guid]::NewGuid().ToString('N') + '.pem')
$rsa = [Security.Cryptography.RSA]::Create(2048)
[IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
$rsa.Dispose()
$env:ATLAS_REPORT_TEST_APP = '123456'
$env:ATLAS_REPORT_TEST_KEY = $keyPath
$failures = @()
$selected = 0
try {
    foreach ($endpoint in @('token', 'metadata', 'authorization', 'lookup', 'create', 'identity', 'completion')) {
        foreach ($mode in @('503', 'timeout')) {
            $name = "$endpoint-$mode"
            if ($name -notlike $Case) { continue }
            $selected++
            $fixture = New-ReportFixture $endpoint
            try {
                if ($mode -eq 'timeout') { $fixture.Mock.failure_delay_milliseconds = [int]5000 }
                $clock = [Diagnostics.Stopwatch]::StartNew()
                $returned = Complete-AtlasJobReport -Job $fixture.Job -Config $fixture.Config -Result $fixture.Job.result `
                    -FailureStage 'run' -JournalPath $fixture.Journal -MaxApiAttempts 1 -ApiTimeoutSeconds 1
                $clock.Stop()
                $requests = Get-AtlasMockRequest -State $fixture.Mock -Method $fixture.Mock.failure_method `
                    -PathLike $fixture.Mock.failure_path_like
                Assert-Report ($requests.Count -eq 1) "$name made $($requests.Count) requests; expected one"
                Assert-Report ($returned.state -eq 'REPORTING_FAILED') "$name retried to $($returned.state) instead of deferring"
                $durable = (Read-AtlasJournal -JournalPath $fixture.Journal)[$fixture.Job.job_id]
                Assert-Report ($durable.state -eq 'REPORTING_FAILED' -and $durable.result.job_state -eq 'FAILED') `
                    "$name lost the durable result"
                if ($mode -eq 'timeout') {
                    Assert-Report ($clock.Elapsed.TotalSeconds -lt 3.5) "$name ignored the supplied one-second timeout"
                }
                if ($endpoint -eq 'create') {
                    Assert-Report $durable.check_create_attempted 'an uncertain POST lost its no-repost marker'
                }
                Write-Host "PASS reporting ${name}: one request, durable REPORTING_FAILED ($([math]::Round($clock.Elapsed.TotalSeconds, 2)) s)"
            } catch {
                $failures += "$name : $($_.Exception.Message)"
                Write-Host "FAIL $($failures[-1])"
            } finally { Remove-ReportFixture $fixture }
        }
    }

    if ('create-multiple-attempt-budget' -like $Case) {
        $selected++
        $fixture = New-ReportFixture 'create'
        try {
            $returned = Complete-AtlasJobReport -Job $fixture.Job -Config $fixture.Config -Result $fixture.Job.result `
                -FailureStage 'run' -JournalPath $fixture.Journal -MaxApiAttempts 4 -ApiTimeoutSeconds 1
            Assert-Report ((Get-AtlasMockRequest -State $fixture.Mock -Method POST -PathLike '*/check-runs').Count -eq 1) `
                'A larger API retry budget repeated a non-idempotent Check Run POST'
            $durable = (Read-AtlasJournal -JournalPath $fixture.Journal)[$fixture.Job.job_id]
            Assert-Report ($returned.state -eq 'REPORTING_FAILED' -and $durable.check_create_attempted) `
                'An uncertain create lost its durable no-repost marker'
            # GitHub still exposes no matching run. Recovery must defer, even
            # after the injected fault clears; it must never POST a second run.
            $returned = Complete-AtlasJobReport -Job $returned -Config $fixture.Config -Result $returned.result `
                -FailureStage 'run' -JournalPath $fixture.Journal -ApiTimeoutSeconds 1
            Assert-Report ($returned.state -eq 'REPORTING_FAILED' -and
                (Get-AtlasMockRequest -State $fixture.Mock -Method POST -PathLike '*/check-runs').Count -eq 1) `
                'Recovery blindly reposted an uncertain Check Run'
            Write-Host 'PASS reporting create remains single-attempt with a larger retry budget and after recovery'
        } finally { Remove-ReportFixture $fixture }
    }

    # As in the pipeline worker-exit drill, override only the worker loop in
    # an isolated module copy. A queue signal makes that test-owned worker
    # throw while the real manager is reporting. No Atlas process is launched.
    $supervisionModes = @()
    if ($IncludeSupervision) { $supervisionModes = @('503', 'timeout') }
    foreach ($mode in $supervisionModes) {
        $selected++
        $fixture = New-ReportFixture 'authorization'
        $fixture.Mock.failure_count = 100
        if ($mode -eq 'timeout') { $fixture.Mock.failure_delay_milliseconds = [int]5000 }
        $queue = New-AtlasJobQueue
        $jobs = [Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
        $jobs[$fixture.Job.job_id] = $fixture.Job
        $faultRoot = Join-Path ([IO.Path]::GetTempPath()) ('atlas-report-worker-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $faultRoot
        Copy-Item -Path (Join-Path $integrationRoot '*.psm1') -Destination $faultRoot
        [IO.File]::AppendAllText((Join-Path $faultRoot 'atlasgithub.service.psm1'), @'

function Start-AtlasJobWorkerLoop {
    param($Queue, $Config, $JournalPath, $PipeSecret, $PolicyPath, $IntegrationRoot)
    while ($Queue.IsEmpty) { Start-Sleep -Milliseconds 10 }
    throw 'test-owned reporting worker exit'
}
'@)
        $shell = [PowerShell]::Create()
        $null = $shell.AddScript({
            param($Root, $Queue, $Jobs, $Config, $Journal)
            Import-Module (Join-Path $Root 'atlasgithub.service.psm1') -Force
            Start-AtlasJobManager -Queue $Queue -Jobs $Jobs -Config $Config -JournalPath $Journal `
                -PipeSecret 'test-only' -PolicyPath 'unused-policy' -IntegrationRoot $Root
        })
        foreach ($argument in @($faultRoot, $queue, $jobs, $fixture.Config, $fixture.Journal)) {
            $null = $shell.AddArgument($argument)
        }
        $handle = $shell.BeginInvoke()
        try {
            $deadline = [DateTimeOffset]::UtcNow.AddSeconds(20)
            while ((Get-AtlasMockRequest -State $fixture.Mock -PathLike '*/installation').Count -eq 0) {
                if ([DateTimeOffset]::UtcNow -ge $deadline) { throw 'Manager never reached downstream authorization' }
                Start-Sleep -Milliseconds 25
            }
            $queue.Enqueue([pscustomobject]@{ stop_test_worker = $true })
            $boundMilliseconds = if ($mode -eq 'timeout') { 7500 } else { 3500 }
            Assert-Report ($handle.AsyncWaitHandle.WaitOne($boundMilliseconds)) "Reporting $mode delayed worker-loss supervision"
            $managerFailure = $null
            try { $null = $shell.EndInvoke($handle) } catch { $managerFailure = $_ }
            Assert-Report ($null -ne $managerFailure -and $managerFailure.Exception.Message -like
                '*An Atlas GitHub job worker stopped unexpectedly.*') 'Manager did not signal the stopped worker'
            Assert-Report ((Get-AtlasMockRequest -State $fixture.Mock -Method GET -PathLike '*/installation').Count -eq 1) `
                "Manager made extra downstream authorization requests during $mode"
            $durable = (Read-AtlasJournal -JournalPath $fixture.Journal)[$fixture.Job.job_id]
            Assert-Report ($durable.state -eq 'REPORTING_FAILED' -and $durable.retry_count -eq 1 -and
                $durable.result.job_state -eq 'FAILED') `
                'Manager lost the pending durable report'
            Write-Host "PASS reporting manager supervises worker loss during a downstream $mode"
        } finally {
            if (-not $handle.IsCompleted) { $shell.Stop() }
            $shell.Dispose()
            Remove-ReportFixture $fixture
            if (-not ([IO.Path]::GetFullPath($faultRoot)).StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Reporting fixture cleanup escaped the temporary directory'
            }
            Remove-Item -LiteralPath $faultRoot -Recurse -Force
        }
    }
    if ($failures.Count -gt 0) { throw ($failures -join '; ') }
    if ($selected -eq 0) { throw "No reporting case matched '$Case'" }
    Write-Output "All $selected reporting budget cases passed."
} finally {
    Remove-Item -LiteralPath $keyPath -Force
    Remove-Item env:ATLAS_REPORT_TEST_APP, env:ATLAS_REPORT_TEST_KEY -ErrorAction SilentlyContinue
}
