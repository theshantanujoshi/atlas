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
function Get-Stats([double[]]$Values) {
    if ($Values.Count -eq 0 -or @($Values | Where-Object { -not [double]::IsFinite($_) }).Count -ne 0) {
        throw 'Benchmark metric has no finite raw samples.'
    }
    $sorted = @($Values | Sort-Object)
    $middle = [int][math]::Floor($sorted.Count / 2)
    $median = if ($sorted.Count % 2 -eq 0) {
        ($sorted[$middle - 1] + $sorted[$middle]) / 2
    } else { $sorted[$middle] }
    return @{ median = $median; p95 = $sorted[[int][math]::Ceiling(0.95 * $sorted.Count) - 1] }
}
function Assert-Observed([string]$Name, [double]$Reported, [double]$Observed, [double]$Limit) {
    $tolerance = 1e-9 * [math]::Max(1, [math]::Abs($Observed))
    if (-not [double]::IsFinite($Reported) -or [math]::Abs($Reported - $Observed) -gt $tolerance) {
        throw "$Name summary differs from raw samples: reported=$Reported observed=$Observed"
    }
    Assert-AtMost $Name $Observed $Limit
}

$summaryData = Get-Content -Raw -LiteralPath $Summary | ConvertFrom-Json
$rows = @(Import-Csv -LiteralPath $Samples)
$hash = (Get-FileHash -LiteralPath $Samples -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -ne $summaryData.csv_sha256) { throw 'Benchmark CSV hash differs from the validated summary' }
if ($rows.Count -ne 930 -or [int]$summaryData.row_count -ne 930 -or
    [int]$summaryData.samples_per_configuration -ne 30) {
    throw 'Benchmark evidence does not contain 30 complete samples and 930 rows'
}
$seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($row in $rows) {
    $workload = [string]$row.workload
    $count = [int]$row.vm_count
    $sample = [int]$row.sample_index
    $worker = [int]$row.worker_index
    if ($workload -notin @('cpu', 'startup', 'console') -or $count -notin @(1, 2, 4, 8) -or
        ($workload -eq 'console' -and $count -ne 1) -or $sample -lt 0 -or $sample -ge 30 -or
        $worker -lt 0 -or $worker -ge $count -or
        [long]$row.seed -ne (0x12345678L + $worker) -or
        [long]$row.guest_commit_bytes -ne 1MB -or
        -not $seen.Add("$workload/$count/$sample/$worker")) {
        throw 'Benchmark raw sample identity, seed, or guest commitment is invalid'
    }
    $firstOutputMs = [double]$row.guest_first_output_ms
    if (-not [double]::IsFinite($firstOutputMs) -or $firstOutputMs -lt 0) {
        throw 'Benchmark raw sample lacks a first output measurement'
    }
    if ($workload -eq 'cpu' -and
        ([long]$row.iterations -ne 100000000 -or $row.guest_checksum -ne $row.native_checksum -or
         [double]$row.native_ms -le 0 -or [double]$row.guest_useful_ms -le 0 -or
         $row.overlap_confirmed -ne '1' -or [int]$row.console_bytes -ne 2)) {
        throw 'CPU raw sample failed checksum, timing, or overlap validation'
    }
    if ($workload -eq 'console' -and [int]$row.console_bytes -ne 4096) {
        throw 'Console raw sample has an invalid output byte count'
    }
    if ($workload -eq 'startup' -and
        ([double]$row.worker_process_start_ms -le 0 -or [double]$row.worker_shutdown_ms -le 0)) {
        throw 'Startup raw sample lacks process lifetime measurements'
    }
}
foreach ($workload in @('cpu', 'startup', 'console')) {
    $counts = if ($workload -eq 'console') { @(1) } else { @(1, 2, 4, 8) }
    foreach ($count in $counts) {
        for ($sample = 0; $sample -lt 30; ++$sample) {
            for ($worker = 0; $worker -lt $count; ++$worker) {
                if (-not $seen.Contains("$workload/$count/$sample/$worker")) {
                    throw "Missing benchmark raw sample: $workload/$count/$sample/$worker"
                }
            }
        }
    }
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

$cpu1Rows = @($rows | Where-Object { $_.workload -eq 'cpu' -and $_.vm_count -eq '1' })
$cpu8Rows = @($rows | Where-Object { $_.workload -eq 'cpu' -and $_.vm_count -eq '8' })
$cpu8Batches = @($cpu8Rows | Where-Object { $_.worker_index -eq '0' })
$startup8Rows = @($rows | Where-Object { $_.workload -eq 'startup' -and $_.vm_count -eq '8' })
$startup8Batches = @($startup8Rows | Where-Object { $_.worker_index -eq '0' })
$consoleRows = @($rows | Where-Object { $_.workload -eq 'console' })
$cpu1Ratio = Get-Stats @($cpu1Rows | ForEach-Object { [double]$_.guest_useful_ms / [double]$_.native_ms })
$cpu8Ratio = Get-Stats @($cpu8Rows | ForEach-Object { [double]$_.guest_useful_ms / [double]$_.native_ms })
$cpu8Wall = Get-Stats @($cpu8Batches | ForEach-Object { [double]$_.batch_wall_ms })
$startup8Wall = Get-Stats @($startup8Batches | ForEach-Object { [double]$_.batch_wall_ms })
$startup8Process = Get-Stats @($startup8Rows | ForEach-Object { [double]$_.worker_process_start_ms })
$consoleExecution = Get-Stats @($consoleRows | ForEach-Object { [double]$_.guest_execution_ms })
Assert-Observed 'one-VM CPU ratio median' $cpu1.guest_to_native_useful_ratio.median $cpu1Ratio.median 2.5
Assert-Observed 'one-VM CPU ratio p95' $cpu1.guest_to_native_useful_ratio.p95 $cpu1Ratio.p95 3.0
Assert-Observed 'eight-VM CPU ratio median' $cpu8.guest_to_native_useful_ratio.median $cpu8Ratio.median 2.5
Assert-Observed 'eight-VM CPU ratio p95' $cpu8.guest_to_native_useful_ratio.p95 $cpu8Ratio.p95 3.5
Assert-Observed 'eight-VM CPU group wall p95 ms' $cpu8.batch_wall_ms.p95 $cpu8Wall.p95 250
Assert-Observed 'eight-VM full lifecycle p95 ms' $startup8.batch_wall_ms.p95 $startup8Wall.p95 500
Assert-Observed 'eight-VM worker process start p95 ms' $startup8.worker_process_start_ms.p95 $startup8Process.p95 60
Assert-Observed 'console execution p95 ms' $console.guest_execution_ms.p95 $consoleExecution.p95 40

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
