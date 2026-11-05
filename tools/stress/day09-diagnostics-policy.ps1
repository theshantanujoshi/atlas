# Day 9 Stress Test — Diagnostics, CLI & Policy Stress
[CmdletBinding()]
param(
    [string]$BinaryDirectory = "",
    [string]$EvidenceDirectory = "build\stress-evidence\day-9",
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$binDir = Find-BinaryDirectory $BinaryDirectory
$evidence = Ensure-EvidenceDirectory $EvidenceDirectory
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Day 9: Diagnostics, CLI & Policy Stress" -ForegroundColor Cyan
Write-Host "Binary Directory:   $binDir" -ForegroundColor Gray
Write-Host "Evidence Directory: $evidence" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$vmmExe = Get-AtlasBinary $binDir 'hybrid_vmm'
$policyTestsExe = Get-AtlasBinary $binDir 'policy_tests'

# Test 9.1: Diagnostic Stream Flood & JSON Schema Conformance
Write-Host "`n[9.1] Executing Diagnostic Stream Flood & Schema Validation..." -ForegroundColor Yellow

$batches = if ($Quick) { 3 } else { 10 }
$allDiagLines = [System.Collections.Generic.List[string]]::new()

for ($b = 0; $b -lt $batches; $b++) {
    $commands = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt 8; $i++) {
        $name = "d{0}v{1}" -f $b, $i
        $commands.Add("create $name smoke 1024 2000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
        $commands.Add("wait $name")
        $commands.Add("delete $name")
    }
    $commands.Add("quit")

    $res = Invoke-AtlasScript -Executable $vmmExe -Commands $commands.ToArray() -EvidenceDirectory $evidence -Label "diag-flood-$b" -TimeoutSeconds 30
    if (-not $res.Success) { throw "Diagnostic flood batch $b failed" }

    $lines = Get-Content -LiteralPath $res.StderrPath
    foreach ($l in $lines) {
        $trimmed = $l.Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            $allDiagLines.Add($trimmed)
        }
    }
}

$malformed = 0
$oversized = 0
$schemaErrors = 0

foreach ($line in $allDiagLines) {
    if ($line.Length -gt 512) { $oversized++ }
    try {
        $json = $line | ConvertFrom-Json
        if ($null -eq $json.event -or $null -eq $json.vm -or $null -eq $json.stage -or
            $null -eq $json.outcome -or $null -eq $json.message) {
            $schemaErrors++
        }
    } catch {
        $malformed++
    }
}

Write-Host "  -> Captured $($allDiagLines.Count) diagnostic lines across $batches batches." -ForegroundColor Gray
Write-Host "  -> Malformed JSON: $malformed | Oversized (>512 bytes): $oversized | Schema errors: $schemaErrors" -ForegroundColor Gray

if ($allDiagLines.Count -ne (2 * $batches) -or $malformed -gt 0 -or $oversized -gt 0 -or $schemaErrors -gt 0) {
    throw "Diagnostic stream failed validation: malformed=$malformed oversized=$oversized schemaErrors=$schemaErrors"
}
Write-Host "  -> PASS: 100% of emitted diagnostics adhere to RFC 8259 schema constraints." -ForegroundColor Green

# Test 9.2: Adversarial CLI Input & Grammar Fuzzing
Write-Host "`n[9.2] Executing Adversarial CLI Grammar Fuzzing..." -ForegroundColor Yellow
$adversarialCases = @(
    "unknown_cmd_alpha",
    "create",
    "create bad/name",
    "create vm unknown_payload",
    "create vm smoke -1",
    "create vm smoke 1024x",
    "create vm smoke 0",
    "create vm smoke 1024 0",
    "create vm smoke 1024 60001",
    "create vm smoke 1024 2000 extra_seed_token",
    "configure missing_vm",
    "start missing_vm",
    "stop missing_vm",
    "inspect missing_vm",
    "wait missing_vm",
    "delete missing_vm",
    "list unexpected_arg",
    ("x" * 5000),
    "quit"
)

$advScript = Join-Path $evidence "adversarial-cli.txt"
[System.IO.File]::WriteAllLines($advScript, $adversarialCases, [System.Text.Encoding]::ASCII)

$start = [System.Diagnostics.ProcessStartInfo]::new()
$start.FileName = $vmmExe
$start.Arguments = "--script `"$advScript`""
$start.UseShellExecute = $false
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$advProc = [System.Diagnostics.Process]::Start($start)
$advOut = $advProc.StandardOutput.ReadToEnd()
$advErr = $advProc.StandardError.ReadToEnd()
$advProc.WaitForExit(15000)
[System.IO.File]::WriteAllText((Join-Path $evidence 'adversarial-cli.stdout.jsonl'), $advOut)
[System.IO.File]::WriteAllText((Join-Path $evidence 'adversarial-cli.stderr.jsonl'), $advErr)

# Expected: Exit code 1 due to syntax/input failure, but no crash/unhandled exception (code 2)
if ($advProc.ExitCode -ne 1) {
    throw "Expected supervisor to exit with code 1 under adversarial input, got $($advProc.ExitCode)"
}
$rejections = @($advErr -split "`r?`n" | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.event -eq 'command_failure' })
if ($rejections.Count -ne ($adversarialCases.Count - 1)) {
    throw "Expected $($adversarialCases.Count - 1) command failures, observed $($rejections.Count)"
}
Write-Host "  -> PASS: Supervisor rejected all malformed inputs cleanly without crashing." -ForegroundColor Green

# Test 9.3: Policy Tests Loop
$policyLoops = if ($Quick) { 10 } else { 50 }
Write-Host "`n[9.3] Executing Policy Constraint Verification ($policyLoops iterations)..." -ForegroundColor Yellow

$polWatch = [System.Diagnostics.Stopwatch]::StartNew()
for ($i = 0; $i -lt $policyLoops; $i++) {
    $res = Invoke-TestBinary -BinaryPath $policyTestsExe -EvidenceDirectory $evidence -Label "policy-$i" -TimeoutSeconds 15
    if (-not $res.Success) { throw "policy_tests iteration $i failed" }
}
$polWatch.Stop()
Write-Host "  -> PASS: $policyLoops policy validation runs passed in $($polWatch.Elapsed.TotalSeconds)s." -ForegroundColor Green

# Orphan check
Assert-NoOrphanWorkers $binDir
Write-Host "`n[Day 9 COMPLETE] Diagnostics, CLI & Policy Stress PASSED." -ForegroundColor Green
