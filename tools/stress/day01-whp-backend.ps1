# Day 1 Stress Test — WHP Backend Baseline & API Fault Injection
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-1",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 1: WHP Backend Baseline & API Fault Injection" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$hardwareTestsExe = Get-AtlasBinary $binDir 'hardware_tests'

# Test 1.1: Hardware Tests Suite (API Faults & Subsystem Integration)
Write-Host "`n[1.1] Executing Hardware & API Fault Tests..." -ForegroundColor Yellow
$scenarios = @('setup', 'smoke', 'io', 'lifecycle', 'isolation')
foreach ($scen in $scenarios) {
    Write-Host "  -> Running scenario: $scen..." -NoNewline
    $res = Invoke-TestBinary -BinaryPath $hardwareTestsExe -Arguments @($scen) -EvidenceDirectory $evidence -Label "hardware-$scen" -TimeoutSeconds 45
    if (-not $res.Success) {
        Write-Host " FAIL" -ForegroundColor Red
        throw "Hardware test scenario '$scen' failed with exit code $($res.ExitCode): $($res.Stderr)"
    }
    Write-Host " PASS ($($res.ElapsedMs)ms)" -ForegroundColor Green
}

# Test 1.2: Rapid Partition Churn
$batches = if ($Quick) { 5 } else { 25 }
$batchSize = 8
$totalVMs = $batches * $batchSize
Write-Host "`n[1.2] Executing Rapid Partition Churn ($totalVMs VMs across $batches batches of $batchSize)..." -ForegroundColor Yellow

$churnWatch = [System.Diagnostics.Stopwatch]::StartNew()
for ($b = 0; $b -lt $batches; $b++) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $batchSize; $i++) {
        $name = "b{0}v{1}" -f $b, $i
        $commands.Add("create $name smoke 1024 5000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "churn-batch-$b" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Partition churn batch $b failed with exit code $($res.ExitCode)"
    }
    $inspectCount = @($res.Events | Where-Object { $_.event -eq 'wait' -and $_.state -eq 'stopped' }).Count
    if ($inspectCount -ne $batchSize) {
        throw "Batch $($b): Expected $batchSize stopped VMs, observed $inspectCount"
    }
}
$churnWatch.Stop()
$meanMs = [math]::Round($churnWatch.ElapsedMilliseconds / $totalVMs, 2)
Write-Host "  -> PASS: $totalVMs partitions created, run, and destroyed in $($churnWatch.Elapsed.TotalSeconds)s (Mean: ${meanMs}ms/VM)" -ForegroundColor Green

# Test 1.3: Verify Zero Orphan Workers
Write-Host "`n[1.3] Checking for Orphan Worker Processes..." -ForegroundColor Yellow
Assert-NoOrphanWorkers $binDir
Write-Host "  -> PASS: Zero orphan workers detected." -ForegroundColor Green

Write-Host "`n[Day 1 COMPLETE] All WHP Backend & Partition Churn Tests PASSED." -ForegroundColor Green
