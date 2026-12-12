<#
.SYNOPSIS
Deterministic host-only regressions for mock snapshots and journal replay.
#>
[CmdletBinding()]
param(
    [ValidateSet('All', 'Mock', 'Journal')][string]$Case = 'All',
    [string]$FixtureDirectory = (Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-residuals-' + [guid]::NewGuid().ToString('N')))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
Import-Module (Join-Path $root 'integration/github/atlasgithub.jobs.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'atlasgithub.mockapi.psm1') -Force
$null = New-Item -ItemType Directory -Path $FixtureDirectory -Force
$script:Passed = 0

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    & $Body
    $script:Passed++
    Write-Host "PASS $Name"
}
function New-TestJob {
    New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
        -RepositoryFullName 'o/r' -CommitSha ('a' * 40) -WorkloadId 'atlas-ci-v1' `
        -PolicyVersion 'v1' -PolicyFingerprint ('a' * 64) -EventType 'check_suite' `
        -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
}
function Write-TestJournal([string]$Name, [object[]]$Entries) {
    $path = Join-Path $FixtureDirectory "$Name.jsonl"
    $lines = @($Entries | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 })
    [System.IO.File]::WriteAllText($path, ($lines -join "`n") + "`n")
    return $path
}
function Assert-JournalFailure([string]$Path, [string]$Expected) {
    $failure = $null
    try { $null = Read-AtlasJournal -JournalPath $Path } catch { $failure = $_ }
    Assert-True ($null -ne $failure) 'Malformed journal was accepted'
    Assert-True ($failure.Exception.Message -ceq $Expected) `
        "Expected '$Expected'; received '$($failure.Exception.Message)'"
    Assert-True ($failure.FullyQualifiedErrorId -notlike '*PropertyNotFound*') `
        'StrictMode property access masked the journal validation failure'
}
function Get-FreePort {
    $reservation = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    try {
        $reservation.Start()
        return $reservation.LocalEndpoint.Port
    } finally { $reservation.Stop() }
}

if ($Case -in @('All', 'Mock')) {
    Test-Case 'mock enumeration survives one cross-runspace POST and a Clear' {
        $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
        try {
            foreach ($id in @(100, 101)) {
                $mock.check_runs.Add([pscustomobject]@{
                    id = $id; head_sha = ('a' * 40); name = 'Atlas'; external_id = "seed-$id"
                    status = 'queued'; app = @{ id = 123456 }
                })
            }
            # Pause a test-runspace enumeration, then make exactly one Add on
            # the accept runspace. This forces the old List invalidation with
            # no probabilistic race, background load or WHP execution.
            $enumerator = $mock.check_runs.GetEnumerator()
            try {
                Assert-True ($enumerator.MoveNext() -and $enumerator.Current.id -eq 100) 'FIFO seed order changed'
                $created = Invoke-RestMethod -Method Post -Uri ($mock.base_url + '/repos/o/r/check-runs') `
                    -ContentType 'application/json' -TimeoutSec 5 -Body (@{
                        head_sha = ('a' * 40); name = 'Atlas'; external_id = 'created'
                    } | ConvertTo-Json -Compress)
                Assert-True ($created.id -eq 4242) 'POST did not create its run'
                Assert-True ($enumerator.MoveNext() -and $enumerator.Current.id -eq 101) `
                    'Concurrent POST invalidated the original snapshot'
                Assert-True (-not $enumerator.MoveNext()) 'Original snapshot included a later POST'
            } finally { $enumerator.Dispose() }

            $uri = $mock.base_url + '/repos/o/r/commits/' + ('a' * 40) + '/check-runs?per_page=2&page='
            $first = Invoke-RestMethod -Uri ($uri + '1') -TimeoutSec 5
            $second = Invoke-RestMethod -Uri ($uri + '2') -TimeoutSec 5
            Assert-True ($first.total_count -eq 3 -and $first.check_runs.Count -eq 2 -and
                $first.check_runs[0].id -eq 100 -and $first.check_runs[1].id -eq 101 -and
                $second.check_runs.Count -eq 1 -and $second.check_runs[0].id -eq 4242) `
                'Fresh API snapshots lost an inserted run or changed pagination order'
            $enumerator = $mock.check_runs.GetEnumerator()
            try {
                $mock.check_runs.Clear()
                $ids = [System.Collections.Generic.List[long]]::new()
                while ($enumerator.MoveNext()) { $ids.Add([long]$enumerator.Current.id) }
                Assert-True (($ids -join ',') -ceq '100,101,4242') 'Clear invalidated a captured snapshot'
            } finally { $enumerator.Dispose() }
            $empty = Invoke-RestMethod -Uri ($uri + '1') -TimeoutSec 5
            Assert-True ($empty.total_count -eq 0 -and $empty.check_runs.Count -eq 0) 'Clear was not visible to API lookup'
            Assert-True ($mock.errors.IsEmpty) 'Mock recorded an unexpected handler failure'
        } finally { Stop-AtlasMockGitHubApi -State $mock }
    }

    Test-Case 'mock fault latency is bounded and applies only to matching faults' {
        $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
        try {
            Assert-True ($mock.failure_delay_milliseconds -eq 0) 'Fault delay default changed'
            $mock.failure_mode = 'error'
            $mock.failure_status = 503
            $mock.failure_count = 1
            $mock.failure_method = 'PATCH'
            $mock.failure_path_like = '/delayed-fault'
            # An invalid delay on a nonmatching request must neither fail nor
            # consume the configured fault. Only matching faults inspect it.
            $mock.failure_delay_milliseconds = -1
            $null = Invoke-RestMethod -Uri ($mock.base_url + '/delayed-fault') -TimeoutSec 5
            $null = Invoke-RestMethod -Method Patch -Uri ($mock.base_url + '/other-path') -TimeoutSec 5
            Assert-True ($mock.failure_count -eq 1 -and $mock.errors.IsEmpty) 'Nonmatching request consumed the fault'
            $mock.failure_delay_milliseconds = 40
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $null = Invoke-RestMethod -Method Patch -Uri ($mock.base_url + '/delayed-fault') `
                -TimeoutSec 5 -SkipHttpErrorCheck -StatusCodeVariable status
            Assert-True ($status -eq 503 -and $mock.failure_count -eq 0 -and $watch.ElapsedMilliseconds -ge 40) `
                'Matching fault omitted the latency, status or one-shot consumption'
            foreach ($invalidDelay in @(-1, 5001, '40')) {
                $mock.failure_count = 1
                $mock.failure_delay_milliseconds = $invalidDelay
                $failed = $false
                try {
                    $null = Invoke-RestMethod -Method Patch -Uri ($mock.base_url + '/delayed-fault') -TimeoutSec 5
                } catch { $failed = $true }
                $errorRecord = $null
                Assert-True ($failed -and $mock.errors.TryDequeue([ref]$errorRecord)) 'Invalid delay was not rejected'
                Assert-True ($errorRecord.message -ceq 'Mock failure delay must be an integer from 0 through 5000 milliseconds.') `
                    'Invalid delay produced an unrelated mock failure'
            }
            Assert-True ($mock.errors.IsEmpty) 'Mock recorded an unrelated handler error'
        } finally { Stop-AtlasMockGitHubApi -State $mock }
    }
}

