# Day 8 Stress Test — Fault Injection & Recovery Drill
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-8",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 8: Fault Injection & Recovery Drill" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$workerTestsExe = Get-AtlasBinary $binDir 'worker_tests'
$pwshExe = Get-PowerShellExecutable

# Test 8.1: Recovery Smoke Check
Write-Host "`n[8.1] Running Recovery Smoke Check..." -ForegroundColor Yellow
$smokeScript = Join-Path $repoRoot 'tools\recovery-smoke.ps1'
$smokeProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
    FileName = $pwshExe
    Arguments = "-NoProfile -File `"$smokeScript`" -Executable `"$vmmExe`""
    UseShellExecute = $false
    RedirectStandardOutput = $true
    RedirectStandardError = $true
})
$smokeOut = $smokeProc.StandardOutput.ReadToEnd()
$smokeErr = $smokeProc.StandardError.ReadToEnd()
$smokeProc.WaitForExit(30000)

if ($smokeProc.ExitCode -ne 0) { throw "recovery-smoke.ps1 failed: $smokeErr $smokeOut" }
Write-Host "  -> PASS: Atlas verified in healthy, operational state." -ForegroundColor Green

# Test 8.2: Recovery Tabletop Validation
Write-Host "`n[8.2] Executing Recovery Tabletop Validation..." -ForegroundColor Yellow
$tabletopScript = Join-Path $repoRoot 'tools\recovery-tabletop.ps1'
$tabletopTestsScript = Join-Path $repoRoot 'tests\recovery-tabletop-tests.ps1'
$tabletopFixtures = Join-Path $evidence "tabletop-fixtures"
$tabletopProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
    FileName = $pwshExe
    Arguments = "-NoProfile -File `"$tabletopTestsScript`" -Recorder `"$tabletopScript`" -Executable `"$vmmExe`" -PowerShellExecutable `"$pwshExe`" -FixtureDirectory `"$tabletopFixtures`""
    UseShellExecute = $false
    RedirectStandardOutput = $true
    RedirectStandardError = $true
})
$tabletopOut = $tabletopProc.StandardOutput.ReadToEnd()
$tabletopErr = $tabletopProc.StandardError.ReadToEnd()
$tabletopProc.WaitForExit(30000)

if ($tabletopProc.ExitCode -ne 0) { throw "recovery-tabletop-tests.ps1 failed: $tabletopErr $tabletopOut" }
Write-Host "  -> PASS: All 6 recovery runbook tabletop scenarios evaluated and verified." -ForegroundColor Green

# Test 8.3: Automated Recovery Drill
Write-Host "`n[8.3] Executing Automated Recovery Drill..." -ForegroundColor Yellow
$drillScript = Join-Path $repoRoot 'tests\recovery-drill.ps1'
$drillFixtures = Join-Path $evidence "drill-fixtures"
$drillProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
    FileName = $pwshExe
    Arguments = "-NoProfile -File `"$drillScript`" -Executable `"$vmmExe`" -FixtureDirectory `"$drillFixtures`""
    UseShellExecute = $false
    RedirectStandardOutput = $true
    RedirectStandardError = $true
})
$drillOut = $drillProc.StandardOutput.ReadToEnd()
$drillErr = $drillProc.StandardError.ReadToEnd()
$drillProc.WaitForExit(60000)

if ($drillProc.ExitCode -ne 0) { throw "recovery-drill.ps1 failed: $drillErr $drillOut" }
Write-Host "  -> PASS: Recovery drill successfully restarted and recovered smoke service." -ForegroundColor Green

# Test 8.4: Worker Fault Matrix
Write-Host "`n[8.4] Executing Worker Process Fault Matrix..." -ForegroundColor Yellow
$faultModes = @('faults', 'terminal-replies', 'recovery-timeout')
foreach ($mode in $faultModes) {
    Write-Host "  -> Running fault scenario: $mode..." -NoNewline
    $res = Invoke-TestBinary -BinaryPath $workerTestsExe -Arguments @($mode) -EvidenceDirectory $evidence -Label "worker-$mode" -TimeoutSeconds 45
    if (-not $res.Success) {
        Write-Host " FAIL" -ForegroundColor Red
        throw "worker_tests $mode failed with exit code $($res.ExitCode): $($res.Stderr)"
    }
    Write-Host " PASS ($($res.ElapsedMs)ms)" -ForegroundColor Green
}

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 8 COMPLETE] Fault Injection & Recovery Drill PASSED." -ForegroundColor Green
