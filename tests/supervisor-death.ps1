[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
$startInfo.FileName = $Executable
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$supervisor = [System.Diagnostics.Process]::new()
$supervisor.StartInfo = $startInfo
$ownedWorkers = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
try {
    if (-not $supervisor.Start()) { throw 'Cannot start test-owned supervisor' }
    foreach ($command in @(
        'create first loop 1024 60000', 'configure first', 'start first',
        'create second loop 1024 60000', 'configure second', 'start second'
    )) { $supervisor.StandardInput.WriteLine($command) }
    $supervisor.StandardInput.Flush()
    while ($ownedWorkers.Count -lt 2) {
        $read = $supervisor.StandardOutput.ReadLineAsync()
        if (-not $read.Wait(5000)) { throw 'Supervisor did not report its started workers' }
        if ($null -eq $read.Result) { throw 'Supervisor exited before starting both workers' }
        $event = $read.Result | ConvertFrom-Json
        if ($event.event -in @('error', 'fatal')) { throw $event.message }
        if ($event.event -eq 'start') {
            $worker = [System.Diagnostics.Process]::GetProcessById([int]$event.worker_pid)
            if ($worker.HasExited) { throw 'Worker was not live before supervisor death' }
            $ownedWorkers.Add($worker)
        }
    }
    # Kill only the known test-owned supervisor. Killing its process tree here
    # would hide a broken job lifetime implementation and invalidate this test.
    $supervisor.Kill()
    if (-not $supervisor.WaitForExit(5000)) { throw 'Test-owned supervisor did not exit' }
    foreach ($worker in $ownedWorkers) {
        if (-not $worker.WaitForExit(5000)) { throw "Owned worker $($worker.Id) survived supervisor death" }
    }
    Write-Host 'PASS killing only the supervisor terminates both live worker jobs'
} finally {
    if ($supervisor.Id -and -not $supervisor.HasExited) { $supervisor.Kill(); $null = $supervisor.WaitForExit(5000) }
    foreach ($worker in $ownedWorkers) {
        if (-not $worker.HasExited) { $worker.Kill(); $null = $worker.WaitForExit(5000) }
        $worker.Dispose()
    }
    $supervisor.Dispose()
}
