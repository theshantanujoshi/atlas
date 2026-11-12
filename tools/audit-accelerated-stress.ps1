[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Executable,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedSha256,
    [ValidateRange(1, 500)][int]$LifecycleBatches = 12,
    [ValidateRange(1, 50)][int]$FaultCycles = 3,
    [ValidateRange(1, 50)][int]$SupervisorKillCycles = 5,
    [ValidateRange(1, 100)][int]$ReuseCycles = 10,
    [ValidateRange(1, 50)][int]$ResourceRounds = 10,
    [ValidateRange(1, 16)][int]$ResourceVmCount = 8,
    [switch]$PlanOnly
)

# Accelerated lifecycle/fault stress for a release audit.
#
# This harness is NOT a soak. It proves many short, complete lifecycles,
# repeated fault injection and recovery, and bounded resource behaviour. It
# cannot substitute for the release contract's 24-hour soak gate, and the
# summary it writes says so explicitly.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$resolvedExecutable = (Resolve-Path -LiteralPath $Executable).Path
$executableDirectory = Split-Path -Parent $resolvedExecutable
$workerExecutable = Join-Path $executableDirectory 'hybrid_vmm.exe'
$executableSha256 = (Get-FileHash -LiteralPath $resolvedExecutable -Algorithm SHA256).Hash.ToLowerInvariant()
if ($ExpectedSha256 -and $executableSha256 -ne $ExpectedSha256.ToLowerInvariant()) {
    throw "Executable hash $executableSha256 does not match the expected candidate $ExpectedSha256"
}
$EvidenceDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($EvidenceDirectory)
$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$repositoryRoot = Split-Path -Parent $PSScriptRoot

$eventsPath = Join-Path $EvidenceDirectory 'audit-events.jsonl'
$resourcePath = Join-Path $EvidenceDirectory 'audit-resources.jsonl'
$iterationPath = Join-Path $EvidenceDirectory 'audit-iterations.jsonl'

$script:counters = @{
    iterations = 0
    passed = 0
    failed = 0
    unexpected_terminations = 0
    cleanup_failures = 0
    orphaned_workers = 0
}

function Write-JsonFile([string]$Path, $Value) {
    [System.IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
}

function Write-Event([string]$Path, $Value) {
    [System.IO.File]::AppendAllText($Path, (($Value | ConvertTo-Json -Depth 10 -Compress) + [Environment]::NewLine),
        [System.Text.UTF8Encoding]::new($false))
}

function Get-AtlasProcesses {
    $found = @()
    foreach ($process in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like '*hybrid_vmm.exe' })) {
        $found += [pscustomobject]@{ pid = $process.Id; path = $process.Path; start_time_utc = $process.StartTime.ToUniversalTime().ToString('o') }
        $process.Dispose()
    }
    return $found
}

function Get-TempArtifacts {
    $pattern = Join-Path ([System.IO.Path]::GetTempPath()) 'atlas-*'
    return @(Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
}

function Get-ProcessSample([System.Diagnostics.Process]$Process, [string]$Role) {
    $Process.Refresh()
    return [pscustomobject]@{
        at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        role = $Role
        pid = $Process.Id
        handles = $Process.HandleCount
        private_bytes = $Process.PrivateMemorySize64
        working_set = $Process.WorkingSet64
        threads = $Process.Threads.Count
        atlas_process_count = @(Get-AtlasProcesses).Count
        temp_artifact_count = @(Get-TempArtifacts).Count
    }
}

function Test-PidAlive([int]$ProcessId) {
    if ($ProcessId -le 0) { return $false }
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $false }
    try { return ($process.Path -and $process.Path -like '*hybrid_vmm.exe') }
    finally { $process.Dispose() }
}

