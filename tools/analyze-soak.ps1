[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [switch]$AllowPartial
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$expectedCandidateSha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'

function ConvertTo-DateTimeOffset($Value) {
    if ($null -eq $Value) { return [DateTimeOffset]::UtcNow }
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [System.DateTime]) { return [DateTimeOffset]$Value }
    $str = [string]$Value
    $dto = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($str, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$dto)) {
        return $dto
    }
    if ([DateTimeOffset]::TryParse($str, [System.Globalization.CultureInfo]::CurrentCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$dto)) {
        return $dto
    }
    return [DateTimeOffset][System.DateTime]::Parse($str)
}

function Get-Median([double[]]$Values) {
    if ($null -eq $Values -or $Values.Count -eq 0) { return 0.0 }
    $sorted = @($Values | Sort-Object)
    $mid = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 0) {
        return ($sorted[$mid - 1] + $sorted[$mid]) / 2.0
    }
    return [double]$sorted[$mid]
}

$planPath = Join-Path $EvidenceDirectory 'plan.json'
$resultPath = Join-Path $EvidenceDirectory 'result.json'
$eventsPath = Join-Path $EvidenceDirectory 'events.jsonl'
$resourcesPath = Join-Path $EvidenceDirectory 'resource-samples.jsonl'
$summaryPath = Join-Path $EvidenceDirectory 'soak-summary.json'

if (-not (Test-Path -LiteralPath $planPath)) { throw "plan.json missing from $EvidenceDirectory" }
if (-not (Test-Path -LiteralPath $resultPath)) { throw "result.json missing from $EvidenceDirectory" }

$plan = Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json
$result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json

if ($plan.executable_sha256 -ne $expectedCandidateSha256) {
    throw "Plan executable hash $($plan.executable_sha256) does not match frozen T6 candidate $expectedCandidateSha256"
}
if ($result.executable_sha256 -ne $expectedCandidateSha256) {
    throw "Result executable hash $($result.executable_sha256) does not match frozen T6 candidate $expectedCandidateSha256"
}

# 1. Duration check
$startedUtc = ConvertTo-DateTimeOffset $result.started_at_utc
$completedUtc = ConvertTo-DateTimeOffset $result.completed_at_utc
$actualDurationMinutes = ($completedUtc - $startedUtc).TotalMinutes
$meetsDuration = ($actualDurationMinutes -ge 1440.0) -and ($result.status -eq 'passed')

