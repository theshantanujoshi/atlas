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

    # Test synthetic 24-hour run with memory violation (> 8 MiB)
    $violationScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-viol-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $violationScratch | Out-Null
        $start24h = [DateTimeOffset]::UtcNow.AddMinutes(-1445)
        $end24h = [DateTimeOffset]::UtcNow
        $vPlan = [ordered]@{
            schema_version = 1
            executable = $Executable
            executable_sha256 = $candidateSha256
            duration_minutes = 1440
            resource_sampling = [ordered]@{ workers = 1; max_interval_seconds = 60 }
        }
        $vResult = [ordered]@{
            schema_version = 1
            run_id = 'test-24h-violation'
            status = 'passed'
            executable_sha256 = $candidateSha256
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
        $restart = [ordered]@{
            drill = 'host-restart'; outcome = 'passed'; elapsed_ms = 250000
            preflight_exit = 0; postflight_exit = 0; smoke_passed = $true
            orphan_processes = 0
            pre_boot_utc = $start24h.AddDays(-1).ToString('o')
            restart_requested_utc = $end24h.AddMinutes(-5).ToString('o')
            post_boot_utc = $end24h.AddMinutes(-4).ToString('o')
        }
        $eventsList.Add(($restart | ConvertTo-Json -Compress))
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), $eventsList.ToArray())

        # First and last 70 minutes of samples for each plateau's supervisor
        # and one worker; $Growth overrides the last window for chosen groups.
        function Write-ResourceSamples([hashtable]$Growth = @{}, [int]$SkipMinutes = 0) {
            $lines = [System.Collections.Generic.List[string]]::new()
            # Run-wide per-minute supervisor series; $SkipMinutes opens a gap at hour 10.
            for ($m = 0; $m -le 1445; $m++) {
                if ($m -ge 600 -and $m -lt 600 + $SkipMinutes) { continue }
                $lines.Add(([ordered]@{ at_utc = $start24h.AddMinutes($m).ToString('o'); plateau_vm_count = 0; role = 'supervisor'; pid = 1000; private_bytes = 10MB; handles = 50 } | ConvertTo-Json -Compress))
            }
            foreach ($plateau in @(1, 2, 4, 8)) {
                foreach ($group in @(@{ role = 'supervisor'; pid = 1000 + $plateau },
                                     @{ role = 'worker'; vm = "w$plateau"; pid = 2000 + $plateau })) {
                    $key = if ($group.role -eq 'worker') { "worker:$plateau" } else { "supervisor:$plateau" }
                    $last = if ($Growth.ContainsKey($key)) { $Growth[$key] } else { @{ bytes = 12MB; handles = 52 } }
                    for ($m = 0; $m -lt 70; $m++) {
                        foreach ($window in @(@{ at = $start24h.AddMinutes($m); bytes = 10MB; handles = 50 },
                                              @{ at = $end24h.AddMinutes(-70 + $m); bytes = $last.bytes; handles = $last.handles })) {
                            $sample = [ordered]@{ at_utc = $window.at.ToString('o'); plateau_vm_count = $plateau; role = $group.role }
                            if ($group.ContainsKey('vm')) { $sample.vm = $group.vm }
                            $sample.pid = $group.pid
                            $sample.private_bytes = $window.bytes
                            $sample.handles = $window.handles
                            $lines.Add(($sample | ConvertTo-Json -Compress))
                        }
                    }
                }
            }
            [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'resource-samples.jsonl'), $lines.ToArray())
        }
        function Assert-ResourceGateFails([string]$Message) {
            $summary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
            if ($summary.overall_passed -or $summary.failed_gates -notcontains 'gate_4_6_resource_growth_limits') {
                throw $Message
            }
        }

        # Supervisor memory violation: 10 MiB growth (> 8 MiB) at the 1-VM plateau
        Write-ResourceSamples @{ 'supervisor:1' = @{ bytes = 20MB; handles = 50 } }
        Assert-ResourceGateFails 'Supervisor memory violation was not flagged'

        # Surviving-worker violations are gated like the supervisor's
        Write-ResourceSamples @{ 'worker:8' = @{ bytes = 200MB; handles = 5000 } }
        Assert-ResourceGateFails 'Worker resource growth was not flagged'

        # A worker omitted from one plateau must not disappear from the gate.
        Write-ResourceSamples
        $resourcesPath = Join-Path $violationScratch 'resource-samples.jsonl'
        $withoutWorker = @(Get-Content -LiteralPath $resourcesPath | Where-Object { $_ -notmatch '"vm":"w8"' })
        [System.IO.File]::WriteAllLines($resourcesPath, [string[]]$withoutWorker)
        Assert-ResourceGateFails 'Missing worker samples at one plateau passed the growth gate'

        # A worker present only in the first hour is still missing the final
        # comparison; its early samples must not make the group optional.
        Write-ResourceSamples
        $withoutLastHour = @(Get-Content -LiteralPath $resourcesPath | Where-Object {
            $sample = $_ | ConvertFrom-Json
            -not ($sample.role -eq 'worker' -and $sample.vm -eq 'w8' -and
                [DateTimeOffset]$sample.at_utc -ge $end24h.AddMinutes(-60))
        })
        [System.IO.File]::WriteAllLines($resourcesPath, [string[]]$withoutLastHour)
        Assert-ResourceGateFails 'A worker missing the last-hour plateau samples passed the growth gate'

        # Missing resource evidence fails rather than passing vacuously
        Remove-Item -LiteralPath (Join-Path $violationScratch 'resource-samples.jsonl')
        Assert-ResourceGateFails 'Missing resource samples passed the growth gate'

        # A gap in the per-minute series fails the gate even with no growth
        Write-ResourceSamples -SkipMinutes 5
        Assert-ResourceGateFails 'A five-minute sampling gap passed the growth gate'

        # The harness's own declaration of missing per-minute sampling is honored
        Write-ResourceSamples
        $vResult.missing_required_evidence = @('per-minute-resource-samples')
        [System.IO.File]::WriteAllText((Join-Path $violationScratch 'result.json'), ($vResult | ConvertTo-Json))
        Assert-ResourceGateFails 'Declared missing per-minute samples passed the growth gate'

        # A full-length run reported as incomplete still meets the duration gate
        $vResult.status = 'incomplete'
        [System.IO.File]::WriteAllText((Join-Path $violationScratch 'result.json'), ($vResult | ConvertTo-Json))
        $incompleteSummary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
        if (-not $incompleteSummary.gates.gate_4_1_duration_24h.passed) {
            throw 'A 24-hour incomplete run was reported as failing the duration gate'
        }
        $vResult.status = 'passed'
        $vResult.missing_required_evidence = @()
        [System.IO.File]::WriteAllText((Join-Path $violationScratch 'result.json'), ($vResult | ConvertTo-Json))

        # A failed batch does not count toward lifecycle coverage
        $failedBatchEvents = @($eventsList | Where-Object { $_ -notmatch '"vm_count":8' }) +
            @(([ordered]@{ vm_count = 8; batch_wall_ms = 10.0; outcome = 'failed' } | ConvertTo-Json -Compress))
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), [string[]]$failedBatchEvents)
        $batchSummary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
        if ($batchSummary.gates.gate_4_2_lifecycle_batches.passed) { throw 'A failed lifecycle batch counted as passed' }
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), $eventsList.ToArray())

        # A claimed restart outcome is insufficient without the measured
        # recovery time, WHP probes, smoke result and worker cleanup.
        foreach ($bad in @(
            @{ field = 'elapsed_ms'; remove = $true },
            @{ field = 'elapsed_ms'; value = 600001 },
            @{ field = 'elapsed_ms'; value = 'NaN' },
            @{ field = 'preflight_exit'; value = 1 },
            @{ field = 'postflight_exit'; value = 1 },
            @{ field = 'smoke_passed'; value = $false },
            @{ field = 'orphan_processes'; value = 1 },
            @{ field = 'post_boot_utc'; value = $start24h.AddDays(-1).ToString('o') },
            @{ field = 'post_boot_utc'; value = $end24h.AddMinutes(-6).ToString('o') },
            @{ field = 'restart_requested_utc'; remove = $true }
        )) {
            $record = [ordered]@{
                drill = 'host-restart'; outcome = 'passed'; elapsed_ms = 250000
                preflight_exit = 0; postflight_exit = 0; smoke_passed = $true
                orphan_processes = 0
                pre_boot_utc = $start24h.AddDays(-1).ToString('o')
                restart_requested_utc = $end24h.AddMinutes(-5).ToString('o')
                post_boot_utc = $end24h.AddMinutes(-4).ToString('o')
            }
            if ($bad.ContainsKey('remove')) { $record.Remove($bad.field) }
            else { $record[$bad.field] = $bad.value }
            $eventsList[8] = $record | ConvertTo-Json -Compress
            [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), $eventsList.ToArray())
            $restartSummary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
            if ($restartSummary.gates.gate_4_5_host_restart_drill.passed) {
                throw "Host restart with invalid $($bad.field) passed its gate"
            }
        }
        $eventsList[8] = $restart | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllLines((Join-Path $violationScratch 'events.jsonl'), $eventsList.ToArray())

        # Clean 24-hour pass with memory growth within 8 MiB (+2 MiB) and handles (+2)
        Write-ResourceSamples
        $passSummary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
        if (-not $passSummary.overall_passed) {
            throw "Synthetic 24h pass failed gates: $($passSummary.failed_gates -join ', ')"
        }
        & $acceptance -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 | Out-Null
    } finally {
        Remove-Item -LiteralPath $violationScratch -Recurse -Force -ErrorAction SilentlyContinue
    }
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output 'soak harness tests passed'