function Invoke-AtlasScript([string]$Label, [string[]]$Commands) {
    $scriptPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-audit-$Label-" + [guid]::NewGuid().ToString('N') + '.txt')
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $resolvedExecutable
    $start.WorkingDirectory = $executableDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = $null
    try {
        [System.IO.File]::WriteAllLines($scriptPath, $Commands, [System.Text.Encoding]::ASCII)
        $start.Arguments = '--script "' + $scriptPath + '"'
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $start
        if (-not $process.Start()) { throw "Could not start the candidate for $Label" }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(180000)) { $process.Kill(); throw "Candidate timed out during $Label" }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        $events = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
        return [pscustomobject]@{ exit_code = $process.ExitCode; events = $events; stdout = $stdout.Result; stderr = $stderr.Result }
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-Child([string]$Label, [string]$File, [string[]]$Arguments, [int]$TimeoutMs = 300000) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $File
    $start.WorkingDirectory = $executableDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if (-not $process.Start()) { throw "Could not start $Label" }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMs)) {
            $process.Kill(); $null = $process.WaitForExit(10000)
            throw "$Label timed out after $TimeoutMs ms"
        }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        return [pscustomobject]@{
            label = $Label; exit_code = $process.ExitCode; duration_ms = $watch.ElapsedMilliseconds
            stdout = $stdout.Result; stderr = $stderr.Result
        }
    } finally {
        $process.Dispose()
    }
}

function Start-InteractiveSupervisor([string]$Label) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $resolvedExecutable
    $start.WorkingDirectory = $executableDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    if (-not $process.Start()) { throw "Could not start the interactive supervisor for $Label" }
    return $process
}

function Read-SupervisorEvent([System.Diagnostics.Process]$Process, [string]$ExpectedEvent, [string]$ExpectedName) {
    while ($true) {
        $lineTask = $Process.StandardOutput.ReadLineAsync()
        if (-not $lineTask.Wait(30000)) { throw "Timed out waiting for the $ExpectedEvent event" }
        if ($null -eq $lineTask.Result) { throw 'The supervisor exited while waiting for an event' }
        $event = $lineTask.Result | ConvertFrom-Json
        if ($event.event -eq 'error' -or $event.event -eq 'fatal') { throw "The supervisor reported: $($event.message)" }
        if ($event.event -eq $ExpectedEvent -and ([string]::IsNullOrEmpty($ExpectedName) -or $event.name -eq $ExpectedName)) {
            return $event
        }
    }
}

function Send-SupervisorCommand([System.Diagnostics.Process]$Process, [string]$Command, [string]$ExpectedEvent, [string]$ExpectedName) {
    $Process.StandardInput.WriteLine($Command)
    $Process.StandardInput.Flush()
    return Read-SupervisorEvent -Process $Process -ExpectedEvent $ExpectedEvent -ExpectedName $ExpectedName
}

function Add-Iteration([string]$Phase, [string]$Label, [bool]$Passed, [int]$DurationMs, [string]$Detail, $Extra) {
    $script:counters.iterations++
    if ($Passed) { $script:counters.passed++ } else { $script:counters.failed++ }
    $record = [ordered]@{
        phase = $Phase; label = $Label; passed = $Passed; duration_ms = $DurationMs
        at_utc = [DateTimeOffset]::UtcNow.ToString('o'); detail = $Detail
    }
    if ($null -ne $Extra) { foreach ($property in $Extra.PSObject.Properties) { $record[$property.Name] = $property.Value } }
    Write-Event -Path $iterationPath -Value $record
}

$plan = [ordered]@{
    schema_version = 1
    tool = 'audit-accelerated-stress'
    executable = $resolvedExecutable
    executable_sha256 = $executableSha256
    lifecycle_batches = $LifecycleBatches
    fault_cycles = $FaultCycles
    supervisor_kill_cycles = $SupervisorKillCycles
    reuse_cycles = $ReuseCycles
    resource_rounds = $ResourceRounds
    resource_vm_count = $ResourceVmCount
    is_soak = $false
    evidence_status = if ($PlanOnly) { 'planned' } else { 'not-started' }
}
if ($PlanOnly) { $plan | ConvertTo-Json -Depth 4 -Compress; return }
if (Test-Path -LiteralPath $EvidenceDirectory) { throw "Evidence directory already exists: $EvidenceDirectory" }
New-Item -ItemType Directory -Path $EvidenceDirectory -ErrorAction Stop | Out-Null
$plan.evidence_status = 'in-progress'
$plan.run_id = [guid]::NewGuid().ToString('N')
$plan.started_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
Write-JsonFile -Path (Join-Path $EvidenceDirectory 'plan.json') -Value $plan

$startedAt = [DateTimeOffset]::UtcNow
$phaseResults = @()
$failures = [System.Collections.Generic.List[string]]::new()

