# Day 5 Stress Test — Worker Process Lifecycle & Supervision Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-5",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 5: Worker Process Lifecycle & Supervision Stress" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$launchTestsExe = Get-AtlasBinary $binDir 'worker_launch_tests'

# Test 5.1: Worker Launch Tests (Job Object & Handle Restrictions)
$launchLoops = if ($Quick) { 10 } else { 30 }
Write-Host "`n[5.1] Executing Worker Launch & Job Containment Tests ($launchLoops iterations)..." -ForegroundColor Yellow

$launchWatch = [System.Diagnostics.Stopwatch]::StartNew()
for ($i = 0; $i -lt $launchLoops; $i++) {
    $res = Invoke-TestBinary -BinaryPath $launchTestsExe -EvidenceDirectory $evidence -Label "launch-test-$i" -TimeoutSeconds 15
    if (-not $res.Success) {
        throw "Worker launch test iteration $i failed: $($res.Stderr)"
    }
}
$launchWatch.Stop()
Write-Host "  -> PASS: $launchLoops worker launch/job verification runs passed in $($launchWatch.Elapsed.TotalSeconds)s." -ForegroundColor Green

# Test 5.2: Supervisor Death & Job Object Kill-On-Close Verification
Write-Host "`n[5.2] Executing Supervisor Death & Job Termination Drill..." -ForegroundColor Yellow
$deathScript = Join-Path $repoRoot 'tests\supervisor-death.ps1'
$pwshExe = Get-PowerShellExecutable

$deathProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
    FileName = $pwshExe
    Arguments = "-NoProfile -File `"$deathScript`" -Executable `"$vmmExe`""
    UseShellExecute = $false
    RedirectStandardOutput = $true
    RedirectStandardError = $true
})
$deathOut = $deathProc.StandardOutput.ReadToEnd()
$deathErr = $deathProc.StandardError.ReadToEnd()
$deathProc.WaitForExit(30000)

if ($deathProc.ExitCode -ne 0) {
    throw "supervisor-death.ps1 failed: $deathErr $deathOut"
}
Write-Host "  -> PASS: All workers terminated cleanly on supervisor death via Job Object." -ForegroundColor Green

# Test 5.3: Rapid Lifecycle Churn (Create-Configure-Start-Wait-Delete)
$batches = if ($Quick) { 5 } else { 20 }
$batchSize = 8
$totalVMs = $batches * $batchSize
Write-Host "`n[5.3] Executing Rapid VM Lifecycle Churn ($totalVMs total VM lifecycles in $batches batches)..." -ForegroundColor Yellow

$churnWatch = [System.Diagnostics.Stopwatch]::StartNew()
for ($b = 0; $b -lt $batches; $b++) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $batchSize; $i++) {
        $name = "w{0}v{1}" -f $b, $i
        $commands.Add("create $name smoke 1024 5000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "worker-churn-$b" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Worker churn batch $b failed with exit code $($res.ExitCode)"
    }
}
$churnWatch.Stop()
$meanMs = [math]::Round($churnWatch.ElapsedMilliseconds / $totalVMs, 2)
Write-Host "  -> PASS: $totalVMs full VM lifecycles completed in $($churnWatch.Elapsed.TotalSeconds)s (Mean: ${meanMs}ms/lifecycle)." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 5 COMPLETE] Worker Process Lifecycle & Supervision Stress PASSED." -ForegroundColor Green
