# Day 10 Stress Test — Full-System Endurance Soak & Acceptance
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-10",
    [int]$DurationMinutes = 1440,
    [string]$PythonExecutable = "",
    [switch]$Quick,
    [switch]$UseFrozenCandidate,
    [string]$CandidateDirectory = '',
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$CandidateSha256 = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 10: Full-System Endurance Soak & Acceptance" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$benchmarkExe = Get-AtlasBinary $binDir 'hybrid_benchmark'
$pwshExe = Get-PowerShellExecutable

$currentHash = (Get-FileHash -LiteralPath $vmmExe -Algorithm SHA256).Hash.ToLowerInvariant()
if ([bool]$CandidateDirectory -ne [bool]$CandidateSha256) {
    throw 'CandidateDirectory and CandidateSha256 must be supplied together'
}
$frozenCandidateSha = if ($CandidateSha256) { $CandidateSha256.ToLowerInvariant() } else { '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861' }
$frozenExe = if ($CandidateDirectory) { Join-Path $CandidateDirectory 'hybrid_vmm.exe' } else { Join-Path $repoRoot 'build\t7-candidate-4cd75c8\bin\hybrid_vmm.exe' }

# Test 10.1: Sustained Multi-Workload Soak Execution
Write-Host "`n[10.1] Executing Multi-Workload Endurance Soak..." -ForegroundColor Yellow

if ($UseFrozenCandidate -or ($currentHash -eq $frozenCandidateSha)) {
    $targetExe = if ($CandidateDirectory) { $frozenExe } elseif ($currentHash -eq $frozenCandidateSha) { $vmmExe } else { $frozenExe }
    if (-not (Test-Path -LiteralPath $targetExe)) { throw "Frozen candidate executable not found: $targetExe" }
    if ((Get-FileHash -LiteralPath $targetExe -Algorithm SHA256).Hash.ToLowerInvariant() -ne $frozenCandidateSha) {
        throw "Candidate executable hash does not match $frozenCandidateSha"
    }
    $targetBenchmark = Join-Path (Split-Path -Parent $targetExe) 'hybrid_benchmark.exe'
    if (-not (Test-Path -LiteralPath $targetBenchmark)) { throw "Matching frozen benchmark not found: $targetBenchmark" }
    $benchmarkExe = $targetBenchmark
    Write-Host "  -> Running against frozen release candidate ($targetExe)..." -ForegroundColor Gray

    $soakHarness = Join-Path $repoRoot 'tools\run-soak.ps1'
    $soakEvidence = Join-Path $evidence "soak-run"

    $soakArgs = if ($Quick) {
        "-NoProfile -File `"$soakHarness`" -Executable `"$targetExe`" -EvidenceDirectory `"$soakEvidence`" -DurationMinutes 1 -MaximumCycles 1 -PlateauSeconds 0 -ExpectedCandidateSha256 $frozenCandidateSha"
    } else {
        "-NoProfile -File `"$soakHarness`" -Executable `"$targetExe`" -EvidenceDirectory `"$soakEvidence`" -DurationMinutes $DurationMinutes -ExpectedCandidateSha256 $frozenCandidateSha"
    }

    $soakProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
        FileName = $pwshExe
        Arguments = $soakArgs
        UseShellExecute = $false
        RedirectStandardOutput = $true
        RedirectStandardError = $true
    })
    $soakOut = $soakProc.StandardOutput.ReadToEnd()
    $soakErr = $soakProc.StandardError.ReadToEnd()
    $soakProc.WaitForExit()
    if ($soakProc.ExitCode -ne 0) { throw "run-soak.ps1 failed: $soakErr $soakOut" }
    if (-not $Quick) {
        & (Join-Path $repoRoot 'tests\soak-acceptance.ps1') -EvidenceDirectory $soakEvidence -ExpectedCandidateSha256 $frozenCandidateSha
        if (-not $?) { throw "Frozen candidate soak acceptance failed" }
    }
} else {
    if (-not $Quick) {
        throw "A full Day 10 soak requires the frozen candidate and 24-hour acceptance evidence; use -UseFrozenCandidate"
    }
    Write-Host "  -> Running generic endurance loop on $vmmExe..." -ForegroundColor Gray

    $cycles = if ($Quick) { 2 } else { [math]::Max(5, [math]::Ceiling($DurationMinutes / 5)) }
    $payloads = @('smoke', 'memory', 'benchmark', 'console-burst')
    $vmCounts = @(1, 2, 4, 8)

    $soakWatch = [System.Diagnostics.Stopwatch]::StartNew()
    for ($cycle = 0; $cycle -lt $cycles; $cycle++) {
        foreach ($count in $vmCounts) {
            $commands = [System.Collections.Generic.List[string]]::new()
            for ($i = 0; $i -lt $count; $i++) {
                $name = "s{0}c{1}v{2}" -f $cycle, $count, $i
                $payload = $payloads[$i % $payloads.Count]
                $commands.Add("create $name $payload 1024 10000")
                $commands.Add("configure $name")
                $commands.Add("start $name")
            }
            for ($i = 0; $i -lt $count; $i++) {
                $name = "s{0}c{1}v{2}" -f $cycle, $count, $i
                $commands.Add("wait $name")
                $commands.Add("delete $name")
            }
            $commands.Add("quit")

            $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "soak-cycle-$cycle-vms-$count" -TimeoutSeconds 45
            if (-not $res.Success) { throw "Soak cycle $cycle (VM count $count) failed with exit code $($res.ExitCode)" }

            $waits = @($res.Events | Where-Object { $_.event -eq 'wait' })
            if ($waits.Count -ne $count) { throw "Expected $count wait events, got $($waits.Count)" }
        }

        # Run fault drill in cycle
        $fCommands = @(
            "create flt loop 1024 20", "configure flt", "start flt", "wait flt", "delete flt",
            "create can loop 1024 10000", "configure can", "start can", "stop can", "wait can", "delete can",
            "quit"
        )
        $fRes = Invoke-AtlasScript -Executable $vmmExe -Commands $fCommands -EvidenceDirectory $evidence -Label "soak-faults-$cycle" -TimeoutSeconds 30
        $fWaits = @($fRes.Events | Where-Object { $_.event -eq 'wait' })
        if ($fWaits.Count -ne 2) { throw "Fault drill in cycle $cycle failed to report both waits" }
        if ($fWaits[0].state -ne 'failed' -or $fWaits[1].outcome -ne 'canceled') {
            throw "Fault drill in cycle $cycle had unexpected state: $($fWaits[0].state) / $($fWaits[1].outcome)"
        }
        Write-Host "  -> Cycle $cycle completed ($($vmCounts.Count) concurrency tiers + fault drills)" -ForegroundColor Gray
    }
    $soakWatch.Stop()
    Write-Host "  -> PASS: Completed $cycles endurance cycles across 1, 2, 4, and 8 concurrent VMs in $($soakWatch.Elapsed.TotalSeconds)s." -ForegroundColor Green
}

