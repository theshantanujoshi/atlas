[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Executable,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [ValidateRange(1, 10080)][int]$DurationMinutes = 1440,
    [ValidateRange(1, 100000)][int]$MaximumCycles,
    [ValidateRange(0, 50)][int]$PlateauSeconds = 45,
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedCandidateSha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861',
    [switch]$PlanOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$expectedCandidateSha256 = $ExpectedCandidateSha256.ToLowerInvariant()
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
        # Keep the resource series going while a batch or drill runs.
        $timeout = [DateTimeOffset]::UtcNow.AddSeconds(120)
        while (-not $process.WaitForExit(5000)) {
            Write-ResourceSampleIfDue
            if ([DateTimeOffset]::UtcNow -ge $timeout) {
                $process.Kill()
                throw "Candidate timed out during $Label"
            }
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

# One supervisor and eight loop-VM workers live for the whole soak, so a leak in
# any of them accumulates where the first/last-hour comparison can see it. A
# plateau starts the first N VMs, holds, and stops them again; the processes
# persist. Samples of the supervisor and every worker are written at most
# $resourceSampleSeconds apart for the whole run, giving the per-minute series.
$resourceSampleSeconds = 30
$resourceVmCount = 8
$script:resourceSupervisor = $null

function Start-ResourceSupervisor([string]$RunId, [string]$RunDirectory, [string]$ResourcesPath) {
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
    if (-not $process.Start()) { throw 'Could not start the resource supervisor' }
    $state = [pscustomobject]@{
        Process = $process
        Stderr = $process.StandardError.ReadToEndAsync()
        EventsPath = Join-Path $RunDirectory 'resource-supervisor.events.jsonl'
        StderrPath = Join-Path $RunDirectory 'resource-supervisor.stderr.txt'
        ResourcesPath = $ResourcesPath
        Vms = [System.Collections.Generic.List[object]]::new()
        ActiveCount = 0
        LastSample = [DateTimeOffset]::MinValue
    }
    $script:resourceSupervisor = $state
    for ($index = 0; $index -lt $resourceVmCount; $index++) {
        $name = 'r{0}v{1}' -f $RunId.Substring(0, 8), $index
        $event = Send-ResourceCommand "create $name loop 1024 60000" 'create' $name
        $state.Vms.Add([pscustomobject]@{ name = $name; pid = [int]$event.worker_pid })
    }
    Write-ResourceSample
}

function Send-ResourceCommand([string]$Command, [string]$ExpectedEvent, [string]$ExpectedName) {
    $state = $script:resourceSupervisor
    $state.Process.StandardInput.WriteLine($Command)
    $state.Process.StandardInput.Flush()
    $event = Read-AtlasEvent -Process $state.Process -ExpectedEvent $ExpectedEvent -ExpectedName $ExpectedName
    Write-Event -Path $state.EventsPath -Value $event
    return $event
}

function Write-ResourceSample {
    $state = $script:resourceSupervisor
    if ($null -eq $state) { return }
    $at = [DateTimeOffset]::UtcNow
    $state.Process.Refresh()
    if ($state.Process.HasExited) { throw 'The resource supervisor exited during the soak' }
    Write-Event -Path $state.ResourcesPath -Value ([pscustomobject]@{
        at_utc = $at.ToString('o'); plateau_vm_count = $state.ActiveCount; role = 'supervisor'
        pid = $state.Process.Id; private_bytes = $state.Process.PrivateMemorySize64; handles = $state.Process.HandleCount
    })
    for ($index = 0; $index -lt $state.Vms.Count; $index++) {
        $vm = $state.Vms[$index]
        $worker = Get-Process -Id $vm.pid -ErrorAction Stop
        try {
            if (-not (Test-WorkerAlive $vm.pid)) { throw "Resource worker $($vm.pid) is no longer the candidate worker" }
            Write-Event -Path $state.ResourcesPath -Value ([pscustomobject]@{
                at_utc = $at.ToString('o'); plateau_vm_count = $state.ActiveCount; role = 'worker'
                vm = $vm.name; active = $index -lt $state.ActiveCount; pid = $vm.pid
                private_bytes = $worker.PrivateMemorySize64; handles = $worker.HandleCount
            })
        } finally { $worker.Dispose() }
    }
    $state.LastSample = $at
}

# Called between and during long operations so sampling never pauses for long.
function Write-ResourceSampleIfDue {
    $state = $script:resourceSupervisor
    if ($null -ne $state -and ([DateTimeOffset]::UtcNow - $state.LastSample).TotalSeconds -ge $resourceSampleSeconds) {
        Write-ResourceSample
    }
}

function Invoke-ResourcePlateau([int]$Count, [int]$HoldSeconds) {
    $state = $script:resourceSupervisor
    for ($index = 0; $index -lt $Count; $index++) {
        $name = $state.Vms[$index].name
        $null = Send-ResourceCommand "configure $name" 'configure' $name
        $null = Send-ResourceCommand "start $name" 'start' $name
    }
    $state.ActiveCount = $Count
    $holdEnd = [DateTimeOffset]::UtcNow.AddSeconds($HoldSeconds)
    while ($true) {
        Write-ResourceSample
        $remaining = ($holdEnd - [DateTimeOffset]::UtcNow).TotalSeconds
        if ($remaining -le 0) { break }
        Start-Sleep -Milliseconds ([int](1000 * [math]::Min($resourceSampleSeconds, $remaining)))
    }
    for ($index = 0; $index -lt $Count; $index++) {
        $vm = $state.Vms[$index]
        $null = Send-ResourceCommand "stop $($vm.name)" 'stop' $vm.name
        $wait = Send-ResourceCommand "wait $($vm.name)" 'wait' $vm.name
        if ($wait.state -ne 'stopped' -or [int]$wait.worker_pid -ne $vm.pid) {
            throw "Resource VM $($vm.name) ended $($wait.state) on worker $($wait.worker_pid), expected stopped on $($vm.pid)"
        }
    }
    $state.ActiveCount = 0
    Write-ResourceSample
}

function Stop-ResourceSupervisor {
    $state = $script:resourceSupervisor
    if ($null -eq $state) { return }
    Write-ResourceSample
    foreach ($vm in $state.Vms) {
        $null = Send-ResourceCommand "delete $($vm.name)" 'delete' $vm.name
        if (Test-WorkerAlive $vm.pid) { throw "Candidate worker $($vm.pid) remained after resource cleanup" }
    }
    $state.Process.StandardInput.WriteLine('quit')
    $state.Process.StandardInput.Flush()
    Write-Event -Path $state.EventsPath -Value (Read-AtlasEvent -Process $state.Process -ExpectedEvent 'quit' -ExpectedName '')
    if (-not $state.Process.WaitForExit(30000) -or $state.Process.ExitCode -ne 0) {
        throw 'The resource supervisor exited unsuccessfully'
    }
}

# Always runs: kills a supervisor left running by a failure (its kill-on-close
# jobs then end the workers) and preserves its stderr diagnostics.
function Close-ResourceSupervisor {
    $state = $script:resourceSupervisor
    if ($null -eq $state) { return }
    $script:resourceSupervisor = $null
    if (-not $state.Process.HasExited) { $state.Process.Kill(); $null = $state.Process.WaitForExit(5000) }
    [System.Threading.Tasks.Task]::WaitAll(@($state.Stderr))
    [System.IO.File]::WriteAllText($state.StderrPath, $state.Stderr.Result, [System.Text.UTF8Encoding]::new($false))
    $state.Process.Dispose()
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
    resource_sampling = [ordered]@{ supervisor = 'persistent'; workers = $resourceVmCount; max_interval_seconds = $resourceSampleSeconds }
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
    Start-ResourceSupervisor -RunId $plan.run_id -RunDirectory $EvidenceDirectory -ResourcesPath $resourcesPath
    do {
        $cycle++
        foreach ($count in @(1, 2, 4, 8)) {
            Write-ResourceSampleIfDue
            $batch = Invoke-LifecycleBatch -Count $count -Cycle $cycle -RunId $plan.run_id -RunDirectory $EvidenceDirectory
            Write-Event -Path $eventsPath -Value $batch
            $batches++
        }
        foreach ($count in @(1, 2, 4, 8)) { Invoke-ResourcePlateau -Count $count -HoldSeconds $PlateauSeconds }
    } while ([DateTimeOffset]::UtcNow -lt $deadline -and (-not $PSBoundParameters.ContainsKey('MaximumCycles') -or $cycle -lt $MaximumCycles))
    $faultCancel = @(Invoke-FaultCancelDrills -RunId $plan.run_id -RunDirectory $EvidenceDirectory)
    foreach ($drill in $faultCancel) { Write-Event -Path $eventsPath -Value $drill }
    Write-ResourceSampleIfDue
    $recoveryDrills = @(Invoke-RecoveryDrills -RunDirectory $EvidenceDirectory)
    foreach ($drill in $recoveryDrills) { Write-Event -Path $eventsPath -Value $drill }
    Stop-ResourceSupervisor
    $missing = @('host-restart')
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
        & $analyzerScript -EvidenceDirectory $EvidenceDirectory -ExpectedCandidateSha256 $expectedCandidateSha256 -AllowPartial | Out-Null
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
        & $analyzerScript -EvidenceDirectory $EvidenceDirectory -ExpectedCandidateSha256 $expectedCandidateSha256 -AllowPartial | Out-Null
    }
    throw
} finally {
    Close-ResourceSupervisor
}
