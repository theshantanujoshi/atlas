# Day 3 Stress Test — Guest Memory (GPA) Mapping Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-3",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 3: Guest Memory (GPA) Mapping Stress" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$hardwareTestsExe = Get-AtlasBinary $binDir 'hardware_tests'

# Test 3.1: GPA Map/Unmap Churn Across Varying RAM Sizes
$ramSizes = @(64, 512, 1024, 4096, 8192, 16384) # in KiB
$cyclesPerSize = if ($Quick) { 2 } else { 8 }
$totalMapCycles = $ramSizes.Count * $cyclesPerSize

Write-Host "`n[3.1] Executing GPA Map/Unmap Churn ($totalMapCycles cycles across 6 RAM configurations)..." -ForegroundColor Yellow

$cycleIndex = 0
foreach ($ram in $ramSizes) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $cyclesPerSize; $i++) {
        $name = "m{0}r{1}" -f $i, $ram
        $commands.Add("create $name memory $ram 3000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("inspect $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "mem-churn-$ram-kib" -TimeoutSeconds 30
    if (-not $res.Success) {
        throw "Memory churn for RAM size $ram KiB failed with exit code $($res.ExitCode)"
    }

    $inspects = @($res.Events | Where-Object { $_.event -eq 'inspect' })
    if ($inspects.Count -ne $cyclesPerSize) {
        throw "Expected $cyclesPerSize inspect events for $ram KiB RAM, got $($inspects.Count)"
    }
    foreach ($insp in $inspects) {
        if ($insp.outcome -ne 'halted' -or $insp.rax -ne 1) {
            throw "VM $($insp.name) failed memory verification: outcome=$($insp.outcome) rax=$($insp.rax)"
        }
    }
    Write-Host "  -> RAM: $ram KiB ($cyclesPerSize cycles) : PASS" -ForegroundColor Gray
}
Write-Host "  -> PASS: All $totalMapCycles GPA map/unmap cycles completed with data integrity." -ForegroundColor Green

# Test 3.2: 8-Worker Aggregate Memory Footprint Verification
Write-Host "`n[3.2] Measuring 8-Worker Aggregate Memory Footprint..." -ForegroundColor Yellow
$maxAllowedBytes = 24 * 1024 * 1024 # 24 MiB (25,165,824 bytes)

# Start supervisor interactively to sample live workers in ready state
$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = $vmmExe
$startInfo.WorkingDirectory = Split-Path -Parent $vmmExe
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true

$supervisor = [System.Diagnostics.Process]::new()
$supervisor.StartInfo = $startInfo
if (-not $supervisor.Start()) { throw "Cannot start supervisor for memory measurement" }

$workerPids = [System.Collections.Generic.List[int]]::new()
try {
    for ($i = 0; $i -lt 8; $i++) {
        $supervisor.StandardInput.WriteLine("create vm$i smoke 1024 5000")
        $supervisor.StandardInput.WriteLine("configure vm$i")
    }
    $supervisor.StandardInput.Flush()

    while ($workerPids.Count -lt 8) {
        $lineTask = $supervisor.StandardOutput.ReadLineAsync()
        $waitSuccess = $lineTask.Wait(5000)
        if (-not $waitSuccess -or $null -eq $lineTask.Result) {
            throw "Supervisor did not report 8 configured workers in time"
        }
        $line = $lineTask.Result.Trim()
        if ($line.StartsWith('{') -and $line.EndsWith('}')) {
            $evt = $line | ConvertFrom-Json
            if ($evt.event -eq 'configure' -and $evt.worker_pid -gt 0) {
                $workerPids.Add([int]$evt.worker_pid)
            }
        }
    }

    # Query total private bytes of ready workers while they are alive
    $totalPrivateBytes = 0
    foreach ($p in $workerPids) {
        $proc = Get-Process -Id $p -ErrorAction SilentlyContinue
        if ($null -eq $proc) { throw "Ready worker PID $p exited before memory sampling" }
        $totalPrivateBytes += $proc.PrivateMemorySize64
        $proc.Dispose()
    }

    for ($i = 0; $i -lt 8; $i++) {
        $supervisor.StandardInput.WriteLine("delete vm$i")
    }
    $supervisor.StandardInput.WriteLine("quit")
    $supervisor.StandardInput.Flush()
    if (-not $supervisor.WaitForExit(5000)) { throw "Supervisor did not exit after memory sampling" }
    if ($supervisor.ExitCode -ne 0) { throw "Supervisor failed during memory sampling: $($supervisor.StandardError.ReadToEnd())" }
} finally {
    if (-not $supervisor.HasExited) { $supervisor.Kill() }
    $supervisor.Dispose()
}

$mibObserved = [math]::Round($totalPrivateBytes / (1024 * 1024), 2)
Write-Host "  -> Aggregate 8-worker private bytes: $totalPrivateBytes bytes ($mibObserved MiB)" -ForegroundColor Gray
Write-Host "  -> Contract gate: <= 25,165,824 bytes (24.0 MiB)" -ForegroundColor Gray

if ($totalPrivateBytes -gt $maxAllowedBytes) {
    throw "8-worker memory footprint ($mibObserved MiB) exceeded release gate (24.0 MiB)."
} else {
    Write-Host "  -> PASS: 8-worker footprint satisfied contract gate." -ForegroundColor Green
}

# Test 3.3: GPA Isolation & Out-of-Bounds Memory Access Traps
Write-Host "`n[3.3] Testing GPA Boundary & Out-of-Bounds Access Interceptions..." -ForegroundColor Yellow
$isoRes = Invoke-TestBinary -BinaryPath $hardwareTestsExe -Arguments @('isolation') -EvidenceDirectory $evidence -Label "gpa-isolation" -TimeoutSeconds 30
if (-not $isoRes.Success) { throw "hardware_tests isolation failed" }

# Test negative payloads via CLI
$negPayloads = @('write-code', 'execute-data', 'unmapped-read', 'unmapped-write')
foreach ($neg in $negPayloads) {
    $negCommands = @(
        "create fault-$neg $neg 1024 2000",
        "configure fault-$neg",
        "start fault-$neg",
        "wait fault-$neg",
        "delete fault-$neg",
        "quit"
    )
    $negRes = Invoke-AtlasScript -Executable $vmmExe -Commands $negCommands -EvidenceDirectory $evidence -Label "neg-$neg" -TimeoutSeconds 15
    $waitEvent = @($negRes.Events | Where-Object { $_.event -eq 'wait' })
    if ($waitEvent.Count -ne 1) { throw "Missing wait event for $neg" }
    if ($waitEvent[0].state -ne 'failed' -or $waitEvent[0].outcome -ne 'failed') {
        throw "Negative payload $neg did not fail as expected: state=$($waitEvent[0].state) outcome=$($waitEvent[0].outcome)"
    }
    Write-Host "  -> Payload '$neg' correctly trapped: state=failed outcome=failed" -ForegroundColor Gray
}
Write-Host "  -> PASS: All GPA violation and isolation boundaries enforced." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 3 COMPLETE] Guest Memory (GPA) Mapping Stress PASSED." -ForegroundColor Green
