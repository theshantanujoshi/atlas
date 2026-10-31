[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Executable,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [ValidateRange(1, 10080)][int]$DurationMinutes = 1440,
    [ValidateRange(1, 100000)][int]$MaximumCycles,
    [ValidateRange(0, 50)][int]$PlateauSeconds = 45,
    [switch]$PlanOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$expectedCandidateSha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
$resolvedExecutable = (Resolve-Path -LiteralPath $Executable).Path
$executableSha256 = (Get-FileHash -LiteralPath $resolvedExecutable -Algorithm SHA256).Hash.ToLowerInvariant()
# Evidence is written with .NET file APIs, which resolve relative paths against
# the process directory; anchor it to the PowerShell location instead.
$EvidenceDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($EvidenceDirectory)
# Workers run hybrid_vmm.exe beside the supervisor (worker_transport.cpp).
$workerExecutable = Join-Path (Split-Path -Parent $resolvedExecutable) 'hybrid_vmm.exe'

# Windows reuses PIDs, so a live PID is a leftover worker only while it still
# runs the worker executable; an unrelated process may now hold that PID.
function Test-WorkerAlive([int]$ProcessId) {
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $false }
    try {
        return [string]::Equals([string]$process.Path, $workerExecutable, [System.StringComparison]::OrdinalIgnoreCase)
    } finally { $process.Dispose() }
}

