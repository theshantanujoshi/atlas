[CmdletBinding()]
param([string]$Case = '*')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$analyzer = Join-Path $root 'tools/analyze-soak.ps1'
$acceptance = Join-Path $PSScriptRoot 'soak-acceptance.ps1'
$candidateSha256 = '0' * 64
$Executable = 'synthetic-fixture-only'
# Test synthetic 24-hour run with memory violation (> 8 MiB)
$violationScratch = Join-Path ([System.IO.Path]::GetTempPath()) ('atlas-soak-viol-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $violationScratch | Out-Null
    $start24h = [DateTimeOffset]'2026-01-01T00:00:00Z'
    $end24h = $start24h.AddMinutes(1445)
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

    # Like run-soak: one supervisor and every persistent worker share a
    # timestamp and plateau, including inactive workers and plateau zero.
    function Write-ResourceSamples([hashtable]$Growth = @{}, [int]$SkipMinutes = 0) {
        $lines = [System.Collections.Generic.List[string]]::new()
        for ($m = 0; $m -le 1445; $m++) {
            if ($m -ge 600 -and $m -lt 600 + $SkipMinutes) { continue }
            $plateau = @(0, 1, 2, 4, 8)[$m % 5]
            foreach ($role in @('supervisor', 'worker')) {
                $key = "${role}:$plateau"
                $last = if ($Growth.ContainsKey($key)) { $Growth[$key] } else { @{ bytes = 12MB; handles = 52 } }
                $sample = [ordered]@{
                    at_utc = $start24h.AddMinutes($m).ToString('o')
                    plateau_vm_count = $plateau; role = $role
                    pid = $(if ($role -eq 'supervisor') { 1000 } else { 2000 })
                    private_bytes = $(if ($m -lt 60) { 10MB } else { $last.bytes })
                    handles = $(if ($m -lt 60) { 50 } else { $last.handles })
                }
                if ($role -eq 'worker') { $sample.vm = 'w0'; $sample.active = $plateau -gt 0 }
                $lines.Add(($sample | ConvertTo-Json -Compress))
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

    # Run each injected defect independently so all pre-fix false passes
    # are recorded, and a crash cannot stand in for a failed gate summary.
    $resourcesPath = Join-Path $violationScratch 'resource-samples.jsonl'
    Write-ResourceSamples
    $clean = @(Get-Content -LiteralPath $resourcesPath | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
    $regressions = @('worker-middle-gap', 'worker-pid-change', 'supervisor-pid-change',
        'sparse-worker-windows', 'out-of-run-before', 'out-of-run-after', 'null-time', 'missing-time', 'invalid-time',
        'changed-vm', 'plateau-mismatch', 'duplicate-worker',
        'worker-supervisor-pid-collision', 'worker-pid-collision')
    $failures = @()
    foreach ($name in $regressions) {
        if ($name -notlike $Case) { continue }
        $vPlan.resource_sampling.workers = if ($name -eq 'worker-pid-collision') { 2 } else { 1 }
        [IO.File]::WriteAllText((Join-Path $violationScratch 'plan.json'), ($vPlan | ConvertTo-Json))
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($original in $clean) {
            $sample = $original.Clone()
            $at = [DateTimeOffset]$sample.at_utc
            $minutes = ($at - $start24h).TotalMinutes
            if ($name -eq 'worker-middle-gap' -and $sample.role -eq 'worker' -and $minutes -ge 600 -and $minutes -lt 605) { continue }
            if ($name -eq 'sparse-worker-windows' -and $sample.role -eq 'worker' -and $minutes -ge 5 -and $minutes -lt 1440) { continue }
            if ($name -eq 'worker-pid-change' -and $sample.role -eq 'worker' -and $minutes -gt 700) { $sample.pid = 9999 }
            if ($name -eq 'supervisor-pid-change' -and $sample.role -eq 'supervisor' -and $minutes -gt 700) { $sample.pid = 9999 }
            if ($name -eq 'worker-supervisor-pid-collision' -and $sample.role -eq 'worker') { $sample.pid = 1000 }
            if ($name -eq 'worker-pid-collision' -and $sample.role -eq 'worker') {
                $secondWorker = $sample.Clone()
                $secondWorker.vm = 'w1'
                $lines.Add(($secondWorker | ConvertTo-Json -Compress))
            }
            if ($sample.role -eq 'worker' -and $minutes -eq 700) {
                switch ($name) {
                    'out-of-run-before' { $sample.at_utc = $start24h.AddSeconds(-1).ToString('o') }
                    'out-of-run-after' { $sample.at_utc = $end24h.AddSeconds(1).ToString('o') }
                    'null-time' { $sample.at_utc = $null }
                    'missing-time' { $sample.Remove('at_utc') }
                    'invalid-time' { $sample.at_utc = 'invalid' }
                    'changed-vm' { $sample.vm = 'replacement' }
                    'plateau-mismatch' { $sample.plateau_vm_count = 8 }
                    'duplicate-worker' { $lines.Add(($sample | ConvertTo-Json -Compress)) }
                }
            }
            $lines.Add(($sample | ConvertTo-Json -Compress))
        }
        [IO.File]::WriteAllLines($resourcesPath, $lines.ToArray())
        try {
            Assert-ResourceGateFails "$name passed resource coverage"
            Write-Host "PASS soak analyzer rejects $name"
        } catch {
            $failures += "$name : $($_.Exception.Message)"
            Write-Host "FAIL $($failures[-1])"
        }
    }
    if ($failures.Count -gt 0) { throw ($failures -join '; ') }
    if ($Case -ne '*') { return }
    $vPlan.resource_sampling.workers = 1
    [IO.File]::WriteAllText((Join-Path $violationScratch 'plan.json'), ($vPlan | ConvertTo-Json))

    # Supervisor memory violation: 10 MiB growth (> 8 MiB) at the 1-VM plateau
    Write-ResourceSamples @{ 'supervisor:1' = @{ bytes = 20MB; handles = 50 } }
    Assert-ResourceGateFails 'Supervisor memory violation was not flagged'

    # Surviving-worker violations are gated like the supervisor's
    Write-ResourceSamples @{ 'worker:8' = @{ bytes = 200MB; handles = 5000 } }
    Assert-ResourceGateFails 'Worker resource growth was not flagged'

    # A worker omitted from one plateau must not disappear from the gate.
    Write-ResourceSamples
    $resourcesPath = Join-Path $violationScratch 'resource-samples.jsonl'
    $withoutWorker = @(Get-Content -LiteralPath $resourcesPath | Where-Object { $_ -notmatch '"role":"worker"' -or $_ -notmatch '"plateau_vm_count":8' })
    [System.IO.File]::WriteAllLines($resourcesPath, [string[]]$withoutWorker)
    Assert-ResourceGateFails 'Missing worker samples at one plateau passed the growth gate'

    # A worker present only in the first hour is still missing the final
    # comparison; its early samples must not make the group optional.
    Write-ResourceSamples
    $withoutLastHour = @(Get-Content -LiteralPath $resourcesPath | Where-Object {
        $sample = $_ | ConvertFrom-Json
        -not ($sample.role -eq 'worker' -and $sample.plateau_vm_count -eq 8 -and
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

    # Distinct persistent workers may coexist; only PID collisions fail.
    $distinctWorkers = [System.Collections.Generic.List[string]]::new()
    foreach ($sample in $clean) {
        $distinctWorkers.Add(($sample | ConvertTo-Json -Compress))
        if ($sample.role -eq 'worker') {
            $secondWorker = $sample.Clone()
            $secondWorker.vm = 'w1'
            $secondWorker.pid = 3000
            $distinctWorkers.Add(($secondWorker | ConvertTo-Json -Compress))
        }
    }
    $vPlan.resource_sampling.workers = 2
    [IO.File]::WriteAllText((Join-Path $violationScratch 'plan.json'), ($vPlan | ConvertTo-Json))
    [IO.File]::WriteAllLines($resourcesPath, $distinctWorkers.ToArray())
    $distinctSummary = & $analyzer -EvidenceDirectory $violationScratch -ExpectedCandidateSha256 $candidateSha256 -AllowPartial
    if (-not $distinctSummary.overall_passed) { throw 'Distinct persistent worker PIDs failed qualification' }
} finally {
    Remove-Item -LiteralPath $violationScratch -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output 'soak analyzer tests passed'
