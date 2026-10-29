[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Summary,
    [Parameter(Mandatory)][string]$Samples
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-AtMost([string]$Name, [double]$Actual, [double]$Limit) {
    if (-not [double]::IsFinite($Actual) -or $Actual -gt $Limit) {
        throw "$Name is $Actual; limit is $Limit"
    }
}

$summaryData = Get-Content -Raw -LiteralPath $Summary | ConvertFrom-Json
$rows = @(Import-Csv -LiteralPath $Samples)
$hash = (Get-FileHash -LiteralPath $Samples -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -ne $summaryData.csv_sha256) { throw 'Benchmark CSV hash differs from the validated summary' }
if ($rows.Count -ne 930 -or [int]$summaryData.row_count -ne 930 -or
    [int]$summaryData.samples_per_configuration -ne 30) {
    throw 'Benchmark evidence does not contain 30 complete samples and 930 rows'
}
foreach ($group in @($rows | Group-Object workload, vm_count, sample_index)) {
    $wall = [double]$group.Group[0].batch_wall_ms
    if (@($group.Group | Where-Object { [double]$_.batch_wall_ms -ne $wall }).Count -ne 0) {
        throw 'Inconsistent batch_wall_ms across worker rows'
    }
    if ($group.Group[0].workload -eq 'startup') {
        $shutdown = [double]$group.Group[0].batch_shutdown_ms
        if (@($group.Group | Where-Object { [double]$_.batch_shutdown_ms -ne $shutdown }).Count -ne 0) {
            throw 'Inconsistent batch_shutdown_ms across worker rows'
        }
    }
}

$cpu1 = $summaryData.groups.cpu_1.metrics
$cpu8 = $summaryData.groups.cpu_8.metrics
$startup8 = $summaryData.groups.startup_8.metrics
$console = $summaryData.groups.console_1.metrics

Assert-AtMost 'one-VM CPU ratio median' $cpu1.guest_to_native_useful_ratio.median 2.5
Assert-AtMost 'one-VM CPU ratio p95' $cpu1.guest_to_native_useful_ratio.p95 3.0
Assert-AtMost 'eight-VM CPU ratio median' $cpu8.guest_to_native_useful_ratio.median 2.5
Assert-AtMost 'eight-VM CPU ratio p95' $cpu8.guest_to_native_useful_ratio.p95 3.5
Assert-AtMost 'eight-VM CPU group wall p95 ms' $cpu8.batch_wall_ms.p95 250
Assert-AtMost 'eight-VM full lifecycle p95 ms' $startup8.batch_wall_ms.p95 500
Assert-AtMost 'eight-VM worker process start p95 ms' $startup8.worker_process_start_ms.p95 60
Assert-AtMost 'console execution p95 ms' $console.guest_execution_ms.p95 40

$cpuRows = @($rows | Where-Object { $_.workload -eq 'cpu' })
if (@($cpuRows | Where-Object { $_.overlap_confirmed -ne '1' }).Count -ne 0) {
    throw 'A CPU benchmark row lacks confirmed guest overlap'
}
$startupRows = @($rows | Where-Object { $_.workload -eq 'startup' -and [int]$_.vm_count -eq 8 })
if ($startupRows.Count -ne 240) { throw 'Eight-VM startup evidence is incomplete' }
$aggregateMaximum = ($startupRows | Group-Object sample_index | ForEach-Object {
    ($_.Group | Measure-Object -Property worker_private_bytes -Sum).Sum
} | Measure-Object -Maximum).Maximum
Assert-AtMost 'eight ready workers maximum private bytes' $aggregateMaximum (24 * 1MB)

Write-Host ('PASS benchmark acceptance: 30 samples/configuration, saved hash, overlap, ' +
    'CPU/startup/memory/capacity/console thresholds')