function Write-JsonFile([string]$Path, $Value) {
    [System.IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
}

function Write-Event([string]$Path, $Value) {
    [System.IO.File]::AppendAllText($Path, (($Value | ConvertTo-Json -Depth 8 -Compress) + [Environment]::NewLine), [System.Text.UTF8Encoding]::new($false))
}

function Invoke-AtlasScript([string]$Label, [string[]]$Commands, [string]$RunDirectory) {
    $scriptPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-soak-$Label-" + [guid]::NewGuid().ToString('N') + '.txt')
    $stdoutPath = Join-Path $RunDirectory "$Label.stdout.jsonl"
    $stderrPath = Join-Path $RunDirectory "$Label.stderr.txt"
    $process = $null
    try {
        [System.IO.File]::WriteAllLines($scriptPath, $Commands, [System.Text.Encoding]::ASCII)
        $start = [System.Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $resolvedExecutable
        $start.WorkingDirectory = Split-Path -Parent $resolvedExecutable
        $start.Arguments = '--script "' + $scriptPath + '"'
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $start
        if (-not $process.Start()) { throw "Could not start candidate for $Label" }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) {
            $process.Kill()
            throw "Candidate timed out during $Label"
        }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        [System.IO.File]::WriteAllText($stdoutPath, $stdout.Result, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($stderrPath, $stderr.Result, [System.Text.UTF8Encoding]::new($false))
        $events = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Events = $events; Stdout = $stdoutPath; Stderr = $stderrPath }
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-LifecycleBatch([int]$Count, [int]$Cycle, [string]$RunId, [string]$RunDirectory) {
    $payloads = @('smoke', 'memory', 'benchmark', 'console-burst')
    $commands = [System.Collections.Generic.List[string]]::new()
    $names = [System.Collections.Generic.List[string]]::new()
    for ($index = 0; $index -lt $Count; $index++) {
        $name = 's{0}c{1}v{2}' -f $RunId.Substring(0, 8), $Cycle, $index
        $payload = $payloads[$index % $payloads.Count]
        $names.Add($name)
        $commands.Add("create $name $payload 1024 60000")
        $commands.Add("configure $name")
        $commands.Add("start $name")
    }
    foreach ($name in $names) { $commands.Add("wait $name") }
    foreach ($name in $names) { $commands.Add("delete $name") }
    $commands.Add('quit')
    $result = Invoke-AtlasScript -Label "cycle-$Cycle-vms-$Count" -Commands $commands.ToArray() -RunDirectory $RunDirectory
    if ($result.ExitCode -ne 0) { throw "Lifecycle batch $Cycle/$Count exited $($result.ExitCode)" }
    $waits = @($result.Events | Where-Object { $_.event -eq 'wait' })
    if ($waits.Count -ne $Count) { throw "Lifecycle batch $Cycle/$Count returned $($waits.Count) waits" }
    foreach ($wait in $waits) {
        if ($wait.state -ne 'stopped' -or $wait.failure_stage -ne 'none' -or -not [string]::IsNullOrEmpty($wait.diagnostic)) {
            throw "Lifecycle batch $Cycle/$Count had unsuccessful VM $($wait.name)"
        }
    }
    $workerPids = @($result.Events | Where-Object { $_.event -eq 'create' } | ForEach-Object { [int]$_.worker_pid })
    foreach ($workerPid in $workerPids) {
        if (Test-WorkerAlive $workerPid) {
            throw "Candidate worker $workerPid remained after lifecycle cleanup"
        }
    }
    return [pscustomobject]@{ cycle = $Cycle; vm_count = $Count; outcome = 'passed'; log = $result.Stdout }
}

function Invoke-FaultCancelDrills([string]$RunId, [string]$RunDirectory) {
    $deadlineName = 'f' + $RunId.Substring(0, 8)
    $deadline = Invoke-AtlasScript -Label 'fault-deadline' -Commands @(
        "create $deadlineName loop 1024 20", "configure $deadlineName", "start $deadlineName",
        "wait $deadlineName", "delete $deadlineName", 'quit'
    ) -RunDirectory $RunDirectory
    $deadlineWait = @($deadline.Events | Where-Object { $_.event -eq 'wait' })
    if ($deadline.ExitCode -ne 1 -or $deadlineWait.Count -ne 1 -or $deadlineWait[0].state -ne 'failed' -or $deadlineWait[0].failure_stage -ne 'run') {
        throw 'Deadline fault was not diagnosed as an expected run failure'
    }

    $cancelName = 'c' + $RunId.Substring(0, 8)
    $cancel = Invoke-AtlasScript -Label 'fault-cancel' -Commands @(
        "create $cancelName loop 1024 60000", "configure $cancelName", "start $cancelName",
        "stop $cancelName", "wait $cancelName", "delete $cancelName", 'quit'
    ) -RunDirectory $RunDirectory
    $cancelWait = @($cancel.Events | Where-Object { $_.event -eq 'wait' })
    if ($cancel.ExitCode -ne 0 -or $cancelWait.Count -ne 1 -or $cancelWait[0].state -ne 'stopped' -or $cancelWait[0].failure_stage -ne 'none') {
        throw 'Host cancellation was not diagnosed as an expected stop'
    }
    return @(
        [pscustomobject]@{ drill = 'deadline-fault'; outcome = 'passed'; log = $deadline.Stdout },
        [pscustomobject]@{ drill = 'host-cancel'; outcome = 'passed'; log = $cancel.Stdout }
    )
}

function Read-AtlasEvent([System.Diagnostics.Process]$Process, [string]$ExpectedEvent, [string]$ExpectedName) {
    while ($true) {
        $lineTask = $Process.StandardOutput.ReadLineAsync()
        if (-not $lineTask.Wait(10000)) { throw "Timed out waiting for $ExpectedEvent" }
        if ($null -eq $lineTask.Result) { throw "Supervisor exited while waiting for $ExpectedEvent" }
        $event = $lineTask.Result | ConvertFrom-Json
        if ($event.event -eq 'error' -or $event.event -eq 'fatal') { throw "Supervisor reported $($event.message)" }
        if ($event.event -eq $ExpectedEvent -and ([string]::IsNullOrEmpty($ExpectedName) -or $event.name -eq $ExpectedName)) { return $event }
    }
}

function Invoke-ResourcePlateau([int]$Count, [string]$RunId, [string]$RunDirectory, [int]$HoldSeconds) {
    $eventsPath = Join-Path $RunDirectory "plateau-$Count.events.jsonl"
    $stderrPath = Join-Path $RunDirectory "plateau-$Count.stderr.txt"
    $process = $null
    $stderr = $null
    $workers = [System.Collections.Generic.List[object]]::new()
    $samples = [System.Collections.Generic.List[object]]::new()
    try {
        $start = [System.Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $resolvedExecutable
        $start.WorkingDirectory = Split-Path -Parent $resolvedExecutable
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $start
        if (-not $process.Start()) { throw "Could not start resource plateau for $Count VMs" }
        $stderr = $process.StandardError.ReadToEndAsync()
        for ($index = 0; $index -lt $Count; $index++) {
            $name = 'r{0}p{1}v{2}' -f $RunId.Substring(0, 8), $Count, $index
            foreach ($command in @("create $name loop 1024 60000", "configure $name", "start $name")) {
                $process.StandardInput.WriteLine($command)
                $process.StandardInput.Flush()
                $expected = $command.Split(' ')[0]
                $event = Read-AtlasEvent -Process $process -ExpectedEvent $expected -ExpectedName $name
                Write-Event -Path $eventsPath -Value $event
                if ($expected -eq 'create') { $workers.Add([pscustomobject]@{ name = $name; pid = [int]$event.worker_pid }) }
            }
        }
        $remaining = $HoldSeconds
        while ($true) {
            $process.Refresh()
            $samples.Add([pscustomobject]@{ at_utc = [DateTimeOffset]::UtcNow.ToString('o'); plateau_vm_count = $Count; role = 'supervisor'; pid = $process.Id; private_bytes = $process.PrivateMemorySize64; handles = $process.HandleCount })
            foreach ($worker in $workers) {
                $workerProcess = Get-Process -Id $worker.pid -ErrorAction Stop
                $workerProcess.Refresh()
                $samples.Add([pscustomobject]@{ at_utc = [DateTimeOffset]::UtcNow.ToString('o'); plateau_vm_count = $Count; role = 'worker'; vm = $worker.name; pid = $worker.pid; private_bytes = $workerProcess.PrivateMemorySize64; handles = $workerProcess.HandleCount })
            }
            if ($remaining -le 0) { break }
            $sleepNow = [math]::Min(45, $remaining)
            Start-Sleep -Seconds $sleepNow
            $remaining -= $sleepNow
        }
        foreach ($worker in $workers) {
            foreach ($command in @("stop $($worker.name)", "wait $($worker.name)", "delete $($worker.name)")) {
                $process.StandardInput.WriteLine($command)
                $process.StandardInput.Flush()
                $event = Read-AtlasEvent -Process $process -ExpectedEvent $command.Split(' ')[0] -ExpectedName $worker.name
                Write-Event -Path $eventsPath -Value $event
            }
            if (Test-WorkerAlive $worker.pid) { throw "Candidate worker $($worker.pid) remained after plateau cleanup" }
        }
        $process.StandardInput.WriteLine('quit')
        $process.StandardInput.Flush()
        Write-Event -Path $eventsPath -Value (Read-AtlasEvent -Process $process -ExpectedEvent 'quit' -ExpectedName '')
        if (-not $process.WaitForExit(30000) -or $process.ExitCode -ne 0) { throw "Resource plateau $Count exited unsuccessfully" }
        return @($samples)
    } finally {
        if ($null -ne $process) {
            if (-not $process.HasExited) { $process.Kill(); $null = $process.WaitForExit(5000) }
            if ($null -ne $stderr) { [System.Threading.Tasks.Task]::WaitAll(@($stderr)); [System.IO.File]::WriteAllText($stderrPath, $stderr.Result, [System.Text.UTF8Encoding]::new($false)) }
            $process.Dispose()
        }
    }
}

function Invoke-RecoveryDrills([string]$RunDirectory) {
    $recoveryScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'tests\recovery-drill.ps1'
    $fixtureDirectory = Join-Path $RunDirectory 'recovery-fixtures'
    $stdoutPath = Join-Path $RunDirectory 'recovery-drill.stdout.jsonl'
    $stderrPath = Join-Path $RunDirectory 'recovery-drill.stderr.txt'
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $output = & $pwsh -NoProfile -File $recoveryScript -Executable $resolvedExecutable -FixtureDirectory $fixtureDirectory 2> $stderrPath
    $exitCode = $LASTEXITCODE
    [System.IO.File]::WriteAllLines($stdoutPath, [string[]]$output, [System.Text.UTF8Encoding]::new($false))
    if ($exitCode -ne 0) { throw "Recovery drill exited $exitCode" }
    $records = @($output | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
    if ($records.Count -ne 2 -or @($records | Where-Object { $_.outcome -ne 'passed' }).Count -ne 0) {
        throw 'Recovery drill did not produce two passing records'
    }
    return $records
}

if ($executableSha256 -ne $expectedCandidateSha256) {
    throw "Executable hash $executableSha256 does not match frozen T6 candidate $expectedCandidateSha256"
}

$plan = [ordered]@{
    schema_version = 1
    executable = $resolvedExecutable
    executable_sha256 = $executableSha256
    duration_minutes = $DurationMinutes
    vm_counts = @(1, 2, 4, 8)
    workloads = @('smoke', 'memory', 'benchmark', 'console-burst')
    required_drills = @('fault-cancel', 'forced-worker-death', 'forced-supervisor-death', 'host-restart')
    evidence_status = if ($PlanOnly) { 'planned' } else { 'not-started' }
}

if (Test-Path -LiteralPath $EvidenceDirectory) {
    throw "Evidence directory already exists: $EvidenceDirectory"
}

if ($PlanOnly) {
    $plan | ConvertTo-Json -Depth 4 -Compress
    return
}

New-Item -ItemType Directory -Path $EvidenceDirectory -ErrorAction Stop | Out-Null
$plan.evidence_status = 'incomplete'
$plan.run_id = [guid]::NewGuid().ToString('N')
$plan.started_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
Write-JsonFile -Path (Join-Path $EvidenceDirectory 'plan.json') -Value $plan
$eventsPath = Join-Path $EvidenceDirectory 'events.jsonl'
$resourcesPath = Join-Path $EvidenceDirectory 'resource-samples.jsonl'
$started = [DateTimeOffset]::UtcNow
$deadline = $started.AddMinutes($DurationMinutes)
$cycle = 0
$batches = 0
$faultCancel = @()
$recoveryDrills = @()
try {
    do {
        $cycle++
        foreach ($count in @(1, 2, 4, 8)) {
            $batch = Invoke-LifecycleBatch -Count $count -Cycle $cycle -RunId $plan.run_id -RunDirectory $EvidenceDirectory
            Write-Event -Path $eventsPath -Value $batch
            $batches++
        }
        foreach ($count in @(1, 2, 4, 8)) {
            $samples = @(Invoke-ResourcePlateau -Count $count -RunId $plan.run_id -RunDirectory $EvidenceDirectory -HoldSeconds $PlateauSeconds)
            foreach ($sample in $samples) { Write-Event -Path $resourcesPath -Value $sample }
        }
    } while ([DateTimeOffset]::UtcNow -lt $deadline -and (-not $PSBoundParameters.ContainsKey('MaximumCycles') -or $cycle -lt $MaximumCycles))
    $faultCancel = @(Invoke-FaultCancelDrills -RunId $plan.run_id -RunDirectory $EvidenceDirectory)
    foreach ($drill in $faultCancel) { Write-Event -Path $eventsPath -Value $drill }
    $recoveryDrills = @(Invoke-RecoveryDrills -RunDirectory $EvidenceDirectory)
    foreach ($drill in $recoveryDrills) { Write-Event -Path $eventsPath -Value $drill }
    $missing = @('host-restart', 'per-minute-resource-samples')
    $status = if ($PSBoundParameters.ContainsKey('MaximumCycles')) { 'partial' } else { 'incomplete' }
    Write-JsonFile -Path (Join-Path $EvidenceDirectory 'result.json') -Value ([ordered]@{
        schema_version = 1
        run_id = $plan.run_id
        status = $status
        executable_sha256 = $executableSha256
        started_at_utc = $started.ToString('o')
        completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        lifecycle_batches_completed = $batches
        fault_cancel_drills_completed = $faultCancel.Count
        recovery_drills_completed = $recoveryDrills.Count
        resource_samples_collected = @(Get-Content -LiteralPath $resourcesPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
        missing_required_evidence = $missing
    })
    $analyzerScript = Join-Path $PSScriptRoot 'analyze-soak.ps1'
    if (Test-Path -LiteralPath $analyzerScript) {
        & $analyzerScript -EvidenceDirectory $EvidenceDirectory -AllowPartial | Out-Null
    }
} catch {
    $err = $_.Exception.Message
    Write-Event -Path $eventsPath -Value ([ordered]@{ event = 'harness_failure'; at_utc = [DateTimeOffset]::UtcNow.ToString('o'); message = $err })
    $collectedSamples = if (Test-Path -LiteralPath $resourcesPath) {
        @(Get-Content -LiteralPath $resourcesPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count
    } else { 0 }
    Write-JsonFile -Path (Join-Path $EvidenceDirectory 'result.json') -Value ([ordered]@{
        schema_version = 1
        run_id = $plan.run_id
        status = 'failed'
        error_message = $err
        executable_sha256 = $executableSha256
        started_at_utc = $started.ToString('o')
        completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        lifecycle_batches_completed = $batches
        fault_cancel_drills_completed = if ($null -ne $faultCancel) { $faultCancel.Count } else { 0 }
        recovery_drills_completed = if ($null -ne $recoveryDrills) { $recoveryDrills.Count } else { 0 }
        resource_samples_collected = $collectedSamples
        missing_required_evidence = @('host-restart', 'per-minute-resource-samples', 'uninterrupted-execution')
    })
    $analyzerScript = Join-Path $PSScriptRoot 'analyze-soak.ps1'
    if (Test-Path -LiteralPath $analyzerScript) {
        & $analyzerScript -EvidenceDirectory $EvidenceDirectory -AllowPartial | Out-Null
    }
    throw
}
