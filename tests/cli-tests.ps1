[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable, [Parameter(Mandatory)][string]$FixtureDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $FixtureDirectory -Force | Out-Null

function Assert-FailedSnapshot($Snapshot, [string]$Stage, [string]$Diagnostic) {
    if ($Snapshot.state -ne 'failed' -or $Snapshot.outcome -ne 'failed' -or
        $Snapshot.failure_stage -ne $Stage -or $Snapshot.diagnostic -notlike "*$Diagnostic*") {
        throw "Expected failed/$Stage snapshot containing '$Diagnostic': $($Snapshot | ConvertTo-Json -Compress)"
    }
}

function Invoke-Case([string]$Name, [string[]]$Commands, [int]$ExpectedExit, [object[]]$Failures = @()) {
    $fixture = Join-Path $FixtureDirectory "$Name script.txt"
    Set-Content -LiteralPath $fixture -Value ($Commands -join "`n") -Encoding utf8
    $stderrPath = Join-Path $FixtureDirectory "$Name stderr.jsonl"
    $outputLines = @(& $Executable --script $fixture 2> $stderrPath)
    $actualExit = $LASTEXITCODE
    if ($actualExit -ne $ExpectedExit) { throw "$Name exited $actualExit; expected $ExpectedExit" }
    $events = @($outputLines | ForEach-Object { $_ | ConvertFrom-Json })
    if ($events.Count -eq 0) { throw "$Name produced no JSON events" }
    $errors = @($events | Where-Object { $_.event -eq 'error' })
    $diagnostics = @(Get-Content -LiteralPath $stderrPath | ForEach-Object { $_ | ConvertFrom-Json })
    $commandFailures = @($diagnostics | Where-Object { $_.event -eq 'command_failure' })
    if ($errors.Count -ne $Failures.Count -or $commandFailures.Count -ne $Failures.Count) {
        throw "$Name produced unexpected command failures: stdout=$($errors | ConvertTo-Json -Compress) stderr=$($commandFailures | ConvertTo-Json -Compress)"
    }
    for ($index = 0; $index -lt $Failures.Count; ++$index) {
        $expected = $Failures[$index]
        if ($errors[$index].message -ne $expected.Message -or
            $commandFailures[$index].message -ne $expected.Message -or
            $commandFailures[$index].stage -ne $expected.Stage -or
            $commandFailures[$index].vm -ne $expected.Vm -or
            $commandFailures[$index].outcome -ne 'failed') {
            throw "$Name lost the expected command failure '$($expected.Message)' at stage '$($expected.Stage)'"
        }
    }
    $ending = if ($Commands.Count -gt 0 -and $Commands[-1] -eq 'quit') { 'quit' } else { 'eof' }
    if ($events[-1].event -ne $ending -or $events[-1].message -ne 'All execution workers stopped and joined') {
        throw "$Name did not complete worker shutdown via $ending"
    }
    $snapshots = @($events | Where-Object { $null -ne $_.PSObject.Properties['worker_pid'] })
    $snapshots += @($events | Where-Object { $_.event -eq 'list' } | ForEach-Object { $_.vms })
    foreach ($workerPid in @($snapshots | ForEach-Object { $_.worker_pid } | Select-Object -Unique)) {
        if ($workerPid -le 0 -or $null -ne (Get-Process -Id $workerPid -ErrorAction SilentlyContinue)) {
            throw "$Name left worker PID $workerPid alive after supervisor exit"
        }
    }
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

$invalidIndex = 0
foreach ($bad in @(
    @{ Command = 'unknown'; Message = 'Unknown command; use help'; Stage = 'unknown'; Vm = '' },
    @{ Command = 'create'; Message = 'Expected NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]'; Stage = 'create'; Vm = '' },
    @{ Command = 'create vm unknown'; Message = 'Unknown built-in guest payload'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke -1'; Message = 'Expected an unsigned decimal integer without a sign or suffix'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke +1'; Message = 'Expected an unsigned decimal integer without a sign or suffix'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke 1024x'; Message = 'Expected an unsigned decimal integer without a sign or suffix'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke 18446744073709551616'; Message = 'Expected an unsigned decimal integer without a sign or suffix'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke 0'; Message = 'Guest RAM must be page-aligned and between 64 KiB and 16 MiB'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke 1024 0'; Message = 'Execution deadline must be between 1 and 60000 milliseconds'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'create vm smoke 1024 60001'; Message = 'Execution deadline must be between 1 and 60000 milliseconds'; Stage = 'create'; Vm = 'vm' },
    @{ Command = 'inspect missing'; Message = 'Unknown VM name'; Stage = 'inspect'; Vm = 'missing' },
    @{ Command = 'list extra'; Message = 'List takes no arguments'; Stage = 'list'; Vm = '' },
    @{ Command = 'create bad/name'; Message = 'VM name contains an unsupported character'; Stage = 'create'; Vm = 'bad/name' },
    @{ Command = ('x' * 5000); Message = 'Command exceeds 4096 bytes'; Stage = 'input'; Vm = '' }
)) {
    $rejected = Invoke-Case "invalid-input-$invalidIndex" @($bad.Command, 'list', 'quit') 1 @($bad)
    ++$invalidIndex
    if ($rejected.Count -ne 3 -or $rejected[1].event -ne 'list' -or $rejected[1].vms.Count -ne 0) {
        throw "Rejected input '$($bad.Command)' changed the empty VM registry"
    }
}
$midBom = Invoke-Case 'bom-after-oversized-line' @(('x' * 5000),
    ([string][char]0xFEFF + 'create vm'), 'list', 'quit') 1 @(
    @{ Message = 'Command exceeds 4096 bytes'; Stage = 'input'; Vm = '' },
    # Diagnostics escape each UTF-8 byte rather than decoding it as Unicode.
    @{ Message = 'Unknown command; use help'; Stage = ([Text.Encoding]::Latin1.GetString(
        [Text.Encoding]::UTF8.GetBytes([string][char]0xFEFF + 'create'))); Vm = '' }
)
if (@($midBom | Where-Object { $_.event -eq 'create' }).Count -ne 0 -or
    @($midBom | Where-Object { $_.event -eq 'error' }).Count -ne 2 -or
    @($midBom | Where-Object { $_.event -eq 'list' -and $_.vms.Count -eq 0 }).Count -ne 1) {
    throw 'BOM after an oversized first line was incorrectly treated as a file-start BOM'
}
$invalidState = Invoke-Case 'invalid-state' @('create vm', 'start vm', 'inspect vm', 'quit') 1 @(
    @{ Message = 'Worker rejected command: Start requires a ready or stopped VM'; Stage = 'start'; Vm = 'vm' }
)
foreach ($snapshot in @($invalidState | Where-Object { $_.event -in @('inspect', 'shutdown') })) {
    Assert-FailedSnapshot $snapshot 'start' 'Start requires a ready or stopped VM'
}
if (@($invalidState | Where-Object { $_.event -eq 'inspect' }).Count -ne 1 -or
    @($invalidState | Where-Object { $_.event -eq 'shutdown' }).Count -ne 1) {
    throw 'Invalid start omitted the failed inspect/shutdown snapshots'
}
$duplicate = Invoke-Case 'duplicate' @('create vm', 'create vm', 'list', 'quit') 1 @(
    @{ Message = 'VM name already exists'; Stage = 'create'; Vm = 'vm' }
)
$duplicateList = @($duplicate | Where-Object { $_.event -eq 'list' })
$duplicateShutdown = @($duplicate | Where-Object { $_.event -eq 'shutdown' })
if (@($duplicate | Where-Object { $_.event -eq 'create' }).Count -ne 1 -or
    $duplicateList.Count -ne 1 -or $duplicateList[0].vms.Count -ne 1 -or
    $duplicateList[0].vms[0].state -ne 'created' -or $null -ne $duplicateList[0].vms[0].outcome -or
    $duplicateList[0].vms[0].failure_stage -ne 'none' -or
    $duplicateList[0].vms[0].worker_pid -ne $duplicate[0].worker_pid -or
    $duplicateShutdown.Count -ne 1 -or $duplicateShutdown[0].state -ne 'created' -or
    $null -ne $duplicateShutdown[0].outcome -or $duplicateShutdown[0].failure_stage -ne 'none' -or
    $duplicateShutdown[0].diagnostic -ne '') {
    throw 'Duplicate create changed the original unstarted VM'
}
$quotaCommands = @(0..8 | ForEach-Object { "create vm$_" }) + @('quit')
$quota = Invoke-Case 'vm-count' $quotaCommands 1 @(
    @{ Message = 'VM admission exceeds the count or committed-memory budget'; Stage = 'create'; Vm = 'vm8' }
)
if (@($quota | Where-Object { $_.event -eq 'create' }).Count -ne 8) { throw 'CLI did not enforce the eight-VM cap' }
if (@($quota | Where-Object { $_.event -eq 'shutdown' -and $_.state -eq 'created' -and
    $null -eq $_.outcome -and $_.failure_stage -eq 'none' }).Count -ne 8) {
    throw 'Admission failure changed the admitted VMs or omitted their shutdowns'
}
# 16 MiB + 4 KiB: page-aligned, so only the 16 MiB cap can reject it.
$ramCap = Invoke-Case 'ram-cap' @('create vm smoke 16388', 'list', 'quit') 1 @(
    @{ Message = 'Guest RAM must be page-aligned and between 64 KiB and 16 MiB'; Stage = 'create'; Vm = 'vm' }
)
if ($ramCap.Count -ne 3 -or $ramCap[1].event -ne 'list' -or $ramCap[1].vms.Count -ne 0) {
    throw 'Rejected RAM configuration reserved a VM'
}
$deadline = Invoke-Case 'deadline' @('create vm loop 1024 20', 'configure vm', 'start vm', 'wait vm', 'inspect vm', 'quit') 1
if (@($deadline | Where-Object {
    $_.event -eq 'wait' -and $_.state -eq 'failed' -and $_.outcome -eq 'failed' -and $_.failure_stage -eq 'run'
}).Count -ne 1) {
    throw 'CLI failed to report a guest deadline failure'
}
$deadlineResults = @($deadline | Where-Object { $_.event -in @('wait', 'inspect', 'shutdown') })
if ($deadlineResults.Count -ne 3) { throw 'Deadline failure omitted wait/inspect/shutdown evidence' }
foreach ($snapshot in $deadlineResults) {
    Assert-FailedSnapshot $snapshot 'run' 'Execution deadline exceeded'
}
$recreated = Invoke-Case 'failed-delete-recreate' @(
    'create vm wrong-result', 'configure vm', 'start vm', 'wait vm',
    'start vm', 'delete vm',
    'create vm smoke', 'configure vm', 'start vm', 'wait vm', 'delete vm', 'list', 'quit'
) 1 @(@{ Message = 'Worker rejected command: Start requires a ready or stopped VM'; Stage = 'start'; Vm = 'vm' })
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
Assert-FailedSnapshot $deleted[0] 'run' 'unexpected result or output'
if ($smoke[0].outcome -ne 'halted' -or $smoke[0].failure_stage -ne 'none' -or
    $smoke[0].diagnostic -ne '' -or $smoke[0].output_hex -ne '2a' -or
    $deleted[1].state -ne 'stopped' -or $deleted[1].outcome -ne 'halted') {
    throw 'Recreated VM did not preserve its successful result through deletion'
}
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$eof = Invoke-Case 'eof-stops-running' @('create vm loop', 'configure vm', 'start vm') 0
if ($stopwatch.Elapsed.TotalSeconds -ge 2) { throw 'EOF did not promptly stop the executing guest' }
$quit = Invoke-Case 'quit-stops-running' @('create vm loop', 'configure vm', 'start vm', 'quit') 0
foreach ($ending in @($eof, $quit)) {
    $shutdown = @($ending | Where-Object { $_.event -eq 'shutdown' })
    if ($shutdown.Count -ne 1 -or $shutdown[0].state -ne 'stopped' -or
        $shutdown[0].outcome -ne 'canceled' -or $shutdown[0].failure_stage -ne 'none' -or
        $shutdown[0].diagnostic -notin @('Host stop requested', 'Guest execution interrupted by host')) {
        throw 'EOF/quit did not join the running guest with a clean canceled outcome'
    }
}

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
        $_.vms[0].state -eq 'failed' -and $_.vms[0].outcome -eq 'failed' -and $_.vms[0].failure_stage -eq 'run' -and
        $_.vms[0].diagnostic -match 'Execution deadline exceeded'
    })
    $shutdownFailure = @($events | Where-Object {
        $_.event -eq 'shutdown' -and $_.name -eq 'vm' -and
        $_.state -eq 'failed' -and $_.outcome -eq 'failed' -and $_.failure_stage -eq 'run' -and
        $_.diagnostic -match 'Execution deadline exceeded'
    })
    if ($process.ExitCode -ne 1 -or $listedFailure.Count -ne 1 -or $shutdownFailure.Count -ne 1) {
        throw "Background failure was lost by list or shutdown: exit=$($process.ExitCode) stdout=$allOutput stderr=$($stderr.Result)"
    }
    if ($events[-1].event -ne 'quit' -or $null -ne
        (Get-Process -Id $shutdownFailure[0].worker_pid -ErrorAction SilentlyContinue)) {
        throw 'Background failure left its worker alive or omitted the quit event'
    }
} finally {
    if ($processStarted -and -not $process.HasExited) {
        $process.Kill($true)
        $null = $process.WaitForExit(5000)
    }
    $process.Dispose()
}
Write-Host 'All CLI scenarios passed.'
