# Day 2 Stress Test — vCPU Execution Loop Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-2",
    [string]$PythonExecutable = "",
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
$consoleGateFailed = $p95 -gt 40.0
if ($consoleGateFailed) {
    Write-Host "  -> FAIL: Console burst p95 execution time ($p95 ms) exceeded release gate (40.0 ms)." -ForegroundColor Red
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
if ($Quick) {
    $cpuRows = @(Import-Csv -LiteralPath $csvFile | Where-Object { $_.workload -eq 'cpu' -and $_.vm_count -eq '1' -and $_.worker_index -eq '0' })
    if ($cpuRows.Count -ne $samples) { throw "Expected $samples one-VM CPU rows in quick benchmark" }
    $ratios = @($cpuRows | ForEach-Object {
        if ($_.guest_checksum -ne $_.native_checksum -or $_.overlap_confirmed -ne '1' -or [double]$_.native_ms -le 0) {
            throw "Invalid one-VM CPU benchmark row"
        }
        [double]$_.guest_useful_ms / [double]$_.native_ms
    } | Sort-Object)
    $ratio1Median = $ratios[[math]::Floor($samples / 2)]
    $ratio1P95 = $ratios[[math]::Ceiling($samples * 0.95) - 1]
    Write-Host "  -> Quick 1-VM CPU Ratio: median=$ratio1Median (req <= 2.5), p95=$ratio1P95 (req <= 3.0)" -ForegroundColor Gray
    if ($ratio1Median -gt 2.5 -or $ratio1P95 -gt 3.0) { throw "1-VM CPU ratio exceeded the Day 2 gate" }
} else {
$summarizer = Join-Path $repoRoot 'tools\summarize-benchmark.py'
$pythonExe = if ($PythonExecutable) { $PythonExecutable } else { (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $pythonExe) { throw "Python is required to evaluate the Day 2 benchmark gate; pass -PythonExecutable" }
if (-not (Test-Path -LiteralPath $pythonExe)) { throw "Python executable not found: $pythonExe" }
if ($pythonExe) {
    $pyStart = [System.Diagnostics.ProcessStartInfo]::new()
    $pyStart.FileName = $pythonExe
    $pyStart.Arguments = "`"$summarizer`" `"$csvFile`""
    $pyStart.UseShellExecute = $false
    $pyStart.RedirectStandardOutput = $true
    $pyStart.RedirectStandardError = $true
    $pyProc = [System.Diagnostics.Process]::Start($pyStart)
    $summaryJson = $pyProc.StandardOutput.ReadToEnd()
    $pyErr = $pyProc.StandardError.ReadToEnd()
    $pyProc.WaitForExit()

    if ($pyProc.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($summaryJson)) {
        throw "Benchmark summary failed: $pyErr"
    }
    if ($pyProc.ExitCode -eq 0) {
        [System.IO.File]::WriteAllText($summaryJsonFile, $summaryJson, [System.Text.UTF8Encoding]::new($false))
        $summary = $summaryJson | ConvertFrom-Json
        if ($null -eq $summary.groups.cpu_1.metrics.guest_to_native_useful_ratio) {
            throw "Benchmark summary lacks the 1-VM CPU ratio"
        }
        $ratio1Median = [double]$summary.groups.cpu_1.metrics.guest_to_native_useful_ratio.median
        $ratio1P95 = [double]$summary.groups.cpu_1.metrics.guest_to_native_useful_ratio.p95
        Write-Host "  -> 1-VM CPU Ratio: median=$ratio1Median (req <= 2.5), p95=$ratio1P95 (req <= 3.0)" -ForegroundColor Gray
        if ($ratio1Median -gt 2.5 -or $ratio1P95 -gt 3.0) {
            throw "1-VM CPU ratio exceeded the Day 2 gate"
        }
    }
}
}
Write-Host "  -> PASS: CPU endurance samples satisfy the Day 2 ratio gate." -ForegroundColor Green

# Test 2.3: Race Conditions & Terminal Replies
Write-Host "`n[2.3] Testing VM Exit Race Conditions & Terminal Reply Verification..." -ForegroundColor Yellow
$raceRes = Invoke-TestBinary -BinaryPath $hardwareTestsExe -Arguments @('lifecycle') -EvidenceDirectory $evidence -Label "race-lifecycle" -TimeoutSeconds 30
if (-not $raceRes.Success) { throw "hardware_tests lifecycle failed" }
$termRes = Invoke-TestBinary -BinaryPath $workerTestsExe -Arguments @('terminal-replies') -EvidenceDirectory $evidence -Label "worker-terminal-replies" -TimeoutSeconds 30
if (-not $termRes.Success) { throw "worker_tests terminal-replies failed" }
Write-Host "  -> PASS: All exit race condition and terminal reply assertions passed." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
if ($consoleGateFailed) {
    throw "Day 2 failed: console burst p95 $p95 ms exceeded the 40.0 ms gate"
}
Write-Host "`n[Day 2 COMPLETE] vCPU Execution Loop Stress PASSED." -ForegroundColor Green