if ($Case -in @('All', 'Journal')) {
    Test-Case 'missing core journal identities fail explicitly in first and later records' {
        foreach ($field in @('installation_id', 'repository_id', 'repository_full_name',
                'commit_sha', 'workload_id', 'policy_version', 'event_type')) {
            foreach ($position in @('first', 'later')) {
                foreach ($defect in @('missing', 'null', 'empty', 'blank')) {
                    $first = New-TestJob
                    $next = New-TestJob
                    $next.state = 'VALIDATED'
                    $broken = if ($position -eq 'first') { $first } else { $next }
                    switch ($defect) {
                        'missing' { $broken.PSObject.Properties.Remove($field) }
                        'null' { $broken.$field = $null }
                        'empty' { $broken.$field = '' }
                        'blank' { $broken.$field = ' ' }
                    }
                    $entries = @(@{ job_id = $first.job_id; job = $first })
                    if ($position -eq 'later') {
                        $entries += @{ job_id = $next.job_id; from = 'RECEIVED'; to = 'VALIDATED'; job = $next }
                    }
                    $path = Write-TestJournal "$defect-$field-$position" $entries
                    Assert-JournalFailure $path 'The job journal contains an incomplete job identity.'
                }
            }
        }
    }

    Test-Case 'supported legacy defaults replay across snapshots and later transitions' {
        $first = New-TestJob
        $next = New-TestJob
        $next.state = 'CHECK_CREATING'
        $first.state = 'QUEUED'
        foreach ($job in @($first, $next)) {
            foreach ($field in @('policy_fingerprint', 'check_create_attempted', 'cancel_requested', 'retry_count', 'delivery_ids')) {
                $job.PSObject.Properties.Remove($field)
            }
        }
        $path = Write-TestJournal 'legacy-defaults' @(
            @{ job_id = $first.job_id; job = $first },
            @{ job_id = $next.job_id; from = 'QUEUED'; to = 'CHECK_CREATING'; job = $next }
        )
        $jobs = Read-AtlasJournal -JournalPath $path
        $job = $jobs[$first.job_id]
        Assert-True ($jobs.Count -eq 1 -and $job.state -ceq 'CHECK_CREATING' -and
            $null -eq $job.policy_fingerprint -and $job.check_create_attempted -eq $true -and
            $job.cancel_requested -eq $false -and $job.retry_count -eq 0 -and $job.delivery_ids.Count -eq 0) `
            'Legacy normalization lost identity, optional defaults or the uncertain-create marker'
        Assert-True ($job.commit_sha -ceq ('a' * 40) -and $job.repository_id -ceq '2') 'Legacy identity changed'
        $next | Add-Member -NotePropertyName policy_fingerprint -NotePropertyValue ('a' * 64)
        $path = Write-TestJournal 'legacy-fingerprint-added' @(
            @{ job_id = $first.job_id; job = $first },
            @{ job_id = $next.job_id; from = 'QUEUED'; to = 'CHECK_CREATING'; job = $next }
        )
        Assert-JournalFailure $path 'The job journal changed an immutable job identity.'
    }

    Test-Case 'immutable identities and accepted delivery membership still fail closed' {
        foreach ($field in @('installation_id', 'repository_id', 'repository_full_name', 'commit_sha',
                'workload_id', 'policy_version', 'policy_fingerprint', 'event_type')) {
            $first = New-TestJob
            $next = New-TestJob
            $next.state = 'VALIDATED'
            $next.$field = 'changed'
            $path = Write-TestJournal "changed-$field" @(
                @{ job_id = $first.job_id; job = $first },
                @{ job_id = $next.job_id; from = 'RECEIVED'; to = 'VALIDATED'; job = $next }
            )
            Assert-JournalFailure $path 'The job journal changed an immutable job identity.'
        }
        $first = New-TestJob
        $next = New-TestJob
        $next.state = 'VALIDATED'
        $next.delivery_ids = @()
        $path = Write-TestJournal 'removed-delivery' @(
            @{ job_id = $first.job_id; job = $first },
            @{ job_id = $next.job_id; from = 'RECEIVED'; to = 'VALIDATED'; job = $next }
        )
        Assert-JournalFailure $path 'The job journal removed an accepted delivery.'
        $next = New-TestJob
        $next.state = 'VALIDATED'
        $first.github_check_run_id = '4242'
        $next.github_check_run_id = '4243'
        $path = Write-TestJournal 'changed-check-id' @(
            @{ job_id = $first.job_id; job = $first },
            @{ job_id = $next.job_id; from = 'RECEIVED'; to = 'VALIDATED'; job = $next }
        )
        Assert-JournalFailure $path 'The job journal changed an assigned Check Run identifier.'
    }

    Test-Case 'complete corruption and discontinuous transitions are still rejected' {
        $job = New-TestJob
        $path = Write-TestJournal 'corrupt-complete-record' @(@{ job_id = $job.job_id; job = $job })
        [System.IO.File]::AppendAllText($path, "{broken}`n")
        Assert-JournalFailure $path 'The job journal contains a malformed complete record.'
        $next = New-TestJob
        $next.state = 'QUEUED'
        $path = Write-TestJournal 'discontinuous-transition' @(
            @{ job_id = $job.job_id; job = $job },
            @{ job_id = $next.job_id; from = 'VALIDATED'; to = 'QUEUED'; job = $next }
        )
        Assert-JournalFailure $path 'The job journal contains a discontinuous state transition.'
    }
}

Write-Host "All $script:Passed residual regression groups passed."
