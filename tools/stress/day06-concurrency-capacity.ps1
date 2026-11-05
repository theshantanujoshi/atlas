# Day 6 Stress Test — Concurrent VM Capacity & Scheduling Pressure
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-6",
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
Write-Host "Day 6: Concurrent VM Capacity & Scheduling Pressure" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$benchmarkExe = Get-AtlasBinary $binDir 'hybrid_benchmark'

# Test 6.1: 8-VM Benchmark Suite & Release Contract Evaluation
$samples = if ($Quick) { 5 } else { 30 }
$warmups = if ($Quick) { 1 } else { 3 }
Write-Host "`n[6.1] Running 8-VM Concurrent Benchmark ($samples samples, $warmups warmups)..." -ForegroundColor Yellow

$csvFile = Join-Path $evidence "8vm-benchmark.csv"
$summaryJsonFile = Join-Path $evidence "8vm-summary.json"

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

# Evaluate quick samples directly; the official summarizer requires 30 samples.
if ($Quick) {
    $cpuRows = @(Import-Csv -LiteralPath $csvFile | Where-Object { $_.workload -eq 'cpu' -and $_.vm_count -eq '8' })
    if ($cpuRows.Count -ne 8 * $samples) { throw "Expected $($samples * 8) eight-VM CPU rows" }
    $ratios = @($cpuRows | ForEach-Object {
        if ($_.guest_checksum -ne $_.native_checksum -or $_.overlap_confirmed -ne '1' -or [double]$_.native_ms -le 0) {
            throw "Invalid eight-VM CPU benchmark row"
        }
        [double]$_.guest_useful_ms / [double]$_.native_ms
    } | Sort-Object)
    $walls = @($cpuRows | Where-Object { $_.worker_index -eq '0' } | ForEach-Object { [double]$_.batch_wall_ms } | Sort-Object)
    if ($walls.Count -ne $samples) { throw "Expected $samples eight-VM batch wall samples" }
    $ratio8Med = ($ratios[($ratios.Count / 2) - 1] + $ratios[$ratios.Count / 2]) / 2
    $ratio8P95 = $ratios[[math]::Ceiling($ratios.Count * 0.95) - 1]
    $batchWall = $walls[[math]::Ceiling($samples * 0.95) - 1]
} else {
$summarizer = Join-Path $repoRoot 'tools\summarize-benchmark.py'
$pythonExe = if ($PythonExecutable) { $PythonExecutable } else { (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $pythonExe) { throw "Python is required to evaluate the full Day 6 benchmark; pass -PythonExecutable" }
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
        if ($null -eq $summary.groups.cpu_8.metrics.guest_to_native_useful_ratio) {
            throw "Benchmark summary lacks the eight-VM CPU ratio"
        }
        $ratio8Med = [double]$summary.groups.cpu_8.metrics.guest_to_native_useful_ratio.median
        $ratio8P95 = [double]$summary.groups.cpu_8.metrics.guest_to_native_useful_ratio.p95
        $batchWall = [double]$summary.groups.cpu_8.metrics.batch_wall_ms.p95
    }
}
}
Write-Host "  -> 8-VM CPU Ratio: median=$ratio8Med (req <= 2.5), p95=$ratio8P95 (req <= 3.5)" -ForegroundColor Gray
Write-Host "  -> 8-VM Batch Wall: p95=$batchWall ms (req <= 250.0 ms)" -ForegroundColor Gray
$benchmarkGateFailed = $ratio8Med -gt 2.5 -or $ratio8P95 -gt 3.5 -or $batchWall -gt 250.0
if ($benchmarkGateFailed) {
    Write-Host "  -> FAIL: Eight-VM CPU or batch-wall measurement exceeded the Day 6 gate." -ForegroundColor Red
} else {
    Write-Host "  -> PASS: 8-VM concurrency measurements satisfy the declared gates." -ForegroundColor Green
}

# Test 6.2: High CPU Scheduling Contention (8 Overlapping Guests)
Write-Host "`n[6.2] Executing 8-VM Overlapping Scheduling Contention..." -ForegroundColor Yellow
$commands = [System.Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("create over$i loop 1024 10000")
    $commands.Add("configure over$i")
}
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("start over$i")
}
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("inspect over$i")
}
# Stop all 8 concurrently
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("stop over$i")
}
for ($i = 0; $i -lt 8; $i++) {
    $commands.Add("delete over$i")
}
$commands.Add("quit")

$res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "overlapping-contention" -TimeoutSeconds 30
if (-not $res.Success) {
    throw "Overlapping contention test failed with exit code $($res.ExitCode)"
}