# 2. Events evaluation
$events = if (Test-Path -LiteralPath $eventsPath) {
    @(Get-Content -LiteralPath $eventsPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
} else { @() }

$lifecycleBatches = @($events | Where-Object { $null -ne $_.PSObject.Properties['batch_wall_ms'] -or ($null -ne $_.PSObject.Properties['vm_count'] -and $_.PSObject.Properties['outcome'].Value -eq 'passed') })
$batchCounts = @($lifecycleBatches | ForEach-Object { [int]$_.vm_count })
$hasAllVmCounts = ($batchCounts -contains 1) -and ($batchCounts -contains 2) -and ($batchCounts -contains 4) -and ($batchCounts -contains 8)
$hasHarnessFailure = @($events | Where-Object { $_.PSObject.Properties['event'] -and $_.event -eq 'harness_failure' }).Count -gt 0
$meetsLifecycle = ($lifecycleBatches.Count -ge 4) -and $hasAllVmCounts -and (-not $hasHarnessFailure)

# 3. Fault and Cancel Drills
$deadlineFault = @($events | Where-Object { $_.PSObject.Properties['drill'] -and $_.drill -eq 'deadline-fault' -and $_.outcome -eq 'passed' })
$hostCancel = @($events | Where-Object { $_.PSObject.Properties['drill'] -and $_.drill -eq 'host-cancel' -and $_.outcome -eq 'passed' })
$meetsFaultCancel = ($deadlineFault.Count -ge 1) -and ($hostCancel.Count -ge 1)

# 4. Recovery Drills (Supervisor and Worker Death)
$supDrill = @($events | Where-Object { $_.PSObject.Properties['scenario'] -and $_.scenario -eq 'forced-supervisor-death-and-restart' -and $_.outcome -eq 'passed' })
$workerDrill = @($events | Where-Object { $_.PSObject.Properties['scenario'] -and $_.scenario -eq 'forced-worker-death-and-smoke-recovery' -and $_.outcome -eq 'passed' })
$recoveryTimeOk = $true
foreach ($d in ($supDrill + $workerDrill)) {
    if ([double]$d.elapsed_ms -ge 600000.0) { $recoveryTimeOk = $false }
}
$meetsRecoveryDrills = ($supDrill.Count -ge 1) -and ($workerDrill.Count -ge 1) -and $recoveryTimeOk

# 5. Host Restart Drill
$hostRestart = @($events | Where-Object { $_.PSObject.Properties['drill'] -and $_.drill -eq 'host-restart' -and $_.outcome -eq 'passed' })
$hasHostRestartEvidence = ($hostRestart.Count -ge 1) -and ($result.missing_required_evidence -notcontains 'host-restart')

# 6. Resource Samples Analysis
$resourceSamples = if (Test-Path -LiteralPath $resourcesPath) {
    @(Get-Content -LiteralPath $resourcesPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
} else { @() }

$resourceStats = [ordered]@{}
$resourceGrowthOk = $true
$growthViolations = [System.Collections.Generic.List[string]]::new()

$supervisorSamples = @($resourceSamples | Where-Object { $_.role -eq 'supervisor' })
if ($supervisorSamples.Count -gt 0) {
    $subPvt = @($supervisorSamples | ForEach-Object { [double]$_.private_bytes })
    $subHnd = @($supervisorSamples | ForEach-Object { [double]$_.handles })
    $resourceStats['supervisor'] = [ordered]@{
        sample_count = $supervisorSamples.Count
        min_private_bytes = ($subPvt | Measure-Object -Minimum).Minimum
        max_private_bytes = ($subPvt | Measure-Object -Maximum).Maximum
        median_private_bytes = Get-Median $subPvt
        min_handles = ($subHnd | Measure-Object -Minimum).Minimum
        max_handles = ($subHnd | Measure-Object -Maximum).Maximum
        median_handles = Get-Median $subHnd
    }
}

foreach ($count in @(1, 2, 4, 8)) {
    $plateauSamples = @($resourceSamples | Where-Object { [int]$_.plateau_vm_count -eq $count })
    if ($plateauSamples.Count -gt 0) {
        $pvt = @($plateauSamples | ForEach-Object { [double]$_.private_bytes })
        $hnd = @($plateauSamples | ForEach-Object { [double]$_.handles })
        $resourceStats["plateau_${count}_vms"] = [ordered]@{
            sample_count = $plateauSamples.Count
            median_private_bytes = Get-Median $pvt
            max_private_bytes = ($pvt | Measure-Object -Maximum).Maximum
            median_handles = Get-Median $hnd
            max_handles = ($hnd | Measure-Object -Maximum).Maximum
        }
    }
}

# If continuous run >= 120 minutes, check 60-minute start vs end medians
$sustainedMedianComparison = $null
if ($actualDurationMinutes -ge 120.0 -and $supervisorSamples.Count -ge 120) {
    $firstHourLimit = $startedUtc.AddMinutes(60)
    $lastHourStart = $completedUtc.AddMinutes(-60)
    $firstHourSup = @($supervisorSamples | Where-Object { (ConvertTo-DateTimeOffset $_.at_utc) -le $firstHourLimit })
    $lastHourSup = @($supervisorSamples | Where-Object { (ConvertTo-DateTimeOffset $_.at_utc) -ge $lastHourStart })
    if ($firstHourSup.Count -gt 0 -and $lastHourSup.Count -gt 0) {
        $firstPvtMed = Get-Median @($firstHourSup | ForEach-Object { [double]$_.private_bytes })
        $lastPvtMed = Get-Median @($lastHourSup | ForEach-Object { [double]$_.private_bytes })
        $pvtGrowth = $lastPvtMed - $firstPvtMed
        $firstHndMed = Get-Median @($firstHourSup | ForEach-Object { [double]$_.handles })
        $lastHndMed = Get-Median @($lastHourSup | ForEach-Object { [double]$_.handles })
        $hndGrowth = $lastHndMed - $firstHndMed

        $sustainedMedianComparison = [ordered]@{
            first_hour_median_private_bytes = $firstPvtMed
            last_hour_median_private_bytes = $lastPvtMed
            private_bytes_growth = $pvtGrowth
            first_hour_median_handles = $firstHndMed
            last_hour_median_handles = $lastHndMed
            handle_growth = $hndGrowth
            private_bytes_limit_exceeded = ($pvtGrowth -gt (8 * 1024 * 1024))
            handles_limit_exceeded = ($hndGrowth -gt 8)
        }
        if ($pvtGrowth -gt (8 * 1024 * 1024)) {
            $growthViolations.Add("Supervisor private memory grew by $pvtGrowth bytes (limit 8 MiB)")
            $resourceGrowthOk = $false
        }
        if ($hndGrowth -gt 8) {
            $growthViolations.Add("Supervisor handles grew by $hndGrowth handles (limit 8)")
            $resourceGrowthOk = $false
        }
    } else {
        $growthViolations.Add('Insufficient 60-minute window samples for median comparison')
        $resourceGrowthOk = $false
    }
} else {
    # If run did not reach sustained 24-hour threshold
    if (-not $meetsDuration) {
        $growthViolations.Add('Run duration insufficient for 24-hour 60-minute median plateau comparison')
        $resourceGrowthOk = $false
    }
}

$gates = [ordered]@{
    gate_4_1_duration_24h = [ordered]@{
        required = 'Continuous >= 24 hours (1440 minutes) on frozen candidate'
        observed_minutes = [math]::Round($actualDurationMinutes, 2)
        passed = $meetsDuration
    }
    gate_4_2_lifecycle_batches = [ordered]@{
        required = 'Batches at 1, 2, 4, 8 VMs with zero unhandled crashes/orphans'
        completed_batches = $lifecycleBatches.Count
        vm_counts_covered = $batchCounts | Select-Object -Unique
        passed = $meetsLifecycle
    }
    gate_4_3_fault_cancel_drills = [ordered]@{
        required = 'Deadline fault diagnosed as run failure; host cancel cleanly stopped'
        deadline_fault_passed = ($deadlineFault.Count -ge 1)
        host_cancel_passed = ($hostCancel.Count -ge 1)
        passed = $meetsFaultCancel
    }
    gate_4_4_recovery_drills = [ordered]@{
        required = 'Supervisor and worker death recovered within 10-minute limit'
        supervisor_recovery_passed = ($supDrill.Count -ge 1)
        worker_recovery_passed = ($workerDrill.Count -ge 1)
        under_10_minutes = $recoveryTimeOk
        passed = $meetsRecoveryDrills
    }
    gate_4_5_host_restart_drill = [ordered]@{
        required = 'Real host restart drill recorded with real-WHP full CTest pass'
        restart_drill_recorded = ($hostRestart.Count -ge 1)
        passed = $hasHostRestartEvidence
    }
    gate_4_6_resource_growth_limits = [ordered]@{
        required = 'First/last 60-minute medians <= +8 MiB and <= +8 handles; zero orphan accumulation'
        violations = @($growthViolations)
        passed = $resourceGrowthOk
    }
}

$failedGates = [System.Collections.Generic.List[string]]::new()
foreach ($g in $gates.Keys) {
    if (-not $gates[$g].passed) { $failedGates.Add($g) }
}

$overallPassed = ($failedGates.Count -eq 0)

$summary = [ordered]@{
    schema_version = 1
    evidence_directory = (Resolve-Path -LiteralPath $EvidenceDirectory).Path
    executable_sha256 = $result.executable_sha256
    run_id = $result.run_id
    started_at_utc = $result.started_at_utc
    completed_at_utc = $result.completed_at_utc
    duration_minutes = [math]::Round($actualDurationMinutes, 2)
    harness_status = $result.status
    overall_passed = $overallPassed
    failed_gates = @($failedGates)
    gates = $gates
    resource_stats = $resourceStats
    sustained_median_comparison = $sustainedMedianComparison
}

[System.IO.File]::WriteAllText($summaryPath, ($summary | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))

if (-not $overallPassed -and -not $AllowPartial) {
    Write-Warning "Soak analysis identified failed gates: $($failedGates -join ', ')"
}

return $summary
