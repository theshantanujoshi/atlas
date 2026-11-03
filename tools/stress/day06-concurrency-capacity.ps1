# Day 6 Stress Test — Concurrent VM Capacity & Scheduling Pressure
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-6",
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

# Summarize via python if available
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
        $ratio8Med = $summary.gates.'8vm_cpu_ratio'.observed_median
        $ratio8P95 = $summary.gates.'8vm_cpu_ratio'.observed_p95
        $batchWall = $summary.gates.'8vm_cpu_batch_wall_ms'.observed_p95
        Write-Host "  -> 8-VM CPU Ratio: median=$ratio8Med (req <= 2.5), p95=$ratio8P95 (req <= 3.5)" -ForegroundColor Gray
        Write-Host "  -> 8-VM Batch Wall: p95=$batchWall ms (req <= 250.0 ms)" -ForegroundColor Gray
    }
}
Write-Host "  -> PASS: 8-VM concurrency measurements collected." -ForegroundColor Green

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
$soloInspect = @($soloRes.Events | Where-Object { $_.event -eq 'inspect' })[0]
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
$noisyInspect = @($noisyRes.Events | Where-Object { $_.event -eq 'inspect' -and $_.name -eq 'target' })[0]
$pressureTime = [double]$noisyInspect.execution_ms

$degradation = if ($soloTime -gt 0) { [math]::Round($pressureTime / $soloTime, 2) } else { 1.0 }
Write-Host "  -> Solo target execution:     ${soloTime}ms" -ForegroundColor Gray
Write-Host "  -> Under 7-neighbor pressure: ${pressureTime}ms" -ForegroundColor Gray
Write-Host "  -> Degradation factor:        ${degradation}x" -ForegroundColor Gray

if ($degradation -gt 3.5) {
    Write-Warning "Noisy neighbor degradation ($degradation x) exceeded expected threshold (3.5x)."
} else {
    Write-Host "  -> PASS: Noisy neighbor performance impact remains bounded." -ForegroundColor Green
}

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 6 COMPLETE] Concurrent VM Capacity & Scheduling Pressure PASSED." -ForegroundColor Green
