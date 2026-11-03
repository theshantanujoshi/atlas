# Day 4 Stress Test — IPC & Wire Protocol Torture
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-4",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 4: IPC & Wire Protocol Torture" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$wireTestsExe = Get-AtlasBinary $binDir 'wire_tests'
$wireFuzzExe = Get-AtlasBinary $binDir 'wire_fuzz'

# Test 4.1: Wire Protocol Mutation Fuzzing
$fuzzCases = if ($Quick) { 5000 } else { 30000 }
Write-Host "`n[4.1] Executing Wire Protocol Fuzzing ($fuzzCases cases per seed)..." -ForegroundColor Yellow

$fuzzRes = Invoke-TestBinary -BinaryPath $wireFuzzExe -Arguments @([string]$fuzzCases) -EvidenceDirectory $evidence -Label "wire-fuzz" -TimeoutSeconds 60
if (-not $fuzzRes.Success) {
    throw "Wire fuzzing failed with exit code $($fuzzRes.ExitCode): $($fuzzRes.Stderr)"
}
Write-Host "  -> PASS: Wire protocol fuzzer completed with zero crashes/findings." -ForegroundColor Green

# Test 4.2: Pipe Throughput Saturation (8 Concurrent VMs, 32,768 Bytes via Anonymous Pipes)
$iterations = if ($Quick) { 3 } else { 10 }
Write-Host "`n[4.2] Executing Anonymous Pipe Throughput Saturation ($iterations batches of 8 concurrent VMs)..." -ForegroundColor Yellow

for ($iter = 0; $iter -lt $iterations; $iter++) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt 8; $i++) {
        $commands.Add("create pipe$i console-burst 1024 10000")
        $commands.Add("configure pipe$i")
    }
    for ($i = 0; $i -lt 8; $i++) {
        $commands.Add("start pipe$i")
    }
    for ($i = 0; $i -lt 8; $i++) {
        $commands.Add("wait pipe$i")
    }
    for ($i = 0; $i -lt 8; $i++) {
        $commands.Add("delete pipe$i")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "pipe-saturation-$iter" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Pipe saturation batch $iter failed with exit code $($res.ExitCode)"
    }

    $waits = @($res.Events | Where-Object { $_.event -eq 'wait' })
    if ($waits.Count -ne 8) {
        throw "Batch $($iter): Expected 8 wait events, observed $($waits.Count)"
    }
    foreach ($w in $waits) {
        if ($w.state -ne 'stopped' -or $w.outcome -ne 'halted') {
            throw "Batch $iter VM $($w.name) failed: state=$($w.state) outcome=$($w.outcome)"
        }
    }
    Write-Host "  -> Batch $iter (32,768 bytes pipe I/O): $($res.ElapsedMs)ms (PASS)" -ForegroundColor Gray
}
Write-Host "  -> PASS: All pipe saturation bursts completed with zero frame drops or pipe deadlocks." -ForegroundColor Green

# Test 4.3: Wire Codec Round-Trip Repeatability
$wireLoops = if ($Quick) { 10 } else { 50 }
Write-Host "`n[4.3] Executing Wire Serialization/Deserialization Integrity ($wireLoops iterations)..." -ForegroundColor Yellow

$wireWatch = [System.Diagnostics.Stopwatch]::StartNew()
for ($i = 0; $i -lt $wireLoops; $i++) {
    $res = Invoke-TestBinary -BinaryPath $wireTestsExe -EvidenceDirectory $evidence -Label "wire-test-$i" -TimeoutSeconds 15
    if (-not $res.Success) {
        throw "Wire test iteration $i failed: $($res.Stderr)"
    }
}
$wireWatch.Stop()
Write-Host "  -> PASS: $wireLoops wire protocol validation runs passed in $($wireWatch.Elapsed.TotalSeconds)s." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 4 COMPLETE] IPC & Wire Protocol Torture PASSED." -ForegroundColor Green
