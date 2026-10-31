[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$OutputDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $Executable).Path
# Workers run hybrid_vmm.exe beside the supervisor (worker_transport.cpp).
# Windows reuses PIDs, so a live PID is an orphan only while it still runs it.
$workerExecutable = Join-Path (Split-Path -Parent $exe) 'hybrid_vmm.exe'
function Test-WorkerAlive([int]$ProcessId) {
    $candidate = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $candidate) { return $false }
    try {
        return [string]::Equals([string]$candidate.Path, $workerExecutable, [System.StringComparison]::OrdinalIgnoreCase)
    } finally { $candidate.Dispose() }
}
# Resolve against the PowerShell location; .NET would use the process directory.
$output = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw "Refusing to overwrite existing fuzz evidence: $output" }
$null = New-Item -ItemType Directory -Path $output -Force
# Each negative guest must fail with its own backend diagnosis. Any other run
# failure, such as "Execution deadline exceeded", means the exit was not handled.
$ioRejected = 'Unsupported guest port I/O'
$memoryRejected = 'Guest memory access outside permitted GPA mappings'
$expectedDiagnostics = [ordered]@{
    'io-input' = $ioRejected; 'io-width' = $ioRejected; 'io-port' = $ioRejected
    'io-string' = $ioRejected; 'io-rep' = $ioRejected
    'io-quota' = 'Guest output or exit quota exceeded'
    'wrong-result' = 'Guest halted with an unexpected result or output'
    'write-code' = $memoryRejected; 'execute-data' = $memoryRejected
    'unmapped-read' = $memoryRejected; 'unmapped-write' = $memoryRejected
}
$cases = @($expectedDiagnostics.Keys)
$sizes = @(64, 1024, 16384)
$results = [System.Collections.Generic.List[object]]::new()
$failures = [System.Collections.Generic.List[string]]::new()
$started = [DateTimeOffset]::UtcNow.ToString('o')
foreach ($payload in $cases) {
    foreach ($ram in $sizes) {
        $id = "$payload-$ram"
        $scriptPath = Join-Path $output "$id.commands.txt"
        $stdoutPath = Join-Path $output "$id.stdout.jsonl"
        $stderrPath = Join-Path $output "$id.stderr.jsonl"
        Set-Content -LiteralPath $scriptPath -Encoding ascii -Value @(
            "create fuzz $payload $ram 2000", 'configure fuzz', 'start fuzz',
            'wait fuzz', 'delete fuzz', 'quit'
        )
        $start = [System.Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $exe
        $start.ArgumentList.Add('--script')
        $start.ArgumentList.Add($scriptPath)
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $start
        $caseStarted = [DateTimeOffset]::UtcNow.ToString('o')
        try {
            if (-not $process.Start()) { throw "Could not start $id" }
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            $timedOut = -not $process.WaitForExit(15000)
            if ($timedOut) { $process.Kill($true); $null = $process.WaitForExit(5000) }
            [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask))
            Set-Content -LiteralPath $stdoutPath -Encoding utf8 -Value $stdoutTask.Result
            Set-Content -LiteralPath $stderrPath -Encoding utf8 -Value $stderrTask.Result
            $events = @($stdoutTask.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
            $create = @($events | Where-Object { $_.event -eq 'create' })
            $wait = @($events | Where-Object { $_.event -eq 'wait' })
            $delete = @($events | Where-Object { $_.event -eq 'delete' })
            $quit = @($events | Where-Object { $_.event -eq 'quit' })
            $orphan = $false
            if ($create.Count -eq 1 -and $create[0].worker_pid -gt 0) {
                $orphan = Test-WorkerAlive $create[0].worker_pid
            }
            $passed = -not $timedOut -and $process.ExitCode -eq 1 -and
                $create.Count -eq 1 -and $wait.Count -eq 1 -and $delete.Count -eq 1 -and $quit.Count -eq 1 -and
                $wait[0].state -eq 'failed' -and $wait[0].failure_stage -eq 'run' -and
                $wait[0].diagnostic -ceq $expectedDiagnostics[$payload] -and -not $orphan
            if ($payload -eq 'io-quota' -and $wait.Count -eq 1) {
                $passed = $passed -and $wait[0].output_hex.Length -eq 131072
            }
            if (-not $passed) { $failures.Add($id) }
            $results.Add([ordered]@{
                id = $id; payload = $payload; ram_kib = $ram; started_at_utc = $caseStarted
                completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o'); timed_out = $timedOut
                exit_code = $process.ExitCode; worker_pid = if ($create.Count -eq 1) { $create[0].worker_pid } else { $null }
                orphan_observed = $orphan; outcome = if ($wait.Count -eq 1) { $wait[0].state } else { 'missing_wait' }
                failure_stage = if ($wait.Count -eq 1) { $wait[0].failure_stage } else { $null }
                diagnostic = if ($wait.Count -eq 1) { $wait[0].diagnostic } else { $null }
                passed = $passed
                stdout_sha256 = (Get-FileHash -LiteralPath $stdoutPath -Algorithm SHA256).Hash.ToLowerInvariant()
                stderr_sha256 = (Get-FileHash -LiteralPath $stderrPath -Algorithm SHA256).Hash.ToLowerInvariant()
            })
            Write-Output "$id passed=$passed exit=$($process.ExitCode) timeout=$timedOut orphan=$orphan"
        } finally {
            if ($process.Id -and -not $process.HasExited) { $process.Kill($true); $null = $process.WaitForExit(5000) }
            $process.Dispose()
        }
    }
}
$report = [ordered]@{
    campaign = 't7-negative-guest-exits-v1'
    started_at_utc = $started
    completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    host = $env:COMPUTERNAME
    executable = $exe
    executable_sha256 = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
    case_count = $results.Count
    failures = @($failures)
    cases = @($results)
}
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $output 'summary.json') -Encoding utf8
if ($failures.Count) { throw "Guest-exit findings: $($failures -join ', ')" }
