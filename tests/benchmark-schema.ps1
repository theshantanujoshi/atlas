[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$lines = @(& $Executable --samples 1 --warmups 0)
if ($LASTEXITCODE -ne 0) { throw "Benchmark exited $LASTEXITCODE" }
$rows = @($lines | ConvertFrom-Csv)
if ($rows.Count -ne 31) { throw "Expected 15 CPU, 15 cold-start and one console row, got $($rows.Count)" }
$required = @('workload','vm_count','sample_index','worker_index','seed','iterations',
    'guest_checksum','native_checksum','guest_setup_ms','guest_first_output_ms',
    'guest_useful_ms','guest_execution_ms','guest_teardown_ms','worker_process_start_ms',
    'worker_control_ms','guest_commit_bytes','worker_private_bytes','worker_working_set_bytes',
    'worker_handles','supervisor_private_bytes','supervisor_handles','native_ms',
    'console_bytes','batch_wall_ms','overlap_confirmed','worker_shutdown_ms','batch_shutdown_ms')
foreach ($field in $required) {
    if (-not $rows[0].PSObject.Properties[$field]) { throw "Missing benchmark CSV field: $field" }
}
foreach ($count in @(1,2,4,8)) {
    $group = @($rows | Where-Object { $_.workload -eq 'cpu' -and [int]$_.vm_count -eq $count })
    if ($group.Count -ne $count) { throw "Missing CPU scale rows for $count VMs" }
    foreach ($row in $group) {
        if ($row.guest_checksum -ne $row.native_checksum) { throw 'Guest and native checksums differ' }
        if ($row.overlap_confirmed -ne '1') { throw 'CPU workers were not simultaneously running' }
        if ([int]$row.iterations -ne 100000000 -or [double]$row.guest_useful_ms -le 0 -or
            [double]$row.native_ms -le 0 -or [double]$row.worker_private_bytes -le 0) {
            throw 'CPU benchmark sample lacks real measurements'
        }
    }
    $cold = @($rows | Where-Object { $_.workload -eq 'startup' -and [int]$_.vm_count -eq $count })
    if ($cold.Count -ne $count) { throw "Missing fresh-process startup rows for $count VMs" }
    foreach ($row in $cold) {
        if ([double]$row.worker_process_start_ms -le 0 -or [double]$row.guest_setup_ms -le 0 -or
            [double]$row.worker_shutdown_ms -le 0 -or [double]$row.batch_shutdown_ms -le 0) {
            throw 'Cold-start benchmark did not measure process and WHP lifetime'
        }
    }
}
$console = @($rows | Where-Object { $_.workload -eq 'console' })
if ($console.Count -ne 1 -or [int]$console[0].console_bytes -ne 4096 -or
    [double]$console[0].guest_execution_ms -le 0) { throw 'Console benchmark sample is missing' }
Write-Host 'PASS benchmark CSV schema, known workload checksums, all four scales and supported console'
