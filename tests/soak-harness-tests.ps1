[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$harness = Join-Path $root 'tools\run-soak.ps1'
$acceptance = Join-Path $PSScriptRoot 'soak-acceptance.ps1'
$analyzer = Join-Path $root 'tools\analyze-soak.ps1'
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-test-' + [guid]::NewGuid().ToString('N'))
# The harness binds every run to one candidate executable. The self-test must
# name the candidate it is actually exercising; otherwise a rebuilt candidate
# fails the harness before any of its gates are tested.
$candidateSha256 = (Get-FileHash -LiteralPath $Executable -Algorithm SHA256).Hash.ToLowerInvariant()

function Assert-Throws([scriptblock]$Action, [string]$Message) {
    try {
        & $Action
    } catch {
        return
    }
    throw $Message
}

try {
    $planOutput = & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1440 -PlanOnly -ExpectedCandidateSha256 $candidateSha256
    if (-not $?) { throw 'Plan-only invocation failed' }
    $plan = $planOutput | ConvertFrom-Json
    if ($plan.duration_minutes -ne 1440) { throw 'Plan did not preserve the requested duration' }
    if ([string]::IsNullOrWhiteSpace($plan.executable_sha256)) { throw 'Plan did not record the executable hash' }
    if ($plan.workloads -notcontains 'smoke' -or $plan.vm_counts -notcontains 8) {
        throw 'Plan omitted required soak coverage'
    }

    New-Item -ItemType Directory -Path $scratch | Out-Null
    Assert-Throws {
        & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1440 -PlanOnly -ExpectedCandidateSha256 $candidateSha256
    } 'Harness accepted an existing evidence directory'

    # A candidate hash that does not match the executable must be rejected
    # before any evidence directory is created.
    $wrongHashScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-wronghash-' + [guid]::NewGuid().ToString('N'))
    Assert-Throws {
        & $harness -Executable $Executable -EvidenceDirectory $wrongHashScratch -DurationMinutes 1 -PlanOnly -ExpectedCandidateSha256 ('0' * 64)
    } 'Harness accepted an executable hash that does not match the candidate'
    if (Test-Path -LiteralPath $wrongHashScratch) {
        throw 'Rejected candidate hash still created an evidence directory'
    }

    Remove-Item -LiteralPath $scratch -Recurse -Force
    & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1 -MaximumCycles 1 -PlateauSeconds 0 -ExpectedCandidateSha256 $candidateSha256
    if (-not $?) { throw 'Single-cycle soak invocation failed' }
    $result = Get-Content -LiteralPath (Join-Path $scratch 'result.json') -Raw | ConvertFrom-Json
    if ($result.status -ne 'partial') { throw "Expected partial result, got $($result.status)" }
    if ($result.lifecycle_batches_completed -ne 4) {
        throw "Expected four lifecycle batches, got $($result.lifecycle_batches_completed)"
    }
    if ($result.fault_cancel_drills_completed -ne 2) {
        throw "Expected two fault/cancel drills, got $($result.fault_cancel_drills_completed)"
    }
    if ($result.resource_samples_collected -lt 19) {
        throw "Expected resource samples for all plateaus, got $($result.resource_samples_collected)"
    }
    if ($result.recovery_drills_completed -ne 2) {
        throw "Expected two recovery drills, got $($result.recovery_drills_completed)"
    }
    # missing_required_evidence is a fixed list in run-soak.ps1, so check the
    # recorded drill events themselves for fault/cancel and recovery coverage.
    $runEvents = @(Get-Content -LiteralPath (Join-Path $scratch 'events.jsonl') |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
    foreach ($drill in @('deadline-fault', 'host-cancel')) {
        if (@($runEvents | Where-Object { $_.PSObject.Properties['drill'] -and $_.drill -eq $drill -and $_.outcome -eq 'passed' }).Count -ne 1) {
            throw "Events did not record a passing $drill drill"
        }
    }
    foreach ($scenario in @('forced-supervisor-death-and-restart', 'forced-worker-death-and-smoke-recovery')) {
        if (@($runEvents | Where-Object { $_.PSObject.Properties['scenario'] -and $_.scenario -eq $scenario -and $_.outcome -eq 'passed' }).Count -ne 1) {
            throw "Events did not record a passing $scenario drill"
        }
    }

    $summaryPath = Join-Path $scratch 'soak-summary.json'
    if (-not (Test-Path -LiteralPath $summaryPath)) { throw 'Harness did not produce soak-summary.json' }
    $summary = Get-Content -LiteralPath $summaryPath -Raw | ConvertFrom-Json
    if ($summary.overall_passed) { throw 'Partial soak run was incorrectly marked as passing overall' }
    if ($summary.failed_gates -notcontains 'gate_4_1_duration_24h') {
        throw 'Summary did not flag 24-hour duration failure'
    }
    if ($summary.failed_gates -notcontains 'gate_4_5_host_restart_drill') {
        throw 'Summary did not flag missing host restart drill'
    }

    Assert-Throws {
        & $acceptance -EvidenceDirectory $scratch -ExpectedCandidateSha256 $candidateSha256
    } 'Soak acceptance passed on partial evidence'

    # Test synthetic interrupted/failed run
    $failScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-fail-' + [guid]::NewGuid().ToString('N'))
    try {
        $dummyPlan = [ordered]@{
            schema_version = 1
            executable = $Executable
            executable_sha256 = $candidateSha256
            duration_minutes = 1
        }
        $dummyResult = [ordered]@{
            schema_version = 1
            run_id = 'test-interrupted'
            status = 'failed'
            error_message = 'Injected test failure'
            executable_sha256 = $candidateSha256
            started_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
            completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
            missing_required_evidence = @('host-restart', 'uninterrupted-execution')
        }
        New-Item -ItemType Directory -Path $failScratch | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $failScratch 'plan.json'), ($dummyPlan | ConvertTo-Json))
        [System.IO.File]::WriteAllText((Join-Path $failScratch 'result.json'), ($dummyResult | ConvertTo-Json))
        $failSummary = & $analyzer -EvidenceDirectory $failScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
        if ($failSummary.overall_passed) { throw 'Failed run was incorrectly marked as passing overall' }
        & pwsh -NoProfile -File $analyzer -EvidenceDirectory $failScratch `
            -ExpectedCandidateSha256 $candidateSha256 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { throw 'Failed qualification analysis exited successfully' }
        $persistedSummary = Get-Content -LiteralPath (Join-Path $failScratch 'soak-summary.json') -Raw | ConvertFrom-Json
        if ($persistedSummary.overall_passed) { throw 'Failed analysis persisted a passing summary' }
    } finally {
        Remove-Item -LiteralPath $failScratch -Recurse -Force -ErrorAction SilentlyContinue
    }

} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output 'soak harness tests passed'