try {
    # ---------------------------------------------------------------- baseline
    $baselineProcesses = @(Get-AtlasProcesses)
    $baselineArtifacts = @(Get-TempArtifacts)
    Write-Event -Path $eventsPath -Value ([ordered]@{
        phase = 'baseline'; at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        atlas_process_count = $baselineProcesses.Count; temp_artifact_count = $baselineArtifacts.Count
        temp_artifacts = @($baselineArtifacts)
    })
    if ($baselineProcesses.Count -ne 0) { throw "Baseline found $($baselineProcesses.Count) Atlas processes" }

    # ------------------------------------------------------- lifecycle batches
    $payloads = @('smoke', 'memory', 'benchmark', 'console-burst')
    $batchIndex = 0
    foreach ($count in @(1, 2, 4, 8)) {
        foreach ($batch in 1..$LifecycleBatches) {
            $batchIndex++
            $runId = $plan.run_id.Substring(0, 8)
            $commands = [System.Collections.Generic.List[string]]::new()
            $names = [System.Collections.Generic.List[string]]::new()
            for ($index = 0; $index -lt $count; $index++) {
                $name = 'b{0}v{1}i{2}x{3}' -f $runId, $count, $batch, $index
                $payload = $payloads[($index + $batch) % $payloads.Count]
                $names.Add($name)
                $commands.Add("create $name $payload 1024 60000")
                $commands.Add("configure $name")
                $commands.Add("start $name")
            }
            foreach ($name in $names) { $commands.Add("wait $name") }
            foreach ($name in $names) { $commands.Add("delete $name") }
            $commands.Add('quit')
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-AtlasScript -Label "batch-$count-$batch" -Commands $commands.ToArray()
            $watch.Stop()
            $waits = @($result.events | Where-Object { $_.event -eq 'wait' })
            $detail = "batch $batch with $count VMs exited $($result.exit_code)"
            $passed = $result.exit_code -eq 0 -and $waits.Count -eq $count
            foreach ($wait in $waits) {
                if ($wait.state -ne 'stopped' -or $wait.outcome -ne 'halted' -or $wait.failure_stage -ne 'none' -or
                    -not [string]::IsNullOrEmpty($wait.diagnostic)) {
                    $passed = $false
                    $detail = "VM $($wait.name) ended $($wait.state)/$($wait.outcome)/$($wait.failure_stage): $($wait.diagnostic)"
                }
            }
            $orphans = @()
            foreach ($event in @($result.events | Where-Object { $_.event -eq 'create' })) {
                if (Test-PidAlive ([int]$event.worker_pid)) { $orphans += [int]$event.worker_pid }
            }
            if ($orphans.Count -ne 0) {
                $passed = $false
                $script:counters.cleanup_failures++
                $script:counters.orphaned_workers += $orphans.Count
                $detail = "Workers remained after cleanup: $($orphans -join ',')"
            }
            if (-not $passed) {
                $script:counters.unexpected_terminations++
                $failures.Add($detail)
                $failurePath = Join-Path $EvidenceDirectory "failed-batch-$count-$batch"
                [System.IO.File]::WriteAllText("$failurePath.stdout.txt", $result.stdout, [System.Text.UTF8Encoding]::new($false))
                [System.IO.File]::WriteAllText("$failurePath.stderr.txt", $result.stderr, [System.Text.UTF8Encoding]::new($false))
                $detail = $detail + " (evidence: $failurePath.stdout.txt)"
            }
            Add-Iteration -Phase 'lifecycle' -Label "batch-$count-$batch" -Passed $passed -DurationMs $watch.ElapsedMilliseconds `
                -Detail $detail -Extra ([pscustomobject]@{ vm_count = $count; exit_code = $result.exit_code })
        }
    }
    $phaseResults += [pscustomobject]@{ phase = 'lifecycle'; iterations = $batchIndex }

    # ------------------------------------------------- repeated guest reuse
    foreach ($cycle in 1..$ReuseCycles) {
        $runId = $plan.run_id.Substring(0, 8)
        $name = 'reuse{0}' -f $runId
        $commands = [System.Collections.Generic.List[string]]::new()
        $commands.Add("create $name memory 1024 60000")
        $commands.Add("configure $name")
        for ($index = 0; $index -lt 5; $index++) { $commands.Add("start $name"); $commands.Add("wait $name") }
        $commands.Add("delete $name")
        $commands.Add('quit')
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-AtlasScript -Label "reuse-$cycle" -Commands $commands.ToArray()
        $watch.Stop()
        $waits = @($result.events | Where-Object { $_.event -eq 'wait' })
        $passed = $result.exit_code -eq 0 -and $waits.Count -eq 5
        foreach ($wait in $waits) {
            if ($wait.state -ne 'stopped' -or $wait.outcome -ne 'halted' -or $wait.failure_stage -ne 'none') {
                $passed = $false
            }
        }
        $detail = "reuse cycle $cycle exited $($result.exit_code) with $($waits.Count) runs"
        if (-not $passed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'reuse' -Label "reuse-$cycle" -Passed $passed -DurationMs $watch.ElapsedMilliseconds -Detail $detail
    }

    # -------------------------------------------------------- fault drills
    foreach ($cycle in 1..$FaultCycles) {
        $runId = $plan.run_id.Substring(0, 8)
        $deadlineName = 'fd{0}' -f $runId
        $deadline = Invoke-AtlasScript -Label "deadline-$cycle" -Commands @(
            "create $deadlineName loop 1024 20", "configure $deadlineName", "start $deadlineName",
            "wait $deadlineName", "delete $deadlineName", 'quit')
        $deadlineWait = @($deadline.events | Where-Object { $_.event -eq 'wait' })
        $deadlinePassed = $deadline.exit_code -eq 1 -and $deadlineWait.Count -eq 1 -and
            $deadlineWait[0].state -eq 'failed' -and $deadlineWait[0].failure_stage -eq 'run' -and
            $deadlineWait[0].diagnostic -like 'Execution deadline exceeded*'
        $detail = "deadline drill $cycle exited $($deadline.exit_code)"
        if (-not $deadlinePassed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'fault' -Label "deadline-$cycle" -Passed $deadlinePassed -DurationMs 0 -Detail $detail

        $cancelName = 'fc{0}' -f $runId
        $cancel = Invoke-AtlasScript -Label "cancel-$cycle" -Commands @(
            "create $cancelName loop 1024 60000", "configure $cancelName", "start $cancelName",
            "stop $cancelName", "wait $cancelName", "delete $cancelName", 'quit')
        $cancelWait = @($cancel.events | Where-Object { $_.event -eq 'wait' })
        $cancelPassed = $cancel.exit_code -eq 0 -and $cancelWait.Count -eq 1 -and
            $cancelWait[0].state -eq 'stopped' -and $cancelWait[0].outcome -eq 'canceled'
        $detail = "cancel drill $cycle exited $($cancel.exit_code)"
        if (-not $cancelPassed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'fault' -Label "cancel-$cycle" -Passed $cancelPassed -DurationMs 0 -Detail $detail

        $supervisorDeath = Invoke-Child -Label "supervisor-death-$cycle" -File $pwsh -Arguments @(
            '-NoProfile', '-File', (Join-Path $repositoryRoot 'tests\supervisor-death.ps1'), '-Executable', $resolvedExecutable)
        $supervisorPassed = $supervisorDeath.exit_code -eq 0
        $detail = "supervisor death drill $cycle exited $($supervisorDeath.exit_code)"
        if (-not $supervisorPassed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'fault' -Label "supervisor-death-$cycle" -Passed $supervisorPassed `
            -DurationMs $supervisorDeath.duration_ms -Detail $detail

        $recovery = Invoke-Child -Label "recovery-drill-$cycle" -File $pwsh -Arguments @(
            '-NoProfile', '-File', (Join-Path $repositoryRoot 'tests\recovery-drill.ps1'),
            '-Executable', $resolvedExecutable,
            '-FixtureDirectory', (Join-Path $EvidenceDirectory "recovery-fixtures-$cycle"))
        $recoveryRecords = @($recovery.stdout -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
        $recoveryPassed = $recovery.exit_code -eq 0 -and $recoveryRecords.Count -eq 2 -and
            @($recoveryRecords | Where-Object { $_.outcome -ne 'passed' }).Count -eq 0
        $detail = "recovery drill $cycle exited $($recovery.exit_code)"
        if (-not $recoveryPassed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'fault' -Label "recovery-drill-$cycle" -Passed $recoveryPassed `
            -DurationMs $recovery.duration_ms -Detail $detail
    }

    # ------------------------------------------- fault injection test binaries
    $binaryScenarios = @(
        @{ label = 'worker-faults'; file = 'worker_tests.exe'; arguments = @('faults') },
        @{ label = 'worker-terminal-replies'; file = 'worker_tests.exe'; arguments = @('terminal-replies') },
        @{ label = 'worker-recovery-timeout'; file = 'worker_tests.exe'; arguments = @('recovery-timeout') },
        @{ label = 'worker-launch'; file = 'worker_launch_tests.exe'; arguments = @() },
        @{ label = 'whp-setup'; file = 'hardware_tests.exe'; arguments = @('setup') },
        @{ label = 'whp-smoke'; file = 'hardware_tests.exe'; arguments = @('smoke') },
        @{ label = 'whp-io'; file = 'hardware_tests.exe'; arguments = @('io') },
        @{ label = 'whp-lifecycle'; file = 'hardware_tests.exe'; arguments = @('lifecycle') },
        @{ label = 'whp-isolation'; file = 'hardware_tests.exe'; arguments = @('isolation') },
        @{ label = 'wire-fuzz'; file = 'wire_fuzz.exe'; arguments = @() }
    )
    foreach ($cycle in 1..$FaultCycles) {
        foreach ($scenario in $binaryScenarios) {
            $path = Join-Path $executableDirectory $scenario.file
            $result = Invoke-Child -Label "$($scenario.label)-$cycle" -File $path -Arguments $scenario.arguments
            $passed = $result.exit_code -eq 0
            $detail = "$($scenario.label) cycle $cycle exited $($result.exit_code)"
            if (-not $passed) {
                $script:counters.unexpected_terminations++
                $failures.Add("$detail :: $($result.stdout) $($result.stderr)")
            }
            Add-Iteration -Phase 'injection' -Label "$($scenario.label)-$cycle" -Passed $passed `
                -DurationMs $result.duration_ms -Detail $detail
        }
    }

    # --------------------------------------- supervisor resource series
    $supervisor = Start-InteractiveSupervisor -Label 'resource-series'
    $supervisorSamples = @()
    try {
        Write-Event -Path $resourcePath -Value (Get-ProcessSample -Process $supervisor -Role 'supervisor-baseline')
        $vmNames = @()
        for ($index = 0; $index -lt $ResourceVmCount; $index++) {
            $name = 'r{0}v{1}' -f $plan.run_id.Substring(0, 8), $index
            $event = Send-SupervisorCommand -Process $supervisor -Command "create $name loop 1024 60000" -ExpectedEvent 'create' -ExpectedName $name
            $vmNames += [pscustomobject]@{ name = $name; pid = [int]$event.worker_pid }
        }
        $roundDurations = @()
        foreach ($round in 1..$ResourceRounds) {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            foreach ($vm in $vmNames) {
                $null = Send-SupervisorCommand -Process $supervisor -Command "configure $($vm.name)" -ExpectedEvent 'configure' -ExpectedName $vm.name
                $null = Send-SupervisorCommand -Process $supervisor -Command "start $($vm.name)" -ExpectedEvent 'start' -ExpectedName $vm.name
                # The guest loops forever, so the host stop must come before the
                # wait; waiting first would block for the whole deadline.
                $null = Send-SupervisorCommand -Process $supervisor -Command "stop $($vm.name)" -ExpectedEvent 'stop' -ExpectedName $vm.name
                $wait = Send-SupervisorCommand -Process $supervisor -Command "wait $($vm.name)" -ExpectedEvent 'wait' -ExpectedName $vm.name
                if ($wait.state -ne 'stopped' -or $wait.outcome -ne 'canceled') {
                    throw "Resource VM $($vm.name) ended $($wait.state)/$($wait.outcome) in round $round"
                }
            }
            $watch.Stop()
            $roundDurations += $watch.ElapsedMilliseconds
            Write-Event -Path $resourcePath -Value (Get-ProcessSample -Process $supervisor -Role 'supervisor-round')
        }
        foreach ($vm in $vmNames) {
            $null = Send-SupervisorCommand -Process $supervisor -Command "delete $($vm.name)" -ExpectedEvent 'delete' -ExpectedName $vm.name
            if (Test-PidAlive $vm.pid) {
                $script:counters.orphaned_workers++
                $script:counters.cleanup_failures++
                $failures.Add("Resource worker $($vm.pid) remained after deletion")
            }
        }
        $null = Send-SupervisorCommand -Process $supervisor -Command 'quit' -ExpectedEvent 'quit' -ExpectedName ''
        if (-not $supervisor.WaitForExit(30000) -or $supervisor.ExitCode -ne 0) { throw 'The resource supervisor exited unsuccessfully' }
        $supervisorSamples = @(Get-Content -LiteralPath $resourcePath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            ForEach-Object { $_ | ConvertFrom-Json })
        $roundSamples = @($supervisorSamples | Where-Object { $_.role -eq 'supervisor-round' })
        $firstRound = $roundSamples | Select-Object -First 1
        $lastRound = $roundSamples | Select-Object -Last 1
        $handleGrowth = [int64]$lastRound.handles - [int64]$firstRound.handles
        $privateGrowth = [int64]$lastRound.private_bytes - [int64]$firstRound.private_bytes
        $passed = $handleGrowth -le 8 -and $privateGrowth -le (8 * 1024 * 1024)
        $detail = "resource rounds handles $($firstRound.handles)->$($lastRound.handles) private $($firstRound.private_bytes)->$($lastRound.private_bytes)"
        if (-not $passed) { $script:counters.cleanup_failures++; $failures.Add($detail) }
        Add-Iteration -Phase 'resource-series' -Label 'supervisor-rounds' -Passed $passed -DurationMs 0 -Detail $detail `
            -Extra ([pscustomobject]@{ handle_growth = $handleGrowth; private_growth = $privateGrowth; round_durations_ms = $roundDurations })
    } finally {
        if (-not $supervisor.HasExited) { $supervisor.Kill(); $null = $supervisor.WaitForExit(10000) }
        $supervisor.Dispose()
    }

    # --------------------------------------------------- supervisor death
    foreach ($cycle in 1..$SupervisorKillCycles) {
        $victim = Start-InteractiveSupervisor -Label "kill-$cycle"
        $workerPid = 0
        try {
            $event = Send-SupervisorCommand -Process $victim -Command "create k$cycle loop 1024 60000" -ExpectedEvent 'create' -ExpectedName "k$cycle"
            $workerPid = [int]$event.worker_pid
            $null = Send-SupervisorCommand -Process $victim -Command "configure k$cycle" -ExpectedEvent 'configure' -ExpectedName "k$cycle"
            $null = Send-SupervisorCommand -Process $victim -Command "start k$cycle" -ExpectedEvent 'start' -ExpectedName "k$cycle"
            $victim.Kill()
            $null = $victim.WaitForExit(10000)
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $orphan = $true
            while ($watch.ElapsedMilliseconds -lt 10000 -and $orphan) {
                $orphan = Test-PidAlive $workerPid
                if ($orphan) { Start-Sleep -Milliseconds 50 }
            }
            $passed = -not $orphan
            $detail = "supervisor kill $cycle left worker $workerPid alive: $orphan"
            if (-not $passed) {
                $script:counters.orphaned_workers++
                $script:counters.cleanup_failures++
                $failures.Add($detail)
            }
            Add-Iteration -Phase 'supervisor-death' -Label "kill-$cycle" -Passed $passed -DurationMs $watch.ElapsedMilliseconds -Detail $detail
        } finally {
            if (-not $victim.HasExited) { $victim.Kill(); $null = $victim.WaitForExit(10000) }
            $victim.Dispose()
        }
        # A fresh supervisor must still execute a supported guest afterwards.
        $recoveryName = 'r{0}' -f $plan.run_id.Substring(0, 8)
        $recoveryRun = Invoke-AtlasScript -Label "post-kill-$cycle" -Commands @(
            "create $recoveryName smoke 1024 60000", "configure $recoveryName", "start $recoveryName",
            "wait $recoveryName", "delete $recoveryName", 'quit')
        $recoveryWaits = @($recoveryRun.events | Where-Object { $_.event -eq 'wait' })
        $recoveryPassed = $recoveryRun.exit_code -eq 0 -and $recoveryWaits.Count -eq 1 -and
            $recoveryWaits[0].state -eq 'stopped' -and $recoveryWaits[0].outcome -eq 'halted' -and
            $recoveryWaits[0].rax -eq 42
        $detail = "post-kill recovery $cycle exited $($recoveryRun.exit_code)"
        if (-not $recoveryPassed) { $script:counters.unexpected_terminations++; $failures.Add($detail) }
        Add-Iteration -Phase 'supervisor-death' -Label "post-kill-recovery-$cycle" -Passed $recoveryPassed -DurationMs 0 -Detail $detail
    }

    # -------------------------------------------------------------- final
    $finalProcesses = @(Get-AtlasProcesses)
    $finalArtifacts = @(Get-TempArtifacts)
    $newArtifacts = @($finalArtifacts | Where-Object { $baselineArtifacts -notcontains $_ })
    Write-Event -Path $eventsPath -Value ([ordered]@{
        phase = 'final'; at_utc = [DateTimeOffset]::UtcNow.ToString('o')
        atlas_process_count = $finalProcesses.Count; temp_artifact_count = $finalArtifacts.Count
        new_temp_artifacts = @($newArtifacts)
    })
    if ($finalProcesses.Count -ne 0) {
        $script:counters.orphaned_workers += $finalProcesses.Count
        $script:counters.cleanup_failures++
        $failures.Add("Final state left $($finalProcesses.Count) Atlas processes")
    }
    if ($newArtifacts.Count -ne 0) {
        $script:counters.cleanup_failures++
        $failures.Add("The run left $($newArtifacts.Count) new atlas-* temporary artifacts")
    }
    $phaseResults += [pscustomobject]@{ phase = 'final'; iterations = 1 }
}
catch {
    $script:counters.failed++
    $failures.Add("Harness failure: $($_.Exception.Message)")
    Write-Event -Path $eventsPath -Value ([ordered]@{ phase = 'harness_failure'; at_utc = [DateTimeOffset]::UtcNow.ToString('o'); message = $_.Exception.Message })
}
finally {
    $completedAt = [DateTimeOffset]::UtcNow
    $resourceSamples = @(if (Test-Path -LiteralPath $resourcePath) {
        @(Get-Content -LiteralPath $resourcePath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
    } else { @() })
    $roundSamples = @($resourceSamples | Where-Object { $_.role -eq 'supervisor-round' })
    $firstRound = $roundSamples | Select-Object -First 1
    $lastRound = $roundSamples | Select-Object -Last 1
    $summary = [ordered]@{
        schema_version = 1
        tool = 'audit-accelerated-stress'
        run_id = $plan.run_id
        status = if ($script:counters.failed -eq 0 -and $failures.Count -eq 0) { 'passed' } else { 'failed' }
        executable = $resolvedExecutable
        executable_sha256 = $executableSha256
        started_at_utc = $startedAt.ToString('o')
        completed_at_utc = $completedAt.ToString('o')
        duration_seconds = [math]::Round(($completedAt - $startedAt).TotalSeconds, 3)
        duration_minutes = [math]::Round(($completedAt - $startedAt).TotalMinutes, 3)
        iterations = $script:counters.iterations
        iterations_passed = $script:counters.passed
        iterations_failed = $script:counters.failed
        unexpected_terminations = $script:counters.unexpected_terminations
        cleanup_failures = $script:counters.cleanup_failures
        orphaned_workers = $script:counters.orphaned_workers
        failures = @($failures)
        resource_samples = $resourceSamples.Count
        supervisor_handle_first_round = if ($null -ne $firstRound) { $firstRound.handles } else { $null }
        supervisor_handle_last_round = if ($null -ne $lastRound) { $lastRound.handles } else { $null }
        supervisor_private_first_round = if ($null -ne $firstRound) { $firstRound.private_bytes } else { $null }
        supervisor_private_last_round = if ($null -ne $lastRound) { $lastRound.private_bytes } else { $null }
        soak_24h_completed = $false
        soak_24h_statement = 'The formal 24-hour soak was not completed. Therefore the 24-hour soak gate is not independently demonstrated by this audit.'
    }
    Write-JsonFile -Path (Join-Path $EvidenceDirectory 'audit-summary.json') -Value $summary
    $plan.evidence_status = $summary.status
    $plan.completed_at_utc = $completedAt.ToString('o')
    Write-JsonFile -Path (Join-Path $EvidenceDirectory 'plan.json') -Value $plan
}

if ($script:counters.failed -ne 0 -or $failures.Count -ne 0) {
    Write-Error ("Accelerated stress failed: " + ($failures -join ' | '))
    exit 1
}
exit 0
