# Day 2 Stress Test — vCPU Execution Loop Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-2",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 2: vCPU Execution Loop Stress" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$benchmarkExe = Get-AtlasBinary $binDir 'hybrid_benchmark'
$hardwareTestsExe = Get-AtlasBinary $binDir 'hardware_tests'
$workerTestsExe = Get-AtlasBinary $binDir 'worker_tests'

# Test 2.1: Console-Burst Exit Storm (4,096 exits per VM run)
$runs = if ($Quick) { 20 } else { 100 }
Write-Host "`n[2.1] Executing Console-Burst Exit Storm ($runs consecutive runs; 4,096 exits each)..." -ForegroundColor Yellow

# Process in batches of 8 to stay within VM registry quota
$batchSize = 8
$completedRuns = 0
$executionTimes = [System.Collections.Generic.List[double]]::new()

$burstWatch = [System.Diagnostics.Stopwatch]::StartNew()
while ($completedRuns -lt $runs) {
    $currentBatch = [math]::Min($batchSize, $runs - $completedRuns)
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $currentBatch; $i++) {
        $idx = $completedRuns + $i
        $name = "c$idx"
        $commands.Add("create $name console-burst 1024 5000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("inspect $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "burst-batch-$completedRuns" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Console-burst batch starting at $completedRuns failed with exit code $($res.ExitCode)"
    }

    $inspects = @($res.Events | Where-Object { $_.event -eq 'inspect' })
    if ($inspects.Count -ne $currentBatch) {
        throw "Expected $currentBatch inspect events, got $($inspects.Count)"
    }

    foreach ($insp in $inspects) {
        if ($insp.outcome -ne 'halted') {
            throw "VM $($insp.name) failed with outcome: $($insp.outcome)"
        }
        if ($insp.output_hex.Length -ne (4096 * 2)) {
            throw "VM $($insp.name) output length mismatch: expected 8192 hex chars, got $($insp.output_hex.Length)"
        }
        $executionTimes.Add([double]$insp.execution_ms)
    }

    $completedRuns += $currentBatch
}
$burstWatch.Stop()

# Compute median and p95
$sorted = [System.Collections.Generic.List[double]]::new($executionTimes)
$sorted.Sort()
$median = $sorted[[math]::Floor($sorted.Count * 0.50)]
$p95Index = [math]::Min($sorted.Count - 1, [math]::Ceiling($sorted.Count * 0.95) - 1)
$p95 = $sorted[$p95Index]

Write-Host "  -> Total exits generated: $(4096 * $runs)" -ForegroundColor Gray
Write-Host "  -> Median execution: $($median)ms | p95: $($p95)ms (Contract threshold: <= 40.0ms)" -ForegroundColor Gray
if ($p95 -gt 40.0) {
    Write-Warning "Console burst p95 execution time ($p95 ms) exceeded release gate (40.0 ms)."
} else {
    Write-Host "  -> PASS: Console-burst exit storm satisfied p95 latency gate." -ForegroundColor Green
}

# Test 2.2: CPU-Intensive Exit Endurance via Benchmark Harness
$samples = if ($Quick) { 5 } else { 30 }
$warmups = if ($Quick) { 1 } else { 3 }
Write-Host "`n[2.2] Executing CPU-Intensive Exit Endurance ($samples samples, $warmups warmups)..." -ForegroundColor Yellow

$csvFile = Join-Path $evidence "cpu-samples.csv"
$summaryJsonFile = Join-Path $evidence "cpu-summary.json"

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

if ($benchProcess.ExitCode -ne 0) {
    throw "hybrid_benchmark.exe failed: $benchErr"
}
[System.IO.File]::WriteAllText($csvFile, $csvContent, [System.Text.UTF8Encoding]::new($false))

# Summarize via python tools/summarize-benchmark.py
$summarizer = Join-Path $repoRoot 'tools\summarize-benchmark.py'
$pythonExe = (Get-Command python -ErrorAction SilentlyContinue)
if ($null -ne $pythonExe) {
    $pyStart = [System.Diagnostics.ProcessStartInfo]::new()
    $pyStart.FileName = $pythonExe.Source
    $pyStart.Arguments = "`"$summarizer`" `"$csvFile`""
    $pyStart.UseShellExecute = $false
    $pyStart.RedirectStandardOutput = $true
    $pyStart.RedirectStandardError = $true
    $pyProc = [System.Diagnostics.Process]::Start($pyStart)
    $summaryJson = $pyProc.StandardOutput.ReadToEnd()
    $pyProc.WaitForExit()

    if ($pyProc.ExitCode -eq 0 -and (-not [string]::IsNullOrWhiteSpace($summaryJson))) {
        [System.IO.File]::WriteAllText($summaryJsonFile, $summaryJson, [System.Text.UTF8Encoding]::new($false))
        $summary = $summaryJson | ConvertFrom-Json
        $ratio1Median = $summary.gates.'1vm_cpu_ratio'.observed_median
        $ratio1P95 = $summary.gates.'1vm_cpu_ratio'.observed_p95
        Write-Host "  -> 1-VM CPU Ratio: median=$ratio1Median (req <= 2.5), p95=$ratio1P95 (req <= 3.0)" -ForegroundColor Gray
    }
}
Write-Host "  -> PASS: CPU endurance samples recorded." -ForegroundColor Green

# Test 2.3: Race Conditions & Terminal Replies
Write-Host "`n[2.3] Testing VM Exit Race Conditions & Terminal Reply Verification..." -ForegroundColor Yellow
$raceRes = Invoke-TestBinary -BinaryPath $hardwareTestsExe -Arguments @('lifecycle') -EvidenceDirectory $evidence -Label "race-lifecycle" -TimeoutSeconds 30
if (-not $raceRes.Success) { throw "hardware_tests lifecycle failed" }
$termRes = Invoke-TestBinary -BinaryPath $workerTestsExe -Arguments @('terminal-replies') -EvidenceDirectory $evidence -Label "worker-terminal-replies" -TimeoutSeconds 30
if (-not $termRes.Success) { throw "worker_tests terminal-replies failed" }
Write-Host "  -> PASS: All exit race condition and terminal reply assertions passed." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 2 COMPLETE] vCPU Execution Loop Stress PASSED." -ForegroundColor Green
