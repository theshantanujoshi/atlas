[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$FixtureDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $FixtureDirectory -Force | Out-Null

$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = $Executable
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$supervisor = [System.Diagnostics.Process]::new()
$supervisor.StartInfo = $startInfo
$workers = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()

function Test-HaltedSmokeSnapshot($Snapshot) {
    $outcome = $Snapshot.PSObject.Properties['outcome']
    return $Snapshot.state -eq 'stopped' -and
        $Snapshot.failure_stage -eq 'none' -and
        ($null -eq $outcome -or $outcome.Value -eq 'halted') -and
        $Snapshot.rax -eq 42 -and
        $Snapshot.output_hex -eq '2a'
}

try {
    if (-not $supervisor.Start()) { throw 'Cannot start test-owned supervisor' }
    foreach ($command in @(
        'create first loop 1024 60000', 'configure first', 'start first',
        'create second loop 1024 60000', 'configure second', 'start second'
    )) { $supervisor.StandardInput.WriteLine($command) }
    $supervisor.StandardInput.Flush()
    while ($workers.Count -lt 2) {
        $line = $supervisor.StandardOutput.ReadLineAsync()
        if (-not $line.Wait(5000)) { throw 'Supervisor did not report two started workers' }
        if ($null -eq $line.Result) { throw 'Supervisor exited before starting both workers' }
        $event = $line.Result | ConvertFrom-Json
        if ($event.event -in @('error', 'fatal')) { throw $event.message }
        if ($event.event -eq 'start') {
            $worker = [System.Diagnostics.Process]::GetProcessById([int]$event.worker_pid)
            if ($worker.HasExited) { throw 'Worker exited before the forced supervisor death' }
            $workers.Add($worker)
        }
    }

    $detectedAt = [DateTimeOffset]::UtcNow
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    # Kill only this test-owned supervisor. Its jobs must terminate the children.
    $supervisor.Kill()
    if (-not $supervisor.WaitForExit(5000)) { throw 'Test-owned supervisor did not exit' }
    foreach ($worker in $workers) {
        if (-not $worker.WaitForExit(5000)) { throw "Worker $($worker.Id) survived supervisor death" }
    }

    $script = Join-Path $FixtureDirectory 'restart-smoke.txt'
    Set-Content -LiteralPath $script -Encoding utf8 -Value @(
        'create recovered smoke', 'configure recovered', 'start recovered',
        'wait recovered', 'delete recovered', 'quit'
    )
    $restartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $restartInfo.FileName = $Executable
    $restartInfo.ArgumentList.Add('--script')
    $restartInfo.ArgumentList.Add($script)
    $restartInfo.UseShellExecute = $false
    $restartInfo.CreateNoWindow = $true
    $restartInfo.RedirectStandardOutput = $true
    $restartInfo.RedirectStandardError = $true
    $restarted = [System.Diagnostics.Process]::new()
    $restarted.StartInfo = $restartInfo
    try {
        if (-not $restarted.Start()) { throw 'Cannot restart supervisor' }
        $stdout = $restarted.StandardOutput.ReadToEndAsync()
        $stderr = $restarted.StandardError.ReadToEndAsync()
        if (-not $restarted.WaitForExit(30000)) { throw 'Restarted supervisor did not finish' }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        if ($restarted.ExitCode -ne 0) { throw "Restarted supervisor failed: $($stdout.Result) $($stderr.Result)" }
        $events = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
        $smoke = @($events | Where-Object { $_.event -eq 'wait' -and $_.name -eq 'recovered' -and (Test-HaltedSmokeSnapshot $_) })
        if ($smoke.Count -ne 1) { throw 'Restarted supervisor did not complete the supported smoke workload' }
        $newWorkers = @($events | Where-Object { $_.event -eq 'create' } | ForEach-Object { [int]$_.worker_pid })
        foreach ($workerPid in $newWorkers) {
            $stillAlive = Get-Process -Id $workerPid -ErrorAction SilentlyContinue
            if ($stillAlive) { throw "Restarted supervisor left worker $workerPid alive" }
        }
        $watch.Stop()
        if ($watch.Elapsed.TotalMinutes -ge 10) { throw 'Recovery exceeded the approved 10-minute limit' }
        [pscustomobject]@{
            scenario = 'forced-supervisor-death-and-restart'
            detected_at_utc = $detectedAt.ToString('o')
            verified_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
            elapsed_ms = [math]::Round($watch.Elapsed.TotalMilliseconds)
            old_supervisor_pid = $supervisor.Id
            old_worker_pids = @($workers | ForEach-Object { $_.Id })
            new_supervisor_pid = $restarted.Id
            executable_sha256 = (Get-FileHash -LiteralPath $Executable -Algorithm SHA256).Hash.ToLowerInvariant()
            outcome = 'passed'
        } | ConvertTo-Json -Compress
    } finally {
        if ($restarted.Id -and -not $restarted.HasExited) {
            $restarted.Kill()
            $null = $restarted.WaitForExit(5000)
        }
        $restarted.Dispose()
    }
} finally {
    if ($supervisor.Id -and -not $supervisor.HasExited) {
        $supervisor.Kill()
        $null = $supervisor.WaitForExit(5000)
    }
    foreach ($worker in $workers) {
        if (-not $worker.HasExited) { $worker.Kill(); $null = $worker.WaitForExit(5000) }
        $worker.Dispose()
    }
    $supervisor.Dispose()
}

# Exercise worker death while the supervisor remains alive, then prove a new
# supported guest can complete in that same supervisor process.
$workerSupervisor = [System.Diagnostics.Process]::new()
$workerSupervisor.StartInfo = $startInfo
$victim = $null
try {
    if (-not $workerSupervisor.Start()) { throw 'Cannot start worker-recovery supervisor' }
    foreach ($command in @('create victim loop 1024 60000', 'configure victim', 'start victim')) {
        $workerSupervisor.StandardInput.WriteLine($command)
    }
    $workerSupervisor.StandardInput.Flush()
    while ($null -eq $victim) {
        $line = $workerSupervisor.StandardOutput.ReadLineAsync()
        if (-not $line.Wait(5000)) { throw 'Worker-recovery supervisor did not start its worker' }
        if ($null -eq $line.Result) { throw 'Worker-recovery supervisor exited early' }
        $event = $line.Result | ConvertFrom-Json
        if ($event.event -in @('error', 'fatal')) { throw $event.message }
        if ($event.event -eq 'start') {
            $victim = [System.Diagnostics.Process]::GetProcessById([int]$event.worker_pid)
            if ($victim.HasExited) { throw 'Victim worker exited before forced death' }
        }
    }
    $detectedAt = [DateTimeOffset]::UtcNow
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $victim.Kill()
    if (-not $victim.WaitForExit(5000)) { throw 'Test-owned victim worker did not exit' }
    foreach ($command in @(
        'inspect victim', 'delete victim', 'create recovered smoke',
        'configure recovered', 'start recovered', 'wait recovered',
        'delete recovered', 'quit'
    )) { $workerSupervisor.StandardInput.WriteLine($command) }
    $workerSupervisor.StandardInput.Flush()
    $workerSupervisor.StandardInput.Close()
    $stdout = $workerSupervisor.StandardOutput.ReadToEndAsync()
    $stderr = $workerSupervisor.StandardError.ReadToEndAsync()
    if (-not $workerSupervisor.WaitForExit(30000)) { throw 'Worker-recovery supervisor did not finish' }
    [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
    # An observed failed VM makes CLI exit 1 even after successful recovery.
    if ($workerSupervisor.ExitCode -ne 1) { throw "Worker-recovery exit was $($workerSupervisor.ExitCode), expected 1" }
    $events = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
    if (@($events | Where-Object {
        $_.event -eq 'inspect' -and $_.name -eq 'victim' -and $_.state -eq 'failed' -and
        $_.failure_stage -eq 'worker'
    }).Count -ne 1) { throw 'Forced worker death was not diagnosed as worker failure' }
    if (@($events | Where-Object { $_.event -eq 'wait' -and $_.name -eq 'recovered' -and (Test-HaltedSmokeSnapshot $_) }).Count -ne 1) { throw 'Supported smoke workload did not recover after worker death' }
    $watch.Stop()
    if ($watch.Elapsed.TotalMinutes -ge 10) { throw 'Worker recovery exceeded the approved 10-minute limit' }
    [pscustomobject]@{
        scenario = 'forced-worker-death-and-smoke-recovery'
        detected_at_utc = $detectedAt.ToString('o')
        verified_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        elapsed_ms = [math]::Round($watch.Elapsed.TotalMilliseconds)
        supervisor_pid = $workerSupervisor.Id
        victim_worker_pid = $victim.Id
        executable_sha256 = (Get-FileHash -LiteralPath $Executable -Algorithm SHA256).Hash.ToLowerInvariant()
        outcome = 'passed'
    } | ConvertTo-Json -Compress
} finally {
    if ($workerSupervisor.Id -and -not $workerSupervisor.HasExited) {
        $workerSupervisor.Kill()
        $null = $workerSupervisor.WaitForExit(5000)
    }
    if ($null -ne $victim) {
        if (-not $victim.HasExited) { $victim.Kill(); $null = $victim.WaitForExit(5000) }
        $victim.Dispose()
    }
    $workerSupervisor.Dispose()
}