$inspects = @($res.Events | Where-Object { $_.event -eq 'inspect' })
if ($inspects.Count -ne 8) { throw "Expected 8 overlapping VM inspect results, got $($inspects.Count)" }
foreach ($insp in $inspects) {
    if ($insp.state -ne 'running' -and $insp.state -ne 'stopped') {
        throw "VM $($insp.name) entered unexpected state under contention: $($insp.state)"
    }
}
Write-Host "  -> PASS: All 8 VMs scheduled concurrently and stopped without deadlocks." -ForegroundColor Green

# Test 6.3: Noisy-Neighbor Impact Comparison
Write-Host "`n[6.3] Measuring Noisy-Neighbor Isolation Impact..." -ForegroundColor Yellow

# Step 1: Run solo target VM
$soloCommands = @(
    "create target benchmark 1024 10000",
    "configure target",
    "start target",
    "wait target",
    "inspect target",
    "delete target",
    "quit"
)
$soloRes = Invoke-AtlasScript -Executable $vmmExe -Commands $soloCommands -EvidenceDirectory $evidence -Label "noisy-solo" -TimeoutSeconds 30
if (-not $soloRes.Success) { throw "Solo noisy-neighbor baseline failed with exit code $($soloRes.ExitCode)" }
$soloInspects = @($soloRes.Events | Where-Object { $_.event -eq 'inspect' -and $_.name -eq 'target' })
if ($soloInspects.Count -ne 1 -or $soloInspects[0].state -ne 'stopped' -or $soloInspects[0].outcome -ne 'halted') {
    throw "Solo noisy-neighbor baseline did not halt cleanly"
}
$soloInspect = $soloInspects[0]
$soloTime = [double]$soloInspect.execution_ms

# Step 2: Run target concurrently with 7 noisy neighbors
$noisyCommands = [System.Collections.Generic.List[string]]::new()
for ($i = 0; $i -lt 7; $i++) {
    $noisyCommands.Add("create noise$i benchmark 1024 10000")
    $noisyCommands.Add("configure noise$i")
}
$noisyCommands.Add("create target benchmark 1024 10000")
$noisyCommands.Add("configure target")

# Start all 8 simultaneously
for ($i = 0; $i -lt 7; $i++) { $noisyCommands.Add("start noise$i") }
$noisyCommands.Add("start target")

# Wait target first
$noisyCommands.Add("wait target")
$noisyCommands.Add("inspect target")

# Clean up
for ($i = 0; $i -lt 7; $i++) {
    $noisyCommands.Add("wait noise$i")
    $noisyCommands.Add("delete noise$i")
}
$noisyCommands.Add("delete target")
$noisyCommands.Add("quit")

$noisyRes = Invoke-AtlasScript -Executable $vmmExe -Commands $noisyCommands.ToArray() -EvidenceDirectory $evidence -Label "noisy-under-pressure" -TimeoutSeconds 60
if (-not $noisyRes.Success) { throw "Noisy-neighbor pressure run failed with exit code $($noisyRes.ExitCode)" }
$noisyInspects = @($noisyRes.Events | Where-Object { $_.event -eq 'inspect' -and $_.name -eq 'target' })
if ($noisyInspects.Count -ne 1 -or $noisyInspects[0].state -ne 'stopped' -or $noisyInspects[0].outcome -ne 'halted') {
    throw "Noisy-neighbor target did not halt cleanly"
}
$noisyInspect = $noisyInspects[0]
$pressureTime = [double]$noisyInspect.execution_ms

$degradation = if ($soloTime -gt 0) { [math]::Round($pressureTime / $soloTime, 2) } else { 1.0 }
Write-Host "  -> Solo target execution:     ${soloTime}ms" -ForegroundColor Gray
Write-Host "  -> Under 7-neighbor pressure: ${pressureTime}ms" -ForegroundColor Gray
Write-Host "  -> Degradation factor:        ${degradation}x" -ForegroundColor Gray

if ($degradation -gt 3.5) {
    throw "Noisy neighbor degradation ($degradation x) exceeded expected threshold (3.5x)."
} else {
    Write-Host "  -> PASS: Noisy neighbor performance impact remains bounded." -ForegroundColor Green
}

# Orphan check
Assert-NoOrphanWorkers $binDir
if ($benchmarkGateFailed) {
    throw "Day 6 failed: eight-VM CPU or batch-wall measurement exceeded the benchmark gate"
}
Write-Host "`n[Day 6 COMPLETE] Concurrent VM Capacity & Scheduling Pressure PASSED." -ForegroundColor Green
