[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable, [Parameter(Mandatory)][string]$FixtureDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $FixtureDirectory -Force | Out-Null

function Invoke-Case([string]$Name, [string[]]$Commands, [int]$ExpectedExit) {
    $fixture = Join-Path $FixtureDirectory "$Name script.txt"
    Set-Content -LiteralPath $fixture -Value ($Commands -join "`n") -Encoding utf8
    $outputLines = @(& $Executable --script $fixture)
    $actualExit = $LASTEXITCODE
    if ($actualExit -ne $ExpectedExit) { throw "$Name exited $actualExit; expected $ExpectedExit" }
    $events = @($outputLines | ForEach-Object { $_ | ConvertFrom-Json })
    if ($events.Count -eq 0) { throw "$Name produced no JSON events" }
    Write-Host "PASS CLI $Name"
    return $events
}

$normal = Invoke-Case 'lifecycle' @(
    'create demo', 'configure demo', 'start demo', 'wait demo', 'inspect demo',
    'start demo', 'wait demo', 'stop demo', 'delete demo', 'list', 'quit'
) 0
$finished = @($normal | Where-Object { $_.event -eq 'inspect' })
if ($finished.Count -ne 1 -or $finished[0].state -ne 'stopped' -or $finished[0].rax -ne 42 -or $finished[0].output_hex -ne '2a') {
    throw 'CLI inspect did not expose the actual guest result'
}
if ($finished[0].first_output_ms -lt 0) { throw 'CLI omitted the observed first-output timing' }
if ($finished[0].outcome -ne 'halted' -or
    @($normal | Where-Object { $_.event -eq 'create' -and $null -eq $_.outcome }).Count -ne 1) {
    throw 'CLI did not distinguish a halted guest from an unstarted result'
}
$canceled = Invoke-Case 'canceled-outcome' @('create vm loop', 'configure vm', 'start vm', 'stop vm', 'inspect vm', 'quit') 0
if (@($canceled | Where-Object { $_.event -eq 'inspect' -and $_.state -eq 'stopped' -and $_.outcome -eq 'canceled' }).Count -ne 1) {
    throw 'CLI did not expose a canceled guest outcome'
}
$null = Invoke-Case 'comments' @('# a comment with more than five separate words is ignored', 'quit') 0
$twoCommands = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/two-ready-vms.txt'))
$two = Invoke-Case 'two-ready-workers' $twoCommands 0
$readyWorkers = @($two | Where-Object { $_.event -eq 'configure' })
if ($readyWorkers.Count -ne 2 -or $readyWorkers[0].worker_pid -eq $readyWorkers[1].worker_pid) {
    throw 'Two ready VMs do not have distinct worker processes'
}

foreach ($badCommand in @(
    'unknown', 'create', 'create vm unknown', 'create vm smoke -1', 'create vm smoke +1',
    'create vm smoke 1024x', 'create vm smoke 18446744073709551616',
    'create vm smoke 0', 'create vm smoke 1024 0', 'create vm smoke 1024 60001',
    'inspect missing', 'list extra', 'create bad/name', ('x' * 5000)
)) {
    $null = Invoke-Case 'invalid-input' @($badCommand, 'quit') 1
}
$midBom = Invoke-Case 'bom-after-oversized-line' @(('x' * 5000),
    ([string][char]0xFEFF + 'create vm'), 'list', 'quit') 1
if (@($midBom | Where-Object { $_.event -eq 'create' }).Count -ne 0 -or
    @($midBom | Where-Object { $_.event -eq 'error' }).Count -ne 2) {
    throw 'BOM after an oversized first line was incorrectly treated as a file-start BOM'
}
$null = Invoke-Case 'invalid-state' @('create vm', 'start vm', 'quit') 1
$null = Invoke-Case 'duplicate' @('create vm', 'create vm', 'quit') 1
$quotaCommands = @(0..8 | ForEach-Object { "create vm$_" }) + @('quit')
$quota = Invoke-Case 'vm-count' $quotaCommands 1
if (@($quota | Where-Object { $_.event -eq 'create' }).Count -ne 8) { throw 'CLI did not enforce the eight-VM cap' }
# 16 MiB + 4 KiB: page-aligned, so only the 16 MiB cap can reject it.
$null = Invoke-Case 'ram-cap' @('create vm smoke 16388', 'quit') 1
$deadline = Invoke-Case 'deadline' @('create vm loop 1024 20', 'configure vm', 'start vm', 'wait vm', 'quit') 1
if (@($deadline | Where-Object {
    $_.event -eq 'wait' -and $_.state -eq 'failed' -and $_.outcome -eq 'failed' -and $_.failure_stage -eq 'run'
}).Count -ne 1) {
    throw 'CLI failed to report a guest deadline failure'
}
$recreated = Invoke-Case 'failed-delete-recreate' @(
    'create vm wrong-result', 'configure vm', 'start vm', 'wait vm',
    'start vm', 'delete vm',
    'create vm smoke', 'configure vm', 'start vm', 'wait vm', 'delete vm', 'list', 'quit'
) 1
$deleted = @($recreated | Where-Object { $_.event -eq 'delete' })
$created = @($recreated | Where-Object { $_.event -eq 'create' })
$smoke = @($recreated | Where-Object { $_.event -eq 'wait' -and $_.payload -eq 'smoke' })
if ($deleted.Count -ne 2 -or $created.Count -ne 2 -or
    $deleted[0].failure_stage -ne 'run' -or
    $deleted[0].diagnostic -notmatch 'unexpected result or output' -or
    $deleted[0].diagnostic -notmatch 'Start requires a ready or stopped VM' -or
    $created[0].worker_pid -eq $created[1].worker_pid -or
    $smoke.Count -ne 1 -or $smoke[0].state -ne 'stopped' -or $smoke[0].rax -ne 42 -or
    @($recreated | Where-Object { $_.event -eq 'list' -and $_.vms.Count -eq 0 }).Count -ne 1) {
    throw 'Failed VM lost its original diagnostic or could not be deleted and recreated'
}
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$null = Invoke-Case 'eof-stops-running' @('create vm loop', 'configure vm', 'start vm') 0
if ($stopwatch.Elapsed.TotalSeconds -ge 2) { throw 'EOF did not promptly stop the executing guest' }
$null = Invoke-Case 'quit-stops-running' @('create vm loop', 'configure vm', 'start vm', 'quit') 0

$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = (Resolve-Path -LiteralPath $Executable).Path
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$process = [System.Diagnostics.Process]::new()
$process.StartInfo = $startInfo
$processStarted = $false
try {
    if (-not $process.Start()) { throw 'Could not start interactive CLI background-failure probe' }
    $processStarted = $true
    $stderr = $process.StandardError.ReadToEndAsync()
    foreach ($command in @('create vm loop 1024 20', 'configure vm', 'start vm')) {
        $process.StandardInput.WriteLine($command)
    }
    $prefix = [System.Collections.Generic.List[string]]::new()
    $startObserved = $false
    for ($index = 0; $index -lt 3; ++$index) {
        $lineTask = $process.StandardOutput.ReadLineAsync()
        if (-not $lineTask.Wait(5000) -or $null -eq $lineTask.Result) {
            throw 'Interactive CLI did not report the start response'
        }
        $prefix.Add($lineTask.Result)
        if (($lineTask.Result | ConvertFrom-Json).event -eq 'start') { $startObserved = $true; break }
    }
    if (-not $startObserved) { throw 'Interactive CLI omitted the start response' }
    Start-Sleep -Milliseconds 100
    $process.StandardInput.WriteLine('list')
    $process.StandardInput.WriteLine('quit')
    $process.StandardInput.Close()
    $stdout = $process.StandardOutput.ReadToEndAsync()
    if (-not $process.WaitForExit(10000)) { throw 'Interactive CLI did not exit after background failure' }
    [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
    $allOutput = ($prefix -join "`n") + "`n" + $stdout.Result
    $events = @($allOutput -split "`r?`n" | Where-Object { $_.StartsWith('{') } |
        ForEach-Object { $_ | ConvertFrom-Json })
    $listedFailure = @($events | Where-Object {
        $_.event -eq 'list' -and $_.vms.Count -eq 1 -and
        $_.vms[0].state -eq 'failed' -and $_.vms[0].failure_stage -eq 'run' -and
        $_.vms[0].diagnostic -match 'Execution deadline exceeded'
    })
    $shutdownFailure = @($events | Where-Object {
        $_.event -eq 'shutdown' -and $_.name -eq 'vm' -and
        $_.state -eq 'failed' -and $_.failure_stage -eq 'run'
    })
    if ($process.ExitCode -ne 1 -or $listedFailure.Count -ne 1 -or $shutdownFailure.Count -ne 1) {
        throw "Background failure was lost by list or shutdown: exit=$($process.ExitCode) stdout=$allOutput stderr=$($stderr.Result)"
    }
} finally {
    if ($processStarted -and -not $process.HasExited) {
        $process.Kill($true)
        $null = $process.WaitForExit(5000)
    }
    $process.Dispose()
}
Write-Host 'All CLI scenarios passed.'
