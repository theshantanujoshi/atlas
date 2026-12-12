[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedCandidateSha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861',
    [switch]$AllowPartial
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$expectedCandidateSha256 = $ExpectedCandidateSha256.ToLowerInvariant()

function ConvertTo-DateTimeOffset($Value) {
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { throw 'Missing evidence timestamp' }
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

# .NET file APIs resolve relative paths against the process directory, not
# the PowerShell location, so resolve once against the PowerShell location.
$EvidenceDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($EvidenceDirectory)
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

$events = if (Test-Path -LiteralPath $eventsPath) {
    @(Get-Content -LiteralPath $eventsPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
} else { @() }
$hasHarnessFailure = @($events | Where-Object { $_.PSObject.Properties['event'] -and $_.event -eq 'harness_failure' }).Count -gt 0

# 1. Duration check. run-soak.ps1 reports a full-length run as 'incomplete'
# (or 'partial' when cycle-bounded) because host-restart and per-minute
# evidence are still missing; gates 4.5 and 4.6 judge those separately.
$startedUtc = ConvertTo-DateTimeOffset $result.started_at_utc
$completedUtc = ConvertTo-DateTimeOffset $result.completed_at_utc
$actualDurationMinutes = ($completedUtc - $startedUtc).TotalMinutes
$meetsDuration = ($actualDurationMinutes -ge 1440.0) -and
    ($result.status -in @('passed', 'incomplete', 'partial')) -and (-not $hasHarnessFailure)

# 2. Lifecycle batches count only when the batch itself passed.
$lifecycleBatches = @($events | Where-Object {
    $_.PSObject.Properties['vm_count'] -and $_.PSObject.Properties['outcome'] -and $_.outcome -eq 'passed'
})
$batchCounts = @($lifecycleBatches | ForEach-Object { [int]$_.vm_count })
$hasAllVmCounts = ($batchCounts -contains 1) -and ($batchCounts -contains 2) -and ($batchCounts -contains 4) -and ($batchCounts -contains 8)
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
function Test-HostRestartEvidence($Event) {
    foreach ($field in @('elapsed_ms', 'preflight_exit', 'postflight_exit',
            'smoke_passed', 'orphan_processes', 'pre_boot_utc', 'post_boot_utc',
            'restart_requested_utc')) {
        if (-not $Event.PSObject.Properties[$field] -or $null -eq $Event.$field) { return $false }
    }
    foreach ($field in @('pre_boot_utc', 'post_boot_utc', 'restart_requested_utc')) {
        if ([string]::IsNullOrWhiteSpace([string]$Event.$field)) { return $false }
    }
    $elapsed = [double]$Event.elapsed_ms
    if ($Event.outcome -ne 'passed' -or
        [double]::IsNaN($elapsed) -or [double]::IsInfinity($elapsed) -or
        $elapsed -lt 0 -or $elapsed -gt 600000 -or
        [int]$Event.preflight_exit -ne 0 -or [int]$Event.postflight_exit -ne 0 -or
        $Event.smoke_passed -ne $true -or [int]$Event.orphan_processes -ne 0) {
        return $false
    }
    try {
        $preBoot = ConvertTo-DateTimeOffset $Event.pre_boot_utc
        $postBoot = ConvertTo-DateTimeOffset $Event.post_boot_utc
        $requested = ConvertTo-DateTimeOffset $Event.restart_requested_utc
    } catch { return $false }
    return $postBoot -gt $preBoot -and $postBoot -ge $requested
}
$hostRestart = @($events | Where-Object { $_.PSObject.Properties['drill'] -and $_.drill -eq 'host-restart' })
$verifiedHostRestart = @($hostRestart | Where-Object { Test-HostRestartEvidence $_ })
$hasHostRestartEvidence = ($verifiedHostRestart.Count -ge 1) -and ($result.missing_required_evidence -notcontains 'host-restart')

# 6. Resource Samples Analysis
# Wrap the whole if-expression: its output unrolls one sample to a scalar
# and zero samples to $null, where strict mode rejects .Count.
$resourceSamples = @(if (Test-Path -LiteralPath $resourcesPath) {
    Get-Content -LiteralPath $resourcesPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json }
})
$expectedWorkerCount = 0
if ($null -ne $plan.PSObject.Properties['resource_sampling'] -and
    $null -ne $plan.resource_sampling -and
    $null -ne $plan.resource_sampling.PSObject.Properties['workers']) {
    $expectedWorkerCount = [int]$plan.resource_sampling.workers
}

$resourceStats = [ordered]@{}
$resourceGrowthOk = $true
$growthViolations = [System.Collections.Generic.List[string]]::new()

# The harness samples the persistent supervisor and ALL persistent workers in
# one batch, with the same timestamp and plateau (including plateau zero).
# Validate that series before calculating medians; sparse workers or replacement
# processes must not silently become evidence of stable surviving workers.
$validSamples = [System.Collections.Generic.List[object]]::new()
foreach ($sample in $resourceSamples) {
    try {
        if (-not $sample.PSObject.Properties['at_utc']) { throw 'Missing evidence timestamp' }
        $at = ConvertTo-DateTimeOffset $sample.at_utc
        if ($at -lt $startedUtc -or $at -gt $completedUtc) { throw 'Resource timestamp outside run' }
        if ($sample.role -notin @('supervisor', 'worker') -or [int]$sample.pid -lt 1 -or
            [int]$sample.plateau_vm_count -notin @(0, 1, 2, 4, 8)) { throw 'Invalid resource identity or plateau' }
        if ($sample.role -eq 'worker' -and (-not $sample.PSObject.Properties['vm'] -or
                [string]::IsNullOrWhiteSpace([string]$sample.vm))) { throw 'Missing persistent worker name' }
        $sample.at_utc = $at.ToUniversalTime().ToString('o')
        $validSamples.Add($sample)
    } catch {
        $growthViolations.Add('Invalid resource sample: ' + $_.Exception.Message)
        $resourceGrowthOk = $false
    }
}
$resourceSamples = @($validSamples.ToArray())
$identities = @($resourceSamples | Group-Object -Property {
    if ($_.role -eq 'worker') { "worker:$($_.vm)" } else { 'supervisor' }
})
if (@($identities | Where-Object { $_.Name -like 'worker:*' }).Count -ne $expectedWorkerCount) {
    $growthViolations.Add('Persistent worker identities do not match the plan')
    $resourceGrowthOk = $false
}
foreach ($identity in $identities) {
    if (@($identity.Group.pid | Sort-Object -Unique).Count -ne 1) {
        $growthViolations.Add("Resource process PID changed for $($identity.Name)")
        $resourceGrowthOk = $false
    }
}
foreach ($batch in @($resourceSamples | Group-Object -Property at_utc)) {
    $supervisors = @($batch.Group | Where-Object { $_.role -eq 'supervisor' })
    $workers = @($batch.Group | Where-Object { $_.role -eq 'worker' })
    if ($supervisors.Count -ne 1 -or $workers.Count -ne $expectedWorkerCount -or
        @($workers.vm | Sort-Object -Unique).Count -ne $expectedWorkerCount -or
        @($batch.Group | ForEach-Object { [int]$_.pid } | Sort-Object -Unique).Count -ne $batch.Group.Count -or
        @($batch.Group.plateau_vm_count | Sort-Object -Unique).Count -ne 1) {
        $growthViolations.Add("Incomplete or inconsistent persistent-process sample batch at $($batch.Name)")
        $resourceGrowthOk = $false
    }
}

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

# Release contract: at each 1/2/4/8-VM plateau, compare first and last
# 60-minute medians for the supervisor and for every surviving worker.
# Missing evidence fails the gate; it never makes the comparison vacuous.
$sustainedMedianComparison = [ordered]@{}
if (@($result.missing_required_evidence) -contains 'per-minute-resource-samples') {
    $growthViolations.Add('Harness declared per-minute resource samples missing')
    $resourceGrowthOk = $false
}
if ($actualDurationMinutes -lt 120.0 -or $resourceSamples.Count -eq 0) {
    $growthViolations.Add('Run duration or resource samples insufficient for first/last 60-minute median comparison')
    $resourceGrowthOk = $false
} else {
    if ($expectedWorkerCount -lt 1) {
        $growthViolations.Add('Plan does not declare the persistent worker count')
        $resourceGrowthOk = $false
    }
    # The contract's per-minute series: supervisor samples must span the run
    # with no gap, including the edges, longer than 60 seconds.
    $sampleTimes = @($supervisorSamples | ForEach-Object { ConvertTo-DateTimeOffset $_.at_utc } | Sort-Object)
    if ($sampleTimes.Count -eq 0) {
        $growthViolations.Add('No supervisor resource samples')
        $resourceGrowthOk = $false
    } else {
        $maxGapSeconds = [math]::Max(($sampleTimes[0] - $startedUtc).TotalSeconds, ($completedUtc - $sampleTimes[-1]).TotalSeconds)
        for ($index = 1; $index -lt $sampleTimes.Count; $index++) {
            $maxGapSeconds = [math]::Max($maxGapSeconds, ($sampleTimes[$index] - $sampleTimes[$index - 1]).TotalSeconds)
        }
        if ($maxGapSeconds -gt 60) {
            $growthViolations.Add("Supervisor resource samples are up to $([math]::Round($maxGapSeconds)) s apart (limit 60 s)")
            $resourceGrowthOk = $false
        }
    }
    $firstHourLimit = $startedUtc.AddMinutes(60)
    $lastHourStart = $completedUtc.AddMinutes(-60)
    foreach ($count in @(1, 2, 4, 8)) {
        $plateauSamples = @($resourceSamples | Where-Object { [int]$_.plateau_vm_count -eq $count })
        $groups = @($plateauSamples | Group-Object -Property {
            if ($_.role -eq 'worker') { "worker:$($_.vm)" } else { [string]$_.role }
        })
        $workerGroups = @($groups | Where-Object { $_.Name -like 'worker:*' })
        if ($workerGroups.Count -ne $expectedWorkerCount) {
            $growthViolations.Add("Expected $expectedWorkerCount persistent workers at the $count-VM plateau; found $($workerGroups.Count)")
            $resourceGrowthOk = $false
        }
        if (@($groups | Where-Object { $_.Name -eq 'supervisor' }).Count -eq 0) {
            $growthViolations.Add("No supervisor resource samples at the $count-VM plateau")
            $resourceGrowthOk = $false
        }
        foreach ($group in $groups) {
            $label = "plateau_${count}_vms/$($group.Name)"
            $first = @($group.Group | Where-Object { (ConvertTo-DateTimeOffset $_.at_utc) -le $firstHourLimit })
            $last = @($group.Group | Where-Object { (ConvertTo-DateTimeOffset $_.at_utc) -ge $lastHourStart })
            if ($first.Count -eq 0 -or $last.Count -eq 0) {
                $growthViolations.Add("Insufficient first/last 60-minute samples for $label")
                $resourceGrowthOk = $false
                continue
            }
            $firstPvtMed = Get-Median @($first | ForEach-Object { [double]$_.private_bytes })
            $lastPvtMed = Get-Median @($last | ForEach-Object { [double]$_.private_bytes })
            $firstHndMed = Get-Median @($first | ForEach-Object { [double]$_.handles })
            $lastHndMed = Get-Median @($last | ForEach-Object { [double]$_.handles })
            $pvtGrowth = $lastPvtMed - $firstPvtMed
            $hndGrowth = $lastHndMed - $firstHndMed
            $sustainedMedianComparison[$label] = [ordered]@{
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
                $growthViolations.Add("$label private memory grew by $pvtGrowth bytes (limit 8 MiB)")
                $resourceGrowthOk = $false
            }
            if ($hndGrowth -gt 8) {
                $growthViolations.Add("$label handles grew by $hndGrowth (limit 8)")
                $resourceGrowthOk = $false
            }
        }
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
        required = 'New host boot, WHP preflight and smoke within 10 minutes; zero orphan workers'
        restart_drill_recorded = ($hostRestart.Count -ge 1)
        restart_drill_verified = ($verifiedHostRestart.Count -ge 1)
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
    throw "Soak analysis identified failed gates: $($failedGates -join ', ')"
}

return $summary
