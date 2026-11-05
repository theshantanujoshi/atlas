# Day 7 Stress Test — Console Device & I/O Dispatch Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-7",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 7: Console Device & I/O Dispatch Stress" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'

# Test 7.1: Console Burst Endurance (Character Integrity & Buffer Verification)
$totalRuns = if ($Quick) { 24 } else { 120 }
$batchSize = 8
Write-Host "`n[7.1] Executing Console Burst Endurance ($totalRuns runs in batches of $batchSize)..." -ForegroundColor Yellow

$completed = 0
while ($completed -lt $totalRuns) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $batchSize; $i++) {
        $name = "cb{0}v{1}" -f $completed, $i
        $commands.Add("create $name console-burst 1024 5000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("inspect $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "burst-endurance-$completed" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Console burst batch at $completed failed with exit code $($res.ExitCode)"
    }

    $inspects = @($res.Events | Where-Object { $_.event -eq 'inspect' })
    if ($inspects.Count -ne $batchSize) {
        throw "Console burst batch at $completed produced $($inspects.Count) inspect events; expected $batchSize"
    }
    foreach ($insp in $inspects) {
        if ($insp.state -ne 'stopped' -or $insp.outcome -ne 'halted' -or $insp.rax -ne 42) {
            throw "VM $($insp.name) did not halt with the expected result"
        }
        # 4096 asterisks (0x2a) -> 8192 hex chars of "2a"
        if ($insp.output_hex -ne ('2a' * 4096)) {
            throw "VM $($insp.name) console output corrupted!"
        }
    }
    $completed += $batchSize
}
Write-Host "  -> PASS: All $totalRuns console bursts produced 4,096 verified uncorrupted bytes each." -ForegroundColor Green

# Test 7.2: Concurrent 8-VM Console Fan-Out
Write-Host "`n[7.2] Executing Concurrent 8-VM Console Dispatch..." -ForegroundColor Yellow
$commands = [System.Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("create fan$i console-burst 1024 10000")
    $commands.Add("configure fan$i")
}
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("start fan$i")
}
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("wait fan$i")
    $commands.Add("inspect fan$i")
    $commands.Add("delete fan$i")
}
$commands.Add("quit")

$res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "concurrent-fanout" -TimeoutSeconds 30
if (-not $res.Success) { throw "Concurrent fanout failed with exit code $($res.ExitCode)" }

$inspects = @($res.Events | Where-Object { $_.event -eq 'inspect' })
if ($inspects.Count -ne 8) { throw "Expected 8 inspect events, observed $($inspects.Count)" }
foreach ($insp in $inspects) {
    if ($insp.output_hex -ne ('2a' * 4096)) {
        throw "Concurrent VM $($insp.name) console output corrupted!"
    }
}
Write-Host "  -> PASS: 8 concurrent VMs generated 32,768 console bytes without crosstalk or corruption." -ForegroundColor Green

# Test 7.3: Guest Exit Fuzzing across All Port/Memory Payloads
Write-Host "`n[7.3] Executing Guest Exit & Negative Port/Memory Fuzzing..." -ForegroundColor Yellow
$fuzzScript = Join-Path $repoRoot 'tools\fuzz-guest-exits.ps1'
$fuzzOutput = Join-Path $evidence "exit-fuzz-evidence"
$pwshExe = Get-PowerShellExecutable

$fuzzProc = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{
    FileName = $pwshExe
    Arguments = "-NoProfile -File `"$fuzzScript`" -Executable `"$vmmExe`" -OutputDirectory `"$fuzzOutput`""
    UseShellExecute = $false
    RedirectStandardOutput = $true
    RedirectStandardError = $true
})
$fuzzOut = $fuzzProc.StandardOutput.ReadToEnd()
$fuzzErr = $fuzzProc.StandardError.ReadToEnd()
$fuzzProc.WaitForExit(90000)

if ($fuzzProc.ExitCode -ne 0) {
    throw "fuzz-guest-exits.ps1 failed: $fuzzErr $fuzzOut"
}
Write-Host "  -> PASS: All 33 negative exit configurations safely intercepted and diagnosed." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 7 COMPLETE] Console Device & I/O Dispatch Stress PASSED." -ForegroundColor Green
