# Master Runner for Atlas 10-Day Stress Testing Series
[CmdletBinding()]
param(
    [int[]]$Day = @(),
    [switch]$All,
    [switch]$Quick,
    [string]$BinaryDirectory = "",
    [string]$PythonExecutable = "",
    [string]$EvidenceRoot = "build\stress-evidence"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidenceRootResolved = Ensure-EvidenceDirectory $EvidenceRoot
$pwshExe = Get-PowerShellExecutable

$targetDays = if ($All -or $Day.Count -eq 0) { 1..10 } else { $Day | Sort-Object -Unique }

Write-Host "======================================================================" -ForegroundColor Cyan
Write-Host "           ATLAS HYPERVISOR — 10-DAY STRESS TESTING SERIES             " -ForegroundColor Cyan
Write-Host "======================================================================" -ForegroundColor Cyan
Write-Host "Target Days:       $($targetDays -join ', ')" -ForegroundColor White
Write-Host "Execution Mode:    $(if ($Quick) { 'Quick Validation' } else { 'Full Standard Stress' })" -ForegroundColor White
Write-Host "Binary Directory:  $binDir" -ForegroundColor White
Write-Host "Evidence Root:     $evidenceRootResolved" -ForegroundColor White
Write-Host "PowerShell Engine: $pwshExe" -ForegroundColor White
Write-Host "======================================================================`n" -ForegroundColor Cyan

$dayScripts = @{
    1  = 'day01-whp-backend.ps1'
    2  = 'day02-vcpu-loop.ps1'
    3  = 'day03-memory-gpa.ps1'
    4  = 'day04-ipc-wire.ps1'
    5  = 'day05-worker-lifecycle.ps1'
    6  = 'day06-concurrency-capacity.ps1'
    7  = 'day07-console-io.ps1'
    8  = 'day08-fault-recovery.ps1'
    9  = 'day09-diagnostics-policy.ps1'
    10 = 'day10-full-soak.ps1'
}

$results = [System.Collections.Generic.List[object]]::new()
$overallSuccess = $true
$suiteWatch = [System.Diagnostics.Stopwatch]::StartNew()

foreach ($d in $targetDays) {
    if (-not $dayScripts.ContainsKey($d)) {
        Write-Warning "Day $d is not a recognized stress campaign day (1..10). Skipping."
        continue
    }

    $scriptName = $dayScripts[$d]
    $scriptPath = Join-Path $PSScriptRoot $scriptName
    $dayEvidence = Join-Path $evidenceRootResolved "day-$d"

    Write-Host "`n>>> Starting Day $d ($scriptName)..." -ForegroundColor Magenta
    $dayWatch = [System.Diagnostics.Stopwatch]::StartNew()

    $argsList = @(
        '-NoProfile',
        '-File', $scriptPath,
        '-BinaryDirectory', $binDir,
        '-EvidenceDirectory', $dayEvidence
    )
    if ($Quick) { $argsList += '-Quick' }
    if ($PythonExecutable -and $d -in @(2, 6, 10)) { $argsList += @('-PythonExecutable', $PythonExecutable) }

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $pwshExe
    foreach ($a in $argsList) { $startInfo.ArgumentList.Add($a) }
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo

    $dayPassed = $false
    try {
        if (-not $process.Start()) { throw "Cannot start process for Day $d" }
        $stderrTask = $process.StandardError.ReadToEndAsync()

        # Stream stdout in real-time
        while (-not $process.StandardOutput.EndOfStream) {
            $line = $process.StandardOutput.ReadLine()
            Write-Host $line
        }

        $process.WaitForExit()
        $stderr = $stderrTask.Result
        $dayWatch.Stop()

        if ($process.ExitCode -eq 0) {
            $dayPassed = $true
            Write-Host ">>> Day $d PASSED in $([math]::Round($dayWatch.Elapsed.TotalSeconds, 2))s" -ForegroundColor Green
        } else {
            $overallSuccess = $false
            Write-Host ">>> Day $d FAILED (ExitCode: $($process.ExitCode))" -ForegroundColor Red
            if (-not [string]::IsNullOrWhiteSpace($stderr)) {
                Write-Host $stderr -ForegroundColor DarkRed
            }
        }
    } catch {
        $dayWatch.Stop()
        $overallSuccess = $false
        Write-Host ">>> Day $d threw exception: $_" -ForegroundColor Red
    } finally {
        $process.Dispose()
    }

    $results.Add([PSCustomObject]@{
        Day       = $d
        Script    = $scriptName
        Passed    = $dayPassed
        ElapsedMs = $dayWatch.ElapsedMilliseconds
        Evidence  = $dayEvidence
    })
}

$suiteWatch.Stop()

Write-Host "`n======================================================================" -ForegroundColor Cyan
Write-Host "                   STRESS TESTING SERIES SUMMARY                      " -ForegroundColor Cyan
Write-Host "======================================================================" -ForegroundColor Cyan

foreach ($r in $results) {
    $status = if ($r.Passed) { "PASS" } else { "FAIL" }
    $color = if ($r.Passed) { "Green" } else { "Red" }
    $seconds = [math]::Round($r.ElapsedMs / 1000.0, 2)
    Write-Host ("  Day {0,2} : [{1}]  {2,-30} ({3,6}s) -> {4}" -f $r.Day, $status, $r.Script, $seconds, $r.Evidence) -ForegroundColor $color
}

Write-Host "`nTotal Campaign Time: $([math]::Round($suiteWatch.Elapsed.TotalSeconds, 2))s" -ForegroundColor White
if ($overallSuccess) {
    Write-Host "Overall Result: ALL TARGETED STRESS TESTS PASSED." -ForegroundColor Green
    exit 0
} else {
    Write-Host "Overall Result: CAMPAIGN FAILED (one or more test days failed)." -ForegroundColor Red
    exit 1
}
