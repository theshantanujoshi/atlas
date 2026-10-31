[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$WorkerTests,
    [Parameter(Mandatory)][string]$HardwareTests,
    [Parameter(Mandatory)][string]$FixtureDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $FixtureDirectory -Force | Out-Null

function Invoke-Captured([string]$Program, [string[]]$Arguments) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Program
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw 'Cannot start diagnostic fixture' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) { throw 'Diagnostic fixture exceeded 30 seconds' }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        return @{ Exit = $process.ExitCode; Out = $stdout.Result; Err = $stderr.Result }
    } finally {
        if ($process.Id -and -not $process.HasExited) {
            $process.Kill()
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
    }
}

function Get-Records([string]$Output) {
    return @($Output -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
}

$script = Join-Path $FixtureDirectory 'deadline.txt'
Set-Content -LiteralPath $script -Encoding utf8 -Value @(
    'create vm loop 1024 20', 'configure vm', 'start vm', 'wait vm', 'quit'
)
$run = Invoke-Captured $Executable @('--script', $script)
if ($run.Exit -ne 1) { throw "Deadline fixture exited $($run.Exit), expected 1" }
$records = @(Get-Records $run.Err)
if (@($records | Where-Object { $_.event -eq 'health' -and $_.stage -eq 'initialize' -and $_.outcome -eq 'ready' }).Count -ne 1) {
    throw 'Supervisor startup health was not emitted'
}
if (@($records | Where-Object { $_.event -eq 'health' -and $_.stage -eq 'shutdown' -and $_.outcome -eq 'degraded' }).Count -ne 1) {
    throw 'Supervisor exit health was not emitted'
}
$runFailure = @($records | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -eq 'vm' -and $_.stage -eq 'run' -and
    $_.outcome -eq 'failed' -and $_.message -match 'deadline'
})
if ($runFailure.Count -lt 1) { throw 'Guest deadline failure lacks an actionable structured record' }
foreach ($record in $records) {
    if ($record.PSObject.Properties.Name -contains 'output_hex') { throw 'Host diagnostic contains guest output' }
    if ($record.message.Length -gt 512) { throw 'Host diagnostic message exceeds its bound' }
}

$commandScript = Join-Path $FixtureDirectory 'command-errors.txt'
Set-Content -LiteralPath $commandScript -Encoding utf8 -Value @(
    'unknown incidental', 'list incidental', 'inspect missing', ('x' * 5000), 'quit'
)
$commandRun = Invoke-Captured $Executable @('--script', $commandScript)
if ($commandRun.Exit -ne 1) { throw "Command error fixture exited $($commandRun.Exit), expected 1" }
$commandRecords = @(Get-Records $commandRun.Err | Where-Object { $_.event -eq 'command_failure' })
foreach ($case in @(@('unknown', ''), @('list', ''), @('inspect', 'missing'))) {
    if (@($commandRecords | Where-Object { $_.stage -eq $case[0] -and $_.vm -ceq $case[1] }).Count -ne 1) {
        throw "Command failure $($case[0]) has an incorrect VM identity"
    }
}
if (@($commandRecords | Where-Object {
    $_.stage -eq 'input' -and $_.vm -ceq '' -and $_.message -match '4096'
}).Count -ne 1) { throw 'Oversized command was mislabeled as an initialization failure' }

$faults = Invoke-Captured $WorkerTests @('faults')
if ($faults.Exit -ne 0) { throw "Worker fault fixture failed: $($faults.Out) $($faults.Err)" }
$faultRecords = @(Get-Records $faults.Err)
if (@($faultRecords | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -eq 'fault' -and
    $_.stage -in @('protocol', 'worker') -and $_.outcome -eq 'failed' -and $_.message
}).Count -lt 1) { throw 'Injected worker fault lacks a structured VM failure record' }
# Supervisor-side records always name the VM; only the production worker
# rejecting a request before initialize has no VM name yet.
if (@($faultRecords | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -ceq '' -and $_.stage -eq 'protocol' -and
    $_.outcome -eq 'failed' -and $_.message
}).Count -lt 1) { throw 'Malformed production worker request lacks a structured protocol record' }
if (@($faultRecords | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -eq 'fault' -and $_.message.Length -eq 512 -and
    $_.message -match 'Worker rejected command'
}).Count -lt 1) { throw 'Oversized worker reason was not bounded to 512 bytes' }
foreach ($record in $faultRecords) {
    if ($record.PSObject.Properties.Name -contains 'output_hex') { throw 'Worker diagnostic contains guest output' }
    if ($record.message.Length -gt 512) { throw 'Worker diagnostic message exceeds its bound' }
}
$hardware = Invoke-Captured $HardwareTests @()
if ($hardware.Exit -ne 0) { throw "WHP setup fixture failed: $($hardware.Out) $($hardware.Err)" }
$hardwareRecords = @(Get-Records $hardware.Err)
if (@($hardwareRecords | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -eq 'fault' -and $_.stage -eq 'configure' -and
    $_.outcome -eq 'failed' -and $_.message -match 'WHvSetupPartition'
}).Count -lt 1) { throw 'Injected WHP setup failure lacks a structured record' }
if (@($hardwareRecords | Where-Object {
    $_.event -eq 'vm_failure' -and $_.vm -eq 'cleanup' -and $_.stage -eq 'cleanup' -and
    $_.outcome -eq 'failed' -and $_.message -match 'WHvDeleteVirtualProcessor'
}).Count -lt 1) { throw 'Injected WHP cleanup failure lacks a structured record' }
foreach ($record in $hardwareRecords) {
    if ($record.PSObject.Properties.Name -contains 'output_hex') { throw 'WHP diagnostic contains guest output' }
    if ($record.message.Length -gt 512) { throw 'WHP diagnostic message exceeds its bound' }
}
Write-Host 'PASS bounded supervisor health, guest, worker, protocol, WHP setup and cleanup records'
