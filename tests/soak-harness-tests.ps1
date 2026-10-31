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

function Assert-Throws([scriptblock]$Action, [string]$Message) {
    try {
        & $Action
    } catch {
        return
    }
    throw $Message
}

try {
    $planOutput = & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1440 -PlanOnly
    if (-not $?) { throw 'Plan-only invocation failed' }
    $plan = $planOutput | ConvertFrom-Json
    if ($plan.duration_minutes -ne 1440) { throw 'Plan did not preserve the requested duration' }
    if ([string]::IsNullOrWhiteSpace($plan.executable_sha256)) { throw 'Plan did not record the executable hash' }
    if ($plan.workloads -notcontains 'smoke' -or $plan.vm_counts -notcontains 8) {
        throw 'Plan omitted required soak coverage'
    }

    New-Item -ItemType Directory -Path $scratch | Out-Null
    Assert-Throws {
        & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1440 -PlanOnly
    } 'Harness accepted an existing evidence directory'

    Remove-Item -LiteralPath $scratch -Recurse -Force
    & $harness -Executable $Executable -EvidenceDirectory $scratch -DurationMinutes 1 -MaximumCycles 1 -PlateauSeconds 0
    if (-not $?) { throw 'Single-cycle soak invocation failed' }
    $result = Get-Content -LiteralPath (Join-Path $scratch 'result.json') -Raw | ConvertFrom-Json
    if ($result.status -ne 'partial') { throw "Expected partial result, got $($result.status)" }
    if ($result.lifecycle_batches_completed -ne 4) {
        throw "Expected four lifecycle batches, got $($result.lifecycle_batches_completed)"
    }
    if ($result.fault_cancel_drills_completed -ne 2) {
        throw "Expected two fault/cancel drills, got $($result.fault_cancel_drills_completed)"
    }
    if ($result.missing_required_evidence -contains 'fault-cancel') {
        throw 'Result did not record fault/cancel coverage'
    }
    if ($result.resource_samples_collected -lt 19) {
        throw "Expected resource samples for all plateaus, got $($result.resource_samples_collected)"
    }
    if ($result.recovery_drills_completed -ne 2) {
        throw "Expected two recovery drills, got $($result.recovery_drills_completed)"
    }
    if ($result.missing_required_evidence -contains 'forced-worker-death' -or $result.missing_required_evidence -contains 'forced-supervisor-death') {
        throw 'Result did not record recovery-drill coverage'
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
        & $acceptance -EvidenceDirectory $scratch
    } 'Soak acceptance passed on partial evidence'

    # Test synthetic interrupted/failed run
    $failScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-fail-' + [guid]::NewGuid().ToString('N'))
    try {
        $dummyPlan = [ordered]@{
            schema_version = 1
            executable = $Executable
            executable_sha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
            duration_minutes = 1
        }
        $dummyResult = [ordered]@{
            schema_version = 1
            run_id = 'test-interrupted'
            status = 'failed'
            error_message = 'Injected test failure'
            executable_sha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
            started_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
            completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
            missing_required_evidence = @('host-restart', 'uninterrupted-execution')
        }
        New-Item -ItemType Directory -Path $failScratch | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $failScratch 'plan.json'), ($dummyPlan | ConvertTo-Json))
        [System.IO.File]::WriteAllText((Join-Path $failScratch 'result.json'), ($dummyResult | ConvertTo-Json))
        $failSummary = & $analyzer -EvidenceDirectory $failScratch -AllowPartial
        if ($failSummary.overall_passed) { throw 'Failed run was incorrectly marked as passing overall' }
    } finally {
        Remove-Item -LiteralPath $failScratch -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Test synthetic 24-hour run with memory violation (> 8 MiB)
    $violationScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-viol-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $violationScratch | Out-Null
        $start24h = [DateTimeOffset]::UtcNow.AddMinutes(-1445)
        $end24h = [DateTimeOffset]::UtcNow
        $vPlan = [ordered]@{
            schema_version = 1
            executable = $Executable
            executable_sha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
            duration_minutes = 1440
        }
        $vResult = [ordered]@{
            schema_version = 1
            run_id = 'test-24h-violation'
            status = 'passed'
            executable_sha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
            started_at_utc = $start24h.ToString('o')
            completed_at_utc = $end24h.ToString('o')
            missing_required_evidence = @()
        }
        [System.IO.File]::WriteAllText((Join-Path $violationScratch 'plan.json'), ($vPlan | ConvertTo-Json))
        [System.IO.File]::WriteAllText((Join-Path $violationScratch 'result.json'), ($vResult | ConvertTo-Json))
        $eventsList = [System.Collections.Generic.List[string]]::new()
        foreach ($c in @(1, 2, 4, 8)) {
            $eventsList.Add(([ordered]@{ vm_count = $c; outcome = 'passed' } | ConvertTo-Json -Compress))
        }
        $eventsList.Add(([ordered]@{ drill = 'deadline-fault'; outcome = 'passed' } | ConvertTo-Json -Compress))
        $eventsList.Add(([ordered]@{ drill = 'host-cancel'; outcome = 'passed' } | ConvertTo-Json -Compress))
        $eventsList.Add(([ordered]@{ scenario = 'forced-supervisor-death-and-restart'; outcome = 'passed'; elapsed_ms = 250.0 } | ConvertTo-Json -Compress))
        $eventsList.Add(([ordered]@{ scenario = 'forced-worker-death-and-smoke-recovery'; outcome = 'passed'; elapsed_ms = 200.0 } | ConvertTo-Json -Compress))
        $eventsList.Add(([ordered]@{ drill = 'host-restart'; outcome = 'passed' } | ConvertTo-Json -Compress))
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), $eventsList.ToArray())

        # Samples with memory violation: 10 MiB growth (> 8 MiB)
        $samplesList = [System.Collections.Generic.List[string]]::new()
        for ($m = 0; $m -lt 70; $m++) {
            $samplesList.Add(([ordered]@{ at_utc = $start24h.AddMinutes($m).ToString('o'); plateau_vm_count = 1; role = 'supervisor'; pid = 1000; private_bytes = 10MB; handles = 50 } | ConvertTo-Json -Compress))
        }
        for ($m = 0; $m -lt 70; $m++) {
            $samplesList.Add(([ordered]@{ at_utc = $end24h.AddMinutes(-70 + $m).ToString('o'); plateau_vm_count = 1; role = 'supervisor'; pid = 1000; private_bytes = 20MB; handles = 50 } | ConvertTo-Json -Compress))
        }
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'resource-samples.jsonl'), $samplesList.ToArray())

        $vSummary = & $analyzer -EvidenceDirectory $violationScratch -AllowPartial
        if ($vSummary.overall_passed) { throw 'Resource memory violation was not flagged' }
        if ($vSummary.failed_gates -notcontains 'gate_4_6_resource_growth_limits') {
            throw 'gate_4_6_resource_growth_limits was not in failed_gates'
        }

        # Clean 24-hour pass with memory growth within 8 MiB (+2 MiB) and handles (+2)
        $samplesList.Clear()
        for ($m = 0; $m -lt 70; $m++) {
            $samplesList.Add(([ordered]@{ at_utc = $start24h.AddMinutes($m).ToString('o'); plateau_vm_count = 1; role = 'supervisor'; pid = 1000; private_bytes = 10MB; handles = 50 } | ConvertTo-Json -Compress))
        }
        for ($m = 0; $m -lt 70; $m++) {
            $samplesList.Add(([ordered]@{ at_utc = $end24h.AddMinutes(-70 + $m).ToString('o'); plateau_vm_count = 1; role = 'supervisor'; pid = 1000; private_bytes = 12MB; handles = 52 } | ConvertTo-Json -Compress))
        }
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'resource-samples.jsonl'), $samplesList.ToArray())

        $passSummary = & $analyzer -EvidenceDirectory $violationScratch -AllowPartial
        if (-not $passSummary.overall_passed) {
            throw "Synthetic 24h pass failed gates: $($passSummary.failed_gates -join ', ')"
        }
        & $acceptance -EvidenceDirectory $violationScratch | Out-Null
    } finally {
        Remove-Item -LiteralPath $violationScratch -Recurse -Force -ErrorAction SilentlyContinue
    }
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output 'soak harness tests passed'