# Test 10.2: Post-Soak Performance Regression Verification
Write-Host "`n[10.2] Verifying Post-Soak Performance Regression..." -ForegroundColor Yellow
$samples = if ($Quick) { 5 } else { 30 }
$warmups = if ($Quick) { 1 } else { 3 }

$benchStart = [System.Diagnostics.ProcessStartInfo]::new()
$benchStart.FileName = $benchmarkExe
$benchStart.Arguments = "--samples $samples --warmups $warmups"
$benchStart.UseShellExecute = $false
$benchStart.RedirectStandardOutput = $true
$benchStart.RedirectStandardError = $true
$benchProcess = [System.Diagnostics.Process]::Start($benchStart)
$csvContent = $benchProcess.StandardOutput.ReadToEnd()
$benchErr = $benchProcess.StandardError.ReadToEnd()
$benchProcess.WaitForExit()

if ($benchProcess.ExitCode -ne 0) { throw "Post-soak benchmark failed: $benchErr" }
$postCsvFile = Join-Path $evidence "post-soak-samples.csv"
[System.IO.File]::WriteAllText($postCsvFile, $csvContent, [System.Text.UTF8Encoding]::new($false))
if ($Quick) {
    Write-Host "  -> Quick benchmark rows recorded; full release gates require 30 samples." -ForegroundColor Gray
} else {
    $pythonExe = if ($PythonExecutable) { $PythonExecutable } else { (Get-Command python -ErrorAction SilentlyContinue).Source }
    if (-not $pythonExe) { throw "Python is required for post-soak benchmark acceptance; pass -PythonExecutable" }
    if (-not (Test-Path -LiteralPath $pythonExe)) { throw "Python executable not found: $pythonExe" }
    $summaryPath = Join-Path $evidence 'post-soak-summary.json'
    $pyStart = [System.Diagnostics.ProcessStartInfo]::new()
    $pyStart.FileName = $pythonExe
    $pyStart.ArgumentList.Add((Join-Path $repoRoot 'tools\summarize-benchmark.py'))
    $pyStart.ArgumentList.Add($postCsvFile)
    $pyStart.UseShellExecute = $false
    $pyStart.RedirectStandardOutput = $true
    $pyStart.RedirectStandardError = $true
    $pyProc = [System.Diagnostics.Process]::Start($pyStart)
    $summaryJson = $pyProc.StandardOutput.ReadToEnd()
    $summaryError = $pyProc.StandardError.ReadToEnd()
    $pyProc.WaitForExit()
    if ($pyProc.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($summaryJson)) {
        throw "Post-soak benchmark summary failed: $summaryError"
    }
    [System.IO.File]::WriteAllText($summaryPath, $summaryJson, [System.Text.UTF8Encoding]::new($false))
    & (Join-Path $repoRoot 'tests\benchmark-acceptance.ps1') -Summary $summaryPath -Samples $postCsvFile
    if (-not $?) { throw "Post-soak benchmark acceptance failed" }
    Write-Host "  -> PASS: Post-soak benchmark met all release gates." -ForegroundColor Green
}

# Orphan check
Assert-NoOrphanWorkers $binDir
if ($Quick) {
    Write-Host "`n[Day 10 QUICK VALIDATION] Partial soak and benchmark completed; 24-hour acceptance remains untested." -ForegroundColor Yellow
} else {
    Write-Host "`n[Day 10 COMPLETE] Full-System Endurance Soak & Acceptance PASSED." -ForegroundColor Green
}
